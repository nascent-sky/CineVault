import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../catalogue/catalogue_repository.dart';
import '../cloud/account_store.dart';
import '../cloud/accounts.dart';
import '../cloud/cloud_library.dart';
import '../cloud/library_sync.dart';
import '../core/performance.dart';
import '../library/hive_library_store.dart';
import '../library/library_repository.dart';
import '../library/personal_library.dart';
import '../providers/watchlist_provider.dart';
import 'application.dart';

/// Recreate the private navigation tree on identity changes, including open
/// editors, search filters and undo callbacks. Token refreshes keep it intact.
class LibrarySession extends StatefulWidget {
  const LibrarySession({
    required this.accounts,
    required this.cloud,
    required this.catalogue,
    required this.performance,
    required this.startupWatch,
    required this.initializeHive,
    super.key,
  });

  final Accounts? accounts;
  final CloudLibrary Function(String owner) cloud;
  final CatalogueRepository catalogue;
  final AppPerformance performance;
  final Stopwatch startupWatch;
  final Future<void> Function() initializeHive;

  @override
  State<LibrarySession> createState() => _LibrarySessionState();
}

class _LibrarySessionState extends State<LibrarySession> {
  late String? owner = widget.accounts?.current?.id;
  StreamSubscription<Member?>? subscription;
  bool switched = false;

  @override
  void initState() {
    super.initState();
    subscription = widget.accounts?.changes.listen(
      (member) {
        if (!mounted || owner == member?.id) return;
        setState(() {
          owner = member?.id;
          switched = true;
        });
      },
      onError: (Object _) {
        // Offline refresh failures leave the existing local session usable.
      },
    );
  }

  @override
  Widget build(BuildContext context) => _Scope(
    key: ValueKey(owner),
    session: widget,
    owner: owner,
    switched: switched,
  );

  @override
  void dispose() {
    subscription?.cancel();
    super.dispose();
  }
}

class _Scope extends StatefulWidget {
  const _Scope({
    required this.session,
    required this.owner,
    required this.switched,
    super.key,
  });
  final LibrarySession session;
  final String? owner;
  final bool switched;
  @override
  State<_Scope> createState() => _ScopeState();
}

class _ScopeState extends State<_Scope> with WidgetsBindingObserver {
  late final WatchlistProvider watchlist;
  late final PersonalLibrary personal;
  LibrarySync? sync;
  PersonalLibrary? guest;

  @override
  void initState() {
    super.initState();
    final session = widget.session;
    final init = session.initializeHive;
    final owner = widget.owner;
    final account = owner == null ? null : AccountStore(owner, init);
    final store = account ?? HiveLibraryStore(initializeHive: init);
    watchlist = WatchlistProvider(
      LibraryRepository(store),
      session.performance,
    );
    personal = PersonalLibrary(
      HivePersonalStore(initialize: init, owner: owner),
    );
    if (account != null) {
      sync = LibrarySync(
        account,
        session.cloud(account.owner),
        watchlist,
        personal,
        lifecycle: session.accounts is AccountLifecycle
            ? session.accounts as AccountLifecycle
            : null,
      );
      watchlist.addListener(_ready);
      WidgetsBinding.instance.addObserver(this);
    }
  }

  void _ready() {
    if (!watchlist.initialized) return;
    watchlist.removeListener(_ready);
    final worker = sync!;
    unawaited(worker.sync());
    final init = widget.session.initializeHive;
    guest = PersonalLibrary(HivePersonalStore(initialize: init));
    unawaited(
      worker.checkGuest(HiveLibraryStore(initializeHive: init), guest!),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) sync?.sync();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final app = CineVaultApp(
      accounts: session.accounts,
      catalogue: session.catalogue,
      watchlist: watchlist,
      personal: personal,
      performance: session.performance,
      startupWatch: session.startupWatch,
      initializeHive: session.initializeHive,
      startInLibrary: widget.switched,
    );
    final worker = sync;
    return worker == null
        ? app
        : ChangeNotifierProvider.value(value: worker, child: app);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    sync?.dispose();
    guest?.dispose();
    watchlist.dispose();
    personal.dispose();
    super.dispose();
  }
}
