import 'dart:convert';
import 'dart:io';

import 'package:cinevault/app/route_contract.dart';
import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/accounts.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/community.dart';
import 'package:cinevault/models/media.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'sync_device.dart';

Future<void> verifyCommunity(
  SupabaseClient first,
  SupabaseClient second,
  String endpoint,
  int id,
) async {
  final a = SupabaseCommunity(first);
  final b = SupabaseCommunity(second);
  final owner = a.viewer!;
  final visitor = b.viewer!;
  final accounts = SupabaseAccounts(first);
  final handle = 'a$id';
  final name = 'Explorer $id';
  await SupabaseAccounts(second).save(
    visitor,
    Profile(
      username: 'b$id',
      displayName: 'Visitor',
      membersVisible: true,
      libraryVisible: true,
    ),
  );
  Future<void> visibility({
    bool shared = true,
    bool public = false,
    bool shelves = false,
  }) async {
    final current = (await accounts.load(owner))!;
    await accounts.save(
      owner,
      Profile(
        username: handle,
        displayName: name,
        biography: 'Films and TV',
        membersVisible: shared,
        publicVisible: public,
        libraryVisible: shelves,
        revision: current.revision,
      ),
    );
  }

  Future<dynamic> anonymous() async {
    final result = await http.post(
      Uri.parse('$endpoint/rest/v1/rpc/community_member'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'handle': handle}),
    );
    expect(result.statusCode, 200, reason: result.body);
    return jsonDecode(result.body);
  }

  Future<List> rows() =>
      second.from('community_titles').select().eq('user_id', owner);
  final library = SupabaseLibrary(first, owner);
  for (final row in await library.changesAfter(0)) {
    if (row.deletedAt == null) {
      await library.write(
        CloudTitle(
          owner: owner,
          kind: row.kind,
          tmdbId: row.tmdbId,
          status: WatchStatus.unmarked,
          revision: row.revision,
          deletedAt: DateTime.now(),
        ),
      );
    }
  }
  Future<CloudTitle> save(
    MediaKind kind,
    int number,
    WatchStatus status, {
    int? revision,
    bool deleted = false,
  }) => library.write(
    CloudTitle(
      owner: owner,
      kind: kind,
      tmdbId: number,
      status: status,
      revision: revision,
      deletedAt: deleted ? DateTime.now() : null,
      details: {
        'title': 'Film $number',
        'releaseYear': 2000 + number,
        'poster': '/art.jpg',
        'notes': 'secret',
        'rating': 5,
        'review': 'secret',
        'watchedDate': 'secret',
      },
    ),
  );
  final film = await save(MediaKind.movie, 1, WatchStatus.likedIt);
  await save(MediaKind.tv, 1, WatchStatus.lovedIt);
  await save(MediaKind.movie, 2, WatchStatus.watched);
  await save(MediaKind.tv, 3, WatchStatus.wantToWatch);
  await save(MediaKind.movie, 4, WatchStatus.unmarked);
  await visibility();
  expect(await anonymous(), isNull);
  expect((await b.member(handle))!.movies, 0);
  expect(await rows(), isEmpty);
  for (final term in ['@$handle', name.toLowerCase()]) {
    final person = (await b.people(1, term)).items.single;
    expect(person.key, owner);
    expect(person.posters, isEmpty);
  }
  await visibility(shelves: true);
  expect(await anonymous(), isNull);
  final member = (await b.member(handle))!;
  expect((member.movies, member.shows), (2, 1));
  expect(member.bio, 'Films and TV');
  expect(member.posters, hasLength(3));
  final publicRows = await rows();
  expect(publicRows, hasLength(4));
  expect(
    publicRows.first.keys,
    unorderedEquals([
      'user_id',
      'media_type',
      'tmdb_id',
      'status',
      'title',
      'poster',
      'release_year',
    ]),
  );
  expect(jsonEncode(publicRows), isNot(contains('secret')));
  expect(
    await second.from('viewing_library').select().eq('user_id', owner),
    isEmpty,
  );
  await expectLater(
    second
        .from('community_titles')
        .update({'title': 'fake'})
        .eq('user_id', owner),
    throwsA(isA<PostgrestException>()),
  );
  for (final shelf in Shelf.values) {
    final page = await b.titles(
      owner,
      1,
      shelf,
      null,
      ShelfOrder.newest,
      'film',
    );
    expect(page.items, hasLength(shelf == Shelf.watched ? 3 : 1));
    if (shelf == Shelf.watched) expect(page.items.first.title, 'Film 2');
  }
  expect(
    (await b.titles(
      owner,
      1,
      Shelf.watched,
      MediaKind.tv,
      ShelfOrder.oldest,
      '1',
    )).items.single.type,
    'tv',
  );
  for (var i = 0; i < 2; i++) {
    await b.setFollowing(owner, true);
  }
  expect((await b.member(handle))!.followed, isTrue);
  expect((await a.member(handle))!.followers, 1);
  // Follow the same route a tap on the follower card opens.
  final follower = (await a.people(
    1,
    '',
    mode: DirectoryMode.followers,
    subject: owner,
  )).items.single;
  final link = CommunityRoute(follower.username).uri;
  final route = parseCineRoute(link) as CommunityRoute;
  final profile = (await a.member(route.username))!;
  expect(profile.key, visitor);
  expect(profile.following, 1);
  expect(profile.movies, 0);
  final dir = await Directory.systemTemp.createTemp('cinevault-community-');
  final device = SyncDevice(dir);
  addTearDown(() async {
    await device.close();
    await dir.delete(recursive: true);
  });
  await device.open(SupabaseLibrary(second, visitor));
  const title = Media(
    id: 27205,
    type: 'movie',
    title: 'Inception',
    posterPath: '/poster.jpg',
  );
  await device.titles.setStatus(title, WatchStatus.lovedIt);
  await device.worker.sync();
  expect((await a.member(route.username))!.movies, 1);
  final shelf = await a.titles(
    visitor,
    1,
    Shelf.loved,
    null,
    ShelfOrder.title,
    '',
  );
  expect(shelf.items.single.posterPath, title.posterPath);
  await device.titles.setStatus(title, WatchStatus.wantToWatch);
  await device.worker.sync();
  expect((await a.member(route.username))!.movies, 0);
  expect(
    (await b.people(
      1,
      '',
      mode: DirectoryMode.following,
      subject: visitor,
    )).items.single.key,
    owner,
  );
  await expectLater(
    second.from('community_follows').insert({
      'follower': owner,
      'target': visitor,
    }),
    throwsA(isA<PostgrestException>()),
  );
  await first.from('community_follows').delete().eq('target', owner);
  expect((await b.member(handle))!.followed, isTrue);
  await visibility(public: true, shelves: true);
  final guest = await anonymous();
  expect(guest['movies'], 2);
  expect(guest['followers'], 0);
  expect(guest.containsKey('email'), isFalse);
  final directory = await http.post(
    Uri.parse('$endpoint/rest/v1/rpc/community_people'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({'term': handle}),
  );
  expect(directory.statusCode, 200, reason: directory.body);
  expect(jsonDecode(directory.body).single['username'], handle);
  final guestShelf = Uri.parse(
    '$endpoint/rest/v1/community_titles?user_id=eq.$owner',
  );
  expect(jsonDecode((await http.get(guestShelf)).body), hasLength(4));
  final changed = await save(
    MediaKind.movie,
    1,
    WatchStatus.lovedIt,
    revision: film.revision,
  );
  expect((await b.member(handle))!.movies, 2);
  await save(
    MediaKind.movie,
    1,
    WatchStatus.unmarked,
    revision: changed.revision,
    deleted: true,
  );
  expect((await anonymous())['movies'], 1);
  await first.from('viewing_library').insert([
    for (var n = 10; n < 36; n++)
      {
        'user_id': owner,
        'media_type': 'movie',
        'tmdb_id': n,
        'status': 'watched',
        'details': {'title': 'Other $n'},
      },
  ]);
  final one = await b.titles(
    owner,
    1,
    Shelf.watched,
    null,
    ShelfOrder.title,
    'Other',
  );
  final two = await b.titles(
    owner,
    2,
    Shelf.watched,
    null,
    ShelfOrder.title,
    'Other',
  );
  expect(one.items.first.title, 'Other 10');
  expect(two.items.last.title, 'Other 35');
  expect(one.hasMore, isTrue);
  expect(two.hasMore, isFalse);
  expect([...one.items, ...two.items].map((m) => m.key).toSet(), hasLength(26));
  await visibility(public: true);
  expect((await anonymous())['movies'], 0);
  expect(jsonDecode((await http.get(guestShelf)).body), isEmpty);
  expect(await rows(), isEmpty);
  await b.setFollowing(owner, false);
  expect((await a.member(handle))!.followers, 0);
  await visibility(shared: false);
  expect(await anonymous(), isNull);
  expect(await b.member(handle), isNull);
  expect((await b.people(1, handle)).items, isEmpty);
  await expectLater(
    b.setFollowing(owner, true),
    throwsA(isA<PostgrestException>()),
  );
}
