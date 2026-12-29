import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../catalogue/catalogue_repository.dart';
import '../catalogue/entity_ref.dart';
import '../models/media.dart';
import 'accounts.dart';
import 'social_discovery.dart';

enum DirectoryMode { discover, followers, following }

enum Shelf {
  watched('Watched'),
  liked('Liked It'),
  loved('Loved It'),
  want('Want to Watch');

  const Shelf(this.label);
  final String label;
}

enum ShelfOrder {
  title('Title A–Z'),
  newest('Newest release'),
  oldest('Oldest release');

  const ShelfOrder(this.label);
  final String label;
}

class CommunityMember implements CatalogueItem {
  CommunityMember.fromRow(Map<String, dynamic> row)
    : key = row['user_id'],
      username = row['username'],
      displayName = row['display_name'],
      avatar = Avatar.values.byName(row['avatar']),
      posters = List<String>.from(row['posters'] ?? const []),
      bio = row['biography'] ?? '',
      public = row['public_visible'] ?? false,
      shared = row['members_visible'] ?? false,
      library = row['library_visible'] ?? false,
      movies = row['movies'] ?? 0,
      shows = row['shows'] ?? 0,
      followers = row['followers'] ?? 0,
      following = row['following'] ?? 0,
      followed = row['followed'] ?? false;

  @override
  final String key;
  final String username, displayName, bio;
  final Avatar avatar;
  final List<String> posters;
  final int movies, shows, followers, following;
  final bool public, shared, library, followed;
}

abstract interface class Community {
  CommunitySafety? get safety;
  void invalidate();
  String? get viewer;
  // Revalidate covered profiles and lists after a connection changes.
  Listenable get changes;
  Future<CommunityMember?> member(String username);
  Future<CataloguePage<CommunityMember>> people(
    int page,
    String search, {
    DirectoryMode mode = DirectoryMode.discover,
    String? subject,
  });
  Future<CataloguePage<Media>> titles(
    String owner,
    int page,
    Shelf shelf,
    MediaKind? kind,
    ShelfOrder order,
    String search,
  );
  Future<void> setFollowing(String target, bool follow);
  Future<SocialResults> social(
    SocialView view,
    int page, {
    String? handle,
    MediaKind? kind,
    ComparisonShelf shelf = ComparisonShelf.shared,
  });
}

class SupabaseCommunity implements Community {
  SupabaseCommunity(this.client);
  final SupabaseClient client;
  static const size = 24;
  @override
  final ValueNotifier<int> changes = ValueNotifier(0);
  @override
  void invalidate() => changes.value++;
  @override
  late final CommunitySafety safety = CommunitySafety(client, invalidate);
  @override
  String? get viewer => client.auth.currentUser?.id;

  // One lookahead row avoids a count query for each page.
  CataloguePage<T> _page<T extends CatalogueItem>(
    int page,
    List rows,
    T Function(Map<String, dynamic>) decode,
  ) => CataloguePage(
    items: rows.take(size).map((e) => decode(e)).toList(),
    page: page,
    totalPages: page + (rows.length > size ? 1 : 0),
    totalResults: (page - 1) * size + rows.length,
  );

  @override
  Future<CommunityMember?> member(String username) async {
    final row = await client.rpc(
      'community_member',
      params: {'handle': username},
    );
    return row == null ? null : CommunityMember.fromRow(row);
  }

  @override
  Future<CataloguePage<CommunityMember>> people(
    int page,
    String search, {
    DirectoryMode mode = DirectoryMode.discover,
    String? subject,
  }) async {
    final rows = await client.rpc(
      'community_people',
      params: {
        'term': search.trim().replaceFirst(RegExp('^@'), ''),
        'subject': subject,
        'direction': mode.name,
        'start_at': (page - 1) * size,
        'batch': size + 1,
      },
    );
    return _page(page, rows, CommunityMember.fromRow);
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
    var query = client
        .from('community_titles')
        .select('tmdb_id,media_type,title,poster,release_year')
        .eq('user_id', owner);
    query = switch (shelf) {
      Shelf.watched => query.inFilter('status', [
        'watched',
        'likedIt',
        'lovedIt',
      ]),
      Shelf.liked => query.eq('status', 'likedIt'),
      Shelf.loved => query.eq('status', 'lovedIt'),
      Shelf.want => query.eq('status', 'planToWatch'),
    };
    if (kind != null) query = query.eq('media_type', kind.name);
    final term = search.trim().replaceAllMapped(
      RegExp(r'[\\%_]'),
      (m) => '\\${m[0]}',
    );
    if (term.isNotEmpty) query = query.ilike('title', '%$term%');
    final sorted = order == ShelfOrder.title
        ? query.order('title', ascending: true)
        : query
              .order(
                'release_year',
                ascending: order == ShelfOrder.oldest,
                nullsFirst: false,
              )
              .order('title', ascending: true);
    final start = (page - 1) * size;
    final rows = await sorted
        .order('media_type', ascending: true)
        .order('tmdb_id', ascending: true)
        .range(start, start + size);
    return _page(page, rows, sharedMedia);
  }

  @override
  Future<SocialResults> social(
    SocialView view,
    int page, {
    String? handle,
    MediaKind? kind,
    ComparisonShelf shelf = ComparisonShelf.shared,
  }) async {
    final owner = viewer;
    if (owner == null) throw StateError('Sign in to discover shared titles.');
    final comparing = view == SocialView.compare;
    final method = switch (view) {
      SocialView.activity => 'community_feed',
      SocialView.picks => 'community_picks',
      SocialView.compare => 'community_compare',
    };
    final result = await client.rpc(
      method,
      params: {
        'start_at': (page - 1) * size,
        'batch': size + 1,
        'kind': kind?.name,
        if (comparing) 'handle': handle,
        if (comparing) 'shelf': shelf.name,
      },
    );
    requireOwner(client, owner);
    final List rows = comparing
        ? (result == null ? [] : result['titles'])
        : result;
    return (
      page: _page(page, rows, SocialTitle.fromRow),
      comparison: comparing && result != null
          ? TasteComparison.fromRow(result['summary'])
          : null,
    );
  }

  @override
  Future<void> setFollowing(String target, bool follow) async {
    final me = viewer;
    if (me == null || me == target) throw StateError('Invalid follow');
    final table = client.from('community_follows');
    if (follow) {
      try {
        await table.insert({'target': target});
      } on PostgrestException catch (e) {
        if (e.code != '23505') rethrow;
      }
    } else {
      await table.delete().eq('follower', me).eq('target', target);
    }
    invalidate();
  }
}

enum ReportAction { dismiss, restrict, restore }

typedef BlockedMember = ({String id, String handle});
typedef CommunityReport = ({
  int id,
  String handle,
  String evidence,
  String reason,
  bool restricted,
});

class CommunitySafety {
  CommunitySafety(this.client, this.invalidate);
  final SupabaseClient client;
  final void Function() invalidate;
  Future<dynamic> _call(String method, [Map<String, dynamic>? params]) async {
    final owner = client.auth.currentUser!.id;
    final result = await client.rpc(method, params: params);
    requireOwner(client, owner);
    return result;
  }

  Future<void> block(String id, bool blocked) async {
    await _call('community_block', {'subject': id, 'blocked': blocked});
    invalidate();
  }

  Future<List<BlockedMember>> blocked() async => [
    for (final row in await _call('community_blocked'))
      (id: row['target'] as String, handle: row['handle'] as String),
  ];

  Future<void> report(String id, String reason, {Media? title}) async {
    await _call('community_report', {
      'subject': id,
      'reason': reason.trim(),
      'kind': title?.type,
      'title_id': title?.id,
    });
  }

  Future<bool> moderator() async => await _call('community_moderator') as bool;
  Future<List<CommunityReport>> queue() async => [
    for (final row in await _call('community_reports'))
      (
        id: row['id'] as int,
        handle: row['handle'] as String,
        evidence: row['evidence'] as String,
        reason: row['reason'] as String,
        restricted: row['restricted'] as bool,
      ),
  ];
  Future<void> review(int id, ReportAction action) async {
    await _call('community_review', {'report_id': id, 'action': action.name});
    invalidate();
  }
}
