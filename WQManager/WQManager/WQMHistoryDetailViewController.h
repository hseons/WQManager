//
//  WQMHistoryDetailViewController.h
//  WQManager
//
//  记录详情页：把一条「只剩文字」的操作记录变成还能继续做事的入口。
//
//  动作推导刻意写成不依赖 UIKit 的纯函数：给定记录本身、以及两份备份现在还在不在，
//  就能算出这一页应该出现哪些动作、哪个是主操作。这样单测可以直接断言结果，
//  不用把整页塞进模拟器里点。
//

#import <Foundation/Foundation.h>
#import <TargetConditionals.h>
#import "WQMOperationStore.h"

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

NS_ASSUME_NONNULL_BEGIN

/// 详情页「可以继续做的事」里的一种动作。顺序即优先级，第一个是主操作。
typedef NS_ENUM(NSInteger, WQMHistoryDetailAction) {
    WQMHistoryDetailActionViewBackup = 0,    // 查看这份备份（进恢复工作台）
    WQMHistoryDetailActionExportBackup,      // 导出这份备份
    WQMHistoryDetailActionViewSafetyBackup,  // 查看恢复前的安全备份
    WQMHistoryDetailActionOpenApp,           // 打开这个 App（空间透镜）
    WQMHistoryDetailActionOpenTrash,         // 查看这批文件（回收站）
    WQMHistoryDetailActionOpenFiles,         // 查看这个 App 的文件
    WQMHistoryDetailActionOpenCleaner,       // 查看这个 App 的缓存
    WQMHistoryDetailActionReviewFailure,     // 查看失败对象（备份或 App）
    WQMHistoryDetailActionCopyError,         // 复制错误信息
    WQMHistoryDetailActionOpenAccess,        // 打开访问能力
};

/// 失败信息是不是在说「没拿到访问能力」。是的话详情页额外给一个访问能力入口。
NS_INLINE BOOL WQMHistoryDetailErrorMentionsAccess(NSString * _Nullable errorMessage)
{
    if (!errorMessage.length) return NO;
    for (NSString *word in @[@"访问", @"权限", @"受限"]) {
        if ([errorMessage rangeOfString:word].location != NSNotFound) return YES;
    }
    NSString *lowercase = errorMessage.lowercaseString;
    for (NSString *word in @[@"access", @"permission", @"denied", @"restricted"]) {
        if ([lowercase rangeOfString:word].location != NSNotFound) return YES;
    }
    return NO;
}

/// 推导动作列表（含回收站会话存活状态）。`backupAvailable` / `safetyBackupAvailable` 由调用方用
/// WQMBackupStore 的清单检查算出来；`trashAvailable` 表示记录关联的回收站会话是否仍有未清空文件。
/// 返回空数组表示这一类记录没有可继续做的事，页面上整块隐藏。
NS_INLINE NSArray<NSNumber *> *WQMHistoryDetailActionsForRecordWithTrash(WQMOperationRecord * _Nullable record,
                                                                         BOOL backupAvailable,
                                                                         BOOL safetyBackupAvailable,
                                                                         BOOL trashAvailable)
{
    if (!record) return @[];
    NSMutableArray<NSNumber *> *actions = [NSMutableArray array];

    BOOL failed = record.status == WQMOperationStatusFailure ||
                  record.status == WQMOperationStatusInterrupted ||
                  record.status == WQMOperationStatusRolledBack;
    if (failed) {
        BOOL backupUsable = record.backupPath.length > 0 && backupAvailable;
        BOOL safetyUsable = record.safetyBackupPath.length > 0 && safetyBackupAvailable;
        BOOL hasApp = record.bundleIdentifier.length > 0;
        if (backupUsable || safetyUsable) {
            [actions addObject:@(WQMHistoryDetailActionReviewFailure)];
        } else if (hasApp) {
            [actions addObject:@(WQMHistoryDetailActionReviewFailure)];
        } else if (record.errorMessage.length) {
            // 连对象都找不到时，唯一有意义的是把错误原文交给用户。
            [actions addObject:@(WQMHistoryDetailActionCopyError)];
        }
        if (record.trashSessionPaths.count > 0 && trashAvailable) {
            [actions addObject:@(WQMHistoryDetailActionOpenTrash)];
        }
        if (record.errorMessage.length &&
            ![actions containsObject:@(WQMHistoryDetailActionCopyError)]) {
            [actions addObject:@(WQMHistoryDetailActionCopyError)];
        }
        if (hasApp && WQMHistoryDetailErrorMentionsAccess(record.errorMessage)) {
            [actions addObject:@(WQMHistoryDetailActionOpenAccess)];
        }
        return actions;
    }

    // 被用户取消但已产生回收站替换会话：仍允许用户从详情直达回收站查看旧文件。
    if (record.status == WQMOperationStatusCancelled) {
        if (record.trashSessionPaths.count > 0 && trashAvailable) {
            [actions addObject:@(WQMHistoryDetailActionOpenTrash)];
        }
        return actions;
    }

    // 还在跑：没有稳定的结果对象可指向，等状态落定再说。
    if (record.status != WQMOperationStatusSuccess) return actions;

    switch (record.kind) {
        case WQMOperationKindBackup:
        case WQMOperationKindSafetyBackup:
        case WQMOperationKindImport:
            if (record.backupPath.length > 0 && backupAvailable) {
                [actions addObject:@(WQMHistoryDetailActionViewBackup)];
                [actions addObject:@(WQMHistoryDetailActionExportBackup)];
            }
            break;
        case WQMOperationKindRestore:
        case WQMOperationKindRollback:
        case WQMOperationKindRecovery:
            if (record.safetyBackupPath.length > 0 && safetyBackupAvailable) {
                [actions addObject:@(WQMHistoryDetailActionViewSafetyBackup)];
            }
            [actions addObject:@(WQMHistoryDetailActionOpenApp)];
            break;
        case WQMOperationKindDeleteFiles:
            if (record.trashSessionPaths.count == 0 || trashAvailable) {
                [actions addObject:@(WQMHistoryDetailActionOpenTrash)];
            }
            break;
        case WQMOperationKindRestoreFiles:
            [actions addObject:@(WQMHistoryDetailActionOpenFiles)];
            break;
        case WQMOperationKindMoveFiles:
        case WQMOperationKindCopyFiles:
            [actions addObject:@(WQMHistoryDetailActionOpenFiles)];
            if (record.trashSessionPaths.count > 0 && trashAvailable) {
                [actions addObject:@(WQMHistoryDetailActionOpenTrash)];
            }
            break;
        case WQMOperationKindCleanCache:
            [actions addObject:@(WQMHistoryDetailActionOpenCleaner)];
            break;
        case WQMOperationKindExport:
        case WQMOperationKindDeleteBackup:
        case WQMOperationKindCrash:
            // 导出/删备份结束后没有可以接着操作的对象；崩溃记录只在失败时有「复制」。
            break;
    }
    return actions;
}

/// 兼容旧签名的动作推导（默认认为关联回收站会话可用）。
NS_INLINE NSArray<NSNumber *> *WQMHistoryDetailActionsForRecord(WQMOperationRecord * _Nullable record,
                                                               BOOL backupAvailable,
                                                               BOOL safetyBackupAvailable)
{
    return WQMHistoryDetailActionsForRecordWithTrash(record, backupAvailable, safetyBackupAvailable, YES);
}

/// 备份类记录成功、但备份目录已经不在：页面上要明确写「备份已删除」，
/// 而不是给一个点下去只会弹错的入口。
NS_INLINE BOOL WQMHistoryDetailBackupIsGone(WQMOperationRecord * _Nullable record, BOOL backupAvailable)
{
    if (!record || record.status != WQMOperationStatusSuccess) return NO;
    BOOL backupKind = record.kind == WQMOperationKindBackup ||
                      record.kind == WQMOperationKindSafetyBackup ||
                      record.kind == WQMOperationKindImport;
    return backupKind && record.backupPath.length > 0 && !backupAvailable;
}

/// 恢复类记录成功、但恢复前的安全备份已经不在。
NS_INLINE BOOL WQMHistoryDetailSafetyBackupIsGone(WQMOperationRecord * _Nullable record, BOOL safetyBackupAvailable)
{
    if (!record || record.status != WQMOperationStatusSuccess) return NO;
    BOOL restoreKind = record.kind == WQMOperationKindRestore ||
                       record.kind == WQMOperationKindRollback ||
                       record.kind == WQMOperationKindRecovery;
    return restoreKind && record.safetyBackupPath.length > 0 && !safetyBackupAvailable;
}

/// 记录关联的回收站会话已全部清空或还原。
NS_INLINE BOOL WQMHistoryDetailTrashIsGone(WQMOperationRecord * _Nullable record, BOOL trashAvailable)
{
    if (!record || record.status == WQMOperationStatusRunning) return NO;
    return record.trashSessionPaths.count > 0 && !trashAvailable;
}

#if TARGET_OS_IPHONE

/// 记录详情页。布局与工程其他页一致：inset grouped 表 + 主题色，
/// 顶部状态卡、摘要、位置、可继续做的事四块。
@interface WQMHistoryDetailViewController : UITableViewController

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithOperation:(WQMOperationRecord *)record;

@end

#endif

NS_ASSUME_NONNULL_END
