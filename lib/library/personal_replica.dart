import '../catalogue/knowledge_models.dart';
import 'personal_models.dart';
import 'replica_merge.dart';

/// Null details represent a deletion. A null revision is an insert.
typedef PersonalChange = ({String key, int? revision, Json? details});

/// Each change has an independent identity, including each repeat viewing,
/// episode and membership. History and hidden suggestions never enter a row.
Map<String, Json> _records(
  PersonalState state,
  Map<String, Json> rows, {
  PersonalState? unchanged,
}) {
  final result = <String, Json>{
    if (!identical(state.diary, unchanged?.diary))
      for (final e in state.diary.values) 'diary:${e.id}': e.toJson(),
    if (!identical(state.favorites, unchanged?.favorites))
      for (final t in state.favorites.values) 'favorite:${t.key}': t.toJson(),
    if (!identical(state.seasons, unchanged?.seasons))
      for (final s in state.seasons.values) 'season:${s.key}': s.toJson(),
    if (!identical(state.marked, unchanged?.marked))
      for (final m in state.marked.values)
        'episode:${m.episode.key}': {
          'episode': m.episode.toJson(),
          'day': calendarDay(m.day),
        },
  };
  if (!identical(state.lists, unchanged?.lists)) {
    for (final list in state.lists.values) {
      if (identical(list, unchanged?.lists[list.id])) continue;
      result['list:${list.id}'] = {
        'id': list.id,
        'name': list.name,
        'description': list.description,
      };
      // Stable positions prevent deleting one item from rewriting its siblings.
      // Concurrent appends at the same position use the route as a tie-breaker.
      var nextPosition = 0;
      for (final title in list.titles) {
        final key = 'member:${Uri.encodeComponent(list.id)}:${title.key}';
        final position = rows[key]?['position'] as int? ?? nextPosition;
        if (position >= nextPosition) nextPosition = position + 1;
        result[key] = {
          'list': list.id,
          'title': title.toJson(),
          'position': position,
        };
      }
    }
  }
  return result;
}

PersonalState _materialize(Map<String, Json> records, PersonalState previous) {
  final members = <String, List<Json>>{};
  final data = <String, List<Json>>{
    'diary': [],
    'favorites': [],
    'seasons': [],
    'episodes': [],
    'lists': [],
    'hidden': [],
    'history': [],
  };
  for (final MapEntry(:key, :value) in records.entries) {
    switch (key.split(':').first) {
      case 'member':
        (members[value['list']] ??= []).add(value);
      case 'diary':
        data['diary']!.add(value);
      case 'favorite':
        data['favorites']!.add(value);
      case 'season':
        data['seasons']!.add(value);
      case 'episode':
        data['episodes']!.add(value);
      case 'list':
        data['lists']!.add({...value});
      default:
        throw const FormatException('Unknown personal record');
    }
  }
  for (final list in data['lists']!) {
    final items = members[list['id']] ?? [];
    items.sort((a, b) {
      final order = (a['position'] as int).compareTo(b['position']);
      return order != 0
          ? order
          : (a['title']['route'] as String).compareTo(b['title']['route']);
    });
    list['titles'] = [for (final item in items) item['title']];
  }
  final restored = PersonalState.fromJson(data);
  return previous.copy(
    diary: restored.diary,
    lists: restored.lists,
    favorites: restored.favorites,
    seasons: restored.seasons,
    marked: restored.marked,
  );
}

/// Stored alongside the account snapshot in the same atomic Hive put.
/// Keep revisions and stable list positions. A pending edit retains its
/// original base until accepted, even if the app closes during a request.
class PersonalReplica {
  PersonalReplica(this.cursor, this.rows);
  final int cursor;
  final Map<String, Json> rows;

  factory PersonalReplica.open(PersonalState state, Json? saved) {
    if (saved == null) {
      // Signed-in snapshots from before personal synchronization.
      return PersonalReplica(0, {}).edit(PersonalState(), state);
    }
    return PersonalReplica(
      saved['cursor'],
      (saved['rows'] as Json).cast<String, Json>(),
    );
  }

  Json toJson() => {'cursor': cursor, 'rows': rows};
  late final List<String> pending = List.unmodifiable([
    for (final e in rows.entries)
      if (e.value.containsKey('base')) e.key,
  ]);

  PersonalReplica edit(
    PersonalState before,
    PersonalState after, {
    bool importing = false,
  }) {
    if (identical(before.diary, after.diary) &&
        identical(before.lists, after.lists) &&
        identical(before.marked, after.marked) &&
        identical(before.seasons, after.seasons) &&
        identical(before.favorites, after.favorites)) {
      return this;
    }
    final old = _records(before, rows, unchanged: after);
    final current = _records(after, rows, unchanged: before);
    final updated = {...rows};
    for (final key in {...old.keys, ...current.keys}) {
      final previous = old[key];
      final value = current[key];
      if (sameRecord(previous, value)) continue;
      final row = {...?rows[key]};
      row.putIfAbsent('base', () => previous);
      if (key.startsWith('member:')) {
        if (value == null) {
          row.remove('position');
        } else {
          row['position'] = value['position'];
        }
      }
      if (importing && previous == null && row['revision'] == null) {
        row['copy'] = true;
      }
      if (!row.containsKey('sending') && sameRecord(value, row['base'])) {
        row.remove('base');
        row.remove('copy');
      }
      if (row.isEmpty) {
        updated.remove(key);
      } else {
        updated[key] = row;
      }
    }
    return PersonalReplica(cursor, updated);
  }

  (PersonalReplica, List<PersonalChange>) prepare(
    PersonalState state,
    List<String> keys,
  ) {
    final records = _records(state, rows);
    final updated = {...rows};
    final batch = <PersonalChange>[];
    for (final key in keys) {
      final row = rows[key];
      if (row == null || !row.containsKey('base')) continue;
      // A create may have committed before its reply was lost. Resolve it
      // before sending a subsequent delete that needs its revision.
      final outgoing =
          records[key] ??
          (row['revision'] == null ? row['sending'] as Json? : null);
      updated[key] = {...row, 'sending': outgoing};
      batch.add((
        key: key,
        revision: row['revision'] as int?,
        details: outgoing,
      ));
    }
    return (PersonalReplica(cursor, updated), batch);
  }

  (PersonalReplica, PersonalState) accept(
    PersonalState state,
    List<PersonalChange> page, {
    required bool acknowledgement,
  }) {
    final updated = {...rows};
    final records = _records(state, rows);
    // A list rename can move its header onto a later page than its members.
    for (final e in rows.entries) {
      if (e.value['detached'] case final Json member) records[e.key] = member;
    }
    var changed = false;
    for (final (:key, :revision, :details) in page) {
      final row = rows[key] ?? {};
      if ((row['revision'] as int? ?? 0) >= revision!) continue;
      final local = records[key];
      final Json? next;
      if (acknowledgement ||
          row.containsKey('sending') && sameRecord(row['sending'], details)) {
        next = local;
      } else if (!row.containsKey('base')) {
        next = details;
      } else if (details == null && row['copy'] == true) {
        next = local;
      } else if (details == null || local == null) {
        next = null;
      } else {
        next = mergeRecord(row['base'] as Json?, local, details);
      }
      updated[key] = {
        'revision': revision,
        if (next != null && key.startsWith('member:'))
          'position': next['position'],
        if (!sameRecord(next, details)) 'base': details,
      };
      if (!sameRecord(local, next)) changed = true;
      if (next == null) {
        records.remove(key);
      } else {
        records[key] = next;
      }
    }
    for (final e in records.entries) {
      if (!e.key.startsWith('member:')) continue;
      final parent = 'list:${e.value['list']}';
      final row = updated[e.key]!;
      if (records.containsKey(parent)) {
        if (row.containsKey('detached')) {
          updated[e.key] = {...row}..remove('detached');
        }
      } else if (updated[parent]?['revision'] != null) {
        // A deleted list also wins against late additions from offline devices.
        final base = row.containsKey('base') ? row['base'] : e.value;
        if (base == null && !row.containsKey('sending')) {
          updated.remove(e.key);
        } else {
          updated[e.key] = {...row, 'base': base}..remove('detached');
        }
      } else {
        updated[e.key] = {...row, 'detached': e.value};
      }
    }
    return (
      PersonalReplica(acknowledgement ? cursor : page.last.revision!, updated),
      changed ? _materialize(records, state) : state,
    );
  }
}
