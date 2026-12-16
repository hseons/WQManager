#import <Foundation/Foundation.h>
#import "WQMDataRefresh.h"
#import "WQMOperationStore.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static WQMOperationRecord *WQMRecord(WQMOperationKind kind, WQMOperationStatus status,
                                     NSString *bundleIdentifier)
{
    WQMOperationRecord *record = [WQMOperationRecord new];
    record.kind = kind;
    record.status = status;
    record.bundleIdentifier = bundleIdentifier;
    return record;
}

int main(void)
{
    @autoreleasepool {
        // 清理缓存成功后，应用列表必须知道这个 App 的体积变了。
        WQMDataRefreshPlan *clean = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindCleanCache, WQMOperationStatusSuccess, @"com.example.social")];
        WQMAssert(clean.scope & WQMDataRefreshScopeAppData, @"clean cache should refresh app data");
        WQMAssert(clean.scope & WQMDataRefreshScopeStorage, @"clean cache should refresh storage");
        WQMAssert(!(clean.scope & WQMDataRefreshScopeTrash), @"clean cache does not touch the bin");
        WQMAssert(!(clean.scope & WQMDataRefreshScopeBackups), @"clean cache does not touch backups");
        WQMAssert([clean affectsAppWithBundleIdentifier:@"com.example.social"], @"affected app should match");
        WQMAssert(![clean affectsAppWithBundleIdentifier:@"com.apple.mobilesafari"],
                  @"other apps stay untouched");

        // 移入回收站：App 变小了，但设备可用空间没变，所以不刷新存储总量。
        WQMDataRefreshPlan *trash = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindDeleteFiles, WQMOperationStatusSuccess, @"com.example.social")];
        WQMAssert(trash.scope & WQMDataRefreshScopeAppData, @"trash moves change the app");
        WQMAssert(trash.scope & WQMDataRefreshScopeTrash, @"trash moves change the bin");
        WQMAssert(!(trash.scope & WQMDataRefreshScopeStorage), @"trash moves do not free device space");

        // 还原文件：容器和回收站都变了，文件回到原处后可用空间也变了。
        WQMDataRefreshPlan *restore = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindRestoreFiles, WQMOperationStatusSuccess, @"com.example.social")];
        WQMAssert(restore.scope & WQMDataRefreshScopeTrash, @"restoring changes the bin");
        WQMAssert(restore.scope & WQMDataRefreshScopeAppData, @"restoring changes the app");
        WQMAssert(restore.scope & WQMDataRefreshScopeStorage, @"restoring changes device usage");

        // 备份：只影响备份列表，不该触发应用列表的体积重算。
        WQMDataRefreshPlan *backup = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindBackup, WQMOperationStatusSuccess, @"com.example.social")];
        WQMAssert(backup.scope == WQMDataRefreshScopeBackups, @"backup only changes the backup list");
        WQMAssert(backup.bundleIdentifiers.count == 0, @"backup does not pin an app to refresh");
        WQMAssert(![backup affectsAppWithBundleIdentifier:@"com.example.social"],
                  @"backup must not rescan app sizes");

        // 删除备份同样只影响备份列表。
        WQMDataRefreshPlan *deleted = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindDeleteBackup, WQMOperationStatusSuccess, @"com.example.social")];
        WQMAssert(deleted.scope == WQMDataRefreshScopeBackups, @"deleting a backup only changes backups");

        // 导出不改任何列表。
        WQMDataRefreshPlan *exported = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindExport, WQMOperationStatusSuccess, @"com.example.social")];
        WQMAssert(exported.scope == WQMDataRefreshScopeNone, @"export leaves lists alone");

        // 写入可能先成功一部分再失败、取消或回滚，每个终态都要失效相关缓存。
        NSArray<NSNumber *> *writeKinds = @[@(WQMOperationKindCleanCache), @(WQMOperationKindDeleteFiles),
            @(WQMOperationKindRestoreFiles), @(WQMOperationKindRestore),
            @(WQMOperationKindRollback), @(WQMOperationKindRecovery),
            @(WQMOperationKindMoveFiles), @(WQMOperationKindCopyFiles)];
        NSArray<NSNumber *> *terminalStatuses = @[@(WQMOperationStatusSuccess), @(WQMOperationStatusFailure),
            @(WQMOperationStatusCancelled), @(WQMOperationStatusInterrupted), @(WQMOperationStatusRolledBack)];
        for (NSNumber *kind in writeKinds) {
            for (NSNumber *status in terminalStatuses) {
                WQMOperationRecord *record = WQMRecord(kind.integerValue, status.integerValue, @"com.example.social");
                record.bytes = 512;
                WQMDataRefreshPlan *partial = [WQMDataRefreshPlan planForRecord:record];
                WQMAssert([partial affectsAppWithBundleIdentifier:@"com.example.social"],
                          @"every terminal write invalidates the affected app");
                WQMAssert(![partial affectsAppWithBundleIdentifier:@"com.example.other"],
                          @"terminal writes preserve the affected bundle filter");
                if (kind.integerValue == WQMOperationKindDeleteFiles ||
                    kind.integerValue == WQMOperationKindRestoreFiles ||
                    kind.integerValue == WQMOperationKindMoveFiles ||
                    kind.integerValue == WQMOperationKindCopyFiles) {
                    WQMAssert(partial.scope & WQMDataRefreshScopeTrash,
                              @"partial trash writes also invalidate the bin");
                }
            }
            WQMDataRefreshPlan *pending = [WQMDataRefreshPlan planForRecord:
                WQMRecord(kind.integerValue, WQMOperationStatusRunning, @"com.example.social")];
            WQMAssert(pending.scope == WQMDataRefreshScopeNone, @"running writes wait for their terminal state");
        }

        // 跨 App 的移动、复制改动两个 App；复制还占用空间，移动不占。
        WQMOperationRecord *crossMove = WQMRecord(WQMOperationKindMoveFiles, WQMOperationStatusSuccess, @"com.example.social");
        crossMove.targetBundleIdentifier = @"com.example.editor";
        WQMDataRefreshPlan *movePlan = [WQMDataRefreshPlan planForRecord:crossMove];
        WQMAssert([movePlan affectsAppWithBundleIdentifier:@"com.example.social"] &&
                  [movePlan affectsAppWithBundleIdentifier:@"com.example.editor"] &&
                  ![movePlan affectsAppWithBundleIdentifier:@"com.example.other"], @"a cross-app move refreshes both apps only");
        WQMAssert(!(movePlan.scope & WQMDataRefreshScopeStorage), @"a move does not change free space");
        WQMOperationRecord *crossCopy = WQMRecord(WQMOperationKindCopyFiles, WQMOperationStatusSuccess, @"com.example.social");
        crossCopy.targetBundleIdentifier = @"com.example.editor";
        WQMDataRefreshPlan *copyPlan = [WQMDataRefreshPlan planForRecord:crossCopy];
        WQMAssert([copyPlan affectsAppWithBundleIdentifier:@"com.example.editor"] &&
                  (copyPlan.scope & WQMDataRefreshScopeStorage), @"a cross-app copy refreshes the target and storage");

        // running 状态只表示开始，还没改到任何东西。
        WQMDataRefreshPlan *running = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindRestore, WQMOperationStatusRunning, @"com.example.social")];
        WQMAssert(running.scope == WQMDataRefreshScopeNone, @"running operations refresh nothing");

        // 没有 Bundle ID 的写入型操作：容器变了，但定位不到具体 App，只能全量。
        WQMDataRefreshPlan *anonymous = [WQMDataRefreshPlan planForRecord:
            WQMRecord(WQMOperationKindCleanCache, WQMOperationStatusSuccess, @"")];
        WQMAssert(anonymous.scope & WQMDataRefreshScopeAppData, @"anonymous clean still changes app data");
        WQMAssert([anonymous affectsAppWithBundleIdentifier:@"com.example.social"],
                  @"without a bundle id every app may be affected");

        // 清空历史：只能整体重读。
        WQMDataRefreshPlan *cleared = [WQMDataRefreshPlan planForRecord:nil];
        WQMAssert(cleared.requiresFullReload, @"cleared history needs a full reload");
        WQMAssert((cleared.scope & WQMDataRefreshScopeBackups) &&
                  (cleared.scope & WQMDataRefreshScopeTrash) &&
                  (cleared.scope & WQMDataRefreshScopeStorage), @"full reload covers every scope");

        // 合并：两个 App 各清理一次，两个都要刷新，顺序按传入顺序且去重。
        WQMDataRefreshPlan *merged = [WQMDataRefreshPlan planForRecords:@[
            WQMRecord(WQMOperationKindCleanCache, WQMOperationStatusSuccess, @"com.example.social"),
            WQMRecord(WQMOperationKindCleanCache, WQMOperationStatusSuccess, @"com.apple.mobilesafari"),
            WQMRecord(WQMOperationKindCleanCache, WQMOperationStatusSuccess, @"com.example.social"),
        ]];
        WQMAssert(merged.bundleIdentifiers.count == 2, @"merged plan dedupes bundle ids");
        WQMAssert([merged.bundleIdentifiers.firstObject isEqualToString:@"com.example.social"],
                  @"merged plan keeps record order");
        WQMAssert([merged affectsAppWithBundleIdentifier:@"com.apple.mobilesafari"],
                  @"merged plan covers every app");
        WQMAssert(![merged affectsAppWithBundleIdentifier:@"com.example.other"],
                  @"merged plan leaves other apps alone");

        // 空数组：没有变化。
        WQMDataRefreshPlan *empty = [WQMDataRefreshPlan planForRecords:@[]];
        WQMAssert(empty.scope == WQMDataRefreshScopeNone, @"no records means no refresh");
        WQMAssert(!empty.requiresFullReload, @"no records is not a full reload");
    }

    if (gFailures) {
        fprintf(stderr, "%lu data refresh test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM data refresh tests passed\n");
    return 0;
}
