import 'dart:convert';
import 'dart:io';

import 'package:cinevault/cloud/accounts.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/library_sync.dart';
import 'package:cinevault/library/hive_library_store.dart';
import 'package:cinevault/library/personal_library.dart';
import 'package:cinevault/models/media.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'sync_device.dart';

/// Cut only the second client's network. All successful responses come from
/// real Auth/PostgREST, including the forced stale compare-and-swap.
class _Network extends http.BaseClient {
  final client = http.Client();
  bool offline = false;
  Future<void> Function()? beforePatch;
  int conflicts = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (offline) throw const SocketException('Test device offline');
    if (request.method == 'PATCH') {
      final wait = beforePatch;
      beforePatch = null;
      await wait?.call();
    }
    final response = await client.send(request);
    if (response.statusCode == 406) conflicts++;
    return response;
  }

  @override
  void close() => client.close();
}

Future<void> verifySync({
  required SupabaseClient first,
  required String endpoint,
  required String clientKey,
  required String email,
  required String password,
  required String otherEmail,
  required String otherPassword,
}) async {
  final root = await Directory.systemTemp.createTemp('cinevault-sync-');
  final a = SyncDevice(await Directory('${root.path}/a').create());
  final b = SyncDevice(await Directory('${root.path}/b').create());
  final network = _Network();
  SupabaseClient client() => SupabaseClient(
    endpoint,
    clientKey,
    httpClient: network,
    authOptions: const AuthClientOptions(authFlowType: AuthFlowType.implicit),
  );
  var second = client();
  addTearDown(() async {
    await a.close();
    await b.close();
    await second.dispose();
    network.close();
    await root.delete(recursive: true);
  });
  final owner = first.auth.currentUser!.id;
  await SupabaseAccounts(second).login(email, password);
  await a.open(SupabaseLibrary(first, owner));
  await b.open(SupabaseLibrary(second, owner));
  const movie = Media(
    id: 27205,
    type: 'movie',
    title: 'Inception',
    posterPath: '/poster.jpg',
    genres: ['Thriller'],
    genreIds: [53],
    originalLanguage: 'en',
  );
  const tv = Media(id: 27205, type: 'tv', title: 'Series');
  WatchlistItem item(SyncDevice d) => d.titles.find(movie.id, movie.type)!;
  Future<void> sync(SyncDevice d) async {
    await d.worker.sync();
    expect(d.worker.state, SyncState.current);
    expect(d.worker.pending, 0);
  }

  await a.titles.setStatus(movie, WatchStatus.likedIt);
  await sync(a);
  await sync(b);
  expect(item(b).genreIds, [53]);
  expect(item(b).status, WatchStatus.likedIt);

  // Merge a duplicate movie with extra information and a distinct TV record.
  final guest = HiveLibraryStore(hive: b.hive, initializeHive: b.init);
  await guest.open();
  await guest.put(
    WatchlistItem(
      id: movie.id,
      type: movie.type,
      title: movie.title,
      status: WatchStatus.wantToWatch,
      notes: 'Guest note',
      userRating: 4.5,
    ),
  );
  await guest.put(WatchlistItem(id: tv.id, type: tv.type, title: tv.title));
  final local = PersonalLibrary(
    HivePersonalStore(hive: b.hive, initialize: b.init),
  );
  await local.saveList('list', 'Guest picks', '');
  await b.worker.checkGuest(guest, local);
  expect(b.worker.offerMerge, isTrue);
  await b.worker.decideGuest(true, b.personal);
  await sync(b);
  expect(b.personal.state.lists.keys, contains('list'));
  expect((await guest.open()).items.length, 2);
  expect(b.titles.items.where((i) => i.key == movie.key), hasLength(1));
  expect(item(b).status, WatchStatus.likedIt);
  await sync(a);
  expect(item(a).notes, 'Guest note');
  expect(item(a).userRating, 4.5);
  expect(a.titles.statusOf(tv.id, tv.type), WatchStatus.wantToWatch);

  network.offline = true;
  await b.titles.setStatus(movie, WatchStatus.lovedIt);
  await b.titles.update(item(b), (
    status: WatchStatus.lovedIt,
    rating: 5.0,
    notes: 'B',
    review: 'Offline review',
    watchedDate: DateTime(2026, 1, 2),
  ));
  await b.worker.sync();
  expect(b.worker.state, SyncState.retrying);
  expect(b.worker.pending, 1);
  final saved = jsonEncode(second.auth.currentSession!.toJson());
  await b.close();
  await second.dispose();
  network.offline = false;
  second = client();
  await second.auth.recoverSession(saved);
  await b.open(SupabaseLibrary(second, owner));
  expect(b.worker.store.decided, isTrue);
  expect(b.worker.pending, 1);
  expect(item(b).review, 'Offline review');
  network.offline = true;
  await b.worker.sync();
  network.offline = false;
  // No manual sync on B after reconnecting.
  for (var i = 0; i < 60 && b.worker.state != SyncState.current; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect(b.worker.state, SyncState.current);
  await sync(a);
  expect(item(a).review, 'Offline review');
  expect(item(a).dateWatched, DateTime(2026, 1, 2));
  expect(item(a).status, WatchStatus.lovedIt);
  expect(item(a).userRating, 5);

  // A commits after B reads but before B's PATCH reaches PostgreSQL.
  await b.titles.update(item(b), (
    status: item(b).status,
    rating: null,
    notes: 'Device B',
    review: item(b).review,
    watchedDate: null,
  ));
  network.beforePatch = () async {
    await a.titles.update(item(a), (
      status: WatchStatus.watched,
      rating: 5.0,
      notes: 'Device A',
      review: 'New review',
      watchedDate: item(a).dateWatched,
    ));
    await sync(a);
  };
  await sync(b);
  expect(network.conflicts, greaterThan(0));
  await sync(a);
  for (final device in [a, b]) {
    expect(item(device).status, WatchStatus.watched);
    expect(item(device).review, 'New review');
    expect(item(device).notes, 'Device A\n\nDevice B');
    expect(item(device).userRating, isNull);
    expect(item(device).dateWatched, isNull);
  }
  await b.titles.setStatus(movie, WatchStatus.likedIt);
  await a.titles.remove(item(a));
  await sync(a);
  await sync(b);
  expect(b.titles.find(movie.id, movie.type), isNull);
  await b.titles.setStatus(movie, WatchStatus.wantToWatch);
  await sync(b);
  await sync(a);
  expect(item(a).status, WatchStatus.wantToWatch);

  // Switch identities with an unsent queue on the same disk.
  await b.titles.remove(item(b));
  final previous = b.worker.cloud;
  await b.close();
  final accounts = SupabaseAccounts(second);
  await accounts.logout();
  await accounts.login(otherEmail, otherPassword);
  await expectLater(previous.changesAfter(0), throwsStateError);
  await b.open(SupabaseLibrary(second, accounts.current!.id));
  await sync(b);
  expect(b.titles.items, isEmpty);
  expect(b.personal.state.lists, isEmpty);
  expect(b.worker.store.decided, isFalse);
  await b.worker.checkGuest(guest, local);
  expect(b.worker.offerMerge, isTrue);
  await b.worker.decideGuest(false, b.personal);
  await b.open(SupabaseLibrary(second, accounts.current!.id));
  expect(b.worker.store.decided, isTrue);
  await sync(b);
  expect(b.titles.items, isEmpty);
  expect(b.personal.state.lists, isEmpty);
  await accounts.logout();
  await accounts.login(email, password);
  await b.open(SupabaseLibrary(second, owner));
  expect(b.worker.pending, 1);
  expect(b.personal.state.lists.keys, contains('list'));
  await sync(b);
  await sync(a);
  expect(a.titles.find(movie.id, movie.type), isNull);
  expect((await guest.open()).items, hasLength(2));
  expect(local.state.lists.keys, contains('list'));
  local.dispose();
}
