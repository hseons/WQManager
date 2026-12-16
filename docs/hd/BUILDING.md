# Building and running HDmanager

## Requirements

- macOS with Xcode **27.2** and its iOS 27.2 SDK for the documented local build.
- Deployment target: **iOS 16.0**.
- Simulator for UI work; a physical iOS 16+ device for container access.
- A signing identity for device builds. The signed entitlements need
  `application-identifier` in the `<TEAM>.<bundle id>` shape.

## Identifiers used by this repository

| Item | Value |
|---|---|
| Main app bundle ID | `mumu.pduola.HDManager` |
| Share extension bundle ID | `mumu.pduola.HDManager.Share` |
| App Group (share inbox) | `group.mumu.wqmanager.hotd0g` |
| Scheme | `HDManager` |
| Deployment target | `16.0` |
| Marketing version | `0.7.1-1` (build `11`) |

If you fork the project, change the bundle identifiers and both entitlements
templates to your own values. Keep the extension bundle id prefixed with the
app bundle id.

The main app and share extension both target iOS 16.0 and must have the same
App Group. The app registers `hdmanager://` for imports and transfer codes;
`com.mumu.wqmanager.backup` remains the shared `.wqbackup` file type.

## Simulator build

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild \
  -project WQManager/WQManager.xcodeproj \
  -scheme HDManager \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/HDManager-DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Install and launch:

```sh
xcrun simctl install booted \
  /tmp/HDManager-DerivedData/Build/Products/Debug-iphonesimulator/HDManager.app
xcrun simctl launch booted mumu.pduola.HDManager
```

On the simulator the sandbox is mostly disabled, so container access and some
icon paths succeed even where a stock device would refuse them. Do not treat
simulator icon results as device evidence.

## Device build

1. Open `WQManager/WQManager.xcodeproj` in Xcode.
2. Select both targets and set your Team under **Signing & Capabilities**.
3. Replace the bundle identifiers and App Group with your own.
4. Keep the App Group capability on both the app and the share extension.
5. Build to your device.

Command-line device builds need a provisioning profile:

```sh
xcodebuild \
  -project WQManager/WQManager.xcodeproj \
  -scheme HDManager \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> \
  CODE_SIGN_STYLE=Automatic \
  build
```

The repository does not ship signing material. `dist/` (local IPAs and
entitlements) is ignored by Git.

### Entitlements after re-signing

For certificate-based signing, the app's `CFBundleIdentifier` must match the
Bundle ID allowed by its provisioning profile. A Bundle ID is not the full
App ID: the signed `application-identifier` is `<App ID Prefix>.<Bundle ID>`.
The App ID Prefix is usually the Team ID, but use the profile's actual prefix.
Apply the same check to the share extension and its own profile.

HDmanager needs `application-identifier` in the signed entitlements, shaped
`<TEAM>.<bundle id>`; the share extension carries its own app id,
`<TEAM>.<bundle id>.Share`. Share-sheet import also requires both components
to retain the same App Group entitlement and the signing profile to allow it.

Re-signing tools that drop unknown keys leave the app without
`application-identifier`. hotd0g then answers `CONNECTION_INTERRUPTED` and the
container list stays empty. Verify on the device instead of guessing:

- **Settings → Access diagnostics** shows whether the XPC connection is up.
- The Xcode console prints `connect: ok=true` before the first grant.

### Cross-Bundle-ID token consumers

The activation-token path has a different signing rule. One helper build must be
signed with the exact profile App ID and whatever entitlement that iOS build
needs to reach `siriactionsd`. Open **Settings → Sandbox Token**, tap **Generate
and Copy Tokens**, and import that clipboard in a target such as Facet.

A target that successfully consumes a token does not need the helper's App ID or
its XPC entitlement in order to use the covered roots. It still needs a valid
signature for its own Bundle ID, and its App Group, extensions and private
entitlements remain independent. The token store consumes saved tokens on every
launch before the first container scan.

## Release IPA

Release assets use three files:

```text
HDmanager-<marketing-version>.ipa
HDmanager-<marketing-version>.ipa.sha256
HDmanager-<marketing-version>-dSYM.zip
```

The IPA is `ldid`-signed with the bundle identifier the build produced. The
`.sha256` file contains only the digest, and the dSYM zip contains
`HDManager.app.dSYM` and `HDManagerShare.appex.dSYM`.

### Who signs, and with what

The shipped IPA is `ldid`-signed: no certificate, no profile, no App ID
registration. `ldid` writes a signature from the entitlements XML passed with
`-S`, and `siriactionsd` accepts the caller when `application-identifier` has
the shape `<TEAM>.<bundle id>`.

```sh
scripts/sign_hdmanager_ldid.sh <TEAM_ID>
```

The script signs the app and the share extension, writes
`dist/HDmanager-<marketing-version>.ipa` plus `.sha256` and `-dSYM.zip`, and
overwrites assets of the same version. `ldid -e <binary>` prints the
entitlements it wrote; `codesign -v` reporting "code object is not signed at
all" is expected for a fake-signed binary.

Build the unsigned payload with:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project WQManager/WQManager.xcodeproj -target HDManager \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath .work/DerivedDataLdid \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    DEPLOYMENT_POSTPROCESSING=YES \
    build
```

`DEPLOYMENT_POSTPROCESSING=YES` makes a plain `build` strip the binaries. The
dSYM is written either way, so crash logs still symbolicate.

### Check before publishing

```sh
scripts/check_release.sh dist/HDmanager-<marketing-version>.ipa
```

The release check shared with WQManager (see [docs/BUILDING.md](../BUILDING.md))
recognises HD Manager by its bundle identifier and checks it against the
`HDManager` and `HDManagerShare` targets: bundle identifiers, version, build,
minimum iOS 16.0, the entitlements in `WQManager/WQManager/HD/HDManager.entitlements`
and `WQManager/WQManagerShare/HDManagerShare.entitlements` with App Group
`group.mumu.wqmanager.hotd0g`, a Release build, and a dated section in
`docs/hd/CHANGELOG.md`. The `application-identifier`, team identifier and
`get-task-allow` this script signs with are accepted only as
`<TEAM>.<bundle id>`, `<TEAM>` and `false` for each bundle; anything else added,
such as `keychain-access-groups`, fails the check.

## Tests

```sh
python3 tests/check_project.py
bash tests/run_tests.sh
```

The script compiles the portable parts of the safety, backup store, operation
store and backup archive layers with `clang` and runs them directly. It needs no
simulator, no signing and no network.

The encryption code has one Swift file, `WQMCrypto.swift` (CryptoKit has no
Objective-C interface). Xcode builds it with the target and generates
`WQManager-Swift.h`; the test script first compiles it on its own with
`swiftc -emit-object -emit-objc-header-path`, then links that object into every
test that uses it, with the Security and LocalAuthentication frameworks. Tests
that touch the key use an in-memory or file-backed key store, never the Mac's
keychain. Each run writes to `$TMPDIR/wqmanager-tests`; two runs at the same time
(two worktrees) should use different output folders.

`WQM_UI_S6_SHEET=<sheet>-<page>` (Debug) opens the recovery password, export or
import sheets on a made-up backup, and `WQM_UI_FORCE_CAPTURED=1` makes the Wi-Fi
transfer screen behave as if the screen were recorded.

## Debug switches

All of these are read from the process environment (set them with
`SIMCTL_CHILD_` on the simulator, or via the scheme on device) and are compiled
only in `DEBUG` builds.

| Variable | Effect |
|---|---|
| `WQM_ICON_DIAG=1` | enable the icon diagnostic log file (disabled by default) |
| `WQM_ICON_DIAG_ALL=1` | diagnose every scanned app (default: first 12) |
| `WQM_ICON_DIAG_DUMP=1` | dump raw icon records to `Documents/` |
| `WQM_ICON_REMOTE=0` | disable App Store artwork lookup |
| `WQM_UI_FIXTURES=1` | use fixed demo data instead of scanning; also seeds four demo backups |
| `WQM_UI_FIXTURES_TAB=n` | open tab `n` (0 apps, 1 backups, 2 cleaner, 3 history, 4 settings) |
| `WQM_UI_HISTORY_EXPAND=1` | expand all history groups |
| `WQM_UI_SETTINGS_DOC=n` | push document row `n` in Settings |
| `WQM_UI_SETTINGS_ACTIVATION=1` | open Settings → Sandbox Token |
| `WQM_UI_SETTINGS_SCROLL=1` | scroll Settings to the bottom |
| `WQM_UI_BACKUP_QUERY=wx` | prefill the backup search field |
| `WQM_UI_ACTION_PANEL=1` | open the action sheet for the first app |
| `WQM_UI_FEATURE=files` | open a new feature with fixture data: `files`, `history`, `trend`, `batch`, `selection`, `backup`, `compare`, `sqlite`, `plist`, `text`, `image`, or `diagnostics` |
| `WQM_UI_RESEED_BACKUPS=1` | add backup fixtures for comparison screenshots (Debug only) |
| `WQM_UI_LENS=1` | push the Space Lens for the first app (fixture app 社交 gets a synthetic 13.71 GB container) |
| `WQM_UI_LENS_APP=com.example.social` | pick which app the Space Lens opens |
| `WQM_UI_LENS_DRILL=Library/WorkMedia` | drill straight into that folder path |
| `WQM_UI_LENS_PREVIEW=settings.json` | open the file preview for that name in the current level |
| `WQM_UI_LENS_LIST=1` | open the Space Lens in list mode |
| `WQM_UI_LENS_PICK=2` | with list mode, select the first two rows (shows the action bar) |
| `WQM_UI_LENS_EXPORT=1` | run the export flow for the current selection |
| `WQM_UI_LENS_DELETE_PROMPT=1` | open the delete confirmation for the current selection |
| `WQM_UI_LENS_DELETE_NOW=1` | delete the selection without the dialogs (skips confirmation, for screenshots only) |
| `WQM_UI_TRASH=1` | open Settings and push the Space Lens bin straight away |
| `WQM_UI_TRASH_EMPTY=1` | empty the bin before pushing it (shows the empty state) |
| `WQM_UI_APPEARANCE=light` | force the window into light mode (`dark` for dark) |
| `WQM_UI_FORCE_SCAN=1` | scan on launch even when a recent scan is cached |
| `WQM_UI_WIFI_LOOPBACK=1` | let the Wi-Fi share session and the migration receiver bind `127.0.0.1`, so simulator UI tests can exercise both without a real network |

### Scan timing

Debug builds also write scan timings (`WQMPerf`, see
[ARCHITECTURE.md](ARCHITECTURE.md#scan-timing)). To time a release-speed build
on a device, build Release with the timing compiled in:

```sh
xcodebuild -project WQManager/WQManager.xcodeproj -scheme HDManager \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO 'GCC_PREPROCESSOR_DEFINITIONS=$(inherited) WQM_PERF=1'
```

Each line is printed as `[WQ] perf …` (visible with `devicectl --console`) and
appended to `Documents/perf-latest.log`, which every launch starts afresh. To
copy it off a device:

```sh
xcrun devicectl device copy from --device <UDID> \
  --domain-type appDataContainer --domain-identifier mumu.pduola.HDManager \
  --source Documents/perf-latest.log --destination perf-latest.log
```

A normal Release build contains none of it. The Apps screen reuses a scan younger
than 30 minutes, so tap Rescan to time the Apps scan.

Icon diagnostics are written to `Documents/icon-diag-<timestamp>.log` inside the
app container and are visible through the Files app
(`On My iPhone/HDmanager`).

## Troubleshooting

### `Failed to write Objective-C generated asset symbols`

Symptom:

```
Assets.xcassets: error: Failed to write Objective-C generated asset symbols.
You don't have permission to save the file "GeneratedAssetSymbols.h"
in the folder "DerivedSources"
Operation not permitted
```

The asset compiler (`actool`) could not write its generated symbol files into
the build's `DerivedSources` directory. This is a build-environment problem, not
an asset-catalog problem. In order:

1. Quit Xcode and delete the project's DerivedData:
   `rm -rf ~/Library/Developer/Xcode/DerivedData/WQManager-*`
2. Reopen the project and do a clean build.
3. If it persists, restart the build service:
   `pkill -f XCBBuildService`
4. Check disk space and file ownership of
   `DerivedData/WQManager-*/Build/Intermediates.noindex/.../DerivedSources`.
5. As a last resort disable symbol generation:
   `ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS=NO`.

### Third-party icons are letter tiles

Expected on stock devices: iOS refuses third-party icon requests
(`-609`). The app then tries App Store artwork; apps without an App Store ID
remain letter tiles. See the README section "Icons on stock iOS".

### `wq_grant` fails for an app

Container access depends on the App Group + `worse_query` extension trick. Make
sure both targets carry `group.mumu.wqmanager.hotd0g`, the app is signed with a valid
profile, and the device was not logged out/restarted in a way that invalidated
the extension. Re-scan from Settings → "Clear App Index Cache".

### Backups appear but restore refuses

Restore requires the same bundle ID to be installed, closed and identity-verified.
Stale identity data after an app update is handled by re-scanning.

## UI regression tests

Install a Debug simulator build first. The UI suite uses an already installed
`mumu.pduola.HDManager` app and synthetic files under its `tmp/WQMContainerFixture`.
It never scans real app data. Supply a booted simulator UDID:

```sh
bash tests/UI/run_ui_tests.sh SIMULATOR_UDID /path/to/Debug-iphonesimulator/HDManager.app
```

The script installs the app, prepares fixtures in its container and runs the
suite against the bundle ID and display name read from that `.app`, so the same
suite also runs against `WQManager.app`.

The suite covers plist navigation, SQLite paging/export, file search, direct
access diagnostics, large-image preview, truncated-text layout, the restore
workbench, Wi-Fi sharing and the migration receiver. Screenshots are attached to
the `.xcresult` bundle. Use `DEVELOPER_DIR` if Command Line Tools are selected
globally.

The Wi-Fi tests bind `127.0.0.1` through `WQM_UI_WIFI_LOOPBACK=1` and need no
network. The migration receiver reads its transfer code from
`WQM_UI_MIGRATION_CODE`; without it the test asserts the invalid-code alert
instead. Both variables are Debug-only and read from the launched process
environment, so `xcrun simctl launch` needs the `SIMCTL_CHILD_` prefix.

Hosted macOS runners use Xcode 26+ and an isolated conventional project generated
from `project.xcproj` settings. `tests/prepare_ci_project.rb` needs the pinned
`xcodeproj` gem (1.27.0), copies only the two source folders into a new destination,
builds every target of `project.xcproj` (both apps and both share extensions) with
the same membership exceptions, and includes the share extension, shared inbox source, localized resources and
SQLite linkage. It never edits the main Xcode 27.2 project. CI builds this copy,
creates its own iOS 26+ simulator, and runs the same UI suite. For a local check:

```sh
gem install xcodeproj --version 1.27.0 --no-document --user-install
ruby tests/prepare_ci_project.rb /tmp/HDManager-CI
xcodebuild -project /tmp/HDManager-CI/WQManager.xcodeproj -scheme HDManager \
  -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```
