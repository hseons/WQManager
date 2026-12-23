//
//  WQMHistoryDetailTests.m
//  WQManager tests
//
//  记录详情页的动作推导是纯函数（见 WQMHistoryDetailViewController.h），
//  这里只测「给定记录 + 两份备份现在还在不在 → 应该出现哪些动作」，
//  不碰 UIKit，也不需要模拟器。
//

#import <Foundation/Foundation.h>
#import "WQMHistoryDetailViewController.h"
#import "WQMOperationStore.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static WQMOperationRecord *WQMMakeRecord(WQMOperationKind kind, WQMOperationStatus status)
{
    WQMOperationRecord *record = [WQMOperationRecord new];
    record.identifier = [[NSUUID UUID] UUIDString];
    record.kind = kind;
    record.status = status;
    record.appName = @"社交";
    record.bundleIdentifier = @"com.example.social";
    record.startedAt = [NSDate dateWithTimeIntervalSince1970:1765000000];
    record.finishedAt = [record.startedAt dateByAddingTimeInterval:42];
    return record;
}

/// 按顺序比较，动作列表的顺序就是界面上的优先级。
static BOOL WQMEqualsActions(NSArray<NSNumber *> *actual, NSArray<NSNumber *> *expected)
{
    if (actual.count != expected.count) return NO;
    for (NSUInteger i = 0; i < actual.count; i++) {
        if (actual[i].integerValue != expected[i].integerValue) return NO;
    }
    return YES;
}

static NSString *WQMDescribeActions(NSArray<NSNumber *> *actions)
{
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSNumber *number in actions) {
        switch ((WQMHistoryDetailAction)number.integerValue) {
            case WQMHistoryDetailActionViewBackup: [names addObject:@"查看备份"]; break;
            case WQMHistoryDetailActionExportBackup: [names addObject:@"导出"]; break;
            case WQMHistoryDetailActionViewSafetyBackup: [names addObject:@"查看安全备份"]; break;
            case WQMHistoryDetailActionOpenApp: [names addObject:@"打开 App"]; break;
            case WQMHistoryDetailActionOpenTrash: [names addObject:@"回收站"]; break;
            case WQMHistoryDetailActionOpenFiles: [names addObject:@"文件"]; break;
            case WQMHistoryDetailActionOpenCleaner: [names addObject:@"缓存"]; break;
            case WQMHistoryDetailActionReviewFailure: [names addObject:@"查看失败对象"]; break;
            case WQMHistoryDetailActionCopyError: [names addObject:@"复制错误"]; break;
            case WQMHistoryDetailActionOpenAccess: [names addObject:@"访问能力"]; break;
        }
    }
    return [names componentsJoinedByString:@"/"];
}

static void WQMAssertActions(WQMOperationRecord *record,
                             BOOL backupAvailable,
                             BOOL safetyAvailable,
                             NSArray<NSNumber *> *expected,
                             NSString *label)
{
    NSArray<NSNumber *> *actual = WQMHistoryDetailActionsForRecord(record, backupAvailable, safetyAvailable);
    WQMAssert(WQMEqualsActions(actual, expected),
              [NSString stringWithFormat:@"%@: 期望 [%@]，实际 [%@]",
               label, WQMDescribeActions(expected), WQMDescribeActions(actual)]);
}

int main(void)
{
    @autoreleasepool {
        // 1. 备份成功、备份还在：主操作是查看，其次导出。
        WQMOperationRecord *backup = WQMMakeRecord(WQMOperationKindBackup, WQMOperationStatusSuccess);
        backup.backupPath = @"/var/mobile/Backups/chat-1";
        backup.bytes = 1024 * 1024;
        WQMAssertActions(backup, YES, NO,
                         @[@(WQMHistoryDetailActionViewBackup), @(WQMHistoryDetailActionExportBackup)],
                         @"备份成功且备份在");
        WQMAssert(!WQMHistoryDetailBackupIsGone(backup, YES), @"备份还在时不应提示已删除");

        // 2. 备份成功但备份已被删：一个可点入口都不给，只留「备份已删除」。
        WQMAssertActions(backup, NO, NO, @[], @"备份成功但备份已删");
        WQMAssert(WQMHistoryDetailBackupIsGone(backup, NO), @"备份不在时必须标记为已删除");
        // 记录里压根没有路径（例如快速备份没写路径）也不算「已删除」，避免误报。
        WQMOperationRecord *noPath = WQMMakeRecord(WQMOperationKindBackup, WQMOperationStatusSuccess);
        WQMAssertActions(noPath, NO, NO, @[], @"备份成功但没有路径");
        WQMAssert(!WQMHistoryDetailBackupIsGone(noPath, NO), @"没有路径时不该说备份已删除");

        // 3. 恢复成功：先看恢复前的安全备份，再打开 App。
        WQMOperationRecord *restore = WQMMakeRecord(WQMOperationKindRestore, WQMOperationStatusSuccess);
        restore.safetyBackupPath = @"/var/mobile/Backups/chat-safety";
        WQMAssertActions(restore, NO, YES,
                         @[@(WQMHistoryDetailActionViewSafetyBackup), @(WQMHistoryDetailActionOpenApp)],
                         @"恢复成功且安全备份在");
        WQMAssert(!WQMHistoryDetailSafetyBackupIsGone(restore, YES), @"安全备份在时不应提示已删除");
        // 安全备份没了：仍然能打开 App，但要明确写「安全备份已删除」。
        WQMAssertActions(restore, NO, NO, @[@(WQMHistoryDetailActionOpenApp)], @"恢复成功但安全备份已删");
        WQMAssert(WQMHistoryDetailSafetyBackupIsGone(restore, NO), @"安全备份不在时必须标记为已删除");

        // 回滚和恢复走同一套。
        WQMOperationRecord *rollback = WQMMakeRecord(WQMOperationKindRollback, WQMOperationStatusSuccess);
        rollback.safetyBackupPath = restore.safetyBackupPath;
        WQMAssertActions(rollback, NO, YES,
                         @[@(WQMHistoryDetailActionViewSafetyBackup), @(WQMHistoryDetailActionOpenApp)],
                         @"回滚成功");

        // 4. 删除文件成功：有回收站会话且存活时指向回收站；清空后隐藏失效入口并提示已清空。
        WQMOperationRecord *deleted = WQMMakeRecord(WQMOperationKindDeleteFiles, WQMOperationStatusSuccess);
        WQMAssertActions(deleted, NO, NO, @[@(WQMHistoryDetailActionOpenTrash)], @"删除文件成功");
        deleted.trashSessionPaths = @[@"/Trash/session-a"];
        WQMAssert(WQMEqualsActions(WQMHistoryDetailActionsForRecordWithTrash(deleted, NO, NO, YES),
                                   @[@(WQMHistoryDetailActionOpenTrash)]), @"删除文件且回收站仍在时可打开回收站");
        WQMAssert(!WQMHistoryDetailTrashIsGone(deleted, YES), @"回收站仍在时不应提示已清空");
        WQMAssert(WQMEqualsActions(WQMHistoryDetailActionsForRecordWithTrash(deleted, NO, NO, NO), @[]),
                  @"删除文件且回收站已清空时不再给失效入口");
        WQMAssert(WQMHistoryDetailTrashIsGone(deleted, NO), @"回收站已清空时必须提示已清空");

        // 4b. 移动/复制产生多层替换回收站会话：与安全备份独立，存活时提供回收站入口，清空后保留打开文件入口。
        WQMOperationRecord *moveReplaced = WQMMakeRecord(WQMOperationKindMoveFiles, WQMOperationStatusSuccess);
        moveReplaced.trashSessionPaths = @[@"/Trash/session-1", @"/Trash/session-2"];
        WQMAssert(WQMEqualsActions(WQMHistoryDetailActionsForRecordWithTrash(moveReplaced, NO, NO, YES),
                                   @[@(WQMHistoryDetailActionOpenFiles), @(WQMHistoryDetailActionOpenTrash)]),
                  @"移动替换产生回收站会话且存活时同时给打开文件和查看回收站");
        WQMAssert(WQMEqualsActions(WQMHistoryDetailActionsForRecordWithTrash(moveReplaced, NO, NO, NO),
                                   @[@(WQMHistoryDetailActionOpenFiles)]),
                  @"移动替换回收站清空后仍可打开文件");
        WQMAssert(WQMHistoryDetailTrashIsGone(moveReplaced, NO), @"移动替换回收站清空后应提示已清空");
        WQMAssert(!WQMHistoryDetailSafetyBackupIsGone(moveReplaced, NO), @"移动替换记录绝不应误报安全备份已删除");

        // 取消但已产生替换会话：仍允许直达回收站查看旧文件。
        WQMOperationRecord *cancelledMove = WQMMakeRecord(WQMOperationKindCopyFiles, WQMOperationStatusCancelled);
        cancelledMove.trashSessionPaths = @[@"/Trash/session-partial"];
        WQMAssert(WQMEqualsActions(WQMHistoryDetailActionsForRecordWithTrash(cancelledMove, NO, NO, YES),
                                   @[@(WQMHistoryDetailActionOpenTrash)]),
                  @"取消但已替换过项目时允许直达回收站");

        // 5. 失败记录：有备份就先看失败时留下的备份，并且永远能复制错误原文。
        WQMOperationRecord *failure = WQMMakeRecord(WQMOperationKindRestore, WQMOperationStatusFailure);
        failure.backupPath = @"/var/mobile/Backups/chat-2";
        failure.errorMessage = @"无法读取备份清单：文件不存在";
        WQMAssertActions(failure, YES, NO,
                         @[@(WQMHistoryDetailActionReviewFailure), @(WQMHistoryDetailActionCopyError)],
                         @"失败且备份在");
        // 备份没了，但知道是哪个 App：仍然能去看那个 App。
        WQMAssertActions(failure, NO, NO,
                         @[@(WQMHistoryDetailActionReviewFailure), @(WQMHistoryDetailActionCopyError)],
                         @"失败但只有 App");
        // 既没备份也没有 App：只剩复制错误。
        WQMOperationRecord *orphan = WQMMakeRecord(WQMOperationKindImport, WQMOperationStatusFailure);
        orphan.bundleIdentifier = @"";  // 空 bundleIdentifier 时页面也不能崩
        orphan.errorMessage = @"备份包格式不对";
        WQMAssertActions(orphan, NO, NO, @[@(WQMHistoryDetailActionCopyError)], @"失败且无对象");
        // 连错误原文都没有：整块隐藏。
        WQMOperationRecord *bare = WQMMakeRecord(WQMOperationKindImport, WQMOperationStatusFailure);
        bare.bundleIdentifier = @"";
        WQMAssertActions(bare, NO, NO, @[], @"失败且无任何线索");

        // 权限类错误额外给访问能力入口，且排在复制错误之前。
        WQMOperationRecord *denied = WQMMakeRecord(WQMOperationKindBackup, WQMOperationStatusFailure);
        denied.errorMessage = @"没有访问权限：无法读取 App 容器";
        WQMAssertActions(denied, NO, NO,
                         @[@(WQMHistoryDetailActionReviewFailure),
                           @(WQMHistoryDetailActionCopyError),
                           @(WQMHistoryDetailActionOpenAccess)],
                         @"失败且提示权限");
        WQMAssert(WQMHistoryDetailErrorMentionsAccess(denied.errorMessage), @"中文权限关键词要能识别");
        WQMAssert(WQMHistoryDetailErrorMentionsAccess(@"Permission denied by sandbox"),
                  @"英文关键词要能识别");
        WQMAssert(!WQMHistoryDetailErrorMentionsAccess(@"磁盘空间不足"), @"无关错误不应命中");

        // 中断、已回滚按失败处理。
        WQMOperationRecord *interrupted = WQMMakeRecord(WQMOperationKindBackup, WQMOperationStatusInterrupted);
        WQMAssertActions(interrupted, NO, NO, @[@(WQMHistoryDetailActionReviewFailure)],
                         @"中断且只有 App");

        // 6. 导出记录没有可继续做的事，整块隐藏。
        WQMOperationRecord *exported = WQMMakeRecord(WQMOperationKindExport, WQMOperationStatusSuccess);
        exported.message = @"备份包已生成";
        WQMAssertActions(exported, YES, YES, @[], @"导出成功无动作");
        WQMOperationRecord *deleteBackup = WQMMakeRecord(WQMOperationKindDeleteBackup,
                                                         WQMOperationStatusSuccess);
        WQMAssertActions(deleteBackup, NO, NO, @[], @"删除备份成功无动作");

        // 进行中 / 已取消：结果还没落定或没有结果对象，等状态变了再给按钮。
        WQMOperationRecord *running = WQMMakeRecord(WQMOperationKindBackup, WQMOperationStatusRunning);
        running.backupPath = @"/var/mobile/Backups/chat-3";
        WQMAssertActions(running, YES, NO, @[], @"进行中不给动作");
        WQMOperationRecord *cancelled = WQMMakeRecord(WQMOperationKindDeleteFiles, WQMOperationStatusCancelled);
        WQMAssertActions(cancelled, NO, NO, @[], @"已取消不给动作");

        // 其余两种成功的记录也各有去处。
        WQMOperationRecord *restoredFiles = WQMMakeRecord(WQMOperationKindRestoreFiles,
                                                          WQMOperationStatusSuccess);
        WQMAssertActions(restoredFiles, NO, NO, @[@(WQMHistoryDetailActionOpenFiles)], @"恢复文件成功");
        WQMOperationRecord *cleaned = WQMMakeRecord(WQMOperationKindCleanCache, WQMOperationStatusSuccess);
        WQMAssertActions(cleaned, NO, NO, @[@(WQMHistoryDetailActionOpenCleaner)], @"清理缓存成功");
        // 导入成功和备份成功一样，只是「查看这份备份」。
        WQMOperationRecord *imported = WQMMakeRecord(WQMOperationKindImport, WQMOperationStatusSuccess);
        imported.backupPath = @"/var/mobile/Backups/chat-4";
        WQMAssertActions(imported, YES, NO,
                         @[@(WQMHistoryDetailActionViewBackup), @(WQMHistoryDetailActionExportBackup)],
                         @"导入成功");

        // nil 记录不应崩，也不该给出动作。
        WQMAssert(WQMHistoryDetailActionsForRecord(nil, YES, YES).count == 0, @"nil 记录应返回空动作");
        WQMAssert(!WQMHistoryDetailBackupIsGone(nil, NO), @"nil 记录的已删除判断应为 NO");
        WQMAssert(!WQMHistoryDetailSafetyBackupIsGone(nil, NO), @"nil 记录的安全备份判断应为 NO");
    }

    if (gFailures) {
        fprintf(stderr, "%lu history detail assertion(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQMHistoryDetailTests passed\n");
    return 0;
}
