import 'dart:convert';

import 'support/live_sync.dart';
import 'support/live_safety.dart';
import 'support/live_community.dart';
import 'support/live_discovery.dart';

import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/accounts.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/core/material.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

const endpoint = 'http://127.0.0.1:49321';
const mail = 'http://127.0.0.1:49325/api/v1';
const clientKey = 'sb_publishable_local_fixture';

Future<String> emailCode(String address, String subject) async {
  for (var i = 0; i < 30; i++) {
    final inbox = jsonDecode(
      (await http.get(Uri.parse('$mail/messages'))).body,
    );
    for (final message in inbox['messages']) {
      if (message['To'][0]['Address'] != address ||
          !message['Subject'].toString().toLowerCase().contains(subject)) {
        continue;
      }
      final url = Uri.parse('$mail/message/${message['ID']}');
      final body = jsonDecode((await http.get(url)).body)['HTML'];
      return RegExp(r'Code ([0-9]+)').firstMatch(body)!.group(1)!;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  throw StateError('No matching test email');
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  test(
    'real accounts, sync, Community navigation and cross-account RLS',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final storage = DeviceSessions('cinevault.test');
      Future<Supabase> start() => Supabase.initialize(
        url: endpoint,
        publishableKey: clientKey,
        debug: false,
        authOptions: FlutterAuthClientOptions(
          detectSessionInUri: false,
          authFlowType: AuthFlowType.implicit,
          pkceAsyncStorage: _NoPkce(),
          localStorage: storage,
        ),
      );
      final id = DateTime.now().microsecondsSinceEpoch;
      final email = 'a$id@example.org';
      final second = 'b$id@example.org';
      final password = 'Local!$id';
      var instance = await start();
      addTearDown(() => instance.dispose());
      var accounts = SupabaseAccounts(instance.client);
      expect(await accounts.register(email, password), isFalse);
      await accounts.confirm(email, await emailCode(email, 'confirm'));
      final owner = accounts.current!.id;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await storage.hasAccessToken(), isTrue);
      await instance.dispose();
      instance = await start();
      accounts = SupabaseAccounts(instance.client);
      expect(accounts.current?.id, owner);
      await instance.client.auth.refreshSession();

      expect(await accounts.load(owner), isNull);
      final profile = await accounts.save(
        owner,
        Profile(username: 'a$id', displayName: 'Ada', avatar: Avatar.star),
      );
      expect((await accounts.load(owner))!.avatar, Avatar.star);
      final library = SupabaseLibrary(instance.client, owner);
      for (final kind in MediaKind.values) {
        await library.write(
          CloudTitle(
            owner: owner,
            kind: kind,
            tmdbId: 42,
            status: WatchStatus.lovedIt,
            details: const {'notes': 'private'},
          ),
        );
      }
      final page = await library.changesAfter(0);
      expect(page, hasLength(2));
      final deleted = CloudTitle(
        owner: owner,
        kind: page.first.kind,
        tmdbId: 42,
        status: WatchStatus.unmarked,
        revision: page.first.revision,
        deletedAt: DateTime.now(),
      );
      await library.write(deleted);
      expect(
        (await library.changesAfter(page.last.revision!)).single.deletedAt,
        isNotNull,
      );
      await expectLater(
        library.write(deleted),
        throwsA(isA<PostgrestException>()),
      );

      await accounts.logout();
      expect(accounts.current, isNull);
      expect(await storage.hasAccessToken(), isFalse);
      await accounts.sendReset(email);
      final recovered = accounts.changes.firstWhere((member) => member != null);
      await accounts.reset(
        email,
        await emailCode(email, 'reset'),
        '${password}New',
      );
      expect((await recovered)?.id, owner);
      await accounts.logout();
      await expectLater(
        accounts.login(email, password),
        throwsA(isA<AuthException>()),
      );
      await accounts.login(email, '${password}New');
      expect(accounts.current!.id, owner);

      for (final table in ['profiles', 'viewing_library']) {
        final guest = await http.get(Uri.parse('$endpoint/rest/v1/$table'));
        expect(guest.statusCode, anyOf(401, 403));
      }
      final other = SupabaseClient(
        endpoint,
        clientKey,
        authOptions: const AuthClientOptions(
          authFlowType: AuthFlowType.implicit,
        ),
      );
      addTearDown(other.dispose);
      final b = SupabaseAccounts(other);
      await b.register(second, password);
      await b.confirm(second, await emailCode(second, 'confirm'));
      final otherId = b.current!.id;
      await verifySync(
        first: instance.client,
        endpoint: endpoint,
        clientKey: clientKey,
        email: email,
        password: '${password}New',
        otherEmail: second,
        otherPassword: password,
      );
      // Older test accounts can have deliberately shared profiles.
      final visible = await other.from('profiles').select();
      expect(visible.every((row) => row['members_visible'] == true), isTrue);
      expect(visible.where((row) => row['user_id'] == owner), isEmpty);
      expect(await other.from('viewing_library').select(), isEmpty);
      await expectLater(
        other.from('viewing_library').insert({
          'user_id': owner,
          'media_type': 'tv',
          'tmdb_id': 1,
          'status': 'watched',
        }),
        throwsA(isA<PostgrestException>()),
      );
      expect(
        await other
            .from('viewing_library')
            .update({'details': {}})
            .eq('user_id', owner)
            .select(),
        isEmpty,
      );
      await expectLater(
        other.from('profiles').insert({
          'user_id': owner,
          'username': 'x$id',
          'display_name': 'forged',
        }),
        throwsA(isA<PostgrestException>()),
      );
      await accounts.save(
        owner,
        Profile(
          username: profile.username,
          displayName: 'Ada',
          membersVisible: true,
          revision: profile.revision,
        ),
      );
      expect(
        (await other.from('profiles').select().eq('user_id', owner))
            .single['display_name'],
        'Ada',
      );
      expect(
        await other
            .from('profiles')
            .update({'display_name': 'forged'})
            .eq('user_id', owner)
            .select(),
        isEmpty,
      );
      expect(await other.from('viewing_library').select(), isEmpty);
      await accounts.logout();
      await accounts.login(second, password);
      expect(accounts.current!.id, otherId);
      await expectLater(library.changesAfter(0), throwsStateError);
      expect(await accounts.load(otherId), isNull);
      await accounts.logout();
      await accounts.login(email, '${password}New');
      await verifyCommunity(instance.client, other, endpoint, id);
      final third = SupabaseClient(
        endpoint,
        clientKey,
        authOptions: const AuthClientOptions(
          authFlowType: AuthFlowType.implicit,
        ),
      );
      addTearDown(third.dispose);
      final c = SupabaseAccounts(third);
      final thirdEmail = 'c$id@example.org';
      await c.register(thirdEmail, password);
      await c.confirm(thirdEmail, await emailCode(thirdEmail, 'confirm'));
      await verifyDiscovery(instance.client, other, third, id);
      await verifySafety(
        instance.client,
        other,
        third,
        endpoint,
        clientKey,
        password,
        id,
      );
      await c.logout();
      await accounts.logout();
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

// The email-code flow never uses a PKCE verifier.
class _NoPkce implements GotrueAsyncStorage {
  @override
  Future<String?> getItem({required String key}) async => null;
  @override
  Future<void> setItem({required String key, required String value}) async {}
  @override
  Future<void> removeItem({required String key}) async {}
}
