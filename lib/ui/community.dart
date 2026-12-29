import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../app/navigation_scope.dart';
import '../app/route_contract.dart';
import '../catalogue/entity_ref.dart';
import '../catalogue/paged_controller.dart';
import '../cloud/accounts.dart';
import '../cloud/community.dart';
import '../cloud/social_discovery.dart';
import '../core/material.dart';
import '../models/media.dart';
import 'account_dialog.dart';
import 'artwork.dart';
import 'catalogue_widgets.dart';
import 'design_system.dart';
import 'community_safety.dart';

class CommunityPage extends StatefulWidget {
  const CommunityPage({this.route, super.key});
  final CommunityRoute? route;
  @override
  State<CommunityPage> createState() => _CommunityPageState();
}

class _CommunityPageState extends State<CommunityPage> {
  late final repo = context.read<Community?>();
  late Future<CommunityMember?>? profile = load();
  @override
  void initState() {
    super.initState();
    if (widget.route != null) repo?.changes.addListener(reload);
  }

  @override
  void dispose() {
    if (widget.route != null) repo?.changes.removeListener(reload);
    super.dispose();
  }

  Future<CommunityMember?>? load() => repo?.member(widget.route!.username);
  void reload() {
    if (!mounted) return;
    setState(() {
      profile = load();
    });
  }

  Widget notice(String message, {VoidCallback? retry}) => CinePage(
    slivers: [
      CineSliver(
        top: 24,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.route != null) const _Return(),
            MessageState(
              icon: Icons.lock_outline,
              message: message,
              onRetry: retry,
            ),
            if (context.read<Accounts?>() case final accounts?)
              Center(
                child: AccountButton(accounts: accounts, onClosed: retry),
              ),
          ],
        ),
      ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    if (repo == null) {
      return notice('Community requires a configured Supabase connection.');
    }
    if (route == null) return _Directory(repo!);
    return FutureBuilder<CommunityMember?>(
      future: profile,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final member = snapshot.data;
        if (snapshot.hasError) {
          return notice('Could not load this profile.', retry: reload);
        }
        if (member == null) {
          return notice(
            'This profile is private or unavailable.',
            retry: reload,
          );
        }
        if (route.list != null) {
          return _Directory(repo!, subject: member, list: route.list);
        }
        return _Profile(repo!, member, reload, key: ValueKey(member.key));
      },
    );
  }
}

class _Return extends StatelessWidget {
  const _Return();
  @override
  Widget build(BuildContext context) =>
      CineLayout.widthOf(context) == CineWidth.compact
      ? BackButton(onPressed: () => CineNavigation.of(context).back(context))
      : const SizedBox.shrink();
}

void _open(BuildContext context, String username, [CommunityList? list]) {
  CineNavigation.of(context).open(context, CommunityRoute(username, list));
}

class _Directory extends StatefulWidget {
  const _Directory(this.repo, {this.subject, this.list});
  final Community repo;
  final CommunityMember? subject;
  final CommunityList? list;
  @override
  State<_Directory> createState() => _DirectoryState();
}

class _DirectoryState extends State<_Directory> {
  final pages = PagedController<CommunityMember>();
  late Future<Profile?>? own;
  String query = '';

  @override
  void initState() {
    super.initState();
    widget.repo.changes.addListener(refresh);
    loadAccount();
    load();
  }

  @override
  void didUpdateWidget(_Directory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.subject != widget.subject) load();
  }

  void loadAccount() {
    final me = widget.repo.viewer;
    own = me == null || widget.subject != null
        ? null
        : context.read<Accounts?>()?.load(me);
  }

  void refresh() {
    if (!mounted) return;
    setState(loadAccount);
    load();
  }

  void load([String? text]) {
    if (text != null) query = text;
    pages.setQuery(
      (page, {required refresh}) => widget.repo.people(
        page,
        query,
        mode: switch (widget.list) {
          null => DirectoryMode.discover,
          CommunityList.following => DirectoryMode.following,
          CommunityList.followers => DirectoryMode.followers,
        },
        subject: widget.subject?.key,
      ),
      debounce: text == null
          ? Duration.zero
          : const Duration(milliseconds: 300),
    );
  }

  @override
  void dispose() {
    widget.repo.changes.removeListener(refresh);
    pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final member = widget.subject;
    final accounts = context.read<Accounts?>();
    final heading = switch (widget.list) {
      null => 'Community',
      CommunityList.followers => 'Followers',
      CommunityList.following => 'Following',
    };
    return PagedBrowseView<CommunityMember>(
      pages: pages,
      heroPrefix: 'members',
      emptyMessage: query.isNotEmpty
          ? 'No profiles match that name.'
          : 'No visible profiles yet.',
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (member != null) const _Return(),
              Expanded(
                child: Text(
                  heading,
                  style: cineDisplay(
                    context,
                    CineLayout.widthOf(context) == CineWidth.compact ? 32 : 44,
                  ),
                ),
              ),
              if (member == null)
                IconButton(
                  tooltip: 'Settings',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => CineNavigation.of(
                    context,
                  ).open(context, const SettingsRoute(SettingsView.settings)),
                ),
              IconButton(
                tooltip: 'Refresh profiles',
                onPressed: refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (member != null)
            Text(
              '@${member.username}',
              style: TextStyle(color: context.cine.muted),
            ),
          if (member == null) ...[
            if (widget.repo.viewer != null) ...[
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.dynamic_feed_rounded),
                    label: const Text('Friends’ activity'),
                    onPressed: () => CineNavigation.of(context)
                        .open(context, const SocialRoute(SocialView.activity)),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: const Text('For you'),
                    onPressed: () =>
                        CineNavigation.of(context)
                            .open(context, const SocialRoute(SocialView.picks)),
                  ),
                ],
              ),
              const SizedBox(height: 18),
            ],
            const Text('Find people by name and explore their shelves.'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (accounts != null)
                  AccountButton(accounts: accounts, onClosed: refresh),
                if (own != null)
                  FutureBuilder<Profile?>(
                    future: own,
                    builder: (context, snapshot) {
                      final profile = snapshot.data;
                      if (profile == null) {
                        if (snapshot.connectionState == ConnectionState.done &&
                            !snapshot.hasError) {
                          return const Text(
                            'Save your profile to follow people.',
                          );
                        }
                        return const SizedBox.shrink();
                      }
                      return TextButton.icon(
                        onPressed: () => _open(context, profile.username),
                        icon: const Icon(Icons.shelves),
                        label: const Text('View my shelves'),
                      );
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          _Search('Username or display name', load),
        ],
      ),
      results: (items) => SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: CineLayout.gutterOf(context)),
        sliver: SliverLayoutBuilder(
          builder: (context, box) => SliverGrid.builder(
            itemCount: items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: (box.crossAxisExtent / 340).floor().clamp(1, 4),
              crossAxisSpacing: 14,
              mainAxisSpacing: 14,
              mainAxisExtent: 70 + MediaQuery.textScalerOf(context).scale(38),
            ),
            itemBuilder: (context, i) {
              final person = items[i];
              return Material(
                color: context.cine.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: context.cine.outline),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _open(context, person.username),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _Identity(person),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Search extends StatelessWidget {
  const _Search(this.label, this.changed);
  final String label;
  final ValueChanged<String> changed;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 620),
    child: TextField(
      textInputAction: TextInputAction.search,
      onChanged: changed,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: const Icon(Icons.search_rounded),
      ),
    ),
  );
}

class _Identity extends StatelessWidget {
  const _Identity(this.member, {this.full = false});
  final CommunityMember member;
  final bool full;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = full && box.maxWidth >= 560;
      final width = wide
          ? 76.0
          : box.maxWidth < 300
          ? 32.0
          : 42.0;
      final art = member.posters;
      return Row(
        children: [
          CircleAvatar(
            radius: wide ? 34 : 22,
            backgroundColor: context.cine.selection,
            child: Icon(
              avatarIcons[member.avatar],
              color: context.cine.accent,
              size: wide ? 34 : 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  member.displayName,
                  style: cineDisplay(
                    context,
                    wide
                        ? 34
                        : full
                        ? 23
                        : 18,
                  ),
                  maxLines: full ? null : 1,
                  overflow: full ? null : TextOverflow.ellipsis,
                ),
                Text(
                  '@${member.username}',
                  style: TextStyle(color: context.cine.muted),
                  maxLines: full ? null : 1,
                  overflow: full ? null : TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (art.isNotEmpty && box.maxWidth >= 240) ...[
            const SizedBox(width: 10),
            ExcludeSemantics(
              child: SizedBox(
                width: width * (1 + (art.length - 1) * .55),
                height: width * 1.55,
                child: Stack(
                  children: [
                    for (final (i, path) in art.indexed)
                      Positioned(
                        left: i * width * .55,
                        top: 0,
                        width: width,
                        height: width * 1.5,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: context.cine.surface,
                              width: 2,
                            ),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: CineArt(path: path),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      );
    },
  );
}

class _Profile extends StatefulWidget {
  const _Profile(this.repo, this.person, this.reload, {super.key});
  final Community repo;
  final CommunityMember person;
  final VoidCallback reload;
  @override
  State<_Profile> createState() => _ProfileState();
}

class _ProfileState extends State<_Profile> {
  final pages = PagedController<Media>();
  Shelf shelf = Shelf.watched;
  MediaKind? kind;
  ShelfOrder order = ShelfOrder.title;
  String query = '';
  bool busy = false;
  bool get mine => widget.repo.viewer == widget.person.key;
  bool get visible => mine || widget.person.library;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(_Profile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.person != widget.person) load();
  }

  void load([String? text]) {
    if (text != null) query = text;
    pages.setQuery(
      !visible
          ? null
          : (page, {required refresh}) => widget.repo.titles(
              widget.person.key,
              page,
              shelf,
              kind,
              order,
              query,
            ),
      debounce: text == null
          ? Duration.zero
          : const Duration(milliseconds: 300),
    );
  }

  @override
  void dispose() {
    pages.dispose();
    super.dispose();
  }

  void notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> follow() async {
    setState(() => busy = true);
    try {
      final person = widget.person;
      await widget.repo.setFollowing(person.key, !person.followed);
    } catch (_) {
      notice(
        'Could not update following. Save a profile first and check your connection.',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> share() async {
    final person = widget.person;
    final site = kIsWeb
        ? Uri.base
        : Uri.parse(
            const String.fromEnvironment(
              'CINEVAULT_WEB_URL',
              defaultValue: 'https://cinevault-explore.netlify.app/',
            ),
          );
    final link = Uri(
      scheme: site.scheme,
      host: site.host,
      port: site.hasPort ? site.port : null,
      path: site.path,
      fragment: CommunityRoute(person.username).uri.toString(),
    );
    try {
      await Clipboard.setData(ClipboardData(text: link.toString()));
      notice(
        person.public ? 'Profile link copied' : 'Members-only link copied',
      );
    } catch (_) {
      notice('Could not copy profile link.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final person = widget.person;
    final accounts = context.read<Accounts?>();
    final prefix = 'shelf-${person.key}';
    return PagedBrowseView<Media>(
      pages: pages,
      heroPrefix: prefix,
      refresh: false,
      emptyMessage: query.isEmpty
          ? 'No titles on this shelf with these filters.'
          : 'No matching titles.',
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _Return(),
              Expanded(
                child: Text(
                  person.public
                      ? 'Public profile'
                      : person.shared
                      ? 'Members only'
                      : 'Private profile',
                  style: TextStyle(color: context.cine.muted),
                ),
              ),
              if (!mine &&
                  widget.repo.viewer != null &&
                  widget.repo.safety != null)
                SafetyMenu(
                  person: person,
                  safety: widget.repo.safety!,
                  titles: () => pages.state.items,
                ),
              if (person.shared)
                IconButton(
                  tooltip: 'Copy profile link',
                  onPressed: share,
                  icon: const Icon(Icons.link),
                ),
              IconButton(
                tooltip: 'Refresh profile',
                onPressed: widget.reload,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [context.cine.selection, context.cine.surface],
              ),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.cine.outline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Identity(person, full: true),
                if (person.bio.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(person.bio),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (!mine && widget.repo.viewer != null)
                      FilledButton.icon(
                        onPressed: busy ? null : follow,
                        icon: Icon(
                          person.followed
                              ? Icons.person_remove_outlined
                              : Icons.person_add_alt_1,
                        ),
                        label: Text(person.followed ? 'Unfollow' : 'Follow'),
                      ),
                    if (!mine && visible && widget.repo.viewer != null)
                      OutlinedButton.icon(
                        onPressed: () => CineNavigation.of(context).open(
                          context,
                          SocialRoute(
                            SocialView.compare,
                            handle: person.username,
                          ),
                        ),
                        icon: const Icon(Icons.compare_arrows_rounded),
                        label: const Text('Compare libraries'),
                      ),
                    if (accounts != null && widget.repo.viewer == null)
                      AccountButton(accounts: accounts),
                    TextButton(
                      onPressed: () => _open(
                        context,
                        person.username,
                        CommunityList.followers,
                      ),
                      child: Text(
                        '${person.followers} ${person.followers == 1 ? "follower" : "followers"}',
                      ),
                    ),
                    TextButton(
                      onPressed: () => _open(
                        context,
                        person.username,
                        CommunityList.following,
                      ),
                      child: Text('${person.following} following'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          if (!visible)
            const MessageState(
              icon: Icons.lock_outline,
              message: 'This library is private.',
            )
          else ...[
            if (mine && !person.library)
              const Text('Only you can see these shelves.'),
            Text(
              '${person.movies} ${person.movies == 1 ? "movie" : "movies"} · ${person.shows} TV ${person.shows == 1 ? "show" : "shows"} watched',
              style: cineDisplay(context, 21),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final item in Shelf.values)
                  ChoiceChip(
                    label: Text(item.label),
                    selected: shelf == item,
                    onSelected: (_) {
                      setState(() => shelf = item);
                      load();
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _Search('Search this library', load),
            Wrap(
              spacing: 18,
              children: [
                DropdownButton<MediaKind?>(
                  value: kind,
                  hint: const Text('All titles'),
                  items: const [
                    DropdownMenuItem(value: null, child: Text('All titles')),
                    DropdownMenuItem(
                      value: MediaKind.movie,
                      child: Text('Movies'),
                    ),
                    DropdownMenuItem(
                      value: MediaKind.tv,
                      child: Text('TV shows'),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => kind = v);
                    load();
                  },
                ),
                DropdownButton<ShelfOrder>(
                  value: order,
                  items: [
                    for (final o in ShelfOrder.values)
                      DropdownMenuItem(value: o, child: Text(o.label)),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() => order = v);
                    load();
                  },
                ),
              ],
            ),
          ],
        ],
      ),
      results: (items) => PosterGrid(items: items, heroPrefix: prefix),
    );
  }
}
