import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/library_sync.dart';
import 'package:cinevault/library/personal_library.dart';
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
  final personal = <String, PersonalChange>{};
  @override
  Future<List<PersonalChange>> personalAfter(
    int cursor, {
    required int limit,
  }) async {
    final rows = personal.values.where((r) => r.revision! > cursor).toList()
      ..sort((a, b) => a.revision!.compareTo(b.revision!));
    return rows.take(limit).toList();
  }

  @override
  Future<List<PersonalChange>> writePersonal(List<PersonalChange> batch) async {
    await pause?.call();
    final result = <PersonalChange>[];
    for (final change in batch) {
      expect(change.revision, personal[change.key]?.revision);
      result.add(
        personal[change.key] = (
          key: change.key,
          revision: ++revision,
          details: change.details,
        ),
      );
    }
    if (loseAck) {
      loseAck = false;
      throw const SocketException('Reply lost');
    }
    return result;
  }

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

  final title = PersonalTitle.media(film);
  final day = DateTime(2026, 1, 3);

  test(
    'same-day repeats survive legacy snapshot migration, restore and retry',
    () async {
      final snapshot = PersonalState(
        diary: {
          for (final id in ['one', 'two'])
            id: Viewing(id, title, day, notes: 'Private'),
        },
        favorites: {title.key: title},
      );
      await HivePersonalStore(
        initialize: device.init,
        hive: device.hive,
        owner: server.owner,
      ).write(jsonEncode({'version': 1, 'personal': snapshot.toJson()}));
      await device.open(server);
      expect(device.worker.pending, 3);
      server.loseAck = true;
      await device.worker.sync();
      expect(device.worker.state, SyncState.retrying);
      await device.open(server);
      await device.worker.sync();
      expect(device.worker.pending, 0);
      expect(server.revision, 3);
      final backup = LibraryBackup(device.personal.state, [], {});
      final json = jsonEncode(backup.toJson());
      expect(json, isNot(contains('revision')));
      expect(json, isNot(contains('sending')));
      expect(backup.toCsv(), contains('Private'));
      final restored = LibraryBackup.fromJson(jsonDecode(json));
      await device.personal.merge(restored.personal);
      await device.personal.merge(restored.personal);
      expect(device.worker.pending, 0);
      expect(device.personal.state.diary.keys, unorderedEquals(['one', 'two']));
      await device.personal.removeViewing('one');
      await device.worker.sync();
      expect(server.personal['diary:one']!.details, isNull);
      await device.personal.merge(restored.personal);
      await device.worker.sync();
      expect(server.personal['diary:one']!.details!['notes'], 'Private');
      expect(server.personal, hasLength(3));
    },
  );

  test(
    'in-flight favorite removal survives a lost create reply and restart',
    () async {
      await device.personal.favorite(title);
      server.pause = () async {
        await device.personal.favorite(title);
      };
      server.loseAck = true;
      await device.worker.sync();
      server.pause = null;
      await device.open(server);
      expect(device.personal.state.favorites, isEmpty);
      expect(device.worker.pending, 1);
      await device.worker.sync();
      expect(server.personal.values.single.details, isNull);
      expect(device.worker.pending, 0);
      await device.personal.favorite(title);
      await device.worker.sync();
      expect(server.personal.values.single.details!['route'], title.key);
    },
  );

  test('paged members survive a later list header, merges and stale offline additions', () async {
    final titles = [
      for (var i = 1; i <= 104; i++)
        PersonalTitle.media(Media(id: i, type: 'movie', title: 'Movie $i')),
    ];
    const id = 'list:one';
    final other = SyncDevice(
      await Directory.systemTemp.createTemp('sync-other-'),
    );
    addTearDown(() async {
      await other.close();
      await other.directory.delete(recursive: true);
    });
    await device.personal.saveList(id, 'Keep name', '', initial: titles.first);
    final incoming = PersonalState(
      lists: {id: PersonalCollection(id, 'Other', '', titles)},
    );
    await device.personal.merge(incoming);
    await device.personal.merge(incoming);
    await device.worker.sync();
    expect(device.worker.pending, 0);
    expect(server.personal, hasLength(105));
    await device.personal.saveList(id, 'New name', '');
    await device.worker.sync();
    await other.open(server);
    await other.worker.sync();
    expect(
      other.personal.state.lists[id]!.titles.map((t) => t.key),
      titles.map((t) => t.key),
    );
    expect(other.personal.state.lists[id]!.name, 'New name');
    final late = PersonalTitle.media(
      const Media(id: 105, type: 'movie', title: 'Late'),
    );
    await other.personal.toggleListMember(id, late);
    await device.personal.removeList(id);
    await device.worker.sync();
    await other.worker.sync();
    expect(other.worker.pending, 0);
    expect(other.personal.state.lists, isEmpty);
    expect(server.personal.values.every((r) => r.details == null), isTrue);
  });

  test('concurrent list appends converge and removal only queues its own membership', () async {
    final peer = SyncDevice(
      await Directory.systemTemp.createTemp('sync-peer-'),
    );
    addTearDown(() async {
      await peer.close();
      await peer.directory.delete(recursive: true);
    });
    await device.personal.saveList('id', 'Picks', '', initial: title);
    await device.worker.sync();
    await peer.open(server);
    await peer.worker.sync();
    final second = PersonalTitle.media(
      const Media(id: 2, type: 'movie', title: 'Second'),
    );
    final third = PersonalTitle.media(
      const Media(id: 3, type: 'movie', title: 'Third'),
    );
    await peer.personal.toggleListMember('id', third);
    await device.personal.toggleListMember('id', second);
    await device.worker.sync();
    await peer.worker.sync();
    await device.worker.sync();
    for (final d in [device, peer]) {
      expect(d.personal.state.lists['id']!.titles.map((t) => t.key), [
        title.key,
        second.key,
        third.key,
      ]);
      expect(d.worker.pending, 0);
    }
    await device.personal.toggleListMember('id', title);
    expect(device.worker.pending, 1);
    await device.worker.sync();
    await peer.worker.sync();
    expect(peer.personal.state.lists['id']!.titles.map((t) => t.key), [
      second.key,
      third.key,
    ]);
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
