<h1 align="center">HDmanager</h1>

<p align="center"><img src="../images/icon.png" width="120" alt="HDmanager icon"></p>

<p align="center">
  <a href="https://github.com/hseons/HDManager/releases/latest"><img src="images/readme-badges.svg" width="760" alt="version 0.7.2 · iOS 16.0+ · Objective-C / UIKit · GPLv3"></a>
</p>

<p align="center"><strong>An open-source iOS app data manager, backup tool and per-app cache cleaner for iOS 16.0 and later, powered by hotd0g.</strong></p>

<p align="center">
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="SAFETY.md">Safety</a> ·
  <a href="IMPLEMENTATION.md">How it works</a> ·
  <a href="BUILDING.md">Building</a>
</p>

HDmanager and [WQManager](https://github.com/hseons/WQManager) are maintained in the same Xcode project. Each app has its own target, share extension and release history. Both can be installed side by side and use the same `.wqbackup` format.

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
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/home-dark.png"><img src="../images/screenshots/home-light.png" width="240" alt="Applications"></picture><br><sub>Applications</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/tools-dark.png"><img src="../images/screenshots/tools-light.png" width="240" alt="Tools"></picture><br><sub>Tools</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/space-changes-dark.png"><img src="../images/screenshots/space-changes-light.png" width="240" alt="Space changes"></picture><br><sub>Space changes</sub></td>
</tr>
<tr>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/large-files-dark.png"><img src="../images/screenshots/large-files-light.png" width="240" alt="Large files"></picture><br><sub>Large files</sub></td>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/file-search-dark.png"><img src="../images/screenshots/file-search-light.png" width="240" alt="File search"></picture><br><sub>File search</sub></td>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/batch-backup-dark.png"><img src="../images/screenshots/batch-backup-light.png" width="240" alt="Batch backup"></picture><br><sub>Batch backup</sub></td>
</tr>
</table>

## Download and installation

The release has the same asset layout as WQManager, with the app name as the prefix and no extra build suffix:

```text
HDmanager-<version>.ipa
HDmanager-<version>.ipa.sha256
HDmanager-<version>-dSYM.zip
```

The app and share extension both have an **iOS 16.0 minimum deployment target**. This is not a claim that every later iOS version has been tested. A normal installation needs an `application-identifier` matching the signed bundle ID. With imported blobswap tokens, only the activation helper needs the exact profile App ID; the consuming app may use a different Bundle ID permitted by its own signature. Share-sheet import additionally requires the **same App Group entitlement in both the app and its extension**. Re-signers must preserve those entitlements; see [building and signing](BUILDING.md).

## hotd0g and compatibility

[hotd0g](https://github.com/lostfnm/hotd0g) is the upstream access technique by Simon Münch. **Its stated iOS 15.0–27.3 RC coverage describes hotd0g, not HDmanager's tested support.** HDmanager deliberately starts at iOS 16.0 for UI adaptation. Actual access depends on the iOS build and signing environment.

HDmanager requests access to app data containers, `/Media`, and Mobile Documents through hotd0g. When hotd0g's connection cannot be established at all (for example when the app runs as a LiveContainer guest), it falls back to WQManager's worse_query technique on iOS builds where that technique is not patched (iOS 27.3 beta 2 and later are patched). Under LiveContainer, the App Group folder reported by `NSFileManager` is a stand-in under LiveContainer's own group, while worse_query tokens are issued for the real group folder; HDmanager resolves the real group root (from the token's covered path, then the container manager) before swapping `Library/Caches`. The implementation is described in [docs/IMPLEMENTATION.md](IMPLEMENTATION.md).

Local tests, a simulator Debug build and an unsigned device-target Release build passed for this release. **Share-sheet import on iOS 16/17 devices and first-load speed on devices remain unverified.** The simulator screenshots are UI samples, not compatibility evidence.

## Cross-Bundle-ID activation (blobswap)

Starting with the sandbox-token bridge, HDmanager can also act as the one-time activation helper used by [blobswap](https://github.com/YangJiiii/blobswap) and [Facet](https://github.com/huami1314/Facet). The helper obtains a sandbox extension, issues read-write token strings for the app-container, `Media` and `Library` roots, and copies them to the clipboard. Each target app imports those tokens once and consumes them again on launch.

The important split is:

```text
activation helper   exact profile App ID; it must be able to reach hotd0g
target app          any Bundle ID allowed by its own signature/profile
```

Use **Settings → Sandbox Token → Generate and Copy Tokens**, then import the clipboard in Facet’s **About → Sandbox Token (blobswap)** page. The same token can be imported by another hotd0g tool, so differently named apps can coexist on one device.

This does **not** turn one explicit provisioning profile into a universal profile. The helper itself still needs the matching App ID and whatever entitlement its iOS build requires; blobswap reports `com.apple.developer.siri` as necessary on some builds. A target app still needs a valid signature for its Bundle ID. Share extensions, App Groups and private entitlements are not supplied by a token. Token validity across reboots, re-signing and every iOS build still needs device testing.

## Language and project relationship

The app has Simplified Chinese and English UI; change the language in Settings. This README is in English, with a [Simplified Chinese version](README.zh-Hans.md).

| | HDmanager | WQManager |
|---|---|---|
| Access backend | hotd0g | worse_query |
| Data focus | App data containers | App Group containers |
| Minimum deployment target | iOS 16.0 | iOS 26.0 |

The `.wqbackup` package format is shared, but app-local storage and signing are independent. Read [SAFETY.md](SAFETY.md) before changing other apps' data. License and upstream credits: [LICENSE](../../LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
