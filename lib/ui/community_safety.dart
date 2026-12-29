import '../cloud/community.dart';
import '../core/material.dart';
import '../models/media.dart';
import 'design_system.dart';

class SafetyMenu extends StatelessWidget {
  const SafetyMenu({
    required this.person,
    required this.safety,
    required this.titles,
    super.key,
  });
  final CommunityMember person;
  final CommunitySafety safety;
  final List<Media> Function() titles;

  Future<void> choose(BuildContext context, bool block) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => block
          ? AlertDialog(
              title: Text('Block @${person.username}?'),
              content: const Text(
                'You’ll stop following each other. Neither account will see the other in Community while signed in. Public pages can still be viewed signed out. You can unblock in Settings.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('Block'),
                ),
              ],
            )
          : _ReportForm(person, safety, titles()),
    );
    if (!context.mounted || confirmed != true) return;
    final messenger = ScaffoldMessenger.of(context);
    var message = 'Report sent for review.';
    if (block) {
      try {
        await safety.block(person.key, true);
        message = 'Account blocked.';
      } catch (_) {
        message = 'Could not block this account. Try again.';
      }
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<bool>(
    tooltip: 'Report or block',
    onSelected: (block) => choose(context, block),
    itemBuilder: (_) => const [
      PopupMenuItem(value: false, child: Text('Report profile or title')),
      PopupMenuItem(value: true, child: Text('Block account')),
    ],
  );
}

class _ReportForm extends StatefulWidget {
  const _ReportForm(this.person, this.safety, this.titles);
  final CommunityMember person;
  final CommunitySafety safety;
  final List<Media> titles;
  @override
  State<_ReportForm> createState() => _ReportFormState();
}

class _ReportFormState extends State<_ReportForm> {
  String reason = '';
  Media? title;
  bool busy = false;
  bool failed = false;
  Future<void> send() async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      await widget.safety.report(widget.person.key, reason, title: title);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('Report @${widget.person.username}'),
    content: SizedBox(
      width: 390,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButton<Media?>(
            isExpanded: true,
            value: title,
            hint: const Text('Profile and biography'),
            items: [
              const DropdownMenuItem(
                value: null,
                child: Text('Profile and biography'),
              ),
              for (final item in widget.titles)
                DropdownMenuItem(
                  value: item,
                  child: Text(
                    '${item.title} · ${item.type == "movie" ? "Movie" : "TV"}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: busy ? null : (v) => setState(() => title = v),
          ),
          const Text(
            'Choose the profile or a title from the current shelf. Moderators receive the selected content and your explanation.',
          ),
          const SizedBox(height: 16),
          TextField(
            enabled: !busy,
            maxLength: 500,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(labelText: 'What happened?'),
            onChanged: (v) => setState(() => reason = v),
          ),
          if (failed)
            Text(
              'Report not sent. Refresh the profile and retry.',
              style: TextStyle(color: context.cine.danger),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy || reason.trim().isEmpty ? null : send,
        child: const Text('Send report'),
      ),
    ],
  );
}

class SafetyQueue extends StatefulWidget {
  const SafetyQueue(this.safety, {required this.reports, super.key});
  final CommunitySafety safety;
  final bool reports;
  @override
  State<SafetyQueue> createState() => _SafetyQueueState();
}

class _SafetyQueueState extends State<SafetyQueue> {
  List<BlockedMember> blocked = [];
  List<CommunityReport> reports = [];
  bool busy = true, failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([Future<void> Function()? action]) async {
    if (!busy) {
      setState(() {
        busy = true;
        failed = false;
      });
    }
    try {
      await action?.call();
      if (widget.reports) {
        reports = await widget.safety.queue();
      } else {
        blocked = await widget.safety.blocked();
      }
    } catch (_) {
      failed = true;
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> review(
    CommunityReport report,
    ReportAction action,
    String label,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('$label?'),
        content: Text(switch (action) {
          ReportAction.dismiss =>
            'Close this report without changing the account.',
          ReportAction.restrict =>
            'Hide @${report.handle} from Community and remove their connections and activity. Their private library stays intact.',
          ReportAction.restore =>
            'Show @${report.handle} according to their privacy choices. Previous connections will stay removed.',
        }),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(label),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      await load(() => widget.safety.review(report.id, action));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (busy) return const LinearProgressIndicator();
    if (failed) {
      return TextButton(
        onPressed: () => load(),
        child: const Text('Unavailable. Check access and retry.'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.reports)
          const Text(
            'Review shared content only. Restrictions hide an account from Community.',
          ),
        if (!widget.reports)
          const Text(
            'Unblocking makes visible profiles available again. Previous follows stay removed.',
          ),
        if (reports.isEmpty && blocked.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              widget.reports ? 'No reports to review.' : 'No blocked accounts.',
            ),
          ),
        for (final person in blocked)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('@${person.handle}'),
            trailing: OutlinedButton(
              onPressed: () =>
                  load(() => widget.safety.block(person.id, false)),
              child: const Text('Unblock'),
            ),
          ),
        for (final report in reports)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('@${report.handle}', style: cineDisplay(context, 19)),
                  const SizedBox(height: 8),
                  Text(report.evidence),
                  const Divider(),
                  Text(report.reason),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (report.restricted)
                        TextButton(
                          onPressed: () => review(
                            report,
                            ReportAction.restore,
                            'Restore sharing',
                          ),
                          child: const Text('Restore sharing'),
                        )
                      else ...[
                        TextButton(
                          onPressed: () => review(
                            report,
                            ReportAction.dismiss,
                            'Dismiss report',
                          ),
                          child: const Text('Dismiss report'),
                        ),
                        OutlinedButton(
                          onPressed: () => review(
                            report,
                            ReportAction.restrict,
                            'Restrict sharing',
                          ),
                          child: const Text('Restrict sharing'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        TextButton.icon(
          onPressed: () => load(),
          icon: const Icon(Icons.refresh),
          label: const Text('Refresh'),
        ),
      ],
    );
  }
}
