import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../app/route_contract.dart';
import '../catalogue/knowledge_models.dart';
import 'personal_models.dart';
import 'account_cleanup.dart';
import 'personal_replica.dart';
import 'replica_merge.dart';

abstract interface class PersonalStore {
  Future<String?> read();
  Future<void> write(String snapshot);
}

class HivePersonalStore implements PersonalStore {
  HivePersonalStore({required this.initialize, HiveInterface? hive, this.owner})
    : _hive = hive ?? Hive;
  final HiveInterface _hive;
  final String? owner;
  final Future<void> Function() initialize;
  Future<Box<String>>? _opening;
  Future<void> erase() async {
    if (owner == null) throw StateError('Cannot erase the guest library');
    await initialize();
    await eraseAccountBox(_hive, 'cinevault_personal_v1_$owner');
  }

  Future<Box<String>> _open() async {
    await initialize();
    return _hive.openBox<String>(
      owner == null ? 'cinevault_personal_v1' : 'cinevault_personal_v1_$owner',
    );
  }

  Future<Box<String>> get _box async {
    try {
      return await (_opening ??= _open());
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  @override
  Future<String?> read() async => (await _box).get('snapshot');

  @override
  Future<void> write(String snapshot) =>
      _box.then((box) => box.put('snapshot', snapshot));
}

class PersonalLibrary extends ChangeNotifier {
  PersonalLibrary(this.store, {DateTime Function()? now})
    : now = now ?? DateTime.now;

  final PersonalStore store;
  String? get owner => switch (store) {
    HivePersonalStore(:final owner) => owner,
    _ => null,
  };
  PersonalReplica? _replica;
  VoidCallback? onEdit;
  List<String> get pending => _replica?.pending ?? [];
  int get cursor => _replica!.cursor;
  final DateTime Function() now;
  final _random = Random.secure();
  PersonalState state = PersonalState();
  bool ready = false;
  bool failed = false;
  bool _disposed = false;
  Future<void>? _opening;
  Future<void> _tail = Future.value();

  bool _erased = false;
  Future<void> eraseAccount() async {
    final storage = store;
    if (storage is! HivePersonalStore || owner == null) {
      throw StateError('No account');
    }
    _erased = true;
    await _tail;
    await _opening;
    state = PersonalState();
    ready = false;
    _replica = null;
    await storage.erase();
  }

  Future<void> initialize() => _erased
      ? Future.error(StateError('Deleted library'))
      : ready
      ? Future.value()
      : _opening ??= _open();

  Future<void> _open() async {
    try {
      final raw = await store.read();
      Json? sync;
      if (raw != null) {
        final record = object(jsonDecode(raw));
        final payload = object(record?['personal']);
        if (record?['version'] != 1 || payload == null) {
          throw const FormatException('Unsupported personal storage.');
        }
        state = PersonalState.fromJson(payload);
        sync = record?['sync'] as Json?;
      }
      if (owner != null) _replica = PersonalReplica.open(state, sync);
      ready = true;
      failed = false;
    } catch (_) {
      failed = true;
    } finally {
      _opening = null;
      if (!_disposed) notifyListeners();
    }
  }

  String newId() =>
      '${now().microsecondsSinceEpoch}-'
      '${_random.nextInt(1 << 30).toRadixString(16)}${_random.nextInt(1 << 30).toRadixString(16)}';

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _tail.then((_) async {
      await initialize();
      if (!ready) throw StateError('Personal library is unavailable.');
      return action();
    });
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> _save(PersonalState updated, PersonalReplica? replica) async {
    await store.write(
      jsonEncode({
        'version': 1,
        'personal': updated.toJson(),
        if (replica != null) 'sync': replica.toJson(),
      }),
    );
    final changed = !identical(state, updated);
    state = updated;
    _replica = replica;
    if (changed && !_disposed) notifyListeners();
  }

  Future<void> _commit(
    PersonalState Function(PersonalState) update, {
    bool importing = false,
  }) => _serialize(() async {
    final updated = update(state);
    if (identical(state, updated)) return;
    final replica = _replica?.edit(state, updated, importing: importing);
    final edited = !identical(_replica, replica);
    await _save(updated, replica);
    if (edited && !_disposed) onEdit?.call();
  });

  Future<List<PersonalChange>> prepare(List<String> keys) =>
      _serialize(() async {
        final (replica, batch) = _replica!.prepare(state, keys);
        if (batch.isNotEmpty) await _save(state, replica);
        return batch;
      });

  Future<void> accept(
    List<PersonalChange> page, {
    bool acknowledgement = false,
  }) => _serialize(() async {
    final (replica, updated) = _replica!.accept(
      state,
      page,
      acknowledgement: acknowledgement,
    );
    await _save(updated, replica);
  });

  Future<void> favorite(PersonalTitle title) => _commit((current) {
    final items = {...current.favorites};
    if (items.remove(title.key) == null) items[title.key] = title;
    return current.copy(favorites: items);
  });

  Future<void> hide(PersonalTitle title, {bool hidden = true}) =>
      _commit((current) {
        final items = {...current.hidden};
        if (hidden) {
          items[title.key] = title;
        } else {
          items.remove(title.key);
        }
        return current.copy(hidden: items);
      });

  Future<void> recordVisit(PersonalTitle title) => _commit((current) {
    final existing = current.history[title.key];
    final time = now();
    if (existing != null &&
        time.difference(existing.time) < const Duration(minutes: 10) &&
        existing.title.name == title.name) {
      return current;
    }
    return current.copy(
      history: PersonalState.trimHistory({
        ...current.history,
        title.key: (
          title: existing?.title.enrichedWith(title) ?? title,
          time: time,
        ),
      }),
    );
  });

  Future<void> clearHistory() =>
      _commit((current) => current.copy(history: {}));

  Future<void> saveViewing(Viewing event) => _commit(
    (current) => current.copy(diary: {...current.diary, event.id: event}),
  );

  Future<void> enrichViewing(String id, List<EntityLink> credits) =>
      _commit((current) {
        final event = current.diary[id];
        if (event == null || credits.isEmpty) return current;
        final title = event.title.enrichedWith(
          PersonalTitle(event.title.route, event.title.name, people: credits),
        );
        return current.copy(
          diary: {
            ...current.diary,
            id: Viewing(
              id,
              title,
              event.day,
              rating: event.rating,
              review: event.review,
              notes: event.notes,
            ),
          },
        );
      });

  Future<void> removeViewing(String id) =>
      _commit((current) => current.copy(diary: {...current.diary}..remove(id)));

  Future<void> saveList(
    String id,
    String name,
    String description, {
    PersonalTitle? initial,
  }) => _commit(
    (current) => current.copy(
      lists: {
        ...current.lists,
        id: PersonalCollection(
          id,
          name,
          description,
          current.lists[id]?.titles ??
              (initial == null ? const [] : List.unmodifiable([initial])),
        ),
      },
    ),
  );

  Future<void> removeList(String id) =>
      _commit((current) => current.copy(lists: {...current.lists}..remove(id)));

  Future<void> toggleListMember(
    String id,
    PersonalTitle title, {
    bool? included,
  }) => _commit((current) {
    final list = current.lists[id];
    if (list == null) return current;
    final titles = {for (final entry in list.titles) entry.key: entry};
    if (included ?? !titles.containsKey(title.key)) {
      titles[title.key] = title;
    } else {
      titles.remove(title.key);
    }
    return current.copy(
      lists: {
        ...current.lists,
        id: PersonalCollection(
          id,
          list.name,
          list.description,
          List.unmodifiable(titles.values),
        ),
      },
    );
  });

  Future<void> saveSeason(SeriesSeason season) => _commit(
    (current) =>
        current.copy(seasons: {...current.seasons, season.key: season}),
  );

  Future<void> mark(PersonalTitle episode, {required bool watched}) =>
      _commit((current) {
        if (episode.route is! EpisodeRoute) {
          throw ArgumentError('Expected an episode.');
        }
        final marked = {...current.marked};
        if (watched) {
          marked.putIfAbsent(episode.key, () => (episode: episode, day: now()));
        } else {
          marked.remove(episode.key);
        }
        return current.copy(marked: marked);
      });

  Future<void> merge(PersonalState incoming) => _commit((current) {
    final history = {...current.history};
    for (final entry in incoming.history.entries) {
      final existing = history[entry.key];
      if (existing == null || entry.value.time.isAfter(existing.time)) {
        history[entry.key] = entry.value;
      }
    }
    final diary = {...current.diary};
    for (final event in incoming.diary.values) {
      final existing = diary[event.id];
      diary[event.id] = existing == null
          ? event
          : Viewing.fromJson(
              mergeRecord(null, event.toJson(), existing.toJson()),
            );
    }
    final lists = {...current.lists};
    for (final list in incoming.lists.values) {
      final existing = lists[list.id];
      final titles = {
        for (final t in existing?.titles ?? const <PersonalTitle>[]) t.key: t,
      };
      for (final t in list.titles) {
        titles.putIfAbsent(t.key, () => t);
      }
      lists[list.id] = existing == null
          ? PersonalCollection(
              list.id,
              list.name,
              list.description,
              List.unmodifiable(titles.values),
            )
          : PersonalCollection(
              list.id,
              existing.name,
              mergeRecord(
                null,
                {'description': list.description},
                {'description': existing.description},
              )['description'],
              List.unmodifiable(titles.values),
            );
    }
    return PersonalState(
      diary: diary,
      lists: lists,
      favorites: {...incoming.favorites, ...current.favorites},
      hidden: {...incoming.hidden, ...current.hidden},
      marked: {...incoming.marked, ...current.marked},
      seasons: {...incoming.seasons, ...current.seasons},
      history: PersonalState.trimHistory(history),
    );
  }, importing: true);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
