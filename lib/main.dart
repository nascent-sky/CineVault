import 'package:flutter/foundation.dart' show kIsWeb, kReleaseMode;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;

import 'app/library_session.dart';
import 'ui/auth_return.dart';
import 'cloud/cloud_library.dart';
import 'cloud/accounts.dart';
import 'cloud/community.dart';
import 'ui/device_key.dart';
import 'ui/design_system.dart' show cineTheme;
import 'catalogue/catalogue_repository.dart';
import 'core/material.dart';
import 'core/network/tmdb_transport.dart';
import 'core/network/catalogue_cache.dart';
import 'core/performance.dart';

Future<void> main() async {
  final startup = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb && handleAuthReturn(Uri.base)) return;
  PaintingBinding.instance.imageCache
    ..maximumSize = 180
    ..maximumSizeBytes = 64 * 1024 * 1024;
  Future<void>? hiveStart;
  // The optional path isolates native verification from the installed library.
  const storage = String.fromEnvironment('CINEVAULT_QA_STORAGE');
  Future<void> initializeHive() =>
      hiveStart ??= Hive.initFlutter(storage.isEmpty ? null : storage);
  final performance = AppPerformance();
  final catalogue = CatalogueRepository(
    TmdbTransport(
      webEndpoint: kIsWeb && kReleaseMode
          ? TmdbTransport.catalogueFunction
          : null,
      credential: () async => kReleaseMode
          ? DeviceKey.value
          : const String.fromEnvironment('TMDB_API_KEY'),
      performance: performance,
      durableCache: HiveCatalogueCache(
        initialize: initializeHive,
        maxBytes: (kIsWeb ? 15 : 40) * 1024 * 1024,
      ),
    ),
  );
  final accounts = await initializeAccounts();
  final session = LibrarySession(
    cloud: (owner) => SupabaseLibrary(Supabase.instance.client, owner),
    accounts: accounts,
    catalogue: catalogue,
    performance: performance,
    startupWatch: startup,
    initializeHive: initializeHive,
  );
  final Widget app = accounts == null
      ? session
      : Provider<Community>.value(
          value: SupabaseCommunity(Supabase.instance.client),
          child: session,
        );
  if (DeviceKey.enabled && !await DeviceKey.load()) {
    runApp(
      MaterialApp(
        theme: cineTheme(),
        home: Scaffold(body: DeviceKey(onDone: () => runApp(app))),
      ),
    );
  } else {
    runApp(app);
  }
}
