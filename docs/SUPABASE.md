# Optional Supabase accounts

These instructions apply to `feature/social-library`. The published v1.0.0 binaries do not include accounts.

## Set up a project

1. Use a Supabase project with email and password sign-in enabled and public schema access through the Data API. Run [the migration](../supabase/migrations/20261221000100_social_library.sql) once in the SQL editor as the project database owner. It expects the standard Supabase auth schema and roles. Review existing tables before applying it to a shared project.
2. Enable email confirmation and configure delivery to your intended users. In the **Confirm signup** and **Reset password** email templates, include the code `{{ .Token }}` in the message body. For example, use `<p>Your CineVault confirmation code is {{ .Token }}</p>` and `<p>Your CineVault password reset code is {{ .Token }}</p>` respectively. Keep the templates distinct. CineVault accepts codes in the app on all three platforms. It does not consume authentication links or change existing title deep links. Turning confirmation off signs new users in immediately.
3. Copy [.env.example](../.env.example) to the ignored `.env` if you have no local configuration yet. Keep your existing TMDB setting. Add the project HTTPS origin and **publishable** key.

```dotenv
SUPABASE_URL=https://PROJECT_REF.supabase.co
SUPABASE_PUBLISHABLE_KEY=sb_publishable_REPLACE_ME
```

Run `flutter pub get`, then `flutter run --dart-define-from-file=.env`. Rebuild after changing settings. Missing or invalid client configuration leaves guest mode available. The account control appears in **My Library** when configured. Network access is needed for account operations.

For release builds, append only these two defines to the existing Android, Windows or Web build command. In PowerShell, with the public settings in your environment, use the following format.

```powershell
flutter build web --release --no-web-resources-cdn --dart-define=SUPABASE_URL=$env:SUPABASE_URL --dart-define=SUPABASE_PUBLISHABLE_KEY=$env:SUPABASE_PUBLISHABLE_KEY
```

All Dart defines are client-visible. Never use a database password, JWT signing secret, service role or secret key in the application. Never bundle the development `.env` in releases. Native TMDB access continues to use a personal device key. Web catalogue requests still use Netlify. The Supabase client does not receive the TMDB key.

## Data boundaries

- **Device** — Hive still holds the library, diary, lists, preferences and backups. This library remains shared by people using the same app installation or browser profile. Signing in, changing accounts and signing out leave these records untouched. There is no automatic upload or cloud merge.
- **Session** — Native tokens use Flutter Secure Storage, separate from the TMDB credential. Web uses Supabase browser storage. Sign out on shared devices. Passwords are passed to Supabase Auth and are never stored in Hive.
- **Profile** — The first save creates the profile. Usernames are unique, lowercase and 3–24 characters using ASCII letters, digits or underscores. Pick a built-in avatar and optionally write a bio. Profiles start private. Sharing enables authenticated members to read the profile row including its ID and timestamps. Email stays in Auth. Only the owner may edit the profile.
- **Cloud library** — Rows are private to their owner regardless of profile sharing. The [repository](../lib/cloud/cloud_library.dart) is a foundation for a future sync worker. Each owner, media type and TMDB ID has at most one record. Use the existing Hive status keys. Keep additional title metadata in `details`. Read changes in revision order, storing each account’s cursor separately after applying a page. Writes require the last observed revision for updates. Reload on a conflict. A non-null `deleted_at` marks a deletion for other devices. No client hard deletes are granted. Deleting the auth user cascades to both tables.

## Local verification

Run `flutter analyze` and `flutter test` for the offline suite. For a real backend test, the [local fixture](../tool/social_test) runs PostgreSQL, Supabase Auth, PostgREST, a loopback gateway and Mailpit. It creates disposable accounts and catches mail locally. Its simplified auth roles and trust configuration are for isolated development only. The database uses temporary storage. Do not expose it externally. Ports 49321 and 49325 must be free.

From the repository root in PowerShell with Docker running, use the following commands. Wait until the Auth health check succeeds before applying the migration.

```powershell
$env:CINEVAULT_TEST_SECRET = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
$dc = @('compose','-p','cinevault-phase11-test','-f','tool/social_test/compose.yaml')
docker @dc up -d
curl.exe --retry 12 --retry-delay 2 --retry-all-errors -fsS http://127.0.0.1:49321/auth/v1/health
Get-Content supabase/migrations/20261221000100_social_library.sql -Raw | docker @dc exec -T db psql -U postgres -v ON_ERROR_STOP=1
docker @dc exec -T db psql -U postgres -c "notify pgrst, 'reload schema';"
flutter test --no-pub test/local_supabase.dart
docker @dc down
Remove-Item Env:CINEVAULT_TEST_SECRET
```

The opt-in test uses real email codes, two accounts, session restoration after SDK restart, direct cross-account API requests, profile visibility, optimistic concurrency and deletion markers. The headless runner simulates platform storage. It does not require hosted project credentials.
