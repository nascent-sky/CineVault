# Optional Supabase accounts

These instructions apply to `feature/social-library`. The published v1.0.0 binaries do not include accounts.

## Set up a project

1. Use a Supabase project with email and password sign-in enabled and public schema access through the Data API. Apply [the account migration](../supabase/migrations/20261221000100_social_library.sql), [the Community migration](../supabase/migrations/20261222000100_community.sql), [the Social Discovery migration](../supabase/migrations/20261223000100_social_discovery.sql), [the personal library migration](../supabase/migrations/20261229000100_personal_library.sql) and [the account safety migration](../supabase/migrations/20261229000200_account_safety.sql) in that order, once each in the SQL editor as the database owner. Apply only the missing migrations on an existing project. Phase 11.5 projects need only the fifth migration. The Community migration uses the standard Supabase Auth roles and enables the pg_trgm extension for indexed name and title searches. Review existing tables before applying it to a shared project.
2. Enable email confirmation and set the Auth site URL to the HTTPS root of your Phase 11 Web build. Default Supabase signup and password recovery links open there. CineVault removes the session fragment from browser history and uses a temporary client so a link never replaces the browser’s signed-in account. After confirmation or reset, sign in on your original device.
3. Copy [.env.example](../.env.example) to the ignored `.env` if you have no local configuration yet. Keep your existing TMDB setting. Add the project HTTPS origin and **publishable** key.

```dotenv
SUPABASE_URL=https://PROJECT_REF.supabase.co
SUPABASE_PUBLISHABLE_KEY=sb_publishable_REPLACE_ME
CINEVAULT_WEB_URL=https://phase-11-7--cinevault-explore.netlify.app/
```

Run `flutter pub get`, then `flutter run --dart-define-from-file=.env`. Rebuild after changing settings. Missing or invalid client configuration leaves guest mode available. The account control appears in **My Library** when configured. Network access is needed for account operations.

## Hosted preview

The [Phase 11.7 preview](https://phase-11-7--cinevault-explore.netlify.app/) uses the CineVault Free project in Mumbai. Use the linked project from the repository root. Check the project reference, migration list, plan and Auth diff before applying changes. On Free, set up [custom SMTP](#authentication-email) before pushing Auth settings. Supabase rejects template changes with its default mailer. Review the [Auth configuration](../supabase/config.toml) and change its origin if you deploy a different preview.

```powershell
npx supabase link --project-ref ubipqawlbwkotlmagdox
npx supabase migration list --remote
npx supabase db push --remote --dry-run
npx supabase db push --remote
npx supabase config diff --remote=ubipqawlbwkotlmagdox
npx supabase config push --remote=ubipqawlbwkotlmagdox
```

The five migrations install the PostgreSQL functions, policies and triggers, including account deletion and moderation. No Supabase Edge Function deployment is needed. Assign moderators by verified Auth UUID as described below.

For release builds on Windows, install Flutter dependencies first. Configure Android release signing for the APK. The [hosted build script](../tool/build_hosted.ps1) passes only the three public settings above to Flutter. Choose `-Target web`, `windows`, `apk` or `all`. Verify the linked Netlify site before publishing a draft under the preview alias.

```powershell
flutter pub get
./tool/build_hosted.ps1 -Target all
netlify status
netlify deploy --no-build --dir build/web --functions netlify/functions --alias phase-11-7
```

All Dart defines are client-visible. Never include the development `.env`, database password, JWT signing secret, SMTP credentials, service role or secret key in distributed builds. Native releases ask for a personal TMDB key on the device. The Web release uses the existing Netlify catalogue function. Keep the alias reserved while it is the Auth redirect destination.

## Authentication email

The [Supabase default mailer](https://supabase.com/docs/guides/auth/auth-smtp) only serves team addresses. For low-volume testing without purchasing a domain, use a dedicated free Gmail account with 2-Step Verification. The sender address will be public. Gmail can throttle mail or block sign-ins. Monitor delivery and move to a transactional provider if volume or reliability requires it.

1. In the dedicated Google account, create an [app password](https://myaccount.google.com/apppasswords) named CineVault. Check [Google's eligibility requirements](https://support.google.com/accounts/answer/185833) if the option is unavailable.
2. Enable custom SMTP in [Supabase Auth](https://supabase.com/dashboard/project/ubipqawlbwkotlmagdox/auth/smtp). Use `smtp.gmail.com`, port `465`, sender name `CineVault`, and the full Gmail address for both sender email and SMTP username. Enter the app password directly in the dashboard. Keep it out of source control, CLI arguments, logs, Flutter defines, Netlify and all local environment files. Revoke it at Google if exposed.
3. Run the configuration diff and push commands above. Confirm both subjects **and** HTML bodies in the dashboard. The [signup](../supabase/templates/confirmation.html) and [recovery](../supabase/templates/recovery.html) templates use Supabase's [single-use link and code](https://supabase.com/docs/guides/auth/auth-email-templates). Keep email confirmation enabled, link tracking off and the Site URL at the preview root. If changing the one-hour expiry, update both messages.
4. Register from the preview with a mailbox outside the project team. Check the actual sender and inbox, open the confirmation link, sign in and reload. Request a password reset, open the recovery link, change the password and check that only the new password works. Generated test links do not verify delivery.
5. For a second device, use a fresh email. Choose **I have a confirmation code** or **Forgot password? → I have a reset code**. Enter the address and code from the same message. Opening the link consumes that code. If a scanner consumes a link first, request a new email.

### Verify a deployed mailer

After applying the two templates, run the configuration check again. The CLI should report that Auth is up to date. A matching configuration verifies the templates and sender settings only. Validate delivery with a real signup, then confirm a separate recovery message and a new password login. Use an account you control. Keep links, codes, session tokens and passwords out of logs and commits.

If signup returns **Error sending confirmation email**, check the project's Auth logs before retrying. Gmail [SMTP error 535](https://support.google.com/mail/answer/3726730?hl=en) indicates that Gmail rejected the SMTP credentials. Verify the sender and SMTP username match the Google account that issued the app password. Generate a fresh app password in that account and save its 16 characters without spaces directly in Supabase. Check whether the user exists before retrying signup. If an unconfirmed account exists, resend confirmation. Never turn off email confirmation to work around a delivery problem.

For a public deployment, set the Auth Site URL and the native profile-sharing URL to the public Web origin together. Verify both link types on that origin before retiring the preview.

## Data boundaries

- **Device** — Hive is the primary store. Guest boxes keep their original names. Signed-in libraries, achievements, personal data, queued changes and pull cursors are partitioned by Supabase user ID. Signing out hides the account data and restores the guest library. Pending operations resume when that user returns. Appearance and browsing preferences remain device-wide.
- **Session** — Native tokens use Flutter Secure Storage, separate from the TMDB credential. Web uses Supabase browser storage. Sign out on shared devices. Passwords are passed to Supabase Auth and are never stored in Hive.
- **Profile** — The first save creates the profile. Usernames are unique, lowercase and 3–24 characters using ASCII letters, digits or underscores. Pick a built-in avatar and optionally write a bio. Profiles start private. Sharing enables authenticated members to read the profile row including its ID and timestamps. Email stays in Auth. Only the owner may edit the profile.
- **Cloud library** — Rows are private to their owner regardless of profile sharing. The [sync worker](../lib/cloud/library_sync.dart) uses the existing Phase 11.1 migration. Each owner, media type and TMDB ID has at most one record. Use the existing Hive status keys. Keep additional title metadata in `details`. Read changes in revision order, storing each account’s cursor separately after applying a page. Writes require the last observed revision for updates. Reload on a conflict. A non-null `deleted_at` marks a deletion for other devices. No client hard deletes are granted. Deleting the auth user also removes their personal records.

## Account management and moderation

Open **Community → Settings** or **My Library → More library options → Settings**. In **My profile → Privacy**, select the profile audience, viewing shelves and follower activity. New profiles start private. Existing users who already shared their shelves keep their previous activity setting on migration. Disabling activity removes feed entries and stops recommendation votes. Sharing shelves alone still permits library comparisons. Turning off shelves disables activity too.

**Delete account** requires a password and final confirmation. The server checks the authenticated user ID, an active session and password authentication in the last five minutes. The migration owner needs access to Auth users and sessions. Keep the `cinevault_private` schema outside the exposed API schemas. No new client key or service credential is needed.

Deleting the Auth user cascades to their app records. The client clears only that account’s Hive boxes and signs out. A second client with a still-valid session checks for account removal before sending its queue. An offline device or one with an expired session may retain local files. If necessary, clear those separately after backing up independent guest data. Deletion cannot recall exported files.

Web builds support `/delete-account`, `/privacy`, `/terms` and `/guidelines`. Serve the app from the origin root with the included SPA fallback. The deletion page supports sign-in and password recovery. These paths apply to this branch once deployed.

Use **Report or block** on a profile. The report can include the visible profile or a title on the current shelf. The server captures only the selected shared content and the reporter’s explanation. Blocking removes both follows and hides the accounts from each other while signed in. Public profiles are still accessible to signed-out visitors. Unblocking in Settings does not restore follows.

Only a project operator should assign reviewers. Verify the account with its owner, then copy its UUID from [Auth users](https://supabase.com/dashboard/project/ubipqawlbwkotlmagdox/auth/users). A display name or mutable profile is insufficient. From the linked checkout, use [the moderator tool](../tool/moderator.ps1) with the authenticated CLI. It defaults to a read-only status check. Grant requires a confirmed, active user. Revocation takes effect on the next privileged request.

```powershell
./tool/moderator.ps1 -UserId <auth-uuid>
./tool/moderator.ps1 -UserId <auth-uuid> -Action Grant
# When access is no longer needed
./tool/moderator.ps1 -UserId <auth-uuid> -Action Revoke
```

For manual administration, the equivalent database operations are shown below. Verify the account first.

```sql
insert into cinevault_private.moderators (user_id) values ('<reviewer-uuid>');
-- Revoke this assignment when no longer needed.
delete from cinevault_private.moderators where user_id = '<reviewer-uuid>';
```

Run the assignment and revocation separately. Reviewers open **Settings → Review reports**. They can dismiss a report, restrict a member’s public and member visibility, or restore sharing according to the member’s privacy preferences. Restrictions remove connections and activity while preserving the private library. Reviewers cannot decide reports they submitted or reports about themselves. Decisions and reviewer IDs remain in the private schema. Reports are removed when either the reporter or subject deletes their account.

## Community and profile links

- In **Community → My profile**, save a username to follow people. Enable **Share profile with members** to appear in member searches. **Public profile** also allows guests to search for you and open your profile. Existing member profiles stay members-only on upgrade. Turning off member sharing clears both public and shelf sharing on save.
- **Share viewing shelves** lets your chosen audience see titles and statuses, poster previews and unique counts. The Watched shelf includes Liked It and Loved It. Each movie and TV show counts once, even when the two media types share a TMDB ID. Use the refresh icon to reload the latest synced profile. Personal badges and Quick Log always use the visitor’s own local library.
- The migration backfills a read-only projection of marked titles and maintains it in the same transaction as each library change. Only owner ID, media type, TMDB ID, title, poster path, release year and status enter this projection. Notes, reviews, ratings, viewing dates, deleted rows and unmarked titles are excluded. Follower and following lists and counts include only connections where the reader can see both profiles. Following someone never unlocks a private library.
- **Copy profile link** uses the current web app address with a route such as `/#/community/film_fan`. For native builds, set `--dart-define=CINEVAULT_WEB_URL=https://your-web-host/` to a Web build of this branch using the same Supabase project. The default is `https://cinevault-explore.netlify.app/`. The published v1.0.0 site does not yet support Community links. Members-only profiles require a signed-in session.

## Social Discovery

Signed-in members can open **Friends’ activity** and **For you** in Community. Follow a profile that shares both viewing shelves and activity to see its recommendations and new reactions. The database reads the viewer ID from the session and applies the same visibility rules to all three views.

- **Friends’ activity** shows the most recent synced reaction per person and title over 90 days. Tap the name for the profile or the poster for the title. Logging a new reaction replaces the old one. Removing a title or moving it to Want to Watch removes its activity. Existing rows, guest copies, private edits and sync retries do not create new activity. Activity uses server time and never exposes diary dates.
- **For you** groups votes by media type and TMDB ID. Each person contributes one vote for a Like or Love. The number of Loves breaks ties. Each card links to one supporter. Synced watches and pending local watches are excluded. Want to Watch titles remain eligible.
- **Compare libraries** on another member’s profile compares your synced titles with their visible titles. You do not have to publish your own library. Both watched, Common favorites, Only you and Only them use the selected media filter. Here a favorite means a Liked It or Loved It reaction. The separate synced favorites list stays private. Each title contributes one watch point and at most one favorite point. Divide the number of points both people have in common by the number held by either person, counting each distinct point once. For instance, four common watches out of eight distinct watches and two common favorites out of seven distinct favorites give 6/15 or 40%. Two empty shelves have no score.

### Native verification

These screenshots use disposable local accounts. The Windows [activity feed](screenshots/phase114/windows-activity.png) and [recommendations](screenshots/phase114/windows-recommendations.png) show the initial libraries. After Quick Log marked *Interstellar* watched on Windows, Android showed the additional shared title in the [comparison](screenshots/phase114/android-comparison.png) and removed it from [recommendations](screenshots/phase114/android-recommendations.png).

## Sync and guest import

- On the first sign-in for each account on a device, **My Library** offers to copy existing guest data. **Keep separate** skips the copy. Guest data is never deleted. When copying, movie and TV IDs are distinct. Duplicate titles keep the strongest reaction, fill missing metadata, prefer existing account ratings and retain distinct notes and reviews. The copy includes personal records. Browsing history and hidden suggestions stay on the device.
- The first sync after upgrade queues existing signed-in diary entries, lists and memberships, favorite movies, shows and people, season snapshots and episode marks. These records are private even with profile and shelf sharing enabled. The new table has owner-only access and no Community projection. No guest records upload without a merge.
- Personal records have a separate pull cursor and share the existing revision sequence and retry schedule. The app sends up to 50 conditional changes per transaction through `sync_personal`. A stale revision rolls back the batch for a fresh read and retry. Diary IDs distinguish same-day repeats. Lists and memberships sync separately, so a rename can coexist with an offline addition. Deleting a list also removes its members. Favorite and episode keys include the full catalogue route.
- Signed-in title edits commit to Hive alongside their last server version. Changes to one title share one pending entry. The app checks on sign-in, edits, resume and every 45 seconds while active. A failed attempt retries after 3 seconds with exponential backoff up to 96 seconds. Tap the status in **My Library** to sync immediately. Keep the app open until it shows **Synced** before switching devices. Uninstalling or clearing app storage can discard unsent edits.
- The worker pulls pages of 100, then sends conditional writes. A stale revision triggers a fresh read and a three-way merge. Independent field edits survive, including cleared ratings and dates. Concurrent changes to the same scalar use the last successful rebased write. Distinct simultaneous notes or reviews are joined as paragraphs. A deletion beats a stale edit. Adding the title again after observing a deletion restores it.
- Backup formats are unchanged. Export includes the active library only, without credentials, queues or sync markers. JSON imports into a signed-in library queue changes to titles and personal records. CSV remains an export format.

## Chrome widget verification

On Windows run `.\tool\test_community_chrome.ps1` after `flutter pub get`. Affected Flutter SDKs convert the local CanvasKit URL to a Windows filesystem path before checking its URL prefix, so the test iframe cannot start. The script serves CanvasKit using the URL path in a build-local copy of Flutter tools. It leaves the installed SDK unchanged. Other platforms can run `flutter test --platform chrome test/community_test.dart`.

## Local verification

Run `flutter analyze` and `flutter test` for the offline suite. For a real backend test, the [local fixture](../tool/social_test) runs PostgreSQL, Supabase Auth, PostgREST, a loopback gateway and Mailpit. It creates disposable accounts and catches mail locally. Its simplified auth roles and trust configuration are for isolated development only. The database uses temporary storage. Do not expose it externally. Ports 49321 and 49325 must be free.

From the repository root in PowerShell with Docker running, use the following commands. Wait until the Auth health check succeeds before applying the migrations.

```powershell
$env:CINEVAULT_TEST_SECRET = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
$dc = @('compose','-p','cinevault-phase11-test','-f','tool/social_test/compose.yaml')
docker @dc up -d
curl.exe --retry 12 --retry-delay 2 --retry-all-errors -fsS http://127.0.0.1:49321/auth/v1/health
Get-Content supabase/migrations/20261221000100_social_library.sql -Raw | docker @dc exec -T db psql -U postgres -v ON_ERROR_STOP=1
Get-Content supabase/migrations/20261222000100_community.sql -Raw | docker @dc exec -T db psql -U postgres -v ON_ERROR_STOP=1
Get-Content supabase/migrations/20261223000100_social_discovery.sql -Raw | docker @dc exec -T db psql -U postgres -v ON_ERROR_STOP=1
Get-Content supabase/migrations/20261229000100_personal_library.sql -Raw | docker @dc exec -T db psql -U postgres -v ON_ERROR_STOP=1
Get-Content supabase/migrations/20261229000200_account_safety.sql -Raw | docker @dc exec -T db psql -U postgres -v ON_ERROR_STOP=1
docker @dc exec -T db psql -U postgres -c "notify pgrst, 'reload schema';"
flutter test --no-pub test/local_supabase.dart
docker @dc down
Remove-Item Env:CINEVAULT_TEST_SECRET
```

The safety test uses the Docker CLI to provision one moderator and check cascading deletes inside the disposable `cinevault-phase11-test-db-1` container. It tests the ordinary API for blocking, reporting, restrictions, consent, password confirmation and stale queues. The opt-in test uses real email codes, three accounts, session restoration after SDK restart, direct cross-account API requests, profile visibility, optimistic concurrency and deletion markers. Two independent clients with separate Hive files also test guest decisions, offline restart, automatic retry, a forced revision conflict, deletion and re-addition, and switching accounts with a pending deletion. Personal sync checks cover same-day repeats, list edits and removals, favorite routes, episode marks, a conflicting diary update and owner-only access. Community checks cover private, member and anonymous requests, user lookup, follow permissions, profile links, page boundaries, shelf filters, and counts after Hive sync, reaction changes and deletions. Social Discovery checks include import suppression across restarts, retry timestamps, reaction changes, deletions, privacy changes, distinct votes and compatibility scores. The headless runner simulates secure token storage. It does not require hosted project credentials.
