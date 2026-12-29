import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../app/navigation_scope.dart';
import '../app/route_contract.dart';
import '../cloud/accounts.dart';
import '../cloud/community.dart';
import '../cloud/library_sync.dart';
import '../core/material.dart';
import 'account_dialog.dart';
import 'community_safety.dart';
import 'design_system.dart';

const _pages = <SettingsView, List<(String, String)>>{
  SettingsView.guidelines: [
    (
      'Respect other viewers',
      'Discuss films and shows without harassment, hate, threats or impersonation. Keep spoilers out of names and biographies.',
    ),
    (
      'Share responsibly',
      'Use your own words. Keep private information, spam, scams and illegal or exploitative material off CineVault.',
    ),
    (
      'Get help',
      'Open a member’s profile and choose Report or block. Select the profile or a shared title from the current shelf. Moderators may restrict sharing. Blocking removes both follows and hides both accounts from one another while signed in.',
    ),
  ],
  SettingsView.terms: [
    (
      'Using CineVault',
      'Use CineVault for personal discovery and library tracking. Keep your login secure and respect the Community guidelines. Do not disrupt the service, evade restrictions or access another person’s private data.',
    ),
    (
      'Your contributions',
      'Share only material you have permission to use. You retain your rights and allow CineVault to store, synchronize, display and moderate contributions as needed to run the service.',
    ),
    (
      'Availability',
      'Catalogue data and images come from TMDB. Availability and accuracy can change. Keep your own backups. You can stop using CineVault or delete your account in Settings.',
    ),
  ],
  SettingsView.privacy: [
    (
      'On this device',
      'Guest libraries stay in Hive unless you choose to merge a copy. Recently explored items and hidden suggestions stay local. Signing out keeps account data and pending edits for your next sign-in.',
    ),
    (
      'Accounts and sync',
      'Supabase handles your email, password authentication and session. Signed-in libraries, including notes, ratings, reviews, diary, favorites, lists and TV progress, sync between devices. Private records are excluded from Community.',
    ),
    (
      'Community',
      'You choose who sees your profile, connections and shelves. Public means anyone, including signed-out visitors. Activity sharing lets followers see recent reactions and receive recommendations. Blocks and reports are stored to enforce safety. Moderators can review a snapshot of reported content and the explanation.',
    ),
    (
      'Catalogue and hosting',
      'Catalogue searches and artwork requests go to TMDB. Web searches pass through Netlify. These services receive request information such as your IP address or search terms. Native TMDB keys stay on the device.',
    ),
    (
      'Removal',
      'Delete your account to remove the login, cloud library, profile, connections, blocks and associated reports. The current device clears its account library. Offline copies can remain on other devices. Exports and copies saved by other people are outside CineVault’s control.',
    ),
  ],
};

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.view, {super.key});
  final SettingsView view;
  @override
  Widget build(BuildContext context) {
    final accounts = context.read<Accounts?>();
    final safety = context.read<Community?>()?.safety;
    final signedIn = accounts?.current != null;
    Widget link(SettingsView page, IconData icon) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        icon,
        color: page == SettingsView.deletion
            ? context.cine.danger
            : context.cine.accent,
      ),
      title: Text(page.title),
      trailing: const Icon(Icons.chevron_right),
      onTap: () =>
          CineNavigation.of(context).open(context, SettingsRoute(page)),
    );
    return CinePage(
      slivers: [
        CineSliver(
          top: 20,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (CineLayout.widthOf(context) == CineWidth.compact)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: BackButton(
                        onPressed: () =>
                            CineNavigation.of(context).back(context),
                      ),
                    ),
                  Text('CINEVAULT', style: cineLabel(context)),
                  const SizedBox(height: 8),
                  Text(view.title, style: cineDisplay(context, 32)),
                  const SizedBox(height: 20),
                  if (view == SettingsView.settings) ...[
                    if (accounts != null)
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              context.cine.selection,
                              context.cine.surface,
                            ],
                          ),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Account and privacy',
                              style: cineDisplay(context, 21),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              signedIn
                                  ? 'Change who can see your profile, viewing shelves and activity.'
                                  : 'Sign in to sync your library and manage sharing.',
                            ),
                            const SizedBox(height: 12),
                            AccountButton(accounts: accounts),
                          ],
                        ),
                      ),
                    if (signedIn && safety != null) ...[
                      link(SettingsView.blocked, Icons.block),
                      FutureBuilder<bool>(
                        future: safety.moderator(),
                        builder: (_, s) => s.data == true
                            ? link(SettingsView.reports, Icons.shield_outlined)
                            : const SizedBox.shrink(),
                      ),
                    ],
                    const SizedBox(height: 12),
                    link(SettingsView.guidelines, Icons.people_outline),
                    link(SettingsView.terms, Icons.article_outlined),
                    link(SettingsView.privacy, Icons.lock_outline),
                    const Divider(),
                    link(SettingsView.deletion, Icons.delete_outline),
                  ] else if (view == SettingsView.deletion) ...[
                    if (!signedIn &&
                        accounts is SupabaseAccounts &&
                        accounts.deleted)
                      Text(
                        'Your account has been deleted. Your guest library is still available.',
                        style: cineDisplay(context, 21),
                      )
                    else ...[
                      const Text(
                        'This permanently removes your CineVault sign-in, profile, library, diary, lists, favorites, TV progress, connections, blocks and associated reports. You cannot undo it.',
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Unsynced changes on this device will also be erased. Guest data and exported files stay separate. Offline devices may keep local copies until they reconnect.',
                      ),
                      const SizedBox(height: 20),
                      if (accounts == null)
                        const Text(
                          'Accounts are unavailable in this build. Use the CineVault installation where you registered.',
                        )
                      else if (!signedIn) ...[
                        const Text(
                          'Sign in to the account you want to delete. You can reset a forgotten password during sign-in.',
                        ),
                        const SizedBox(height: 12),
                        AccountButton(accounts: accounts),
                      ] else
                        _DeleteForm(accounts.current!.email),
                    ],
                  ] else if (_pages[view] case final sections?) ...[
                    for (final (heading, text) in sections) ...[
                      Text(heading, style: cineDisplay(context, 20)),
                      const SizedBox(height: 6),
                      Text(text, style: const TextStyle(height: 1.5)),
                      const SizedBox(height: 20),
                    ],
                    if (view == SettingsView.privacy)
                      link(SettingsView.deletion, Icons.delete_outline),
                  ] else if (safety != null && signedIn)
                    SafetyQueue(safety, reports: view == SettingsView.reports)
                  else
                    const Text('Sign in to access account settings.'),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DeleteForm extends StatefulWidget {
  const _DeleteForm(this.email);
  final String email;
  @override
  State<_DeleteForm> createState() => _DeleteFormState();
}

class _DeleteFormState extends State<_DeleteForm> {
  bool busy = false;
  String password = '';
  String? error;
  Future<void> submit() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('Permanently delete account?'),
        content: Text(
          'Delete ${widget.email} and all associated CineVault data? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.cine.danger,
              foregroundColor:
                  ThemeData.estimateBrightnessForColor(context.cine.danger) ==
                      Brightness.dark
                  ? Colors.white
                  : Colors.black,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Delete permanently'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await context.read<LibrarySync>().deleteAccount(password);
    } on AuthException {
      error = 'Could not verify your password. Please try again.';
    } catch (_) {
      error = 'Deletion could not be confirmed. Check your connection and try signing in again.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(widget.email, style: cineDisplay(context, 19)),
      const SizedBox(height: 16),
      TextField(
        obscureText: true,
        enableSuggestions: false,
        autocorrect: false,
        enabled: !busy,
        decoration: const InputDecoration(labelText: 'Confirm your password'),
        onChanged: (value) => setState(() => password = value),
      ),
      const SizedBox(height: 18),
      if (error != null)
        Text(error!, style: TextStyle(color: context.cine.danger)),
      OutlinedButton.icon(
        onPressed: busy || password.isEmpty ? null : submit,
        style: OutlinedButton.styleFrom(foregroundColor: context.cine.danger),
        icon: const Icon(Icons.delete_outline),
        label: Text(busy ? 'Deleting…' : 'Delete account'),
      ),
    ],
  );
}
