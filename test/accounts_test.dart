import 'dart:async';
import 'dart:io';

import 'package:cinevault/app/library_session.dart';
import 'package:cinevault/app/route_contract.dart';
import 'package:cinevault/ui/settings.dart';
import 'package:cinevault/cloud/account_store.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/library/hive_library_store.dart';
import 'package:cinevault/library/personal_library.dart';
import 'package:hive/hive.dart';
import 'package:provider/provider.dart';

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

class _EmptyCloud implements CloudLibrary {
  _EmptyCloud(this.owner);
  @override
  final String owner;
  int reads = 0;
  @override
  Future<List<CloudTitle>> changesAfter(int revision, {int limit = 100}) async {
    reads++;
    return [];
  }

  @override
  Future<List<PersonalChange>> personalAfter(
    int cursor, {
    required int limit,
  }) async => [];
  @override
  Future<List<PersonalChange>> writePersonal(List<PersonalChange> batch) =>
      throw StateError('Unexpected upload');
  @override
  Future<CloudTitle> write(CloudTitle title) =>
      throw StateError('Unexpected upload');
}

void main() {
  test('direct account and policy routes round trip', () {
    for (final page in SettingsView.values) {
      final parsed = parseCineRoute(SettingsRoute(page).uri) as SettingsRoute;
      expect(parsed.view, page);
    }
    expect(SettingsRoute(SettingsView.deletion).uri.path, '/delete-account');
    expect(
      const Profile(
        username: 'private',
        displayName: 'Private',
        activityVisible: true,
        libraryVisible: true,
      ).toRow()['activity_visible'],
      isFalse,
    );
  });

  testWidgets(
    'guest deletion link requires sign-in and exposes no destructive action',
    (tester) async {
      final accounts = _Accounts();
      addTearDown(accounts.events.close);
      await tester.pumpWidget(
        Provider<Accounts>.value(
          value: accounts,
          child: MaterialApp(
            theme: cineTheme(),
            home: const Scaffold(body: SettingsPage(SettingsView.deletion)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.text('Delete permanently'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('Forgot password?'), findsOneWidget);
    },
  );

  testWidgets(
    'real session host isolates the guest and shows consent and manual sync',
    (tester) async {
      final accounts = _Accounts();
      addTearDown(accounts.events.close);
      const owner = 'test-member';
      final cloud = _EmptyCloud(owner);
      Future<void> init() async {}
      late Directory dir;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('session-');
        Hive.init(dir.path);
        final guest = HiveLibraryStore(initializeHive: init);
        await guest.open();
        await guest.put(
          WatchlistItem(id: 1, type: 'movie', title: 'Guest only'),
        );
        await AccountStore(owner, init).open();
        await HivePersonalStore(initialize: init).read();
        await HivePersonalStore(initialize: init, owner: owner).read();
        await Hive.openBox<String>('appearance_preferences');
        await Hive.openBox<bool>('browsing_preferences');
      });
      addTearDown(() async {
        await Hive.close();
        Hive.resetAdapters();
        await dir.delete(recursive: true);
      });
      final performance = AppPerformance();
      final transport = TmdbTransport(
        credential: () async => 'fixture',
        performance: performance,
        client: MockClient(TmdbFixture().respond),
      );
      addTearDown(transport.close);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        LibrarySession(
          accounts: accounts,
          cloud: (_) => cloud,
          catalogue: CatalogueRepository(transport),
          performance: performance,
          startupWatch: Stopwatch()..start(),
          initializeHive: init,
        ),
      );
      await tester.pumpAndSettle();
      await tester.binding.handlePushRoute('/library/watchlist');
      await tester.pumpAndSettle();
      WatchlistProvider library() => tester
          .element(find.text('My Library').last)
          .read<WatchlistProvider>();
      expect(library().items.single.title, 'Guest only');
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      await accounts.login(owner, 'password');
      await tester.pumpAndSettle();
      expect(find.text('Merge library'), findsOneWidget);
      expect(find.text('Keep separate'), findsOneWidget);
      expect(library().items, isEmpty);
      final reads = cloud.reads;
      await tester.tap(find.text('Synced'));
      await tester.pumpAndSettle();
      expect(cloud.reads, greaterThan(reads));
      await accounts.logout();
      await tester.pumpAndSettle();
      expect(library().items.single.title, 'Guest only');
      expect(find.text('Synced'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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

  for (final recovery in [false, true]) {
    testWidgets(
      'enter a ${recovery ? "reset" : "signup"} code on a second device',
      (tester) async {
        final accounts = _Accounts();
        addTearDown(accounts.events.close);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: AccountButton(accounts: accounts)),
          ),
        );
        Future<void> tap(String label) async {
          final target = find.text(label);
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap('Sign in');
        if (recovery) await tap('Forgot password?');
        await tap(
          recovery ? 'I have a reset code' : 'I have a confirmation code',
        );
        await tester.enterText(
          find.byType(TextField).first,
          'second@example.org',
        );
        await tester.enterText(
          find.byKey(const ValueKey('email-code')),
          '01234567',
        );
        if (recovery) {
          await tester.enterText(find.byType(TextField).last, 'new-password');
        }
        final submit = find.byType(FilledButton);
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(accounts.current?.email, 'second@example.org');
      },
    );
  }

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
      expect(find.text('viewer@example.org'), findsOneWidget);
      await enter(1, '12345678');
      await tap(find.byType(FilledButton));
      expect(accounts.current?.email, 'viewer@example.org');
      await tap(find.byTooltip('Choose star avatar'));
      await enter(0, 'CineFan');
      await enter(1, 'Movie fan');
      await enter(2, 'Love documentaries');
      await tap(find.text('Share profile with members'));
      await tap(find.text('Public profile'));
      await tap(find.text('Share viewing shelves'));
      await tap(find.text('Share activity with followers'));
      await tap(find.text('Save profile'));
      expect(accounts.profile?.username, 'cinefan');
      expect(accounts.profile?.avatar, Avatar.star);
      expect(accounts.profile?.membersVisible, isTrue);
      expect(accounts.profile?.publicVisible, isTrue);
      expect(accounts.profile?.libraryVisible, isTrue);
      expect(accounts.profile?.activityVisible, isTrue);
      await tap(find.text('Share profile with members'));
      await tap(find.text('Save profile'));
      expect(accounts.profile?.activityVisible, isFalse);
      expect(accounts.profile?.libraryVisible, isFalse);
      expect(accounts.profile?.publicVisible, isFalse);
      expect(find.text('Profile saved'), findsOneWidget);
      await tap(find.text('Sign out'));
      expect(accounts.current, isNull);
      expect(find.text('Movie fan'), findsNothing);
      await tap(find.text('Forgot password?'));
      await enter(0, 'viewer@example.org');
      await tap(find.byType(FilledButton));
      expect(find.text('viewer@example.org'), findsOneWidget);
      await enter(1, '45678901');
      await enter(2, 'new-password');
      await tap(find.byType(FilledButton));
      expect(find.text('Movie fan'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
