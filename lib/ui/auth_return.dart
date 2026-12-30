import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../app/browser_back_stub.dart'
    if (dart.library.js_interop) '../app/browser_back_web.dart';
import '../core/material.dart';
import 'design_system.dart';

/// Supabase's default email links return a session in the fragment. Consume
/// only those callbacks, before the hash router or persistent client starts.
bool isAuthReturn(Uri url) {
  if (url.fragment.isEmpty || url.fragment.startsWith('/')) return false;
  return RegExp(r'(^|&)(access_token|error|error_code)=')
      .hasMatch(url.fragment);
}

bool handleAuthReturn(Uri url) {
  if (!isAuthReturn(url)) return false;
  replaceBrowserState(null, '', '/');
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: cineTheme(Brightness.light),
      darkTheme: cineTheme(),
      home: _EmailReturn(url),
    ),
  );
  return true;
}

class _EmailReturn extends StatefulWidget {
  const _EmailReturn(this.url);
  final Uri url;
  @override
  State<_EmailReturn> createState() => _EmailReturnState();
}

class _EmailReturnState extends State<_EmailReturn> {
  SupabaseClient? client;
  bool busy = true;
  bool recovery = false;
  String message = 'Checking the email link…';
  final password = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(verify());
  }

  Future<void> verify() async {
    try {
      final type = Uri.splitQueryString(widget.url.fragment)['type'];
      if (type != 'signup' && type != 'recovery') throw const FormatException();
      // Never replace an unrelated account already signed in on this browser.
      final api = client = SupabaseClient(
        const String.fromEnvironment('SUPABASE_URL'),
        const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
        authOptions: const AuthClientOptions(
          authFlowType: AuthFlowType.implicit,
          autoRefreshToken: false,
        ),
      );
      final result = await api.auth.getSessionFromUrl(
        Uri(path: '/', fragment: widget.url.fragment),
      );
      recovery = type == 'recovery';
      message = recovery
          ? 'Choose a new password for ${result.session.user.email}.'
          : 'Email confirmed. You can now sign in to CineVault on any device.';
      if (!recovery) await endSession();
    } catch (_) {
      message = 'This email link is invalid or expired. Request a fresh link from CineVault.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> endSession() async {
    try {
      await client?.auth.signOut(scope: SignOutScope.local);
    } catch (_) {
      // The temporary client has no persistent session or refresh timer.
    }
  }

  Future<void> reset() async {
    if (busy || password.text.length < 8) return;
    setState(() => busy = true);
    try {
      await client!.auth.updateUser(UserAttributes(password: password.text));
      recovery = false;
      message = 'Password updated. Return to CineVault and sign in with your new password.';
      await endSession();
    } catch (_) {
      message = 'Password update failed. Try a different password or request a fresh link.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    password.dispose();
    client?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('CINEVAULT', style: cineLabel(context)),
                const SizedBox(height: 12),
                Text(
                  recovery ? 'Reset password' : 'Your account',
                  style: cineDisplay(context, 30),
                ),
                const SizedBox(height: 14),
                Text(message),
                const SizedBox(height: 20),
                if (busy)
                  const LinearProgressIndicator()
                else if (recovery) ...[
                  TextField(
                    controller: password,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    autofillHints: const [AutofillHints.newPassword],
                    decoration: const InputDecoration(
                      labelText: 'New password',
                      helperText: 'At least 8 characters',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: password.text.length >= 8 ? reset : null,
                    child: const Text('Update password'),
                  ),
                ],
                if (!busy)
                  TextButton(
                    onPressed: () => replaceLocation('/#/library/watchlist'),
                    child: const Text('Return to CineVault'),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
