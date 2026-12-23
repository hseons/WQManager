#!/bin/sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SOURCE_DIR="$ROOT/WQManager/WQManager"
OUTPUT_DIR="${TMPDIR:-/tmp}/wqmanager-tests"

mkdir -p "$OUTPUT_DIR"
# Code that asks WQMBackupStorage for its folders gets a scratch home, never
# the real ~/Library/Application Support of the machine running the tests.
WQM_STORAGE_HOME="$OUTPUT_DIR/storage-home"
rm -rf "$WQM_STORAGE_HOME"
mkdir -p "$WQM_STORAGE_HOME"
export WQM_STORAGE_HOME

# The Swift part of the app (WQMCrypto) as one object and its Objective-C header,
# linked into the tests that use it.
SWIFT_OUT="$OUTPUT_DIR/swift"
mkdir -p "$SWIFT_OUT"
xcrun swiftc -parse-as-library -wmo -module-name WQManager -emit-object \
  -emit-objc-header-path "$SWIFT_OUT/WQManager-Swift.h" "$SOURCE_DIR"/*.swift -o "$SWIFT_OUT/WQManagerSwift.o"
SWIFT_LIBS="$(dirname "$(xcrun -f swiftc)")/../lib/swift/macosx"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMAccessDiagnostics.m" \
  "$ROOT/tests/WQMAccessDiagnosticsTests.m" -o "$OUTPUT_DIR/WQMAccessDiagnosticsTests"
"$OUTPUT_DIR/WQMAccessDiagnosticsTests"

for product in WQ HD; do
  flag=""
  if [ "$product" = HD ]; then flag="-DHD_MANAGER=1"; fi
  clang $flag -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
    "$SOURCE_DIR/WQMScanDiagnosticsReport.m" \
    "$ROOT/tests/WQMScanDiagnosticsReportTests.m" -o "$OUTPUT_DIR/WQMScanDiagnosticsReportTests-$product"
  "$OUTPUT_DIR/WQMScanDiagnosticsReportTests-$product"
done

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$ROOT/tests/WQWorseQueryPatchedBuildTests.m" -o "$OUTPUT_DIR/WQWorseQueryPatchedBuildTests"
"$OUTPUT_DIR/WQWorseQueryPatchedBuildTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQLaunchServices.m" "$ROOT/tests/WQLSNameCacheTests.m" -o "$OUTPUT_DIR/WQLSNameCacheTests"
"$OUTPUT_DIR/WQLSNameCacheTests"

# Runs itself as a child that crashes, so the handlers are exercised for real.
clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMCrashRecorder.m" \
  "$ROOT/tests/WQMCrashRecorderTests.m" -o "$OUTPUT_DIR/WQMCrashRecorderTests"
"$OUTPUT_DIR/WQMCrashRecorderTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$SOURCE_DIR/WQMSafetyPolicy.m" \
  "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" \
  "$ROOT/tests/WQMSafetyPolicyTests.m" \
  -o "$OUTPUT_DIR/WQMSafetyPolicyTests"

"$OUTPUT_DIR/WQMSafetyPolicyTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  -framework CoreFoundation \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" \
  "$SOURCE_DIR/WQMBackupStore.m" \
  "$ROOT/tests/WQMBackupStoreTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" -o "$OUTPUT_DIR/WQMBackupStoreTests"

"$OUTPUT_DIR/WQMBackupStoreTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  -framework CoreFoundation \
  "$ROOT/tests/WQMSupportDigestTests.m" "$SOURCE_DIR/WQMFileCopy.m" \
  -o "$OUTPUT_DIR/WQMSupportDigestTests"

"$OUTPUT_DIR/WQMSupportDigestTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$SOURCE_DIR/WQMOperationStore.m" \
  "$ROOT/tests/WQMOperationStoreTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" -o "$OUTPUT_DIR/WQMOperationStoreTests"

"$OUTPUT_DIR/WQMOperationStoreTests"

clang \
  -fobjc-arc \
  -fblocks \
  -fmodules \
  -I"$SOURCE_DIR" \
  -I"$SWIFT_OUT" \
  -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" \
  "$SOURCE_DIR/WQMBackupStore.m" \
  "$SOURCE_DIR/WQMOperationStore.m" \
  -lAppleArchive "$SOURCE_DIR/WQMMigrationArchive.m" "$SOURCE_DIR/WQMBackupArchiveService.m" \
  "$SOURCE_DIR/WQMSealedPackage.m" "$SOURCE_DIR/WQMPasswordKey.m" "$SOURCE_DIR/WQMEncryptedBackup.m" \
  "$SOURCE_DIR/WQMEncryptedBackupReader.m" \
  "$ROOT/tests/WQMBackupArchiveTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" \
  "$SOURCE_DIR/WQMKeyStore.m" "$SWIFT_OUT/WQManagerSwift.o" -framework LocalAuthentication -framework Security -L"$SWIFT_LIBS" \
  -o "$OUTPUT_DIR/WQMBackupArchiveTests"

"$OUTPUT_DIR/WQMBackupArchiveTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMLoadController.m" \
  "$SOURCE_DIR/WQMPreferences.m" \
  "$ROOT/tests/WQMLoadControllerTests.m" \
  -o "$OUTPUT_DIR/WQMLoadControllerTests"

"$OUTPUT_DIR/WQMLoadControllerTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMHousekeeping.m" \
  "$SOURCE_DIR/WQMSharedInbox.m" \
  "$ROOT/tests/WQMHousekeepingTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" -o "$OUTPUT_DIR/WQMHousekeepingTests"

"$OUTPUT_DIR/WQMHousekeepingTests"

clang -fobjc-arc -fblocks -fmodules -I"$SOURCE_DIR" -I"$SWIFT_OUT" \
  "$ROOT/tests/WQMCryptoTests.m" "$SWIFT_OUT/WQManagerSwift.o" -L"$SWIFT_LIBS" -o "$OUTPUT_DIR/WQMCryptoTests"
"$OUTPUT_DIR/WQMCryptoTests"

# The one rule for a recovery or export password (§8.4).
clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMPasswordStrength.m" \
  "$ROOT/tests/WQMPasswordStrengthTests.m" -o "$OUTPUT_DIR/WQMPasswordStrengthTests"
"$OUTPUT_DIR/WQMPasswordStrengthTests"

clang -fobjc-arc -fblocks -fmodules -I"$SOURCE_DIR" -I"$SWIFT_OUT" \
  "$SOURCE_DIR/WQMKeyStore.m" "$SOURCE_DIR/WQMBackupStorage.m" "$ROOT/tests/WQMKeyStoreTests.m" \
  "$SWIFT_OUT/WQManagerSwift.o" -framework LocalAuthentication -framework Security -L"$SWIFT_LIBS" \
  -o "$OUTPUT_DIR/WQMKeyStoreTests"
"$OUTPUT_DIR/WQMKeyStoreTests"

clang -fobjc-arc -fblocks -fmodules -I"$SOURCE_DIR" -I"$SWIFT_OUT" \
  "$SOURCE_DIR/WQMEncryptedBackup.m" "$SOURCE_DIR/WQMKeyStore.m" "$SOURCE_DIR/WQMBackupStorage.m" \
  "$ROOT/tests/WQMEncryptedBackupTests.m" "$SWIFT_OUT/WQManagerSwift.o" -framework LocalAuthentication \
  -framework Security -L"$SWIFT_LIBS" -o "$OUTPUT_DIR/WQMEncryptedBackupTests"

# Killed while writing, and what an encrypted round trip keeps (S4b-4).
clang -fobjc-arc -fblocks -fmodules -I"$SOURCE_DIR" -I"$SWIFT_OUT" \
  "$SOURCE_DIR/WQMEncryptedBackup.m" "$SOURCE_DIR/WQMKeyStore.m" "$SOURCE_DIR/WQMBackupStorage.m" \
  "$ROOT/tests/WQMEncryptedDurabilityTests.m" "$SWIFT_OUT/WQManagerSwift.o" -framework LocalAuthentication \
  -framework Security -L"$SWIFT_LIBS" -o "$OUTPUT_DIR/WQMEncryptedDurabilityTests"
"$OUTPUT_DIR/WQMEncryptedDurabilityTests"
"$OUTPUT_DIR/WQMEncryptedBackupTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMStorageMigration.m" "$SOURCE_DIR/WQMSharedInbox.m" \
  "$ROOT/tests/WQMBackupStorageTests.m" -o "$OUTPUT_DIR/WQMBackupStorageTests"
"$OUTPUT_DIR/WQMBackupStorageTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMBackupRegistry.m" "$SOURCE_DIR/WQMBackupStorage.m" \
  "$ROOT/tests/WQMBackupRegistryTests.m" -o "$OUTPUT_DIR/WQMBackupRegistryTests"
"$OUTPUT_DIR/WQMBackupRegistryTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMStorageService.m" \
  "$SOURCE_DIR/WQMBackupStore.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" \
  "$SOURCE_DIR/WQMSharedInbox.m" \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$ROOT/tests/WQMStorageServiceTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" -o "$OUTPUT_DIR/WQMStorageServiceTests"

"$OUTPUT_DIR/WQMStorageServiceTests"

for product in WQ HD; do
  flag=""
  if [ "$product" = HD ]; then flag="-DHD_MANAGER=1"; fi
  clang $flag \
    -fobjc-arc \
    -fblocks \
    -I"$SOURCE_DIR" \
    -framework Foundation \
    "$SOURCE_DIR/WQMLanguageManager.m" \
    "$SOURCE_DIR/WQMOperationStore.m" \
    "$ROOT/tests/WQMHistoryExportTests.m" \
    "$SOURCE_DIR/WQMBackupStorage.m" -o "$OUTPUT_DIR/WQMHistoryExportTests-$product"

  "$OUTPUT_DIR/WQMHistoryExportTests-$product"
done

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$SOURCE_DIR/WQMOperationStore.m" \
  "$ROOT/tests/WQMHistoryDetailTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" -o "$OUTPUT_DIR/WQMHistoryDetailTests"

"$OUTPUT_DIR/WQMHistoryDetailTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" \
  "$ROOT/tests/WQMAppSortTests.m" \
  -o "$OUTPUT_DIR/WQMAppSortTests"

"$OUTPUT_DIR/WQMAppSortTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$ROOT/tests/WQMDeviceStorageTests.m" -o "$OUTPUT_DIR/WQMDeviceStorageTests"
"$OUTPUT_DIR/WQMDeviceStorageTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  -framework CoreFoundation \
  "$SOURCE_DIR/WQMLanguageManager.m" \
  "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" \
  "$ROOT/tests/WQMSearchTests.m" \
  -o "$OUTPUT_DIR/WQMSearchTests"

"$OUTPUT_DIR/WQMSearchTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  -framework CoreGraphics \
  "$SOURCE_DIR/WQMBubbleLayout.m" \
  "$ROOT/tests/WQMBubbleLayoutTests.m" \
  -o "$OUTPUT_DIR/WQMBubbleLayoutTests"

"$OUTPUT_DIR/WQMBubbleLayoutTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMTrashStore.m" \
  "$SOURCE_DIR/WQMSharedInbox.m" \
  "$ROOT/tests/WQMTrashStoreTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" -o "$OUTPUT_DIR/WQMTrashStoreTests"

"$OUTPUT_DIR/WQMTrashStoreTests"

# HD Manager falls back to its own App Group.
clang -DHD_MANAGER=1 -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMTrashStore.m" "$SOURCE_DIR/WQMSharedInbox.m" "$ROOT/tests/WQMTrashStoreTests.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" -o "$OUTPUT_DIR/WQMTrashStoreTests-HD"
"$OUTPUT_DIR/WQMTrashStoreTests-HD"

# Moving into the bin: identity, link, change and running checks before a rename.
clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMSafeTrashMover.m" \
  "$ROOT/tests/WQMSafeTrashMoverTests.m" -o "$OUTPUT_DIR/WQMSafeTrashMoverTests"
"$OUTPUT_DIR/WQMSafeTrashMoverTests"

# Space Lens move and copy: names, destinations, clashes, staging cleanup.
clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMSafeTrashMover.m" "$SOURCE_DIR/WQMMoveCopyService.m" \
  "$SOURCE_DIR/WQMTrashStore.m" "$SOURCE_DIR/WQMSharedInbox.m" "$SOURCE_DIR/WQMBackupStorage.m" \
  "$SOURCE_DIR/WQMFileCopy.m" "$SOURCE_DIR/WQMAppModel.m" "$SOURCE_DIR/WQMBackupSelection.m" \
  "$ROOT/tests/WQMMoveCopyServiceTests.m" -o "$OUTPUT_DIR/WQMMoveCopyServiceTests"
"$OUTPUT_DIR/WQMMoveCopyServiceTests"

clang \
  -fobjc-arc \
  -fblocks \
  -I"$SOURCE_DIR" \
  -framework Foundation \
  "$SOURCE_DIR/WQMFilePreviewModel.m" \
  "$ROOT/tests/WQMFilePreviewTests.m" \
  -o "$OUTPUT_DIR/WQMFilePreviewTests"

"$OUTPUT_DIR/WQMFilePreviewTests"

# Feature persistence, bounded reads, serial jobs and partial-restore semantics.
clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMScanHistory.m" \
  "$ROOT/tests/WQMScanHistoryTests.m" -o "$OUTPUT_DIR/WQMScanHistoryTests"
"$OUTPUT_DIR/WQMScanHistoryTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMFileCatalog.m" "$SOURCE_DIR/WQBulkListing.m" "$ROOT/tests/WQMFileCatalogTests.m" -o "$OUTPUT_DIR/WQMFileCatalogTests"
"$OUTPUT_DIR/WQMFileCatalogTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -framework CoreFoundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMBackupStore.m" \
  "$SOURCE_DIR/WQMFileCatalog.m" "$SOURCE_DIR/WQBulkListing.m" "$SOURCE_DIR/WQMFileAudit.m" "$SOURCE_DIR/WQMBackupFileRecovery.m" \
  "$ROOT/tests/WQMBackupFileRecoveryTests.m" "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" -o "$OUTPUT_DIR/WQMBackupFileRecoveryTests"
"$OUTPUT_DIR/WQMBackupFileRecoveryTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMFileCatalog.m" "$SOURCE_DIR/WQBulkListing.m" "$SOURCE_DIR/WQMFileAudit.m" \
  "$ROOT/tests/WQMFileAuditTests.m" -o "$OUTPUT_DIR/WQMFileAuditTests"
"$OUTPUT_DIR/WQMFileAuditTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMBackupQueue.m" \
  "$ROOT/tests/WQMBackupQueueTests.m" -o "$OUTPUT_DIR/WQMBackupQueueTests"
"$OUTPUT_DIR/WQMBackupQueueTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -framework CoreFoundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMBackupSelection.m" \
  "$SOURCE_DIR/WQMBackupStore.m" "$ROOT/tests/WQMBackupSelectionTests.m" "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" -o "$OUTPUT_DIR/WQMBackupSelectionTests"
"$OUTPUT_DIR/WQMBackupSelectionTests"

# What the backup detail page greys out, decided in one place.
clang -fobjc-arc -fblocks -fmodules -I"$SOURCE_DIR" -I"$SWIFT_OUT" -framework Foundation -framework CoreFoundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMBackupStore.m" \
  "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" "$SOURCE_DIR/WQMBackupCapability.m" \
  "$SOURCE_DIR/WQMKeyStore.m" "$SWIFT_OUT/WQManagerSwift.o" -framework LocalAuthentication -framework Security -L"$SWIFT_LIBS" \
  "$ROOT/tests/WQMBackupCapabilityTests.m" -o "$OUTPUT_DIR/WQMBackupCapabilityTests"
"$OUTPUT_DIR/WQMBackupCapabilityTests"

clang -DDEBUG=1 -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -framework CoreFoundation -framework Network \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMBackupService.m" \
  "$SOURCE_DIR/WQMRestoreService.m" "$SOURCE_DIR/WQMBackupStore.m" \
  "$SOURCE_DIR/WQMLoadController.m" "$SOURCE_DIR/WQMPreferences.m" \
  "$SOURCE_DIR/WQMOperationStore.m" "$SOURCE_DIR/WQMStorageService.m" \
  "$SOURCE_DIR/WQMSharedInbox.m" -lAppleArchive "$SOURCE_DIR/WQMMigrationArchive.m" \
  "$SOURCE_DIR/WQMMigrationTransfer.m" "$SOURCE_DIR/WQMWiFiShareSession.m" \
  "$SOURCE_DIR/WQMBackupArchiveService.m" "$ROOT/tests/WQMBackupRestoreTests.m" "$SOURCE_DIR/WQMHousekeeping.m" "$SOURCE_DIR/WQMEncryptedCatalog.m" "$SOURCE_DIR/WQMFileCatalog.m" "$SOURCE_DIR/WQBulkListing.m" "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" "$SOURCE_DIR/WQMEncryptedBackup.m" "$SOURCE_DIR/WQMEncryptedBackupReader.m" "$SOURCE_DIR/WQMKeyChange.m" "$SOURCE_DIR/WQMRecoveryPassword.m" "$SOURCE_DIR/WQMSealedPackage.m" "$SOURCE_DIR/WQMPasswordKey.m" "$SOURCE_DIR/WQMPasswordStrength.m" "$SOURCE_DIR/WQMKeyStore.m" "$SWIFT_OUT/WQManagerSwift.o" -fmodules -I"$SWIFT_OUT" -framework Security -framework LocalAuthentication -L"$SWIFT_LIBS" -o "$OUTPUT_DIR/WQMBackupRestoreTests"
"$OUTPUT_DIR/WQMBackupRestoreTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -lsqlite3 \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMStructuredFile.m" \
  "$ROOT/tests/WQMStructuredFileTests.m" -o "$OUTPUT_DIR/WQMStructuredFileTests"
"$OUTPUT_DIR/WQMStructuredFileTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMScanHistory.m" \
  "$SOURCE_DIR/WQMAppScanner.m" "$SOURCE_DIR/WQMScanConcurrency.m" "$ROOT/tests/WQMAppScannerTests.m" \
  -o "$OUTPUT_DIR/WQMAppScannerTests"
"$OUTPUT_DIR/WQMAppScannerTests"

# HD Manager scans in two passes: names first, then sizes.
clang -DHD_MANAGER=1 -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMScanHistory.m" \
  "$SOURCE_DIR/WQMAppScanner.m" "$SOURCE_DIR/WQMScanConcurrency.m" "$ROOT/tests/WQMAppScannerTests.m" \
  -o "$OUTPUT_DIR/WQMAppScannerTests-HD"
"$OUTPUT_DIR/WQMAppScannerTests-HD"

# HD Manager only: the hotd0g direct App Data listing.
clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQDirectContainerList.m" "$ROOT/tests/WQDirectContainerListTests.m" \
  -o "$OUTPUT_DIR/WQDirectContainerListTests"
"$OUTPUT_DIR/WQDirectContainerListTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMFileCatalog.m" "$SOURCE_DIR/WQBulkListing.m" "$SOURCE_DIR/WQMDirectorySnapshot.m" \
  "$ROOT/tests/WQMDirectorySnapshotTests.m" -o "$OUTPUT_DIR/WQMDirectorySnapshotTests"
"$OUTPUT_DIR/WQMDirectorySnapshotTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMContainerOverview.m" \
  "$ROOT/tests/WQMContainerOverviewTests.m" -o "$OUTPUT_DIR/WQMContainerOverviewTests"
"$OUTPUT_DIR/WQMContainerOverviewTests"

clang -DDEBUG=1 -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -framework Network \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMWiFiShareSession.m" \
  "$ROOT/tests/WQMWiFiShareTests.m" -o "$OUTPUT_DIR/WQMWiFiShareTests"
"$OUTPUT_DIR/WQMWiFiShareTests"

clang -DDEBUG=1 -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -framework CoreFoundation \
  -framework Network -framework CoreGraphics -framework CoreImage -framework ImageIO -framework Vision \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMRestoreService.m" \
  "$SOURCE_DIR/WQMBackupService.m" "$SOURCE_DIR/WQMBackupStore.m" \
  "$SOURCE_DIR/WQMLoadController.m" "$SOURCE_DIR/WQMPreferences.m" \
  "$SOURCE_DIR/WQMOperationStore.m" "$SOURCE_DIR/WQMStorageService.m" \
  "$SOURCE_DIR/WQMSharedInbox.m" -lAppleArchive "$SOURCE_DIR/WQMMigrationArchive.m" \
  "$SOURCE_DIR/WQMMigrationTransfer.m" "$SOURCE_DIR/WQMMigrationCardReader.m" \
  "$SOURCE_DIR/WQMBackupArchiveService.m" \
  "$ROOT/tests/WQMMigrationCardReaderTests.m" "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" "$SOURCE_DIR/WQMEncryptedBackup.m" "$SOURCE_DIR/WQMEncryptedBackupReader.m" "$SOURCE_DIR/WQMKeyChange.m" "$SOURCE_DIR/WQMRecoveryPassword.m" "$SOURCE_DIR/WQMSealedPackage.m" "$SOURCE_DIR/WQMPasswordKey.m" "$SOURCE_DIR/WQMPasswordStrength.m" "$SOURCE_DIR/WQMKeyStore.m" "$SWIFT_OUT/WQManagerSwift.o" -fmodules -I"$SWIFT_OUT" -framework Security -framework LocalAuthentication -L"$SWIFT_LIBS" -o "$OUTPUT_DIR/WQMMigrationCardReaderTests"
"$OUTPUT_DIR/WQMMigrationCardReaderTests"

# The same checks as HD Manager builds them (its own scheme, plus codes from WQManager).
clang -DDEBUG=1 -DHD_MANAGER=1 -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -framework CoreFoundation \
  -framework Network -framework CoreGraphics -framework CoreImage -framework ImageIO -framework Vision \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMAppModel.m" \
  "$SOURCE_DIR/WQMBackupSelection.m" "$SOURCE_DIR/WQMRestoreService.m" \
  "$SOURCE_DIR/WQMBackupService.m" "$SOURCE_DIR/WQMBackupStore.m" \
  "$SOURCE_DIR/WQMLoadController.m" "$SOURCE_DIR/WQMPreferences.m" \
  "$SOURCE_DIR/WQMOperationStore.m" "$SOURCE_DIR/WQMStorageService.m" \
  "$SOURCE_DIR/WQMSharedInbox.m" -lAppleArchive "$SOURCE_DIR/WQMMigrationArchive.m" \
  "$SOURCE_DIR/WQMMigrationTransfer.m" "$SOURCE_DIR/WQMMigrationCardReader.m" \
  "$SOURCE_DIR/WQMBackupArchiveService.m" \
  "$ROOT/tests/WQMMigrationCardReaderTests.m" "$SOURCE_DIR/WQMBackupStorage.m" "$SOURCE_DIR/WQMBackupRegistry.m" "$SOURCE_DIR/WQMEncryptedBackup.m" "$SOURCE_DIR/WQMEncryptedBackupReader.m" "$SOURCE_DIR/WQMKeyChange.m" "$SOURCE_DIR/WQMRecoveryPassword.m" "$SOURCE_DIR/WQMSealedPackage.m" "$SOURCE_DIR/WQMPasswordKey.m" "$SOURCE_DIR/WQMPasswordStrength.m" "$SOURCE_DIR/WQMKeyStore.m" "$SWIFT_OUT/WQManagerSwift.o" -fmodules -I"$SWIFT_OUT" -framework Security -framework LocalAuthentication -L"$SWIFT_LIBS" -o "$OUTPUT_DIR/WQMMigrationCardReaderTests-HD"
"$OUTPUT_DIR/WQMMigrationCardReaderTests-HD"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMLanguageManager.m" "$SOURCE_DIR/WQMOperationStore.m" \
  "$SOURCE_DIR/WQMDataRefresh.m" \
  "$ROOT/tests/WQMDataRefreshTests.m" "$SOURCE_DIR/WQMBackupStorage.m" -o "$OUTPUT_DIR/WQMDataRefreshTests"
"$OUTPUT_DIR/WQMDataRefreshTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQLSInlineString.m" \
  "$ROOT/tests/WQLSInlineStringTests.m" -o "$OUTPUT_DIR/WQLSInlineStringTests"
"$OUTPUT_DIR/WQLSInlineStringTests"
clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation -framework CoreGraphics \
  "$SOURCE_DIR/WQMRenderedIconData.m" \
  "$ROOT/tests/WQMRenderedIconDataTests.m" -o "$OUTPUT_DIR/WQMRenderedIconDataTests"
"$OUTPUT_DIR/WQMRenderedIconDataTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQBulkListing.m" \
  "$ROOT/tests/WQBulkListingTests.m" -o "$OUTPUT_DIR/WQBulkListingTests"
"$OUTPUT_DIR/WQBulkListingTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMFileCatalog.m" "$SOURCE_DIR/WQBulkListing.m" \
  "$ROOT/tests/WQMFileIndexTests.m" -o "$OUTPUT_DIR/WQMFileIndexTests"
"$OUTPUT_DIR/WQMFileIndexTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQGrantTable.m" \
  "$ROOT/tests/WQGrantTableTests.m" -o "$OUTPUT_DIR/WQGrantTableTests"
"$OUTPUT_DIR/WQGrantTableTests"

clang -fobjc-arc -fblocks -I"$SOURCE_DIR" -framework Foundation \
  "$SOURCE_DIR/WQMScanConcurrency.m" \
  "$ROOT/tests/WQMScanConcurrencyTests.m" -o "$OUTPUT_DIR/WQMScanConcurrencyTests"
"$OUTPUT_DIR/WQMScanConcurrencyTests"
