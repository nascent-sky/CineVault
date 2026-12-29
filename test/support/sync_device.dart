import 'dart:io';

import 'package:cinevault/cloud/account_store.dart';
import 'package:cinevault/cloud/accounts.dart';
import 'package:cinevault/cloud/cloud_library.dart';
import 'package:cinevault/cloud/library_sync.dart';
import 'package:cinevault/core/performance.dart';
import 'package:cinevault/library/library_repository.dart';
import 'package:cinevault/library/personal_library.dart';
import 'package:cinevault/providers/watchlist_provider.dart';
import 'package:hive/hive.dart';
// Hive exposes only one global instance. Give each test device its own files.
// ignore: implementation_imports
import 'package:hive/src/hive_impl.dart';

class SyncDevice {
  SyncDevice(this.directory);
  final Directory directory;
  final HiveInterface hive = HiveImpl();
  late LibrarySync worker;
  late PersonalLibrary personal;
  WatchlistProvider get titles => worker.watchlist;
  bool active = false;
  Future<void> init() async {}

  Future<void> open(CloudLibrary cloud, {AccountLifecycle? lifecycle}) async {
    await close();
    hive.init(directory.path);
    final store = AccountStore(cloud.owner, init, hive: hive);
    final provider = WatchlistProvider(
      LibraryRepository(store),
      AppPerformance(),
    );
    personal = PersonalLibrary(
      HivePersonalStore(initialize: init, owner: cloud.owner, hive: hive),
    );
    worker = LibrarySync(
      store,
      cloud,
      provider,
      personal,
      lifecycle: lifecycle,
      debounce: const Duration(minutes: 1),
      retryDelay: const Duration(milliseconds: 200),
    );
    active = true;
    await provider.initialize();
    await personal.initialize();
    if (!provider.initialized || !personal.ready) {
      throw StateError('Could not open test device');
    }
  }

  Future<void> close() async {
    if (!active) return;
    active = false;
    worker.dispose();
    titles.dispose();
    personal.dispose();
    await hive.close();
  }
}
