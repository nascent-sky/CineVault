import 'dart:io';

import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/community.dart';
import 'package:cinevault/cloud/social_discovery.dart';
import 'package:cinevault/models/media.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'sync_device.dart';

Future<void> verifyDiscovery(
  SupabaseClient first,
  SupabaseClient second,
  SupabaseClient third,
  int id,
) async {
  final viewer = SupabaseCommunity(first);
  final friend = SupabaseCommunity(second);
  final other = SupabaseCommunity(third);
  final handle = 'b$id';
  final target = friend.viewer!;
  final me = viewer.viewer!;
  // Start with known sets, including a private viewer.
  await first
      .from('viewing_library')
      .update({'status': 'unmarked'})
      .eq('user_id', me);
  await first
      .from('profiles')
      .update({'members_visible': true})
      .eq('user_id', me);
  await second
      .from('profiles')
      .update({'activity_visible': true})
      .eq('user_id', target);
  await third.from('profiles').insert({
    'activity_visible': true,
    'username': 'c$id',
    'display_name': 'Third',
    'members_visible': true,
    'library_visible': true,
  });
  Future<void> add(
    SupabaseClient c,
    int n,
    String status, {
    String type = 'movie',
  }) async {
    await c.from('viewing_library').insert({
      'media_type': type,
      'tmdb_id': n,
      'status': status,
      'details': {'title': 'Film $n', 'notes': 'private'},
    });
  }

  await add(first, 801, 'lovedIt');
  await add(first, 802, 'watched');
  await add(first, 803, 'planToWatch');
  await add(second, 801, 'likedIt');
  await add(second, 803, 'lovedIt');
  await add(second, 801, 'watched', type: 'tv');
  await add(third, 803, 'likedIt');
  Future<List<SocialTitle>> feed() async =>
      (await viewer.social(SocialView.activity, 1)).page.items;
  Future<List<SocialTitle>> picks() async =>
      (await viewer.social(SocialView.picks, 1)).page.items;
  Future<SocialResults> compare(ComparisonShelf shelf, {MediaKind? kind}) =>
      viewer.social(
        SocialView.compare,
        1,
        handle: handle,
        kind: kind,
        shelf: shelf,
      );
  expect(await feed(), isEmpty);
  expect(await picks(), isEmpty);
  await viewer.setFollowing(target, true);
  final initial = await feed();
  expect(initial.map((e) => e.media.key), ['tv-801', 'movie-803', 'movie-801']);
  expect(initial.map((e) => e.reaction), [
    WatchStatus.watched,
    WatchStatus.lovedIt,
    WatchStatus.likedIt,
  ]);
  expect((await picks()).single.media.id, 803);
  expect(await third.from('community_activity').select(), isEmpty);
  await expectLater(
    first.from('community_activity').insert({'user_id': target}),
    throwsA(isA<PostgrestException>()),
  );
  // A retry or private annotation update must not bump an event.
  Future<void> update(Map<String, dynamic> values) async {
    await second
        .from('viewing_library')
        .update(values)
        .eq('user_id', target)
        .eq('media_type', 'movie')
        .eq('tmdb_id', 801);
  }

  await update({
    'status': 'likedIt',
    'details': {'title': 'Film 801', 'review': 'private'},
  });
  expect((await feed()).last.date, initial.last.date);
  await update({'status': 'lovedIt'});
  final revised = await feed();
  expect(revised, hasLength(3));
  expect(revised.first.media.key, 'movie-801');
  expect(revised.first.reaction, WatchStatus.lovedIt);

  await viewer.setFollowing(other.viewer!, true);
  expect(await feed(), hasLength(4));
  final pick = (await picks()).single;
  expect((pick.likes, pick.loves, pick.username), (1, 1, handle));
  final shared = await compare(ComparisonShelf.shared);
  expect(shared.page.items.single.media.key, 'movie-801');
  final counts = shared.comparison!;
  expect(
    (
      counts.watched,
      counts.shared,
      counts.favorites,
      counts.favoriteUnion,
      counts.score,
    ),
    (4, 1, 1, 2, 33),
  );
  expect(
    (await compare(ComparisonShelf.favorites)).page.items.single.media.key,
    'movie-801',
  );
  expect((await compare(ComparisonShelf.mine)).page.items.single.media.id, 802);
  expect(
    (await compare(
      ComparisonShelf.theirs,
      kind: MediaKind.tv,
    )).page.items.single.media.key,
    'tv-801',
  );
  expect(
    (await compare(
      ComparisonShelf.theirs,
      kind: MediaKind.movie,
    )).page.items.single.media.id,
    803,
  );

  final root = await Directory.systemTemp.createTemp('cinevault-feed-');
  final device = SyncDevice(root);
  addTearDown(() async {
    await device.close();
    await root.delete(recursive: true);
  });
  final cloud = SupabaseLibrary(second, target);
  await device.open(cloud);
  await device.worker.sync();
  final guest = WatchlistItem(
    id: 811,
    type: 'movie',
    title: 'Imported',
    status: WatchStatus.likedIt,
  );
  await device.worker.store.copyGuest([guest]);
  await device.open(cloud);
  await device.worker.sync();
  expect(device.worker.pending, 0);
  expect((await picks()).map((t) => t.media.id), contains(811));
  expect(await feed(), hasLength(4));
  await device.titles.setStatus(
    const Media(id: 811, type: 'movie', title: 'Imported'),
    WatchStatus.lovedIt,
  );
  await device.worker.sync();
  expect((await feed()).first.media.id, 811);
  await device.titles.remove(device.titles.find(811, 'movie')!);
  await device.worker.sync();
  expect(await feed(), hasLength(4));

  await second
      .from('profiles')
      .update({'library_visible': false})
      .eq('user_id', target);
  expect((await feed()).single.username, 'c$id');
  expect((await picks()).single.loves, 0);
  expect((await compare(ComparisonShelf.mine)).comparison, isNull);
  expect(
    await first.from('community_activity').select().eq('user_id', target),
    isEmpty,
  );
  await viewer.setFollowing(other.viewer!, false);
  expect(await picks(), isEmpty);
  expect(await feed(), isEmpty);

  await second
      .from('profiles')
      .update({'library_visible': true, 'activity_visible': true})
      .eq('user_id', target);
  await second.from('viewing_library').insert([
    for (var n = 1000; n < 1027; n++)
      {
        'media_type': 'movie',
        'tmdb_id': n,
        'status': 'likedIt',
        'details': {'title': 'Film $n'},
      },
  ]);
  for (final view in SocialView.values) {
    final firstPage = (await viewer.social(
      view,
      1,
      handle: handle,
      shelf: ComparisonShelf.theirs,
    )).page;
    final next = (await viewer.social(
      view,
      2,
      handle: handle,
      shelf: ComparisonShelf.theirs,
    )).page;
    expect(firstPage.hasMore, isTrue);
    expect(next.hasMore, isFalse);
    final items = [...firstPage.items, ...next.items];
    expect(items.map((t) => t.key).toSet(), hasLength(items.length));
    expect(items.where((t) => t.media.id >= 1000), hasLength(27));
  }
  await second
      .from('profiles')
      .update({'library_visible': false, 'members_visible': false})
      .eq('user_id', target);
  expect(await feed(), isEmpty);
  expect(await picks(), isEmpty);
  expect((await compare(ComparisonShelf.shared)).comparison, isNull);
}
