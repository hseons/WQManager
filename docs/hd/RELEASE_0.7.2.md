# HDmanager 0.7.2

Released 2026-12-22 · Build 14 · Requires iOS 16.0 or later.

Changes since 0.7.1-1:

- Move or copy files and folders in Space Lens. Keep both, skip or replace conflicts, or merge folders. Replaced items go to the recycle bin.
- Review a crash report in History after an unexpected exit (covers uncaught exceptions and certain fatal signals; system memory-pressure terminations or force-quits do not necessarily produce a report), or copy diagnostics when scanning returns no apps.
- See how many files kept changing during single or batch backups before restoring them.
- Show thermal cooldown pause/resume status during large backups and allow cancelling while paused.
- Keep the last index after a failed refresh. Device details, status messages and diagnostics no longer attribute HD results to WQ-specific restrictions.
- Identify access reports and history exports by the HDManager prefix. The maintainer credit now names the current project.
- Keep the progress banner clear of the Dynamic Island when Reduce Motion is on.
- When the container parent cannot be opened directly (for example inside LiveContainer), continue scanning through the standard enumeration path and report the failure reason in scan diagnostics.
- On iOS 27.3.1, resolve app names from the latest LaunchServices store layout, including scans that list app containers directly. Scan diagnostics now include name-store details, and the tools menu can copy them.

## Upgrading

HDmanager and WQManager share the backup format but retain separate storage and release histories. This update does not migrate your library. Keep an independent copy of important backups and your recovery password.

## Pending verification

Check iOS 16/17 layout, share import and return, both languages and appearances, Reduce Motion, large-backup device runs (recording data size, encryption mode, single vs. batch, foreground/lock duration, thermal state, peak memory, termination logs, and restore result), and scan timing and cancellation on physical devices. Distribute the exact same `scripts/check_release.sh`-verified HDmanager IPA, `.sha256` and `-dSYM.zip` to both repositories. The minimum deployment target is not a claim of device coverage.

## Release assets

- `HDmanager-0.7.2.ipa` — 0.7.2 (build 14), ldid-signed (Team `7CWD652HZ9`), App Group `group.mumu.wqmanager.hotd0g`
- `HDmanager-0.7.2.ipa.sha256` — `48fbf1ef3426a0114d0883d4b492c12cf6441d27c0545258b13ea112b9fae6fb`
- `HDmanager-0.7.2-dSYM.zip` — debug symbols
- `WQManager-0.7.2.ipa` — 0.7.2 (build 12), ldid-signed, App Group `group.mumu.wqmanager`
- `WQManager-0.7.2.ipa.sha256` — `f4c16c60ef6d396490592632603fa78d377f1b661e6f5f3ac313f627c0ada6af`
- `WQManager-0.7.2-dSYM.zip` — debug symbols
