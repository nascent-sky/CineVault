import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../library/library_repository.dart';
import '../library/personal_library.dart';
import '../providers/watchlist_provider.dart';
import 'account_store.dart';
import 'accounts.dart';
import 'cloud_library.dart';

enum SyncState { waiting, syncing, current, retrying }

/// Single worker per account. The repository queue covers only local commits,
/// so offline requests and slow connections never block title edits.
class LibrarySync extends ChangeNotifier {
  LibrarySync(
    this.store,
    this.cloud,
    this.watchlist,
    this.personal, {
    this.lifecycle,
    this.pollInterval = const Duration(seconds: 45),
    this.retryDelay = const Duration(seconds: 3),
    this.debounce = const Duration(milliseconds: 600),
  }) {
    if (store.owner != cloud.owner || store.owner != personal.owner) {
      throw ArgumentError('Mismatched accounts');
    }
    store.onEdit = _edited;
    personal.onEdit = _edited;
  }

  final AccountLifecycle? lifecycle;
  Future<void>? _purging;
  bool _deleting = false;

  Future<void> deleteAccount(String password) async {
    if (_closed || _deleting || lifecycle == null) {
      throw StateError('Account unavailable');
    }
    _deleting = true;
    try {
      await lifecycle!.deleteCloud(store.owner, password);
      await _purge();
    } finally {
      _deleting = false;
    }
  }

  // Also used by a second device when its still-valid token outlives the
  // account. A timeout or an auth error is never evidence of deletion.
  Future<void> _purge() => _purging ??= _erase();
  Future<void> _erase() async {
    _stop();
    try {
      await Future.wait([
        watchlist.eraseAccount(store.erase),
        personal.eraseAccount(),
      ]);
    } finally {
      await lifecycle!.finishDeletion(store.owner);
    }
  }

  final PersonalLibrary personal;
  final AccountStore store;
  final CloudLibrary cloud;
  final WatchlistProvider watchlist;
  final Duration pollInterval;
  final Duration retryDelay;
  final Duration debounce;
  SyncState state = SyncState.waiting;
  int get pending => store.pendingCount + personal.pending.length;
  bool _closed = false;
  int _failures = 0;
  Timer? _timer;
  Future<void>? _running;
  LibrarySnapshot? _guest;
  PersonalLibrary? _guestPersonal;
  bool get offerMerge => _guest != null;
  bool deciding = false;
  bool mergeError = false;

  Future<void> checkGuest(LibraryStore guest, PersonalLibrary personal) async {
    if (_closed || store.decided || personal.owner != null) return;
    try {
      final snapshot = await guest.open();
      await personal.initialize();
      if (_closed) return;
      if (!personal.ready) throw StateError('Guest library unavailable');
      if (snapshot.items.isNotEmpty ||
          snapshot.achievements.isNotEmpty ||
          personal.state.toJson().values.any(
            (list) => (list as List).isNotEmpty,
          )) {
        _guest = snapshot;
        _guestPersonal = personal;
      } else {
        await store.decide(false);
      }
    } catch (_) {
      mergeError = true;
    }
    _notify();
  }

  Future<void> decideGuest(bool copy) async {
    final guest = _guest;
    if (guest == null || deciding || _closed) return;
    deciding = true;
    mergeError = false;
    _notify();
    try {
      if (copy) {
        await personal.merge(_guestPersonal!.state);
        if (_closed) return;
        await watchlist.applyReplica(() => store.copyGuest(guest.items));
        await watchlist.mergeBackup((
          items: [],
          achievements: guest.achievements,
        ));
      }
      await store.decide(copy);
      _guest = null;
      _guestPersonal = null;
      if (copy) unawaited(sync());
    } catch (_) {
      mergeError = true;
    } finally {
      deciding = false;
      _notify();
    }
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  void _edited() {
    _notify();
    if (_running == null) _schedule(debounce);
  }

  void _schedule(Duration delay) {
    if (_closed) return;
    _timer?.cancel();
    _timer = Timer(delay, sync);
  }

  Future<void> sync() {
    if (_closed || !watchlist.initialized) return Future.value();
    return _running ??= Future<void>.microtask(_run).whenComplete(() {
      _running = null;
      if (_closed) return;
      if (_failures > 0) {
        _schedule(retryDelay * (1 << (_failures - 1).clamp(0, 5)));
      } else {
        _schedule(pending > 0 ? debounce : pollInterval);
      }
    });
  }

  Future<void> _run() async {
    if (_closed) return;
    _timer?.cancel();
    state = SyncState.syncing;
    _notify();
    try {
      if (lifecycle != null && !await lifecycle!.active(store.owner)) {
        await _purge();
        return;
      }
      await _pull();
      for (final key in store.pending) {
        if (_closed) return;
        await _push(key);
      }
      if (_closed) return;
      await personal.initialize();
      if (!personal.ready) throw StateError('Personal library is unavailable');
      await _pullPersonal();
      final keys = personal.pending;
      for (var start = 0; start < keys.length && !_closed; start += 50) {
        await _pushPersonal(keys.skip(start).take(50).toList());
      }
      _failures = 0;
      state = pending == 0 ? SyncState.current : SyncState.waiting;
    } catch (_) {
      _failures++;
      state = SyncState.retrying;
    }
    _notify();
  }

  Future<void> _pullPersonal() async {
    const limit = 100;
    while (!_closed) {
      final page = await cloud
          .personalAfter(personal.cursor, limit: limit)
          .timeout(const Duration(seconds: 20));
      if (_closed || page.isEmpty) return;
      await personal.accept(page);
      if (page.length < limit) return;
    }
  }

  Future<void> _pushPersonal(List<String> keys) async {
    for (var attempt = 0; attempt < 3 && !_closed; attempt++) {
      final batch = await personal.prepare(keys);
      if (batch.isEmpty || _closed) return;
      try {
        final saved = await cloud
            .writePersonal(batch)
            .timeout(const Duration(seconds: 20));
        if (!_closed) await personal.accept(saved, acknowledgement: true);
        return;
      } on PostgrestException catch (error) {
        if (error.code != '23505' && error.code != 'PT409') rethrow;
        await _pullPersonal();
      }
    }
    if (!_closed) throw StateError('Personal revision still changing');
  }

  Future<void> _pull() async {
    const limit = 100;
    while (!_closed) {
      final rows = await cloud
          .changesAfter(store.cursor, limit: limit)
          .timeout(const Duration(seconds: 20));
      if (_closed || rows.isEmpty) return;
      await watchlist.applyReplica(() => store.accept(rows));
      if (_closed) return;
      await store.advance(rows.last.revision!);
      if (rows.length < limit) return;
    }
  }

  Future<void> _push(String key) async {
    for (var attempt = 0; attempt < 3 && !_closed; attempt++) {
      CloudTitle? request;
      await watchlist.applyReplica(() async {
        request = await store.prepare(key);
        return {};
      });
      if (request == null || _closed) return;
      try {
        final result = await cloud
            .write(request!)
            .timeout(const Duration(seconds: 20));
        if (_closed) return;
        await watchlist.applyReplica(
          () => store.accept([result], acknowledgement: true),
        );
        return;
      } on PostgrestException catch (error) {
        // A competing insert or revision-guarded update. Rebase before retry.
        if (error.code != '23505' && error.code != 'PGRST116') rethrow;
        await _pull();
      }
    }
    if (!_closed) throw StateError('Revision still changing');
  }

  void _stop() {
    _closed = true;
    _timer?.cancel();
    store.onEdit = null;
    personal.onEdit = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }
}
