import 'dart:async';

import 'package:cinevault/app/application.dart';
import 'package:cinevault/catalogue/catalogue_repository.dart';
import 'package:cinevault/cloud/accounts.dart';
import 'package:cinevault/core/network/tmdb_transport.dart';
import 'package:cinevault/core/performance.dart';
import 'package:cinevault/library/library_repository.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:cinevault/providers/watchlist_provider.dart';
import 'package:cinevault/core/material.dart';
import 'package:cinevault/ui/account_dialog.dart';
import 'package:cinevault/ui/design_system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'support/memory_library_store.dart';
import 'support/tmdb_fixture.dart';

class _Accounts implements Accounts {
  final events = StreamController<Member?>.broadcast();
  @override
  Member? current;
  @override
  Stream<Member?> get changes => events.stream;
  Profile? profile;
  @override
  Future<bool> register(String email, String password) async => false;
  @override
  Future<void> confirm(String email, String code) => login(email, code);
  @override
  Future<void> login(String email, String password) async {
    current = (id: email, email: email);
    events.add(current);
  }

  @override
  Future<void> logout() async {
    current = null;
    events.add(null);
  }

  @override
  Future<void> sendReset(String email) async {}
  @override
  Future<void> reset(String email, String code, String password) =>
      login(email, password);
  @override
  Future<Profile?> load(String owner) async => profile;
  @override
  Future<Profile> save(String owner, Profile value) async => profile = value;
}

void main() {
  test('missing or unsafe configuration leaves guest mode available', () async {
    for (final key in ['', 'sb_secret_not_for_clients']) {
      expect(
        await initializeAccounts(url: 'https://example.org', key: key),
        isNull,
      );
    }
    expect(
      await initializeAccounts(
        url: 'http://example.org',
        key: 'sb_publishable_example',
      ),
      isNull,
    );
  });
  testWidgets(
    'session changes leave the guest shelf and device records intact',
    (tester) async {
      final accounts = _Accounts();
      addTearDown(accounts.events.close);
      final item = WatchlistItem(id: 27205, type: 'movie', title: 'Inception');
      final store = MemoryLibraryStore()..titles[item.key] = item;
      final performance = AppPerformance();
      final watchlist = WatchlistProvider(
        LibraryRepository(store),
        performance,
      );
      final transport = TmdbTransport(
        credential: () async => 'fixture',
        performance: performance,
        client: MockClient(TmdbFixture().respond),
      );
      addTearDown(watchlist.dispose);
      addTearDown(transport.close);
      await tester.pumpWidget(
        CineVaultApp(
          accounts: accounts,
          watchlist: watchlist,
          catalogue: CatalogueRepository(transport),
          performance: performance,
          startupWatch: Stopwatch()..start(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.binding.handlePushRoute('/library/watchlist');
      await tester.pumpAndSettle();
      expect(find.text('Sign in'), findsOneWidget);
      await accounts.login('viewer@example.org', 'password');
      await tester.pumpAndSettle();
      await tester.tap(find.text('My profile'));
      await tester.pumpAndSettle();
      expect(find.text('viewer@example.org'), findsOneWidget);
      await accounts.logout();
      await tester.pumpAndSettle();
      expect(find.text('viewer@example.org'), findsNothing);
      await tester.tap(find.byType(CloseButton).last);
      await tester.pumpAndSettle();
      expect(find.text('My Library'), findsWidgets);
      expect(store.titles[item.key], same(item));
      expect(store.puts, 0);
    },
  );

  for (final (width, theme) in [
    (350.0, Brightness.light),
    (1200.0, Brightness.dark),
  ]) {
    testWidgets('optional sign-in, profile and logout at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 700);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final accounts = _Accounts();
      addTearDown(accounts.events.close);
      await tester.pumpWidget(
        MaterialApp(
          theme: cineTheme(theme),
          home: Scaffold(
            body: Center(child: AccountButton(accounts: accounts)),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> enter(int index, String text) async {
        final field = find.byType(TextField).at(index);
        await tester.ensureVisible(field);
        await tester.enterText(field, text);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Sign in'));
      await tap(find.text('Continue as guest'));
      expect(accounts.current, isNull);
      await tap(find.text('Sign in'));
      await tap(find.text('Create account'));
      await enter(0, 'viewer@example.org');
      await enter(1, 'password');
      await tap(find.byType(FilledButton));
      await enter(0, '123456');
      await tap(find.byType(FilledButton));
      expect(accounts.current?.email, 'viewer@example.org');
      await tap(find.byTooltip('Choose star avatar'));
      await enter(0, 'CineFan');
      await enter(1, 'Movie fan');
      await enter(2, 'Love documentaries');
      await tap(find.text('Share profile with members'));
      await tap(find.text('Save profile'));
      expect(accounts.profile?.username, 'cinefan');
      expect(accounts.profile?.avatar, Avatar.star);
      expect(accounts.profile?.membersVisible, isTrue);
      expect(find.text('Profile saved'), findsOneWidget);
      await tap(find.text('Sign out'));
      expect(accounts.current, isNull);
      expect(find.text('Movie fan'), findsNothing);
      await tap(find.text('Forgot password?'));
      await enter(0, 'viewer@example.org');
      await tap(find.byType(FilledButton));
      await enter(0, '456789');
      await enter(1, 'new-password');
      await tap(find.byType(FilledButton));
      expect(find.text('Movie fan'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
