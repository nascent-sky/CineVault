import 'dart:async';
import 'dart:io';

import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/library_sync.dart';
import 'package:cinevault/library/personal_models.dart';
import 'package:cinevault/models/media.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/sync_device.dart';

class _Server implements CloudLibrary {
  @override
  final String owner = 'test-user';
  final records = <int, CloudTitle>{};
  int revision = 0;
  bool loseAck = false;
  int reads = 0;
  int writes = 0;
  Future<void> Function()? pause;
  @override
  Future<List<CloudTitle>> changesAfter(int cursor, {int limit = 100}) async {
    reads++;
    final rows = records.values.where((row) => row.revision! > cursor).toList()
      ..sort((a, b) => a.revision!.compareTo(b.revision!));
    return rows.take(limit).toList();
  }

  @override
  Future<CloudTitle> write(CloudTitle row) async {
    writes++;
    await pause?.call();
    expect(row.revision, records[row.tmdbId]?.revision);
    final saved = records[row.tmdbId] = CloudTitle(
      owner: owner,
      kind: row.kind,
      tmdbId: row.tmdbId,
      status: row.status,
      details: row.details,
      updatedAt: DateTime.utc(2026),
      deletedAt: row.deletedAt,
      revision: ++revision,
    );
    if (loseAck) {
      loseAck = false;
      throw const SocketException('Reply lost');
    }
    return saved;
  }
}

void main() {
  const film = Media(id: 1, type: 'movie', title: 'Movie');
  late SyncDevice device;
  late _Server server;
  setUp(() async {
    server = _Server();
    device = SyncDevice(await Directory.systemTemp.createTemp('sync-'));
    await device.open(server);
  });
  tearDown(() async {
    await device.close();
    await device.directory.delete(recursive: true);
  });

  test('pulls multiple pages and retains the cursor across restarts', () async {
    for (var id = 1; id <= 203; id++) {
      await server.write(
        CloudTitle(
          owner: server.owner,
          kind: MediaKind.movie,
          tmdbId: id,
          status: WatchStatus.watched,
          details: {'title': 'Title $id'},
        ),
      );
    }
    await device.worker.sync();
    expect(server.reads, 3);
    expect(device.titles.watchedCount, 203);
    await device.open(server);
    expect(device.worker.store.cursor, 203);
    expect(device.worker.pending, 0);
    expect(device.titles.watchedCount, 203);
    await device.worker.sync();
    expect(server.reads, 4);
  });

  test(
    'editing during a write does not block or discard the next edit',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      server.pause = () async {
        started.complete();
        await release.future;
      };
      await device.titles.setStatus(film, WatchStatus.watched);
      final push = device.worker.sync();
      await started.future;
      await device.titles.setStatus(film, WatchStatus.lovedIt);
      expect(device.worker.sync(), same(push));
      release.complete();
      await push;
      expect(device.worker.pending, 1);
      expect(device.titles.statusOf(1, 'movie'), WatchStatus.lovedIt);
      server.pause = null;
      await device.worker.sync();
      expect(server.records[1]!.status, WatchStatus.lovedIt);
      expect(device.worker.pending, 0);
    },
  );

  test(
    'lost insert acknowledgement and offline delete survive restart',
    () async {
      await device.titles.setStatus(film, WatchStatus.wantToWatch);
      server.loseAck = true;
      await device.worker.sync();
      expect(device.worker.state, SyncState.retrying);
      await device.titles.remove(device.titles.items.single);
      await device.open(server);
      expect(device.titles.items, isEmpty);
      expect(device.worker.pending, 1);
      await device.worker.sync();
      expect(server.records[1]!.deletedAt, isNotNull);
      expect(server.writes, 2);
      expect(device.worker.pending, 0);
    },
  );

  test(
    'guest copy and JSON import deduplicate and retain independent annotations',
    () async {
      final item = WatchlistItem(
        id: 1,
        type: 'movie',
        title: 'Film',
        notes: 'Good',
        userRating: 3.5,
        status: WatchStatus.likedIt,
        genreIds: [28],
        releaseYear: 2025,
      );
      final backup = LibraryBackup(PersonalState(), [item], {});
      final parsed = LibraryBackup.fromJson(backup.toJson());
      await device.titles.mergeBackup((
        items: parsed.watchlist,
        achievements: {},
      ));
      final guest = WatchlistItem(
        id: 1,
        type: 'movie',
        title: 'Film',
        notes: 'Not Good',
        review: 'Guest',
        status: WatchStatus.lovedIt,
      );
      for (var i = 0; i < 2; i++) {
        await device.titles.applyReplica(
          () => device.worker.store.copyGuest([guest]),
        );
      }
      expect(device.worker.pending, 1);
      await device.worker.sync();
      await device.open(server);
      final result = device.titles.items.single;
      expect(result.userRating, 3.5);
      expect(result.notes, 'Good\n\nNot Good');
      expect(result.review, 'Guest');
      expect(result.status, WatchStatus.lovedIt);
      expect(result.genreIds, [28]);
      expect(result.releaseYear, 2025);
      expect(
        LibraryBackup(PersonalState(), [result], {}).toCsv(),
        contains('Guest'),
      );
    },
  );

  test('sync acknowledgement keeps Quick Log undo valid', () async {
    final log = await device.titles.quickLog(film);
    await device.worker.sync();
    await device.titles.undoQuickLog(log!);
    await device.worker.sync();
    expect(server.records[1]!.deletedAt, isNotNull);
  });
}
