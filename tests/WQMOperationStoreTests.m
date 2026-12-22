#import <Foundation/Foundation.h>
#import "WQMOperationStore.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

int main(void)
{
    @autoreleasepool {
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [WQMOperationStore setStorageRootForTesting:root];
        [WQMOperationStore clear];

        WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindBackup
                                                               appName:@"社交"
                                                      bundleIdentifier:@"com.example.social"];
        WQMAssert(record != nil, @"begin should return a record");
        WQMAssert([WQMOperationStore allOperations].count == 1, @"running record should persist");
        // The store keeps snapshots: a worker's record reaches it only through
        // updateRecord, and what it hands out can change without touching it.
        record.scope = @"draft";
        WQMAssert([WQMOperationStore allOperations].firstObject.scope.length == 0,
                  @"a record being filled in is not visible before updateRecord");
        [WQMOperationStore allOperations].firstObject.appName = @"changed outside";
        WQMAssert([[WQMOperationStore allOperations].firstObject.appName isEqualToString:@"社交"],
                  @"records handed out are copies");
        record.status = WQMOperationStatusSuccess;
        record.finishedAt = NSDate.date;
        record.bytes = 1024;
        record.backupPath = @"/tmp/backup";
        [WQMOperationStore updateRecord:record];

        [WQMOperationStore setStorageRootForTesting:root];
        NSArray<WQMOperationRecord *> *loaded = [WQMOperationStore allOperations];
        WQMAssert(loaded.count == 1, @"record should reload from disk");
        WQMAssert(loaded.firstObject.status == WQMOperationStatusSuccess, @"status should round-trip");
        WQMAssert(loaded.firstObject.bytes == 1024, @"byte count should round-trip");
        WQMAssert([loaded.firstObject.bundleIdentifier isEqualToString:@"com.example.social"],
                  @"bundle id should round-trip");

        // A record left Running by a crashed previous process must not stay
        // "Running" forever after the next launch.
        WQMOperationRecord *stale = [WQMOperationStore beginOperation:WQMOperationKindExport
                                                              appName:@"社交"
                                                     bundleIdentifier:@"com.example.social"];
        WQMAssert(stale.status == WQMOperationStatusRunning, @"new record starts as running");
        [WQMOperationStore setStorageRootForTesting:root];
        WQMOperationRecord *recovered = [WQMOperationStore allOperations].firstObject;
        WQMAssert(recovered.status == WQMOperationStatusInterrupted,
                  @"running record should become interrupted after relaunch");
        WQMAssert(recovered.finishedAt != nil, @"interrupted record should get a finish time");
        WQMAssert(recovered.message.length > 0, @"interrupted record should explain itself");

        // 首页的体积缓存靠这个判断失效：写入型操作必须全部为 YES，
        // 只读操作必须为 NO。少一个就会让「清理完体积没变」再次出现。
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindRestore), @"restore writes the container");
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindRollback), @"rollback writes the container");
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindRecovery), @"recovery writes the container");
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindCleanCache), @"clean cache writes the container");
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindDeleteFiles), @"delete files writes the container");
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindRestoreFiles), @"restore from trash writes the container");
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindMoveFiles), @"move files writes the container");
        WQMAssert(WQMOperationWritesContainer(WQMOperationKindCopyFiles), @"copy files writes the container");
        WQMAssert([[WQMOperationRecord displayNameForKind:WQMOperationKindMoveFiles] length] > 0 &&
                  [[WQMOperationRecord displayNameForKind:WQMOperationKindCopyFiles] length] > 0,
                  @"move and copy have display names");
        WQMAssert(!WQMOperationWritesContainer(WQMOperationKindBackup), @"backup reads the container");
        WQMAssert(!WQMOperationWritesContainer(WQMOperationKindSafetyBackup), @"safety backup reads the container");
        WQMAssert(!WQMOperationWritesContainer(WQMOperationKindExport), @"export reads the container");
        WQMAssert(!WQMOperationWritesContainer(WQMOperationKindImport), @"import does not touch an app container");
        WQMAssert(!WQMOperationWritesContainer(WQMOperationKindDeleteBackup), @"deleting a backup does not touch a container");

        // 回收站还原新增的操作类型必须能落盘、并显示成「还原文件」。
        WQMOperationRecord *restored = [WQMOperationStore beginOperation:WQMOperationKindRestoreFiles
                                                                appName:@"社交"
                                                       bundleIdentifier:@"com.example.social"];
        restored.scope = @"/Documents/report.pdf";
        restored.safetyBackupPath = @"/tmp/trash/session/report.pdf";
        restored.bytes = 2048;
        restored.status = WQMOperationStatusSuccess;
        restored.finishedAt = NSDate.date;
        [WQMOperationStore updateRecord:restored];
        [WQMOperationStore setStorageRootForTesting:root];
        WQMOperationRecord *restoredAgain = [WQMOperationStore allOperations].firstObject;
        WQMAssert(restoredAgain.kind == WQMOperationKindRestoreFiles, @"restore-files kind should round-trip");
        WQMAssert(restoredAgain.bytes == 2048, @"restore-files byte count should round-trip");
        WQMAssert(WQMOperationWritesContainer(restoredAgain.kind), @"restored record must invalidate cache");
        WQMAssert([[WQMOperationRecord displayNameForKind:WQMOperationKindRestoreFiles] length] > 0,
                  @"restore-files kind needs a display name");

        // 跨 App 移动记下目标 App，重新读取后仍在。
        WQMOperationRecord *moved = [WQMOperationStore beginOperation:WQMOperationKindMoveFiles
                                                             appName:@"社交"
                                                    bundleIdentifier:@"com.example.social"];
        moved.targetAppName = @"剪辑";
        moved.targetBundleIdentifier = @"com.example.editor";
        moved.status = WQMOperationStatusSuccess;
        moved.finishedAt = NSDate.date;
        [WQMOperationStore updateRecord:moved];
        [WQMOperationStore setStorageRootForTesting:root];
        WQMOperationRecord *movedAgain = nil;
        for (WQMOperationRecord *candidate in [WQMOperationStore allOperations]) {
            if ([candidate.identifier isEqualToString:moved.identifier]) movedAgain = candidate;
        }
        WQMAssert(movedAgain.kind == WQMOperationKindMoveFiles &&
                  [movedAgain.targetAppName isEqualToString:@"剪辑"] &&
                  [movedAgain.targetBundleIdentifier isEqualToString:@"com.example.editor"],
                  @"move-files kind and target app should round-trip");
        WQMAssert([[movedAgain copy] targetBundleIdentifier].length > 0, @"copies keep the target app");

        // 删除历史记录只影响指定记录，关联文件和其他记录必须保留，重启后仍然生效。
        NSString *backupFile = [root stringByAppendingPathComponent:@"backup-payload"];
        NSString *safetyFile = [root stringByAppendingPathComponent:@"trash-payload"];
        NSString *journalFile = [root stringByAppendingPathComponent:@"restore-journal"];
        for (NSString *path in @[backupFile, safetyFile, journalFile]) [@"fixture" writeToFile:path atomically:YES
            encoding:NSUTF8StringEncoding error:nil];
        restoredAgain.backupPath = backupFile;
        restoredAgain.safetyBackupPath = safetyFile;
        restoredAgain.journalPath = journalFile;
        [WQMOperationStore updateRecord:restoredAgain];
        NSUInteger previousCount = [WQMOperationStore allOperations].count;
        NSError *deleteError = nil;
        WQMAssert([WQMOperationStore removeRecordWithIdentifier:restoredAgain.identifier error:&deleteError],
                  @"finished record should be removable");
        WQMAssert(deleteError == nil, @"successful removal should have no error");
        [WQMOperationStore setStorageRootForTesting:root];
        WQMAssert([WQMOperationStore allOperations].count == previousCount - 1, @"only one record should be removed on disk");
        for (WQMOperationRecord *remaining in [WQMOperationStore allOperations]) {
            WQMAssert(![remaining.identifier isEqualToString:restoredAgain.identifier], @"deleted identifier must stay absent after reload");
        }
        for (NSString *path in @[backupFile, safetyFile, journalFile]) WQMAssert(
            [NSFileManager.defaultManager fileExistsAtPath:path], @"history removal must preserve linked files");
        WQMOperationRecord *active = [WQMOperationStore beginOperation:WQMOperationKindBackup appName:@"Active" bundleIdentifier:@"test.active"];
        WQMAssert(![WQMOperationStore removeRecordWithIdentifier:active.identifier error:&deleteError], @"running record must stay until finished");
        WQMAssert(deleteError != nil, @"blocked removal should explain why");
        WQMAssert(![WQMOperationStore removeRecordWithIdentifier:@"missing" error:nil], @"missing record should not remove another row");

        // 写入失败时既不能从内存丢失记录，也不能报告删除成功。
        NSString *operationsPath = [root stringByAppendingPathComponent:@"Operations.plist"];
        NSData *savedOperations = [NSData dataWithContentsOfFile:operationsPath];
        [NSFileManager.defaultManager removeItemAtPath:operationsPath error:nil];
        [NSFileManager.defaultManager createDirectoryAtPath:operationsPath withIntermediateDirectories:NO attributes:nil error:nil];
        previousCount = [WQMOperationStore allOperations].count;
        deleteError = nil;
        WQMAssert(![WQMOperationStore removeRecordWithIdentifier:record.identifier error:&deleteError], @"write failure should be reported");
        WQMAssert(deleteError != nil, @"write failure should return its error");
        WQMAssert([WQMOperationStore allOperations].count == previousCount, @"failed removal must leave memory intact");
        [NSFileManager.defaultManager removeItemAtPath:operationsPath error:nil];
        [savedOperations writeToFile:operationsPath atomically:YES];

        // R6: recordCompletedOperation:error: 写入失败时既不更新内存也不应归档崩溃报告；恢复可写后恰好落盘一条且跨启动去重。
        [WQMOperationStore clear];
        NSString *crashReport = @"WQManager 0.7.2 (11)\nUncaught exception WQMTestCrash";
        [NSFileManager.defaultManager removeItemAtPath:operationsPath error:nil];
        [NSFileManager.defaultManager createDirectoryAtPath:operationsPath withIntermediateDirectories:NO attributes:nil error:nil];
        WQMOperationRecord *crashFail = [WQMOperationRecord new];
        crashFail.kind = WQMOperationKindCrash;
        crashFail.status = WQMOperationStatusFailure;
        crashFail.appName = @"WQManager";
        crashFail.errorMessage = crashReport;
        NSError *crashSaveError = nil;
        WQMAssert(![WQMOperationStore recordCompletedOperation:crashFail error:&crashSaveError],
                  @"R6 crash record write failure must return NO");
        WQMAssert(crashSaveError != nil && [WQMOperationStore allOperations].count == 0,
                  @"R6 failed write must not add a phantom crash record to memory");
        // 恢复可写并重新落盘，随后跨启动重复提交同一份报告应去重为恰好一条。
        [NSFileManager.defaultManager removeItemAtPath:operationsPath error:nil];
        crashSaveError = nil;
        WQMAssert([WQMOperationStore recordCompletedOperation:crashFail error:&crashSaveError] && crashSaveError == nil,
                  @"R6 crash record should succeed once storage is writable");
        [WQMOperationStore setStorageRootForTesting:root];
        WQMOperationRecord *crashDup = [WQMOperationRecord new];
        crashDup.kind = WQMOperationKindCrash;
        crashDup.status = WQMOperationStatusFailure;
        crashDup.appName = @"WQManager";
        crashDup.errorMessage = crashReport;
        WQMAssert([WQMOperationStore recordCompletedOperation:crashDup error:nil],
                  @"R6 duplicate crash report returns YES idempotently");
        WQMAssert([WQMOperationStore allOperations].count == 1,
                  @"R6 identical crash report must appear exactly once across relaunches");

        // R7: trashSessionPaths 独立序列化，且旧记录误写在 SafetyBackupPath 的回收站路径自动迁移。
        NSString *trashOne = @"/Library/Application Support/WQManager/Trash/session-1";
        NSString *trashTwo = @"/Library/Application Support/WQManager/Trash/session-2";
        WQMOperationRecord *moveWithTrash = [WQMOperationStore beginOperation:WQMOperationKindMoveFiles
                                                                      appName:@"社交"
                                                             bundleIdentifier:@"com.example.social"];
        moveWithTrash.status = WQMOperationStatusSuccess;
        moveWithTrash.trashSessionPaths = @[trashOne, trashTwo];
        moveWithTrash.finishedAt = NSDate.date;
        [WQMOperationStore updateRecord:moveWithTrash];
        [WQMOperationStore setStorageRootForTesting:root];
        WQMOperationRecord *moveLoaded = nil;
        for (WQMOperationRecord *candidate in [WQMOperationStore allOperations]) {
            if ([candidate.identifier isEqualToString:moveWithTrash.identifier]) moveLoaded = candidate;
        }
        WQMAssert(moveLoaded.trashSessionPaths.count == 2 && moveLoaded.safetyBackupPath.length == 0,
                  @"R7 move record keeps all trash sessions separate from safetyBackupPath");

        // 旧格式 plist（DeleteFiles 把回收站路径写在 SafetyBackupPath）读回时应迁移到 trashSessionPaths。
        NSDictionary *legacyRoot = @{
            @"Format": @1,
            @"Operations": @[@{
                @"Identifier": @"legacy-delete-1",
                @"Kind": @(WQMOperationKindDeleteFiles),
                @"Status": @(WQMOperationStatusSuccess),
                @"AppName": @"社交",
                @"BundleID": @"com.example.social",
                @"SafetyBackupPath": @"trash:old-session",
                @"StartedAt": NSDate.date,
                @"FinishedAt": NSDate.date,
            }],
        };
        NSData *legacyData = [NSPropertyListSerialization dataWithPropertyList:legacyRoot
                                                                        format:NSPropertyListBinaryFormat_v1_0
                                                                       options:0 error:nil];
        [legacyData writeToFile:operationsPath atomically:YES];
        [WQMOperationStore setStorageRootForTesting:root];
        WQMOperationRecord *migrated = [WQMOperationStore allOperations].firstObject;
        WQMAssert(migrated.safetyBackupPath.length == 0 && migrated.trashSessionPaths.count == 1 &&
                  [migrated.trashSessionPaths.firstObject hasSuffix:@"/old-session"],
                  @"R7 legacy SafetyBackupPath for trash migrates into trashSessionPaths");

        [WQMOperationStore clear];
        WQMAssert([WQMOperationStore allOperations].count == 0, @"clear should remove records");
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
    }

    if (gFailures) {
        fprintf(stderr, "%lu operation test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM operation store tests passed\n");
    return 0;
}

