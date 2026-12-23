#import <Foundation/Foundation.h>
#import "WQMBackupStore.h"
#import "WQAppsSupport.h"
#import "WQMLanguageManager.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static NSString *WQMWriteBackup(NSString *root, NSString *bundleID, NSDate *created,
                                unsigned long long totalBytes, NSString *directory)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *path = [[root stringByAppendingPathComponent:bundleID]
                      stringByAppendingPathComponent:directory];
    NSString *documents = [path stringByAppendingPathComponent:@"Documents"];
    [fm createDirectoryAtPath:documents withIntermediateDirectories:YES attributes:nil error:nil];
    [@"x" writeToFile:[documents stringByAppendingPathComponent:@"note.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSDictionary *manifest = @{
        @"Complete": @YES,
        @"Format": @2,
        @"BundleID": bundleID,
        @"DisplayName": [bundleID componentsSeparatedByString:@"."].firstObject,
        @"Scope": @"快速备份",
        @"ScopeCode": @"quick",
        @"Reason": @"test",
        @"Created": created,
        @"Parts": @[@"Documents"],
        @"PartHashes": @{@"Documents": @"abc123"},
        @"TotalBytes": @(totalBytes),
        @"SystemVersion": @"26.0",
    };
    [manifest writeToFile:[path stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
    return path;
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *backup = [root stringByAppendingPathComponent:@"com.example.app/20261110-120000-000"];
        NSString *documents = [backup stringByAppendingPathComponent:@"Documents"];
        WQMAssert([fm createDirectoryAtPath:documents withIntermediateDirectories:YES attributes:nil error:nil],
                  @"fixture backup directory should be created");
        NSString *payload = [documents stringByAppendingPathComponent:@"note.txt"];
        [@"fixture" writeToFile:payload atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSDictionary *manifest = @{
            @"Complete": @YES,
            @"Format": @2,
            @"BundleID": @"com.example.app",
            @"DisplayName": @"Example",
            @"Scope": @"快速备份",
            @"ScopeCode": @"quick",
            @"Reason": @"test",
            @"Created": NSDate.date,
            @"Parts": @[@"Documents"],
            @"PartHashes": @{@"Documents": @"abc123"},
            @"TotalBytes": @7,
            @"SystemVersion": @"26.0",
        };
        [manifest writeToFile:[backup stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];

        NSString *error = nil;
        WQMBackupRecord *record = [WQMBackupRecord recordAtPath:backup error:&error];
        WQMAssert(record != nil, error ?: @"valid fixture backup should load");
        WQMAssert([record.bundleIdentifier isEqualToString:@"com.example.app"], @"bundle id should round-trip");
        WQMAssert([record.parts isEqualToArray:@[@"Documents"]], @"parts should round-trip");
        WQMAssert([record.scopeCode isEqualToString:@"quick"], @"scope code should round-trip");
        WQMAssert(record.totalBytes == 7, @"backup size should come from the manifest");
        WQMAssert(record.changedDuringBackupCount == 0, @"no changed-file count when the manifest has none");
        NSMutableDictionary *changing = [manifest mutableCopy];
        changing[@"ChangedDuringBackupCount"] = @4;
        changing[@"ChangedDuringBackup"] = @[@"Documents/a.db", @"Documents/a.db-wal", @"Library/x", @"Library/y"];
        WQMAssert([WQMBackupRecord recordFromManifest:changing path:backup checkPayload:NO error:nil].changedDuringBackupCount == 4,
                  @"files that kept changing are counted from the manifest");
        for (id odd in @[@"4", @(-2), @YES]) {
            changing[@"ChangedDuringBackupCount"] = odd;
            WQMAssert([WQMBackupRecord recordFromManifest:changing path:backup checkPayload:NO error:nil].changedDuringBackupCount == 0,
                      [NSString stringWithFormat:@"an invalid changed-file count (%@) reads as none", odd]);
        }
        WQMAssert(record.manifestFingerprint.length > 0, @"manifest fingerprint should be captured");
        WQMAssert([record.manifestFingerprint isEqualToString:
                   [WQMBackupRecord recordAtPath:backup error:nil].manifestFingerprint],
                  @"manifest fingerprint should be stable across reloads");

        // Format 4 is kept for App Group backups (docs/BACKUP_ENCRYPTION_PLAN.md §6.8). A
        // version that does not know it refuses it, wherever the manifest comes from (a
        // folder, an encrypted container's summary, an import), instead of taking it for
        // an app's backup and restoring a group into an app container.
        NSMutableDictionary *groupManifest = [manifest mutableCopy];
        groupManifest[@"Format"] = @4;
        groupManifest[@"Kind"] = @"appGroup";
        groupManifest[@"BundleID"] = @"group.com.example.shared";
        NSString *unsupported = WQML(@"BACKUP_ERROR_UNSUPPORTED_FORMAT", @"不支持的备份格式");
        NSString *formatError = nil;
        WQMAssert([WQMBackupRecord recordFromManifest:groupManifest path:backup checkPayload:NO error:&formatError] == nil &&
                  [formatError isEqualToString:unsupported], @"a Format 4 summary must be refused as an unsupported format");
        [groupManifest writeToFile:[backup stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
        formatError = nil;
        WQMAssert([WQMBackupRecord recordAtPath:backup error:&formatError] == nil && [formatError isEqualToString:unsupported],
                  @"a Format 4 backup folder must be refused as an unsupported format");
        [manifest writeToFile:[backup stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
        WQMAssert([WQMBackupRecord recordAtPath:backup error:nil] != nil, @"the fixture loads again once its manifest is back");
        // The library's own folders have no dot, so no bundle id can name them (§6.1).
        for (NSString *reserved in @[@"_encrypted", @"_keys", @"_groups"]) {
            WQMAssert(!WQAppsSupportBundleIDValid(reserved), [NSString stringWithFormat:@"%@ must not pass as a bundle id", reserved]);
        }

        NSString *unexpected = [backup stringByAppendingPathComponent:@"Unexpected"];
        [fm createDirectoryAtPath:unexpected withIntermediateDirectories:NO attributes:nil error:nil];
        WQMAssert([WQMBackupRecord recordAtPath:backup error:&error] == nil,
                  @"unexpected contents must invalidate a backup");
        [fm removeItemAtPath:root error:nil];

        // Grouping keeps backups of one app together, newest first.
        NSString *groupRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [WQMBackupStore setBackupRootForTesting:groupRoot];
        NSDate *now = [NSDate dateWithTimeIntervalSince1970:1763000000];
        NSString *older = WQMWriteBackup(groupRoot, @"com.example.app",
                                         [now dateByAddingTimeInterval:-3600], 10, @"a");
        NSString *newer = WQMWriteBackup(groupRoot, @"com.example.app", now, 20, @"b");
        NSString *other = WQMWriteBackup(groupRoot, @"com.other.app",
                                         [now dateByAddingTimeInterval:-60], 5, @"c");
        (void)older; (void)newer; (void)other;

        NSArray<WQMBackupGroup *> *groups = [WQMBackupStore groupsForRecords:[WQMBackupStore allBackups]];
        WQMAssert(groups.count == 2, @"two apps should produce two groups");
        if (groups.count == 2) {
            WQMAssert([groups[0].bundleIdentifier isEqualToString:@"com.example.app"],
                      @"the group with the newest backup comes first");
            WQMAssert(groups[0].backups.count == 2, @"app group should contain both backups");
            WQMAssert(groups[0].totalBytes == 30, @"group size should add up its backups");
            WQMAssert([groups[0].backups[0].createdAt compare:groups[0].backups[1].createdAt] == NSOrderedDescending,
                      @"backups inside a group are newest first");
            WQMAssert([groups[1].bundleIdentifier isEqualToString:@"com.other.app"],
                      @"the remaining app keeps its own group");
        }
        WQMAssert([WQMBackupStore groupsForRecords:@[]].count == 0, @"no records means no groups");

        // 异常备份：缺清单的目录要单独列出，正常备份和 allBackups 都不受影响。
        NSString *broken = [groupRoot stringByAppendingPathComponent:@"com.broken.app/20261110-130000-000"];
        [fm createDirectoryAtPath:[broken stringByAppendingPathComponent:@"Documents"]
      withIntermediateDirectories:YES attributes:nil error:nil];
        // Encrypted backups and recovery-password keys live beside the bundle folders
        // and are neither listed nor anomalous here.
        for (NSString *reserved in @[@"_encrypted/0B5E7C2A-0000-4000-8000-000000000001", @"_keys/ABCDEF"]) {
            [fm createDirectoryAtPath:[groupRoot stringByAppendingPathComponent:reserved]
          withIntermediateDirectories:YES attributes:nil error:nil];
        }
        NSString *strayFile = [groupRoot stringByAppendingPathComponent:@"com.example.app/README"];
        [@"not a backup" writeToFile:strayFile atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSArray<NSDictionary<NSString *, id> *> *anomalies = [WQMBackupStore anomalousBackups];
        WQMAssert(anomalies.count == 1, @"only the directory without a manifest is anomalous; _encrypted and _keys are not");
        if (anomalies.count == 1) {
            WQMAssert([anomalies[0][@"path"] isEqualToString:broken], @"anomaly keeps its full path");
            WQMAssert([anomalies[0][@"name"] isEqualToString:@"20261110-130000-000"], @"anomaly keeps its directory name");
            WQMAssert([anomalies[0][@"reason"] length] > 0, @"anomaly explains why it cannot be read");
        }
        WQMAssert([WQMBackupStore allBackups].count == 3, @"anomalous directories must not enter allBackups");
        WQMAssert([WQMBackupRecord recordAtPath:newer error:nil] != nil, @"valid backups still load");

        // 校验时间 sidecar：写入后可读回，且不改变 manifest 指纹。
        NSString *verifiedPath = newer;
        WQMAssert([WQMBackupStore contentVerifiedAtForPath:verifiedPath] == nil, @"a fresh backup is unverified");
        WQMBackupRecord *before = [WQMBackupRecord recordAtPath:verifiedPath error:nil];
        NSError *verifyError = nil;
        WQMAssert([WQMBackupStore recordContentVerifiedForPath:verifiedPath error:&verifyError],
                  verifyError.localizedDescription ?: @"verification timestamp should be recorded");
        NSDate *verifiedAt = [WQMBackupStore contentVerifiedAtForPath:verifiedPath];
        WQMAssert(verifiedAt != nil, @"verification timestamp should be readable");
        WQMAssert(fabs([verifiedAt timeIntervalSinceNow]) < 30, @"verification timestamp should be now");
        WQMBackupRecord *after = [WQMBackupRecord recordAtPath:verifiedPath error:nil];
        WQMAssert(after != nil, @"recording verification must not damage the backup");
        WQMAssert([after.manifestFingerprint isEqualToString:before.manifestFingerprint],
                  @"verification must not change the manifest fingerprint");
        // 成功后复检失败：当前状态必须变成失败，旧通过时间仅保留为历史。
        WQMAssert([WQMBackupStore recordContentVerificationFailedForPath:verifiedPath error:&verifyError],
                  @"failed verification should be persisted");
        NSDate *failedAt = [WQMBackupStore contentVerificationFailedAtForPath:verifiedPath];
        WQMAssert(failedAt != nil && fabs([failedAt timeIntervalSinceNow]) < 30,
                  @"failed timestamp should be readable and current");
        WQMAssert([WQMBackupStore contentVerifiedAtForPath:verifiedPath] == nil,
                  @"a later failed check must hide the previous passed state");
        NSString *sidecar = [groupRoot stringByAppendingPathComponent:@".verification/com.example.app/b.plist"];
        NSDictionary *state = [NSDictionary dictionaryWithContentsOfFile:sidecar];
        WQMAssert([state[@"VerifiedAt"] isEqual:verifiedAt], @"the previous passed time is retained for history");
        [WQMBackupStore setBackupRootForTesting:groupRoot];
        WQMAssert([[WQMBackupStore contentVerificationFailedAtForPath:verifiedPath] isEqual:failedAt],
                  @"failed status survives rereading the store");
        WQMAssert([[WQMBackupRecord recordAtPath:verifiedPath error:nil].manifestFingerprint
                   isEqualToString:before.manifestFingerprint], @"failed verification leaves the manifest unchanged");
        WQMAssert([WQMBackupStore recordContentVerifiedForPath:verifiedPath error:&verifyError],
                  @"a corrected backup may pass a subsequent check");
        WQMAssert([WQMBackupStore contentVerificationFailedAtForPath:verifiedPath] == nil,
                  @"a subsequent passed check clears the failure");
        WQMAssert([WQMBackupStore contentVerifiedAtForPath:verifiedPath] != nil,
                  @"a subsequent passed check restores the current passed state");
        WQMAssert([WQMBackupStore contentVerifiedAtForPath:@"/tmp/not-a-backup"] == nil,
                  @"paths outside the backup root have no verification state");
        NSError *invalidError = nil;
        WQMAssert(![WQMBackupStore recordContentVerifiedForPath:@"/tmp/not-a-backup" error:&invalidError],
                  @"recording verification outside the backup root must fail");
        WQMAssert(invalidError != nil, @"invalid verification path should return an error");
        WQMAssert(![WQMBackupStore recordContentVerificationFailedForPath:@"/tmp/not-a-backup" error:nil],
                  @"failed verification cannot be recorded outside the backup root");
        WQMAssert([WQMBackupStore contentVerificationFailedAtForPath:@"/tmp/not-a-backup"] == nil,
                  @"invalid paths have no failed state");
        WQMAssert([WQMBackupStore anomalousBackups].count == 1,
                  @"the verification sidecar must not look like a backup");
        [WQMBackupStore setBackupRootForTesting:nil];
        [fm removeItemAtPath:groupRoot error:nil];
    }

    if (gFailures) {
        fprintf(stderr, "%lu backup test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM backup store tests passed\n");
    return 0;
}
