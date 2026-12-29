import 'dart:convert';
import 'dart:io';

import 'package:cinevault/app/route_contract.dart';
import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/accounts.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/library_sync.dart';
import 'package:cinevault/library/hive_library_store.dart';
import 'package:cinevault/library/personal_library.dart';
import 'package:cinevault/library/personal_models.dart';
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
  Future<void> Function()? beforePersonal;
  bool personalConflict = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (offline) throw const SocketException('Test device offline');
    if (request.method == 'PATCH') {
      final wait = beforePatch;
      beforePatch = null;
      await wait?.call();
    }
    if (request.url.path.endsWith('/sync_personal')) {
      final action = beforePersonal;
      beforePersonal = null;
      await action?.call();
    }
    final response = await client.send(request);
    if (request.url.path.endsWith('/sync_personal') &&
        response.statusCode == 409) {
      personalConflict = true;
    }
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
  final film = PersonalTitle.media(movie);
  final show = PersonalTitle.media(tv);
  const person = PersonalTitle(
    TitleRoute((kind: EntityKind.person, id: 27205)),
    'Person',
  );
  const ep = PersonalTitle(
    EpisodeRoute((seriesId: 27205, seasonNumber: 1, episodeNumber: 1)),
    'Pilot',
  );
  const next = PersonalTitle(
    EpisodeRoute((seriesId: 27205, seasonNumber: 1, episodeNumber: 2)),
    'Next',
  );
  final day = DateTime(2026, 2, 3);
  await local.saveList('list', 'Guest picks', '', initial: film);
  await local.saveViewing(Viewing('first', film, day, notes: 'private'));
  await local.saveViewing(Viewing('repeat', film, day));
  await local.saveSeason(SeriesSeason(show, 1, [ep, next]));
  await local.mark(ep, watched: true);
  await local.recordVisit(person);
  await local.hide(show);
  for (final title in [film, show, person]) {
    await local.favorite(title);
  }
  await b.worker.checkGuest(guest, local);
  expect(b.worker.offerMerge, isTrue);
  await b.worker.decideGuest(true);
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

  expect(a.personal.state.diary.keys, unorderedEquals(['first', 'repeat']));
  expect(a.personal.state.lists['list']!.titles.single.key, film.key);
  expect(a.personal.state.marked.keys.single, ep.key);
  expect(a.personal.state.seasons.values.single.episodes, hasLength(2));
  expect(a.personal.state.favorites, hasLength(3));
  expect(a.personal.state.hidden, isEmpty);
  expect(a.personal.state.history, isEmpty);
  network.offline = true;
  await b.personal.saveViewing(
    Viewing('first', film, day, review: 'offline', notes: 'private'),
  );
  await b.personal.toggleListMember('list', show);
  await b.personal.mark(next, watched: true);
  await b.worker.sync();
  expect(b.worker.state, SyncState.retrying);
  await b.open(SupabaseLibrary(second, owner));
  expect(b.worker.pending, 3);
  network.offline = false;
  // Force a real compare-and-swap race after B pulls and before its RPC.
  network.beforePersonal = () async {
    await a.personal.saveViewing(
      Viewing('first', film, day, notes: 'updated', rating: 4),
    );
    await a.personal.saveList('list', 'Renamed', 'kept');
    await a.personal.mark(ep, watched: false);
    await a.personal.favorite(person);
    await sync(a);
  };
  await sync(b);
  expect(network.personalConflict, isTrue);
  await sync(a);
  for (final d in [a, b]) {
    final state = d.personal.state;
    expect(state.diary['first']!.review, 'offline');
    expect(state.diary['first']!.notes, 'updated');
    expect(state.diary['first']!.rating, 4);
    expect(state.lists['list']!.name, 'Renamed');
    expect(state.lists['list']!.titles, hasLength(2));
    expect(state.marked.keys.single, next.key);
    expect(state.favorites.containsKey(person.key), isFalse);
  }
  await a.personal.removeViewing('repeat');
  await a.personal.toggleListMember('list', film);
  await sync(a);
  await sync(b);
  expect(b.personal.state.lists['list']!.titles.single.key, show.key);
  expect(b.personal.state.diary.keys.single, 'first');
  await b.personal.removeViewing('first');
  // Switch identities with an unsent queue on the same disk.
  await b.titles.remove(item(b));
  final previous = b.worker.cloud;
  await b.close();
  final accounts = SupabaseAccounts(second);
  await accounts.logout();
  await accounts.login(otherEmail, otherPassword);
  await expectLater(previous.changesAfter(0), throwsStateError);
  await expectLater(previous.personalAfter(0, limit: 10), throwsStateError);
  expect(
    await second.from('personal_library').select().eq('user_id', owner),
    isEmpty,
  );
  expect(
    await second
        .from('personal_library')
        .update({'details': {}})
        .eq('user_id', owner)
        .select(),
    isEmpty,
  );
  await expectLater(
    second.rpc(
      'sync_personal',
      params: {
        'owner_id': owner,
        'changes': [
          {'record_key': 'diary:fake', 'details': {}},
        ],
      },
    ),
    throwsA(isA<PostgrestException>().having((e) => e.code, 'denied', '42501')),
  );
  await b.open(SupabaseLibrary(second, accounts.current!.id));
  await sync(b);
  expect(b.titles.items, isEmpty);
  expect(b.personal.state.lists, isEmpty);
  expect(b.worker.store.decided, isFalse);
  await b.worker.checkGuest(guest, local);
  expect(b.worker.offerMerge, isTrue);
  await b.worker.decideGuest(false);
  await b.open(SupabaseLibrary(second, accounts.current!.id));
  expect(b.worker.store.decided, isTrue);
  await sync(b);
  expect(b.titles.items, isEmpty);
  expect(b.personal.state.lists, isEmpty);
  await accounts.logout();
  await accounts.login(email, password);
  await b.open(SupabaseLibrary(second, owner));
  expect(b.worker.pending, 2);
  expect(b.personal.state.lists.keys, contains('list'));
  await sync(b);
  await sync(a);
  expect(a.titles.find(movie.id, movie.type), isNull);
  expect((await guest.open()).items, hasLength(2));
  expect(local.state.lists.keys, contains('list'));
  expect(a.personal.state.diary, isEmpty);
  await a.personal.removeList('list');
  await sync(a);
  await sync(b);
  expect(b.personal.state.lists, isEmpty);
  expect(local.state.diary, hasLength(2));
  expect(local.state.favorites, hasLength(3));
  // Exceed both the RPC batch size and a pull page. Descending revision
  // order would silently skip the earliest viewing on a subsequent pull.
  await a.personal.merge(
    PersonalState(
      diary: {
        for (var i = 0; i < 103; i++)
          'event-$i': Viewing('event-$i', film, day),
      },
    ),
  );
  await sync(a);
  await sync(b);
  expect(
    b.personal.state.diary.keys,
    unorderedEquals(a.personal.state.diary.keys),
  );
  expect(b.personal.state.diary, hasLength(103));
  final cursor = b.personal.cursor;
  await sync(b);
  expect(b.personal.cursor, cursor);
  local.dispose();
}
