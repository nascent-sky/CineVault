import 'dart:io';

import 'package:cinevault/cloud/accounts.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/community.dart';
import 'package:cinevault/cloud/social_discovery.dart';
import 'package:cinevault/library/personal_library.dart';
import 'package:cinevault/models/media.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'sync_device.dart';

// Only the disposable fixture's database owner can provision a moderator.
// The application and all interactions under test use regular user sessions.
Future<String> _fixture(String query) async {
  final result = await Process.run('docker', [
    'exec',
    'cinevault-phase11-test-db-1',
    'psql',
    '-U',
    'postgres',
    '-At',
    '-v',
    'ON_ERROR_STOP=1',
    '-c',
    query,
  ]);
  if (result.exitCode != 0) {
    throw StateError('Local database fixture unavailable');
  }
  return result.stdout.toString().trim();
}

Future<void> verifySafety(
  SupabaseClient first,
  SupabaseClient second,
  SupabaseClient third,
  String endpoint,
  String key,
  String password,
  int id,
) async {
  final viewer = SupabaseCommunity(first);
  final friend = SupabaseCommunity(second);
  final moderator = SupabaseCommunity(third);
  final me = viewer.viewer!;
  final target = friend.viewer!;
  final handle = 'b$id';
  final mod = moderator.viewer!;
  for (final uuid in [me, target, mod]) {
    if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(uuid)) {
      throw StateError('Bad fixture UUID');
    }
  }
  Future<void> privacy(bool activity) async {
    await second
        .from('profiles')
        .update({
          'members_visible': true,
          'library_visible': true,
          'activity_visible': activity,
        })
        .eq('user_id', target);
  }

  Future<List<SocialTitle>> social(SocialView view) async =>
      (await viewer.social(
        view,
        1,
      )).page.items.where((e) => e.username == handle).toList();
  await privacy(true);
  await viewer.setFollowing(target, true);
  await friend.setFollowing(me, true);
  await second.from('viewing_library').insert({
    'media_type': 'movie',
    'tmdb_id': 901,
    'status': 'lovedIt',
    'details': {'title': 'Shared', 'notes': 'secret'},
  });
  expect(await social(SocialView.activity), isNotEmpty);
  expect(await social(SocialView.picks), isNotEmpty);
  await privacy(false);
  expect((await viewer.member(handle))!.movies, greaterThan(0));
  expect(await social(SocialView.activity), isEmpty);
  expect(await social(SocialView.picks), isEmpty);
  await privacy(true);
  expect(await social(SocialView.activity), isEmpty);
  expect(await social(SocialView.picks), isNotEmpty);
  final denied = throwsA(
    isA<PostgrestException>().having((e) => e.code, 'permission', '42501'),
  );
  await expectLater(viewer.safety.queue(), denied);
  await expectLater(viewer.safety.review(1, ReportAction.restrict), denied);
  await expectLater(viewer.safety.report(me, 'self'), denied);
  await viewer.safety.report(target, 'Check biography');
  const film = Media(id: 901, type: 'movie', title: 'Shared');
  await viewer.safety.report(target, 'Check title', title: film);
  await viewer.safety.block(target, true);
  expect((await viewer.safety.blocked()).single.id, target);
  expect(await viewer.member(handle), isNull);
  expect(await friend.member('a$id'), isNull);
  expect((await viewer.people(1, handle)).items, isEmpty);
  expect(
    await first.from('community_titles').select().eq('user_id', target),
    isEmpty,
  );
  expect(await social(SocialView.picks), isEmpty);
  expect(
    (await viewer.social(SocialView.compare, 1, handle: handle)).comparison,
    isNull,
  );
  await expectLater(friend.setFollowing(me, true), denied);
  await expectLater(viewer.safety.report(target, 'hidden'), denied);
  await viewer.safety.block(target, false);
  expect((await viewer.member(handle))!.followed, isFalse);
  expect((await friend.member('a$id'))!.followed, isFalse);
  await _fixture("insert into cinevault_private.moderators values ('$mod')");
  expect(await moderator.safety.moderator(), isTrue);
  final queue = (await moderator.safety.queue())
      .where((r) => r.handle == handle)
      .toList();
  expect(queue, hasLength(2));
  expect(queue.last.evidence, contains('Shared'));
  expect(queue.last.evidence, isNot(contains('secret')));
  await moderator.safety.review(queue.first.id, ReportAction.dismiss);
  await moderator.safety.review(queue.last.id, ReportAction.restrict);
  expect(await viewer.member(handle), isNull);
  expect((await viewer.people(1, handle)).items, isEmpty);
  expect(await friend.member(handle), isNotNull);
  await moderator.safety.review(queue.last.id, ReportAction.restore);
  expect(await viewer.member(handle), isNotNull);

  final stale = SupabaseClient(
    endpoint,
    key,
    authOptions: const AuthClientOptions(authFlowType: AuthFlowType.implicit),
  );
  final account = SupabaseAccounts(second);
  final old = SupabaseAccounts(stale);
  final email = account.current!.email;
  await old.login(email, password);
  final root = await Directory.systemTemp.createTemp('safety-');
  final a = SyncDevice(await Directory('${root.path}/a').create());
  final b = SyncDevice(await Directory('${root.path}/b').create());
  addTearDown(() async {
    await a.close();
    await b.close();
    await stale.dispose();
    await root.delete(recursive: true);
  });
  await a.open(SupabaseLibrary(second, target), lifecycle: account);
  await b.open(SupabaseLibrary(stale, target), lifecycle: old);
  await a.worker.sync();
  await b.worker.sync();
  final guest = PersonalLibrary(
    HivePersonalStore(initialize: a.init, hive: a.hive),
  );
  await guest.saveList('guest', 'Guest', '');
  await a.personal.saveList('account', 'Account', '');
  await a.worker.sync();
  await b.personal.saveList('offline', 'Offline', '');
  await b.titles.setStatus(film, WatchStatus.watched);
  expect(b.worker.pending, greaterThan(0));
  await expectLater(
    a.worker.deleteAccount('wrong-password'),
    throwsA(isA<AuthException>()),
  );
  expect(a.personal.state.lists, contains('account'));
  await expectLater(
    second.rpc('delete_my_account', params: {'expected_owner': me}),
    denied,
  );
  await viewer.safety.block(target, true);
  await a.worker.deleteAccount(password);
  expect(await viewer.safety.blocked(), isEmpty);
  expect(account.current, isNull);
  expect(await old.active(target), isFalse);
  await expectLater(
    stale.from('profiles').insert({
      'username': 'ghost$id',
      'display_name': 'Ghost',
    }),
    throwsA(isA<PostgrestException>()),
  );
  await expectLater(
    stale.from('viewing_library').insert({
      'media_type': 'tv',
      'tmdb_id': 1,
      'status': 'watched',
    }),
    throwsA(isA<PostgrestException>()),
  );
  await b.worker.sync();
  expect(old.current, isNull);
  for (final d in [a, b]) {
    expect(d.worker.pending, 0);
    expect(d.titles.items, isEmpty);
    expect(d.personal.state.lists, isEmpty);
    expect(await d.hive.boxExists('cinevault_viewing_$target'), isFalse);
    expect(await d.hive.boxExists('cinevault_personal_v1_$target'), isFalse);
  }
  expect((await guest.store.read())!, contains('Guest'));
  guest.dispose();
  await expectLater(
    account.login(email, password),
    throwsA(isA<AuthException>()),
  );
  expect(await viewer.member(handle), isNull);
  expect(await SupabaseAccounts(first).active(me), isTrue);
  for (final (table, column) in [
    ('auth.users', 'id'),
    ('auth.sessions', 'user_id'),
    ('auth.refresh_tokens', 'user_id'),
    ('auth.identities', 'user_id'),
    ('public.profiles', 'user_id'),
    ('public.viewing_library', 'user_id'),
    ('public.personal_library', 'user_id'),
    ('public.community_titles', 'user_id'),
    ('public.community_activity', 'user_id'),
    ('cinevault_private.reports', 'target'),
  ]) {
    expect(
      await _fixture("select count(*) from $table where $column='$target'"),
      '0',
      reason: table,
    );
  }
}
