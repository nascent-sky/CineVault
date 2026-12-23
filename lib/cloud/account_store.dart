import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../catalogue/entity_ref.dart';
import '../library/library_repository.dart';
import '../library/personal_models.dart';
import '../models/watchlist_item.dart';
import 'cloud_library.dart';

typedef _Row = Map<String, dynamic>;
typedef LocalChanges = Map<String, WatchlistItem?>;

bool _equal(Object? a, Object? b) {
  if (a is List && b is List) return listEquals(a, b);
  if (a is _Row && b is _Row) {
    return a.length == b.length && a.keys.every((k) => _equal(a[k], b[k]));
  }
  return a == b;
}

String _combine(String first, String second) {
  if (first.isEmpty) return second;
  bool containsBlock(String text, String block) =>
      '\n\n$text\n\n'.contains('\n\n$block\n\n');
  if (second.isEmpty || containsBlock(first, second)) return first;
  if (containsBlock(second, first)) return second;
  return '$first\n\n$second';
}

/// A new title on both devices (or a guest copy) has no common ancestor.
/// Fill gaps, keep the strongest reaction and retain both sets of annotations.
/// For concurrent edits only the fields actually edited locally are replayed.
_Row _merge(_Row? base, _Row local, _Row remote) {
  final result = {...remote};
  for (final field in local.keys) {
    final ours = local[field];
    final theirs = remote[field];
    if (_equal(ours, theirs) || (base != null && _equal(ours, base[field]))) {
      continue;
    }
    if ((field == 'notes' || field == 'review') &&
        (base == null || theirs != base[field])) {
      result[field] = _combine(theirs as String, ours as String);
    } else if (base != null ||
        theirs == null ||
        theirs == '' ||
        (theirs is List && theirs.isEmpty)) {
      result[field] = ours;
    } else if (field == 'status' &&
        WatchStatus.tryParse(ours)!.index >
            WatchStatus.tryParse(theirs)!.index) {
      result[field] = ours;
    }
  }
  return result;
}

/// Account Hive records contain the title, its merge base and any outstanding
/// request together. A single local put commits the edit and its queue entry.
class AccountStore implements LibraryStore {
  AccountStore(this.owner, this.initialize, {HiveInterface? hive})
    : _hive = hive ?? Hive;

  final String owner;
  final Future<void> Function() initialize;
  final HiveInterface _hive;
  late Box<String> _box;
  final _pending = <String>{};
  VoidCallback? onEdit;

  List<String> get pending => _pending.toList();
  int get pendingCount => _pending.length;
  int get cursor => int.parse(_box.get('_cursor') ?? '0');
  bool get decided => _box.containsKey('_guest');
  Future<void> decide(bool copy) =>
      _box.put('_guest', copy ? 'copied' : 'separate');

  _Row _read(String key) => jsonDecode(_box.get(key) ?? '{}') as _Row;
  bool _dirty(_Row row) =>
      row.containsKey('sending') || !_equal(row['local'], row['base']);
  void _index(String key, _Row row) {
    if (_dirty(row)) {
      _pending.add(key);
    } else {
      _pending.remove(key);
    }
  }

  @override
  Future<LibrarySnapshot> open() async {
    await initialize();
    _box = await _hive.openBox<String>('cinevault_viewing_$owner');
    final items = <WatchlistItem>[];
    final achievements = <String>{};
    _pending.clear();
    for (final key in _box.keys.cast<String>()) {
      if (key.startsWith('_achievement:')) achievements.add(_box.get(key)!);
      if (key.startsWith('_')) continue;
      final row = _read(key);
      if (row['local'] case final _Row local) {
        items.add(LibraryBackup.decodeTitle(local));
      }
      _index(key, row);
    }
    return (items: items, achievements: achievements);
  }

  @override
  Future<void> unlock(String id) => _box.put('_achievement:$id', id);

  @override
  Future<void> put(WatchlistItem item) =>
      _edit(item.key, LibraryBackup.encodeTitle(item));
  @override
  Future<void> delete(String key) => _edit(key, null);

  Future<void> _edit(String key, _Row? local) async {
    final row = _read(key)..['local'] = local;
    if (row['guestStatus'] != local?['status']) row.remove('guestStatus');
    await _box.put(key, jsonEncode(row));
    _index(key, row);
    onEdit?.call();
  }

  Future<LocalChanges> copyGuest(List<WatchlistItem> items) async {
    final changes = <String, WatchlistItem?>{};
    final updates = <String, _Row>{};
    for (final item in items) {
      final row = _read(item.key);
      final existing = row['local'] as _Row?;
      final guest = LibraryBackup.encodeTitle(item);
      final merged = existing == null ? guest : _merge(null, guest, existing);
      if (_equal(existing, merged)) continue;
      row['local'] = merged;
      // Keep import provenance across retries and rebases, but never silence
      // a pending reaction that the member made independently of this copy.
      if (merged['status'] != existing?['status']) {
        row['guestStatus'] = merged['status'];
      }
      // Copying a guest-only title is an explicit add, even if the first
      // download later reveals a historical deletion for this same ID.
      if (row['revision'] == null && existing == null) row['copy'] = true;
      updates[item.key] = row;
      changes[item.key] = LibraryBackup.decodeTitle(merged);
    }
    await _commit(updates);
    if (updates.isNotEmpty) onEdit?.call();
    return changes;
  }

  Future<void> _commit(Map<String, _Row> updates) async {
    if (updates.isEmpty) return;
    await _box.putAll(
      updates.map((key, row) => MapEntry(key, jsonEncode(row))),
    );
    updates.forEach(_index);
  }

  /// Save what was sent before starting I/O. If the process dies after the
  /// server commits, the next pull can recognize the lost acknowledgement.
  Future<CloudTitle?> prepare(String key) async {
    final row = _read(key);
    if (!_dirty(row)) return null;
    final local = row['local'] as _Row?;
    final revision = row['revision'] as int?;
    // A pending create might already be committed. Resolve it before sending
    // a subsequent delete, which needs the server's assigned revision.
    final outgoing =
        local ?? (revision == null ? row['sending'] as _Row : null);
    row['sending'] = outgoing;
    await _box.put(key, jsonEncode(row));
    final parts = key.split('-');
    return CloudTitle(
      owner: owner,
      kind: MediaKind.values.byName(parts.first),
      tmdbId: int.parse(parts.last),
      revision: revision,
      status: outgoing == null
          ? WatchStatus.unmarked
          : WatchStatus.tryParse(outgoing['status'])!,
      details: outgoing == null
          ? const {}
          : ({
                ...outgoing,
                if (row['guestStatus'] == outgoing['status'])
                  'guestImport': true,
              }
              ..remove('status')
              ..remove('type')
              ..remove('id')),
      deletedAt: outgoing == null ? DateTime.now().toUtc() : null,
    );
  }

  _Row? _decode(CloudTitle title) {
    if (title.deletedAt != null) return null;
    final data = {
      'title': '${title.kind.name} #${title.tmdbId}',
      'added': title.updatedAt?.toIso8601String(),
      ...title.details,
      'status': title.status.storageKey,
      'type': title.kind.name,
      'id': title.tmdbId,
    };
    return LibraryBackup.encodeTitle(LibraryBackup.decodeTitle(data));
  }

  /// Cursor updates are only for ordered reads, never individual write acks.
  Future<LocalChanges> accept(
    List<CloudTitle> page, {
    bool acknowledgement = false,
  }) async {
    final updates = <String, _Row>{};
    final changes = <String, WatchlistItem?>{};
    for (final title in page) {
      if (title.owner != owner) throw StateError('Wrong library owner');
      final key = '${title.kind.name}-${title.tmdbId}';
      final row = _read(key);
      if ((row['revision'] as int? ?? 0) >= title.revision!) continue;
      final remote = _decode(title);
      final local = row['local'] as _Row?;
      final sent = row.containsKey('sending') && _equal(row['sending'], remote);
      final _Row? next;
      if (acknowledgement || sent) {
        // Another local edit may have arrived during the network request.
        next = local;
      } else if (!_dirty(row)) {
        next = remote;
      } else if (remote == null && row['copy'] == true) {
        next = local;
      } else if (remote == null || local == null) {
        next = null; // A concurrent delete wins over a stale edit.
      } else {
        next = _merge(row['base'] as _Row?, local, remote);
      }
      updates[key] = {
        'revision': title.revision,
        'base': remote,
        if (next != null &&
            row['guestStatus'] == next['status'] &&
            remote?['status'] != next['status'])
          'guestStatus': row['guestStatus'],
        'local': next,
      };
      if (!_equal(next, local)) {
        changes[key] = next == null ? null : LibraryBackup.decodeTitle(next);
      }
    }
    await _commit(updates);
    return changes;
  }

  // Advance only after the provider and Hive have both applied the batch.
  // Interruption before this write is safe because row revisions reject replays.
  Future<void> advance(int revision) =>
      _box.put('_cursor', revision.toString());
}
