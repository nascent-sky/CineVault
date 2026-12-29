import 'package:supabase_flutter/supabase_flutter.dart';

import '../catalogue/entity_ref.dart';
import '../library/personal_replica.dart';
import '../models/watchlist_item.dart';
import 'accounts.dart';

export '../library/personal_replica.dart' show PersonalChange;

/// One repository per signed-in owner. No implicit import from the device.
abstract interface class CloudLibrary {
  String get owner;
  Future<List<CloudTitle>> changesAfter(int revision, {int limit = 100});

  /// Null revision creates a title. Updates require the last observed revision.
  Future<CloudTitle> write(CloudTitle title);
  Future<List<PersonalChange>> personalAfter(int cursor, {required int limit});
  Future<List<PersonalChange>> writePersonal(List<PersonalChange> batch);
}

class CloudTitle {
  const CloudTitle({
    required this.owner,
    required this.kind,
    required this.tmdbId,
    required this.status,
    this.details = const {},
    this.revision,
    this.updatedAt,
    this.deletedAt,
  });

  final String owner;
  final MediaKind kind;
  final int tmdbId;
  final WatchStatus status;
  final Map<String, dynamic> details;
  final int? revision;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  factory CloudTitle.fromRow(Map<String, dynamic> row) => CloudTitle(
    owner: row['user_id'],
    kind: MediaKind.values.byName(row['media_type']),
    tmdbId: row['tmdb_id'],
    status: WatchStatus.tryParse(row['status'])!,
    details: row['details'],
    revision: row['revision'],
    updatedAt: DateTime.parse(row['updated_at']),
    deletedAt: DateTime.tryParse(row['deleted_at'] ?? ''),
  );
}

class SupabaseLibrary implements CloudLibrary {
  SupabaseLibrary(this._client, this.owner);
  final SupabaseClient _client;
  @override
  final String owner;

  @override
  Future<List<CloudTitle>> changesAfter(int revision, {int limit = 100}) async {
    requireOwner(_client, owner);
    final rows = await _client
        .from('viewing_library')
        .select()
        .eq('user_id', owner)
        .gt('revision', revision)
        .order('revision', ascending: true)
        .limit(limit);
    requireOwner(_client, owner);
    return rows.map(CloudTitle.fromRow).toList();
  }

  PersonalChange _personal(Map<String, dynamic> row) {
    if (row['user_id'] != owner) {
      throw StateError('Wrong personal library owner');
    }
    return (
      key: row['record_key'] as String,
      revision: row['revision'] as int,
      details: row['deleted_at'] == null
          ? row['details'] as Map<String, dynamic>
          : null,
    );
  }

  @override
  Future<List<PersonalChange>> personalAfter(
    int cursor, {
    required int limit,
  }) async {
    requireOwner(_client, owner);
    final rows = await _client
        .from('personal_library')
        .select()
        .eq('user_id', owner)
        .gt('revision', cursor)
        .order('revision', ascending: true)
        .limit(limit);
    requireOwner(_client, owner);
    return rows.map(_personal).toList();
  }

  @override
  Future<List<PersonalChange>> writePersonal(List<PersonalChange> batch) async {
    requireOwner(_client, owner);
    final rows = await _client.rpc<List<Map<String, dynamic>>>(
      'sync_personal',
      params: {
        'owner_id': owner,
        'changes': [
          for (final change in batch)
            {
              'record_key': change.key,
              'revision': change.revision,
              'details': change.details,
            },
        ],
      },
    );
    requireOwner(_client, owner);
    if (rows.length != batch.length) {
      throw StateError('Incomplete acknowledgement');
    }
    return rows.map(_personal).toList();
  }

  @override
  Future<CloudTitle> write(CloudTitle title) async {
    requireOwner(_client, owner);
    if (title.owner != owner ||
        (title.revision == null && title.deletedAt != null)) {
      throw ArgumentError('Invalid owner or new tombstone');
    }
    final table = _client.from('viewing_library');
    final values = {
      'status': title.status.storageKey,
      'details': title.details,
    };
    final row = title.revision == null
        ? await table
              .insert({
                'user_id': owner,
                'media_type': title.kind.name,
                'tmdb_id': title.tmdbId,
                ...values,
              })
              .select()
              .single()
        : await table
              .update({
                ...values,
                'deleted_at': title.deletedAt?.toUtc().toIso8601String(),
              })
              .eq('user_id', owner)
              .eq('media_type', title.kind.name)
              .eq('tmdb_id', title.tmdbId)
              .eq('revision', title.revision!)
              .select()
              .single();
    requireOwner(_client, owner);
    return CloudTitle.fromRow(row);
  }
}
