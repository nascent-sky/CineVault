# CineVault changelog

## [1.1.0](https://github.com/nascent-sky/CineVault/releases/tag/v1.1.0) — Social Library

[Open CineVault on the Web](https://cinevault-explore.netlify.app/) · [Android APK](https://github.com/nascent-sky/CineVault/releases/download/v1.1.0/CineVault-Android.apk) · [Windows x64 ZIP](https://github.com/nascent-sky/CineVault/releases/download/v1.1.0/CineVault-Windows-x64.zip) · [SHA-256 checksums](https://github.com/nascent-sky/CineVault/releases/download/v1.1.0/SHA256SUMS.txt)

CineVault 1.1.0 adds optional accounts, cross-device sync and Community. Keep using your existing guest library, or sign in when you want to take it to another device.

### Your library

- Sign up with email and password. Use the confirmation link or one-time code, including on a second device. Password recovery is available from **Sign in**.
- Sync viewing statuses, reactions, ratings, reviews, notes, repeat diary entries, custom lists, favorites and TV progress. Hive saves changes locally first. Pending edits retry after reconnection.
- When prompted on first sign-in, choose **Merge library** to copy guest records or **Keep separate** to start independently. Signing out returns to the original guest library.
- Use the sync indicator for a manual retry. JSON backups and CSV exports remain available.

### Community and privacy

- Find and follow people, browse shared shelves and compare watched titles, favorites and differences.
- See recent activity and find unwatched recommendations with reasons drawn from people you follow.
- Profiles start private. Choose member or public visibility, shelf access and activity sharing. Personal notes, ratings, reviews, diary entries, lists and episode progress stay private.
- Report profiles or shared titles, block and unblock members, and manage account deletion in Settings. [Guidelines](https://cinevault-explore.netlify.app/guidelines) · [Privacy](https://cinevault-explore.netlify.app/privacy) · [Terms](https://cinevault-explore.netlify.app/terms) · [Delete account](https://cinevault-explore.netlify.app/delete-account)

### Installation and upgrades

Export a JSON backup before changing installations. To keep your local library, install the signed APK over v1.0.0, use the same Windows user, or reopen the Web app in the same browser profile. Keep site data intact.

- **Web** — Open the live site. Catalogue access uses the existing Netlify function.
- **Android** — Open `CineVault-Android.apk` and approve the update. If Android reports a signature conflict with an old debug build, back up your data before uninstalling anything.
- **Windows x64** — Close CineVault, extract the entire `CineVault-Windows-x64.zip` into a fresh folder and launch `cinevault.exe`. Keep the bundled runtime DLLs and data folder together.

Android and Windows connect directly to TMDB. On first use, enter a personal [TMDB v3 API key](https://www.themoviedb.org/settings/api) or choose **Use offline**. The Web app requires no personal catalogue key.

### Web navigation

Compact Web layouts reserve space for the hosting badge so Library, Community and Appearance remain reachable.

## [1.0.0](https://github.com/nascent-sky/CineVault/releases/tag/v1.0.0) — Discover, Explore & Collect

Initial stable release with Advanced Discover, People Explorer, viewing statuses, Quick Log, local shelves, diary, favorites, lists, TV progress, statistics, backups and artwork-driven light and dark themes.
