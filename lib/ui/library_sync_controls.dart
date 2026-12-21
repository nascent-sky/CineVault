import 'package:provider/provider.dart';

import '../cloud/library_sync.dart';
import '../core/material.dart';
import '../library/personal_library.dart';
import 'design_system.dart';

class LibrarySyncControls extends StatelessWidget {
  const LibrarySyncControls({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<LibrarySync>();
    final busy = sync.state == SyncState.syncing;
    final (icon, label) = switch (sync.state) {
      SyncState.current when sync.pending == 0 => (
        Icons.cloud_done_outlined,
        'Synced',
      ),
      SyncState.syncing => (Icons.sync_rounded, 'Syncing…'),
      SyncState.retrying => (
        Icons.cloud_off_outlined,
        'Sync paused · Retrying',
      ),
      _ => (Icons.cloud_upload_outlined, 'Saved locally'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message: 'Sync now',
          child: TextButton.icon(
            onPressed: busy ? null : sync.sync,
            icon: Icon(icon, size: 18),
            label: Text(
              sync.pending == 0 ? label : '$label · ${sync.pending} pending',
            ),
            style: TextButton.styleFrom(foregroundColor: context.cine.muted),
          ),
        ),
        if (sync.offerMerge)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.cine.elevated,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: context.cine.outline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Copy your guest library?',
                  style: cineDisplay(context, 21),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Merge movies, TV shows, ratings, reviews and notes into this account and sync them across devices. Diary, lists and episode progress are copied locally. Your guest library stays intact.',
                ),
                if (sync.mergeError)
                  Text(
                    'Copy interrupted. Retry to finish.',
                    style: TextStyle(color: context.cine.danger),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    FilledButton(
                      onPressed: sync.deciding
                          ? null
                          : () => sync.decideGuest(
                              true,
                              context.read<PersonalLibrary>(),
                            ),
                      child: Text(sync.deciding ? 'Saving…' : 'Merge library'),
                    ),
                    TextButton(
                      onPressed: sync.deciding
                          ? null
                          : () => sync.decideGuest(
                              false,
                              context.read<PersonalLibrary>(),
                            ),
                      child: const Text('Keep separate'),
                    ),
                  ],
                ),
              ],
            ),
          )
        else if (sync.mergeError)
          const Text(
            'Could not read the guest library. Reopen the app to retry.',
          ),
      ],
    );
  }
}
