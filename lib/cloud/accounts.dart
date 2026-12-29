import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef Member = ({String id, String email});

enum Avatar { film, ticket, star, camera, popcorn, moon }

class Profile {
  const Profile({
    required this.username,
    required this.displayName,
    this.avatar = Avatar.film,
    this.biography = '',
    this.membersVisible = false,
    this.publicVisible = false,
    this.libraryVisible = false,
    this.activityVisible = false,
    this.revision,
  });

  final String username;
  final String displayName;
  final Avatar avatar;
  final String biography;
  final bool membersVisible, publicVisible, libraryVisible, activityVisible;
  final int? revision;

  factory Profile.fromRow(Map<String, dynamic> row) => Profile(
    username: row['username'],
    displayName: row['display_name'],
    avatar: Avatar.values.byName(row['avatar']),
    biography: row['biography'],
    membersVisible: row['members_visible'],
    publicVisible: row['public_visible'] == true,
    libraryVisible: row['library_visible'] == true,
    activityVisible: row['activity_visible'] == true,
    revision: row['revision'],
  );

  Map<String, dynamic> toRow() => {
    'username': username.trim().toLowerCase(),
    'display_name': displayName.trim(),
    'avatar': avatar.name,
    'biography': biography.trim(),
    'members_visible': membersVisible,
    'public_visible': membersVisible && publicVisible,
    'library_visible': membersVisible && libraryVisible,
    'activity_visible': membersVisible && libraryVisible && activityVisible,
  };
}

abstract interface class Accounts {
  Member? get current;
  Stream<Member?> get changes;
  Future<bool> register(String email, String password);
  Future<void> confirm(String email, String code);
  Future<void> login(String email, String password);
  Future<void> sendReset(String email);
  Future<void> reset(String email, String code, String password);
  Future<void> logout();
  Future<Profile?> load(String owner);
  Future<Profile> save(String owner, Profile profile);
}

class DeviceSessions extends LocalStorage {
  DeviceSessions(this.key);
  final String key;
  static const _storage = FlutterSecureStorage();
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() => _storage.containsKey(key: key);
  @override
  Future<String?> accessToken() => _storage.read(key: key);
  // SDK auth notifications are asynchronous. A late refresh must not
  // overwrite a subsequent logout or another account's sign-in.
  Future<void> _pending = Future.value();
  Future<void> _serialize(Future<void> Function() operation) {
    final next = _pending.then((_) => operation());
    _pending = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<void> persistSession(String value) =>
      _serialize(() => _storage.write(key: key, value: value));
  @override
  Future<void> removePersistedSession() =>
      _serialize(() => _storage.delete(key: key));
}

Future<Accounts?> initializeAccounts({
  String url = const String.fromEnvironment('SUPABASE_URL'),
  String key = const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      !key.startsWith('sb_publishable_')) {
    return null;
  }
  try {
    final supabase = await Supabase.initialize(
      url: uri.origin,
      publishableKey: key,
      debug: false,
      authOptions: FlutterAuthClientOptions(
        // Email codes work on all platforms without intercepting title links.
        detectSessionInUri: false,
        authFlowType: AuthFlowType.implicit,
        localStorage: kIsWeb
            ? null
            : DeviceSessions('cinevault.session.${uri.host}'),
      ),
    );
    return SupabaseAccounts(supabase.client);
  } catch (_) {
    // A device storage failure must never lock the user out of their library.
    return null;
  }
}

abstract interface class AccountLifecycle {
  Future<bool> active(String owner);
  Future<void> deleteCloud(String owner, String password);
  Future<void> finishDeletion(String owner);
}

class SupabaseAccounts implements Accounts, AccountLifecycle {
  bool deleted = false;

  @override
  Future<bool> active(String owner) async {
    requireOwner(_client, owner);
    final exists = await _client.rpc<bool>('cinevault_account_active');
    requireOwner(_client, owner);
    return exists;
  }

  @override
  Future<void> deleteCloud(String owner, String password) async {
    requireOwner(_client, owner);
    final email = _auth.currentUser!.email!;
    await _auth.signInWithPassword(email: email, password: password);
    requireOwner(_client, owner);
    await _client.rpc('delete_my_account', params: {'expected_owner': owner});
  }

  @override
  Future<void> finishDeletion(String owner) async {
    if (current?.id != owner) return;
    deleted = true;
    await logout();
  }

  SupabaseAccounts(this._client);
  final SupabaseClient _client;
  GoTrueClient get _auth => _client.auth;
  Completer<void>? _resetting;

  @override
  Member? get current {
    if (_resetting != null) return null;
    final user = _auth.currentUser;
    return user == null ? null : (id: user.id, email: user.email ?? '');
  }

  @override
  Stream<Member?> get changes => _auth.onAuthStateChange.asyncMap((_) async {
    await _resetting?.future;
    return current;
  }).distinct();

  @override
  Future<bool> register(String email, String password) async =>
      (await _auth.signUp(email: email, password: password)).session != null;

  @override
  Future<void> confirm(String email, String code) async {
    await _auth.verifyOTP(email: email, token: code, type: OtpType.signup);
  }

  @override
  Future<void> login(String email, String password) async {
    deleted = false;
    await _auth.signInWithPassword(email: email, password: password);
  }

  @override
  Future<void> sendReset(String email) => _auth.resetPasswordForEmail(email);

  @override
  Future<void> reset(String email, String code, String password) async {
    // Verification creates a session. Wait for the password change before
    // replacing the recovery form, so a rejected password can be reported.
    if (_resetting != null) throw StateError('Reset already in progress');
    final operation = _resetting = Completer<void>();
    try {
      await _auth.verifyOTP(email: email, token: code, type: OtpType.recovery);
      try {
        await _auth.updateUser(UserAttributes(password: password));
      } catch (_) {
        await logout();
        rethrow;
      }
    } finally {
      _resetting = null;
      operation.complete();
    }
  }

  @override
  Future<void> logout() => _auth.signOut(scope: SignOutScope.local);

  @override
  Future<Profile?> load(String owner) async {
    requireOwner(_client, owner);
    final row = await _client
        .from('profiles')
        .select()
        .eq('user_id', owner)
        .maybeSingle();
    requireOwner(_client, owner);
    return row == null ? null : Profile.fromRow(row);
  }

  @override
  Future<Profile> save(String owner, Profile profile) async {
    requireOwner(_client, owner);
    final table = _client.from('profiles');
    final row = profile.revision == null
        ? await table
              .insert({'user_id': owner, ...profile.toRow()})
              .select()
              .single()
        : await table
              .update(profile.toRow())
              .eq('user_id', owner)
              .eq('revision', profile.revision!)
              .select()
              .single();
    requireOwner(_client, owner);
    return Profile.fromRow(row);
  }
}

void requireOwner(SupabaseClient client, String owner) {
  if (client.auth.currentUser?.id != owner) {
    throw StateError('The active account changed.');
  }
}
