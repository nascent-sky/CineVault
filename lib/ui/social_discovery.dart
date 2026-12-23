import 'package:provider/provider.dart';

import '../app/navigation_scope.dart';
import '../app/route_contract.dart';
import '../catalogue/entity_ref.dart';
import '../catalogue/paged_controller.dart';
import '../cloud/community.dart';
import '../cloud/social_discovery.dart';
import '../core/material.dart';
import '../models/watchlist_item.dart';
import '../providers/watchlist_provider.dart';
import 'catalogue_widgets.dart';
import 'design_system.dart';
import 'viewing_status.dart';

class SocialDiscoveryPage extends StatefulWidget {
  const SocialDiscoveryPage({required this.route, super.key});
  final SocialRoute route;
  @override
  State<SocialDiscoveryPage> createState() => _SocialDiscoveryState();
}

class _SocialDiscoveryState extends State<SocialDiscoveryPage> {
  final pages = PagedController<SocialTitle>();
  late final repo = context.read<Community?>();
  late int connections = repo?.connectionVersion ?? 0;
  MediaKind? kind;
  ComparisonShelf shelf = ComparisonShelf.shared;
  TasteComparison? summary;
  bool hidden = false;
  int generation = 0;
  SocialView get view => widget.route.view;
  bool get comparing => view == SocialView.compare;
  String get handle => widget.route.handle ?? '';

  @override
  void initState() {
    super.initState();
    if (repo?.viewer != null) load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == true &&
        repo?.viewer != null &&
        connections != repo!.connectionVersion) {
      connections = repo!.connectionVersion;
      load();
    }
  }

  void load() {
    final request = ++generation;
    pages.setQuery((page, {required refresh}) async {
      final result = await repo!.social(
        view,
        page,
        handle: widget.route.handle,
        kind: kind,
        shelf: shelf,
      );
      if (mounted && request == generation && comparing) {
        final unavailable = result.comparison == null;
        if (page == 1 || unavailable) {
          setState(() {
            summary = result.comparison;
            hidden = unavailable;
          });
        }
      }
      return result.page;
    });
  }

  @override
  void dispose() {
    pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = CineLayout.widthOf(context) == CineWidth.compact;
    final canBrowse = repo?.viewer != null;
    final title = switch (view) {
      SocialView.activity => 'Friends’ activity',
      SocialView.picks => 'For you',
      SocialView.compare => 'Compare libraries',
    };
    final prefix = 'social-${widget.route.uri}';
    final header = Row(
      children: [
        if (compact)
          BackButton(onPressed: () => CineNavigation.of(context).back(context)),
        Expanded(
          child: Text(title, style: cineDisplay(context, compact ? 28 : 40)),
        ),
        if (canBrowse)
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              setState(() => hidden = false);
              load();
            },
          ),
      ],
    );
    if (!canBrowse || hidden) {
      return CinePage(
        slivers: [
          CineSliver(top: 24, child: header),
          CineSliver(
            top: 24,
            child: MessageState(
              icon: Icons.lock_outline,
              message: !canBrowse
                  ? 'Sign in through Community to explore shared libraries.'
                  : 'This library is private or unavailable.',
            ),
          ),
        ],
      );
    }

    // The server filters synced records. Also hide pending local watches
    // immediately, including Quick Log, without changing the page cursor.
    LocalTitleFilter? excluded;
    if (view == SocialView.picks) {
      final library = context.watch<WatchlistProvider>();
      excluded = library.initialized
          ? LocalTitleFilter({
              for (final item in library.items)
                if (item.status.countsAsWatched) item.key,
            }, true)
          : LocalTitleFilter({}, false, 'Opening your library…');
    }
    return PagedBrowseView<SocialTitle>(
      pages: pages,
      heroPrefix: prefix,
      localFilter: excluded,
      emptyMessage: switch (view) {
        SocialView.activity =>
          'No recent reactions. Follow people who share their viewing shelves.',
        SocialView.picks => 'No unwatched picks yet. Follow people who share their likes and loves.',
        SocialView.compare => 'No titles in this group.',
      },
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          const SizedBox(height: 8),
          if (comparing)
            Text(
              'You and @$handle · Synced shelves',
              style: TextStyle(color: context.cine.muted),
            )
          else
            Text(
              view == SocialView.activity
                  ? 'Latest reactions from people you follow in the last 90 days.'
                  : 'Unwatched titles your friends liked or loved, ranked by votes with loves breaking ties.',
              style: TextStyle(color: context.cine.muted),
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final entry in const <MediaKind?, String>{
                null: 'All',
                MediaKind.movie: 'Movies',
                MediaKind.tv: 'TV shows',
              }.entries)
                ChoiceChip(
                  label: Text(entry.value),
                  selected: kind == entry.key,
                  onSelected: (_) {
                    if (kind == entry.key) return;
                    setState(() {
                      kind = entry.key;
                      summary = null;
                    });
                    load();
                  },
                ),
            ],
          ),
          if (summary case final counts?) ...[
            const SizedBox(height: 18),
            _Compatibility(counts),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final entry in {
                  ComparisonShelf.shared: 'Both watched · ${counts.shared}',
                  ComparisonShelf.favorites:
                      'Common favorites · ${counts.favorites}',
                  ComparisonShelf.mine: 'Only you · ${counts.mineOnly}',
                  ComparisonShelf.theirs:
                      'Only @$handle · ${counts.theirsOnly}',
                }.entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: shelf == entry.key,
                    onSelected: (_) {
                      setState(() => shelf = entry.key);
                      load();
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
      results: (items) => comparing
          ? PosterGrid(
              items: items.map((t) => t.media).toList(),
              heroPrefix: prefix,
            )
          : CatalogueGrid(
              count: items.length,
              extraHeight: 80,
              itemBuilder: (context, index) {
                final entry = items[index];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PosterCard(
                      media: entry.media,
                      heroTag: '$prefix-${entry.key}',
                    ),
                    const SizedBox(height: 6),
                    _Reason(entry),
                  ],
                );
              },
            ),
    );
  }
}

class _Reason extends StatelessWidget {
  const _Reason(this.item);
  final SocialTitle item;

  @override
  Widget build(BuildContext context) {
    final date = item.date;
    final status = date != null
        ? item.reaction!
        : item.loves > 0
        ? WatchStatus.lovedIt
        : WatchStatus.likedIt;
    final others = item.likes + item.loves - 1;
    final who = date != null || others == 0
        ? '@${item.username}'
        : '@${item.username} +$others';
    final when = date == null
        ? null
        : MaterialLocalizations.of(context).formatShortDate(date);
    final reason = when != null
        ? '${status.label} · $when'
        : [
            if (item.loves > 0) '${item.loves} loved',
            if (item.likes > 0) '${item.likes} liked',
          ].join(' · ');
    return Material(
      color: context.cine.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () =>
            CineNavigation.of(context)
                .open(context, CommunityRoute(item.username!)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      who,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: context.cine.accent,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: context.cine.muted,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  ExcludeSemantics(child: ViewingStatusIcon(status, size: 15)),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      reason,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.25,
                        color: context.cine.muted,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Compatibility extends StatelessWidget {
  const _Compatibility(this.counts);
  final TasteComparison counts;
  @override
  Widget build(BuildContext context) {
    final score = counts.score;
    final colors = context.cine;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(colors: [colors.selection, colors.surface]),
        border: Border.all(color: colors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            score == null ? 'No watched titles yet' : '$score% taste match',
            style: cineDisplay(context, 26),
          ),
          if (score != null) ...[
            const SizedBox(height: 12),
            ExcludeSemantics(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: LinearProgressIndicator(
                  value: score / 100,
                  minHeight: 7,
                  backgroundColor: colors.outline,
                  color: colors.accent,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '${counts.shared} of ${counts.watched} watched titles in common · ${counts.favorites} of ${counts.favoriteUnion} favorites in common',
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'Each watched title counts once. Liked It or Loved It adds one favorite point. The match is the share of points you both have out of all distinct points.',
            style: TextStyle(color: colors.muted, height: 1.45),
          ),
        ],
      ),
    );
  }
}
