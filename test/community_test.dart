import 'package:cinevault/app/application.dart';
import 'package:cinevault/app/route_contract.dart';
import 'package:cinevault/catalogue/catalogue_repository.dart';
import 'package:cinevault/catalogue/entity_ref.dart';
import 'package:cinevault/cloud/community.dart';
import 'package:cinevault/core/material.dart';
import 'package:cinevault/core/network/tmdb_transport.dart';
import 'package:cinevault/core/performance.dart';
import 'package:cinevault/library/library_repository.dart';
import 'package:cinevault/models/media.dart';
import 'package:cinevault/models/watchlist_item.dart';
import 'package:cinevault/providers/watchlist_provider.dart';
import 'package:cinevault/ui/viewing_status.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'support/memory_library_store.dart';

class _Community implements Community {
  @override
  String get viewer => 'visitor';
  @override
  int connectionVersion = 0;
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
    connectionVersion++;
  }
}

void main() {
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
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }

        await tap(find.byIcon(Icons.people_alt_rounded).first);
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
