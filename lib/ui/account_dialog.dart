import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthException, PostgrestException;

import '../cloud/accounts.dart';
import '../cloud/community.dart';
import '../core/material.dart';
import 'design_system.dart';

class AccountButton extends StatelessWidget {
  const AccountButton({required this.accounts, this.onClosed, super.key});
  final Accounts accounts;
  final VoidCallback? onClosed;
  @override
  Widget build(BuildContext context) => StreamBuilder<Member?>(
    stream: accounts.changes,
    builder: (context, _) => OutlinedButton.icon(
      icon: const Icon(Icons.account_circle_outlined),
      label: Text(accounts.current == null ? 'Sign in' : 'My profile'),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (_) => _AccountDialog(accounts),
      ).then((_) => onClosed?.call()),
    ),
  );
}

class _AccountDialog extends StatelessWidget {
  const _AccountDialog(this.accounts);
  final Accounts accounts;

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
    clipBehavior: Clip.antiAlias,
    backgroundColor: context.cine.surface,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 530),
      child: StreamBuilder<Member?>(
        stream: accounts.changes,
        builder: (context, _) {
          final member = accounts.current;
          return SingleChildScrollView(
            key: ValueKey(member?.id),
            padding: EdgeInsets.all(
              MediaQuery.sizeOf(context).width < 400 ? 16 : 24,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.movie_filter_outlined,
                      color: context.cine.accent,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('CINEVAULT', style: cineLabel(context)),
                    ),
                    const CloseButton(),
                  ],
                ),
                if (member == null)
                  _SignIn(accounts)
                else
                  _MemberPanel(accounts, member),
              ],
            ),
          );
        },
      ),
    ),
  );
}

enum _Step { login, register, confirm, recover, reset }

class _SignIn extends StatefulWidget {
  const _SignIn(this.accounts);
  final Accounts accounts;

  @override
  State<_SignIn> createState() => _SignInState();
}

class _SignInState extends State<_SignIn> {
  final email = TextEditingController();
  final password = TextEditingController();
  final code = TextEditingController();
  _Step step = _Step.login;
  String? error;
  bool busy = false;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    code.dispose();
    super.dispose();
  }

  void go(_Step next) {
    if (!mounted) return;
    setState(() {
      step = next;
      error = null;
      password.clear();
      code.clear();
    });
  }

  Future<void> submit() async {
    if (busy) return;
    final api = widget.accounts;
    final address = email.text.trim();
    final secret = password.text;
    final token = code.text.trim();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!address.contains('@')) {
        error = 'Enter your email address.';
        return;
      }
      if ((step == _Step.register || step == _Step.reset) &&
          secret.length < 8) {
        error = 'Use at least 8 characters for your password.';
        return;
      }
      if ((step == _Step.reset || step == _Step.confirm) && token.isEmpty) {
        error = 'Enter the code from your email.';
        return;
      }
      switch (step) {
        case _Step.login:
          await api.login(address, secret);
        case _Step.register:
          if (!await api.register(address, secret)) go(_Step.confirm);
        case _Step.confirm:
          await api.confirm(address, token);
        case _Step.recover:
          await api.sendReset(address);
          go(_Step.reset);
        case _Step.reset:
          await api.reset(address, token, secret);
      }
    } on AuthException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Could not reach your account. Check your connection and retry.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (step) {
      _Step.login => 'Sign in',
      _Step.register => 'Create account',
      _Step.confirm => 'Confirm email',
      _Step.recover => 'Send reset email',
      _Step.reset => 'Reset password',
    };
    final needsCode = step == _Step.confirm || step == _Step.reset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: cineDisplay(context, 28)),
        const SizedBox(height: 12),
        Text(
          needsCode
              ? 'Open the link in your email, then return to sign in. Or enter your email address and one-time code here.'
              : 'Sign in to sync your library, diary, lists, favorites and TV progress. You choose whether to copy your guest library.',
          style: TextStyle(color: context.cine.muted),
        ),
        const SizedBox(height: 20),
        TextField(
          controller: email,
          enabled: !busy,
          keyboardType: TextInputType.emailAddress,
          autofillHints: const [AutofillHints.email],
          decoration: const InputDecoration(labelText: 'Email'),
        ),
        if (needsCode) ...[
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('email-code'),
            controller: code,
            enabled: !busy,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            decoration: const InputDecoration(labelText: 'One-time code'),
          ),
        ],
        if (step != _Step.recover && step != _Step.confirm) ...[
          const SizedBox(height: 12),
          TextField(
            controller: password,
            enabled: !busy,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => submit(),
            autofillHints: [
              step == _Step.login
                  ? AutofillHints.password
                  : AutofillHints.newPassword,
            ],
            decoration: InputDecoration(
              labelText: step == _Step.reset ? 'New password' : 'Password',
            ),
          ),
        ],
        if (error != null) _Notice(error!, failed: true),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: busy ? null : submit,
          child: Text(busy ? 'Please wait…' : title),
        ),
        if (step == _Step.recover)
          TextButton(
            onPressed: busy ? null : () => go(_Step.reset),
            child: const Text('I have a reset code'),
          ),
        if (step == _Step.login) ...[
          TextButton(
            onPressed: busy ? null : () => go(_Step.register),
            child: const Text('Create account'),
          ),
          TextButton(
            onPressed: busy ? null : () => go(_Step.recover),
            child: const Text('Forgot password?'),
          ),
          TextButton(
            onPressed: busy ? null : () => go(_Step.confirm),
            child: const Text('I have a confirmation code'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Continue as guest'),
          ),
        ] else
          TextButton(
            onPressed: busy ? null : () => go(_Step.login),
            child: const Text('Back to sign in'),
          ),
      ],
    );
  }
}

class _MemberPanel extends StatefulWidget {
  const _MemberPanel(this.accounts, this.member);
  final Accounts accounts;
  final Member member;

  @override
  State<_MemberPanel> createState() => _MemberPanelState();
}

class _MemberPanelState extends State<_MemberPanel> {
  late Future<Profile?> profile = widget.accounts.load(widget.member.id);
  String? error;

  Future<void> logout() async {
    try {
      await widget.accounts.logout();
    } catch (_) {
      if (mounted) setState(() => error = 'Unable to sign out. Please retry.');
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('My profile', style: cineDisplay(context, 28)),
      const SizedBox(height: 6),
      Text(widget.member.email, style: TextStyle(color: context.cine.muted)),
      const SizedBox(height: 16),
      FutureBuilder<Profile?>(
        future: profile,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          if (snapshot.hasError) {
            return TextButton(
              onPressed: () => setState(
                () => profile = widget.accounts.load(widget.member.id),
              ),
              child: const Text('Could not load profile. Retry'),
            );
          }
          return _ProfileEditor(
            widget.accounts,
            widget.member.id,
            snapshot.data,
          );
        },
      ),
      if (error != null) _Notice(error!, failed: true),
      TextButton.icon(
        onPressed: logout,
        icon: const Icon(Icons.logout),
        label: const Text('Sign out'),
      ),
    ],
  );
}

const avatarIcons = {
  Avatar.film: Icons.movie_outlined,
  Avatar.ticket: Icons.local_movies_outlined,
  Avatar.star: Icons.star_rounded,
  Avatar.camera: Icons.videocam_rounded,
  Avatar.popcorn: Icons.theaters_rounded,
  Avatar.moon: Icons.nights_stay_rounded,
};

class _ProfileEditor extends StatefulWidget {
  const _ProfileEditor(this.accounts, this.owner, this.initial);
  final Accounts accounts;
  final String owner;
  final Profile? initial;
  @override
  State<_ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<_ProfileEditor> {
  late final username = TextEditingController(text: widget.initial?.username);
  late final name = TextEditingController(text: widget.initial?.displayName);
  late final bio = TextEditingController(text: widget.initial?.biography);
  late Avatar avatar = widget.initial?.avatar ?? Avatar.film;
  late bool public = widget.initial?.publicVisible ?? false;
  late bool activity = widget.initial?.activityVisible ?? false;
  late bool shelves = widget.initial?.libraryVisible ?? false;
  late bool visible = widget.initial?.membersVisible ?? false;
  late int? revision = widget.initial?.revision;
  bool busy = false;
  String? error;
  bool saved = false;

  @override
  void dispose() {
    username.dispose();
    name.dispose();
    bio.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final handle = username.text.trim().toLowerCase();
    setState(() {
      saved = false;
      error = null;
      busy = true;
    });
    try {
      if (!RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(handle)) {
        error = 'Use 3–24 letters, numbers or underscores for your username.';
        return;
      }
      if (name.text.trim().isEmpty) {
        error = 'Enter a display name.';
        return;
      }
      final result = await widget.accounts.save(
        widget.owner,
        Profile(
          username: handle,
          displayName: name.text.trim(),
          avatar: avatar,
          biography: bio.text.trim(),
          membersVisible: visible,
          publicVisible: public,
          libraryVisible: shelves,
          activityVisible: activity,
          revision: revision,
        ),
      );
      if (!mounted) return;
      context.read<Community?>()?.invalidate();
      revision = result.revision;
      username.text = result.username;
      saved = true;
    } on PostgrestException catch (e) {
      error = switch (e.code) {
        '23505' => 'That username is taken. Try another.',
        'PGRST116' => 'Your profile changed elsewhere. Reopen it to reload.',
        _ => 'Unable to save your profile. Please retry.',
      };
    } catch (_) {
      error = 'Could not save changes. Check your connection and retry.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            colors: [context.cine.selection, context.cine.elevated],
          ),
        ),
        child: Column(
          children: [
            CircleAvatar(
              radius: 32,
              backgroundColor: context.cine.accent,
              child: Icon(
                avatarIcons[avatar],
                color: context.cine.onAccent,
                size: 34,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                for (final item in Avatar.values)
                  IconButton(
                    tooltip: 'Choose ${item.name} avatar',
                    isSelected: item == avatar,
                    color: item == avatar
                        ? context.cine.accent
                        : context.cine.muted,
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            avatar = item;
                            saved = false;
                          }),
                    icon: Icon(avatarIcons[item]),
                  ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      for (final (controller, label, max) in [
        (username, 'Username', 24),
        (name, 'Display name', 60),
        (bio, 'Biography', 320),
      ]) ...[
        TextField(
          controller: controller,
          enabled: !busy,
          maxLength: max,
          maxLines: controller == bio ? 3 : 1,
          onChanged: (_) {
            if (saved) setState(() => saved = false);
          },
          decoration: InputDecoration(
            labelText: label,
            counterText: '',
            prefixText: controller == username ? '@' : null,
          ),
        ),
        const SizedBox(height: 12),
      ],
      Text('Privacy', style: cineDisplay(context, 21)),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Share profile with members'),
        subtitle: const Text(
          'Let signed-in members find you and see your bio and visible connections.',
        ),
        value: visible,
        onChanged: busy
            ? null
            : (v) => setState(() {
                visible = v;
                if (!v) {
                  public = false;
                  shelves = false;
                  activity = false;
                }
                saved = false;
              }),
      ),
      if (error != null) _Notice(error!, failed: true),
      if (visible) ...[
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('Public profile'),
          subtitle: const Text(
            'Also let visitors find and view your profile without signing in.',
          ),
          value: public,
          onChanged: busy
              ? null
              : (v) => setState(() {
                  public = v;
                  saved = false;
                }),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('Share viewing shelves'),
          subtitle: Text(
            'Show titles, reactions and counts to ${public ? "everyone" : "members"}. Notes, reviews and ratings stay private.',
          ),
          value: shelves,
          onChanged: busy
              ? null
              : (v) => setState(() {
                  shelves = v;
                  if (!v) activity = false;
                  saved = false;
                }),
        ),
        if (shelves)
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Share activity with followers'),
            subtitle: const Text(
              'Show new reactions in feeds and use liked and loved titles for recommendations. Turning this off removes past feed entries.',
            ),
            value: activity,
            onChanged: busy
                ? null
                : (value) => setState(() {
                    activity = value;
                    saved = false;
                  }),
          ),
      ],
      if (saved) const _Notice('Profile saved'),
      FilledButton(
        onPressed: busy ? null : save,
        child: Text(busy ? 'Saving…' : 'Save profile'),
      ),
    ],
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, {this.failed = false});
  final String text;
  final bool failed;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        text,
        style: TextStyle(
          color: failed ? context.cine.danger : context.cine.accent,
        ),
      ),
    ),
  );
}
