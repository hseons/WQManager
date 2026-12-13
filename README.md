<h1 align="center">HD Manager</h1>

<p align="center"><img src="docs/images/icon.png" width="120" alt="HD Manager icon"></p>

<p align="center"><strong>An open-source iOS app data manager, backup tool and per-app cache cleaner for iOS 16.0 and later, powered by hotd0g.</strong></p>

<p align="center">
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="SAFETY.md">Safety</a> ·
  <a href="docs/IMPLEMENTATION.md">How it works</a> ·
  <a href="docs/BUILDING.md">Building</a>
</p>

HD Manager is a separate project from [WQManager](https://github.com/hseons/WQManager). They share the interface and `.wqbackup` format, but **HD Manager uses hotd0g for container access**. The apps can be installed side by side; this repository builds HD Manager only.

## What it does

- **Apps:** List app data containers directly through hotd0g. Names appear first; size measurement continues afterward. A completed scan is cached for the next launch.
- **Back up and restore:** Export verifiable `.wqbackup` packages and restore to the same app with a safety backup, post-write verification and rollback.
- **Clean:** Select an app's `Library/Caches` or `tmp` directories, then confirm before deleting.
- **Explore:** Browse app containers, inspect large files, search across accessible files and review space changes.
- **Share and transfer:** Import `.wqbackup` from Files or the share sheet; move backups over local Wi-Fi.

Everything is processed locally; there is no account or analytics service.

## Screenshots

The same 0.7.1 interface as WQManager, captured on an iPhone simulator with **sample data**. Light and dark images follow your GitHub theme; these screenshots do not demonstrate device-level hotd0g access.

<table>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/home-dark.png"><img src="docs/images/screenshots/home-light.png" width="240" alt="Applications"></picture><br><sub>Applications</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/tools-dark.png"><img src="docs/images/screenshots/tools-light.png" width="240" alt="Tools"></picture><br><sub>Tools</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/space-changes-dark.png"><img src="docs/images/screenshots/space-changes-light.png" width="240" alt="Space changes"></picture><br><sub>Space changes</sub></td>
</tr>
<tr>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/large-files-dark.png"><img src="docs/images/screenshots/large-files-light.png" width="240" alt="Large files"></picture><br><sub>Large files</sub></td>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/file-search-dark.png"><img src="docs/images/screenshots/file-search-light.png" width="240" alt="File search"></picture><br><sub>File search</sub></td>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/batch-backup-dark.png"><img src="docs/images/screenshots/batch-backup-light.png" width="240" alt="Batch backup"></picture><br><sub>Batch backup</sub></td>
</tr>
</table>

## Download and installation

The release has the same asset layout as WQManager, with the app name as the prefix and no extra build suffix:

```text
HDManager-<version>.ipa
HDManager-<version>.ipa.sha256
HDManager-<version>-dSYM.zip
```

The app and share extension both have an **iOS 16.0 minimum deployment target**. This is not a claim that every later iOS version has been tested. A working installation needs an `application-identifier` matching the signed bundle ID. Share-sheet import additionally requires the **same App Group entitlement in both the app and its extension**. Re-signers must preserve those entitlements; see [building and signing](docs/BUILDING.md).

## hotd0g and compatibility

[hotd0g](https://github.com/lostfnm/hotd0g) is the upstream access technique by Simon Münch. **Its stated iOS 15.0–27.3 RC coverage describes hotd0g, not HD Manager's tested support.** HD Manager deliberately starts at iOS 16.0 for UI adaptation. Actual access depends on the iOS build and signing environment.

HD Manager requests access to app data containers, `/Media`, and Mobile Documents through hotd0g. It does not switch to WQManager's worse_query backend when a hotd0g grant fails. The implementation is described in [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md).

Local tests, a simulator Debug build and an unsigned device-target Release build passed for this release. **Share-sheet import on iOS 16/17 devices and first-load speed on devices remain unverified.** The simulator screenshots are UI samples, not compatibility evidence.

## Language and project relationship

The app has Simplified Chinese and English UI; change the language in Settings. This README is in English, with a [Simplified Chinese version](README.zh-Hans.md).

| | HD Manager | WQManager |
|---|---|---|
| Access backend | hotd0g | worse_query |
| Data focus | App data containers | App Group containers |
| Minimum deployment target | iOS 16.0 | iOS 26.0 |

The `.wqbackup` package format is shared, but app-local storage and signing are independent. Read [SAFETY.md](SAFETY.md) before changing other apps' data. License and upstream credits: [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
