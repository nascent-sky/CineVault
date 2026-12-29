import 'package:cinevault/app/application.dart';
import 'package:cinevault/app/route_contract.dart';
import 'package:cinevault/catalogue/catalogue_repository.dart';
import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/community.dart';
import 'package:cinevault/cloud/social_discovery.dart';
import 'package:cinevault/core/material.dart';
import 'package:cinevault/core/network/tmdb_transport.dart';
import 'package:cinevault/core/performance.dart';
import 'package:cinevault/library/library_repository.dart';
import 'package:cinevault/models/media.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:cinevault/providers/watchlist_provider.dart';
import 'package:cinevault/ui/viewing_status.dart';
import 'package:cinevault/ui/community_safety.dart';
import 'package:cinevault/ui/design_system.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'support/memory_library_store.dart';

class _Community implements Community {
  @override
  CommunitySafety? get safety => null;
  @override
  void invalidate() => changes.value++;
  @override
  String get viewer => 'visitor';
  @override
  final ValueNotifier<int> changes = ValueNotifier(0);
  @override
  Future<SocialResults> social(
    SocialView view,
    int page, {
    String? handle,
    MediaKind? kind,
    ComparisonShelf shelf = ComparisonShelf.shared,
  }) async {
    final title = SocialTitle.fromRow({
      'tmdb_id': 27205,
      'media_type': 'movie',
      'title': 'Inception',
      'username': 'ada',
      'display_name': 'Ada Lovelace',
      'status': 'lovedIt',
      'loves': 1,
      'likes': 1,
      if (view == SocialView.activity) 'reacted_at': '2026-12-23T00:00:00Z',
    });
    return (
      page: CataloguePage(
        items: [title],
        page: page,
        totalResults: 1,
        totalPages: 1,
      ),
      comparison: view == SocialView.compare
          ? const TasteComparison(
              shared: 2,
              watched: 4,
              favorites: 1,
              favoriteUnion: 2,
              mineOnly: 1,
              theirsOnly: 1,
            )
          : null,
    );
  }

  bool followed = false;
  String term = '';
  Shelf? lastShelf;
  (MediaKind?, ShelfOrder, String)? filters;
  static const movie = Media(id: 27205, type: 'movie', title: 'Inception');
  @override
  Future<CommunityMember?> member(String username) async =>
      username == 'missing'
      ? null
      : CommunityMember.fromRow({
          'user_id': username,
          'username': username,
          'display_name': username == 'ada' ? 'Ada Lovelace' : 'Grace Hopper',
          'avatar': 'star',
          'biography': 'Cinema club',
          'public_visible': true,
          'members_visible': true,
          'library_visible': username == 'ada',
          'movies': 1,
          'shows': 2,
          'followers': followed ? 2 : 1,
          'followed': followed,
          'posters': ['/film.jpg', '/poster.jpg', '/test.jpg'],
        });
  @override
  Future<CataloguePage<CommunityMember>> people(
    int page,
    String search, {
    DirectoryMode mode = DirectoryMode.discover,
    String? subject,
  }) async {
    term = search;
    final person = await member(
      mode == DirectoryMode.discover ? 'ada' : 'grace',
    );
    return CataloguePage(
      items: [person!],
      page: 1,
      totalPages: 1,
      totalResults: 1,
    );
  }

  @override
  Future<CataloguePage<Media>> titles(
    String owner,
    int page,
    Shelf shelf,
    MediaKind? kind,
    ShelfOrder order,
    String search,
  ) async {
    expect(owner, 'ada');
    lastShelf = shelf;
    filters = (kind, order, search);
    return const CataloguePage(
      items: [movie],
      page: 1,
      totalPages: 1,
      totalResults: 1,
    );
  }

  @override
  Future<void> setFollowing(String target, bool follow) async {
    followed = follow;
    invalidate();
  }
}

class _Safety extends Fake implements CommunitySafety {
  String? blockedId;
  (String, String, Media?)? sent;
  @override
  Future<void> report(String id, String reason, {Media? title}) async {
    sent = (id, reason, title);
  }

  @override
  Future<void> block(String id, bool blocked) async {
    blockedId = blocked ? id : null;
  }
}

void main() {
  testWidgets('report a shared title and confirm a block on a narrow screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(350, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final safety = _Safety();
    final person = (await _Community().member('ada'))!;
    await tester.pumpWidget(
      MaterialApp(
        theme: cineTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: SafetyMenu(
              person: person,
              safety: safety,
              titles: () => [_Community.movie],
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('Report or block'));
    await tap(find.text('Report profile or title'));
    await tap(find.byType(DropdownButton<Media?>));
    await tap(find.text('Inception · Movie').last);
    await tester.enterText(find.byType(TextField), 'Spam');
    await tester.pumpAndSettle();
    await tap(find.text('Send report'));
    expect(safety.sent, ('ada', 'Spam', _Community.movie));
    await tap(find.byTooltip('Report or block'));
    await tap(find.text('Block account'));
    expect(safety.blockedId, isNull);
    await tap(find.text('Block'));
    expect(safety.blockedId, 'ada');
    expect(tester.takeException(), isNull);
  });
  test('social links restore their destinations and comparison handle', () {
    for (final view in SocialView.values) {
      final handle = view == SocialView.compare ? 'film_fan' : null;
      final link = SocialRoute(view, handle: handle).uri;
      final parsed = parseCineRoute(link) as SocialRoute;
      expect((parsed.view, parsed.handle), (view, handle));
    }
  });

  test('taste match distinguishes empty, disjoint and identical libraries', () {
    int? score(int shared, int union, int favorites, int favUnion) =>
        TasteComparison(
          watched: union,
          shared: shared,
          favorites: favorites,
          favoriteUnion: favUnion,
          mineOnly: union - shared,
          theirsOnly: 0,
        ).score;
    expect(score(0, 0, 0, 0), isNull);
    expect(score(0, 2, 0, 1), 0);
    expect(score(3, 3, 2, 2), 100);
    expect(score(3, 3, 1, 2), 80);
  });

  test('profile and connection links round trip', () {
    for (final list in [null, ...CommunityList.values]) {
      final route = CommunityRoute('film_fan', list);
      final parsed = parseCineRoute(route.uri) as CommunityRoute;
      expect(parsed.username, 'film_fan');
      expect(parsed.list, list);
    }
    expect(
      parseCineRoute(Uri.parse('/community/bad+name')),
      isA<UnknownRoute>(),
    );
  });
  for (final width in [350.0, 800.0, 1280.0]) {
    testWidgets(
      'Community, follow, browse, personal badges and back at $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 840);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repo = _Community();
        final performance = AppPerformance();
        final store = MemoryLibraryStore();
        final watchlist = WatchlistProvider(
          LibraryRepository(store),
          performance,
        );
        final transport = TmdbTransport(
          credential: () async => 'fixture',
          performance: performance,
          client: MockClient(
            (request) async => Response(
              request.url.path.endsWith('/movie/27205')
                  ? '{"id":27205,"title":"Inception"}'
                  : '{"results":[],"page":1,"total_pages":1}',
              200,
              headers: {'content-type': 'application/json'},
            ),
          ),
        );
        addTearDown(watchlist.dispose);
        addTearDown(transport.close);
        // Chrome's widget-test iframe has no browser-managed Flutter history.
        // Replay the exact route information that the app sent to the engine.
        final history = <RouteInformation>[];
        if (kIsWeb) {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.navigation,
            (call) async {
              if (call.method == 'routeInformationUpdated') {
                final args = call.arguments as Map;
                final entry = RouteInformation(
                  uri: Uri.parse(args['uri']),
                  state: args['state'],
                );
                if (args['replace'] == true && history.isNotEmpty) {
                  history.removeLast();
                }
                history.add(entry);
              }
              return null;
            },
          );
        }
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = call.arguments['text'];
            }
            return null;
          },
        );
        await tester.pumpWidget(
          Provider<Community>.value(
            value: repo,
            child: CineVaultApp(
              watchlist: watchlist,
              catalogue: CatalogueRepository(transport),
              performance: performance,
              startupWatch: Stopwatch()..start(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder finder) async {
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          if (kIsWeb) {
            history.removeLast();
            final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
            await (app.routeInformationProvider!
                    as PlatformRouteInformationProvider)
                .didPushRouteInformation(history.last);
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
        }

        await tap(find.byIcon(Icons.people_alt_rounded).first);
        await tap(find.text('Friends’ activity'));
        expect(find.text('Inception'), findsOneWidget);
        await tap(find.byType(StatusPoster).first);
        expect(
          find.byTooltip('Viewing status for Inception · Unmarked'),
          findsOneWidget,
        );
        await back();
        await tap(find.text('@ada').last);
        await tap(find.text('Compare libraries'));
        expect(find.text('50% taste match'), findsOneWidget);
        await tap(find.text('Common favorites · 1'));
        await tap(find.text('TV shows'));
        await back();
        await back();
        await back();
        await tap(find.text('For you'));
        expect(find.text('1 loved · 1 liked'), findsOneWidget);
        await watchlist.setStatus(_Community.movie, WatchStatus.watched);
        await tester.pumpAndSettle();
        expect(find.byType(StatusPoster), findsNothing);
        await watchlist.setStatus(_Community.movie, WatchStatus.unmarked);
        await tester.pumpAndSettle();
        expect(find.byType(StatusPoster), findsOneWidget);
        await back();
        await tester.enterText(find.byType(TextField), 'ada');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(repo.term, 'ada');
        await tap(find.byTooltip('Appearance'));
        await tap(find.text('Light').last);
        await tap(find.text('Ada Lovelace'));
        expect(find.text('1 movie · 2 TV shows watched'), findsOneWidget);
        await tap(find.byTooltip('Copy profile link'));
        expect(copied, endsWith('#/community/ada'));
        await tap(find.text('Follow'));
        expect(repo.followed, isTrue);
        await tap(find.text('Unfollow'));
        expect(repo.followed, isFalse);
        await tap(find.text('1 follower'));
        await tap(find.text('Grace Hopper'));
        expect(find.text('This library is private.'), findsOneWidget);
        await tap(find.text('Follow'));
        await back();
        await back();
        expect(find.text('2 followers'), findsOneWidget);
        await tap(find.widgetWithText(ChoiceChip, 'Loved It'));
        expect(repo.lastShelf, Shelf.loved);
        await tap(find.text('Title A–Z'));
        await tap(find.text('Newest release').last);
        await tap(find.text('All titles').first);
        await tap(find.text('Movies').last);
        final search = find.byType(TextField);
        await tester.enterText(search, 'ince');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(repo.filters, (MediaKind.movie, ShelfOrder.newest, 'ince'));
        final poster = find.byType(StatusPoster).first;
        await tester.ensureVisible(poster);
        await tester.pumpAndSettle();
        await tester.longPress(poster);
        await tester.pumpAndSettle();
        await tap(find.widgetWithText(MenuItemButton, 'Liked It'));
        expect(watchlist.statusOf(27205, 'movie'), WatchStatus.likedIt);
        expect(
          find.byTooltip('Change status for Inception · Liked It'),
          findsOneWidget,
        );
        await tap(poster);
        expect(
          find.byTooltip('Viewing status for Inception · Liked It'),
          findsOneWidget,
        );
        await back();
        await back();
        expect(find.text('ada'), findsOneWidget);
        await tester.binding.handlePushRoute('/community/missing');
        await tester.pumpAndSettle();
        expect(
          find.text('This profile is private or unavailable.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
