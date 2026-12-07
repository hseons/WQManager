#import "WQMBackupActionsPresenter.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupListCells.h"
#import "WQMBackupStore.h"
#import "WQMFilesViewController.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMRestoreService.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import "WQMWiFiShareViewController.h"

@implementation WQMBackupActionsPresenter {
    __weak UIViewController *_host;
    WQMBackupArchiveService *_archiveService;
    WQMConfirmationGate *_deleteGate;
    NSProgress *_packingMigration;
}

- (instancetype)initWithHost:(UIViewController *)host
{
    self = [super init];
    if (self) {
        _host = host;
        _archiveService = [WQMBackupArchiveService new];
    }
    return self;
}

- (void)dealloc
{
    [_packingMigration cancel];
}

+ (void)presentMigrationScreen:(UIViewController *)screen from:(UIViewController *)host
{
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:screen];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    navigation.preferredContentSize = screen.preferredContentSize;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    [host presentViewController:navigation animated:YES completion:nil];
}

- (void)notifyChange
{
    if (self.changeHandler) self.changeHandler();
}

- (void)presentActionsForBackup:(WQMBackupRecord *)backup
                       versions:(NSArray<WQMBackupRecord *> *)versions
                     sourceView:(UIView *)sourceView
                     sourceRect:(CGRect)sourceRect
{
    UIViewController *host = _host;
    if (!host) return;
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:backup.displayName
                         message:[NSString stringWithFormat:@"%@ · %@", backup.scopeName,
                                  WQMFormatBytes(backup.totalBytes)]
                  preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    __weak UIViewController *weakHost = host;
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"EXPORT_BACKUP", @"导出备份包") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [weakSelf exportBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [weakSelf shareMigrationForBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"VIEW_DETAILS", @"查看详情") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [weakSelf showDetailsForBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_BROWSE", @"浏览备份内容") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakHost.navigationController pushViewController:[[WQMFilesViewController alloc] initWithBackup:backup] animated:YES];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"WORKBENCH_TITLE", @"恢复工作台") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        WQMRestoreWorkbenchViewController *workbench = [[WQMRestoreWorkbenchViewController alloc]
            initWithBackups:versions.count ? versions : @[backup] targetApp:nil restore:nil];
        [weakHost.navigationController pushViewController:workbench animated:YES];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_COMPARE", @"备份对比") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf chooseComparisonForBackup:backup among:versions];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_EDIT_NOTE", @"编辑备注") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [weakSelf editNoteForBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:backup.protectedBackup ? WQML(@"BACKUP_UNPROTECT", @"取消重要备份保护")
                                                                           : WQML(@"BACKUP_PROTECT", @"保护重要备份")
                                              style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf updateMetadataForBackup:backup note:backup.note protected:!backup.protectedBackup];
    }]];
    if (!backup.protectedBackup) {
        [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"DELETE_BACKUP", @"删除备份") style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *action) { [weakSelf confirmDeleteBackup:backup]; }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sourceView;
    sheet.popoverPresentationController.sourceRect = sourceRect;
    [host presentViewController:sheet animated:YES completion:nil];
}

#pragma mark Wi‑Fi transfer

- (void)shareMigrationForBackup:(WQMBackupRecord *)backup
{
    if (_packingMigration) return;
    __weak typeof(self) weakSelf = self;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"MIGRATION_PACKING", @"正在准备迁移包…")
        status:WQML(@"IMPORT_VERIFYING", @"校验备份包…") cancelHandler:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self) [self->_packingMigration cancel];
        }]) return;
    _packingMigration = [_archiveService prepareMigrationForBackup:backup completion:^(NSURL *file, NSString *digest, NSError *error) {
        [WQMLongOperationBanner.shared hideWithCompletion:^{
            __strong typeof(weakSelf) self = weakSelf;
            BOOL cancelled = !self || self->_packingMigration.cancelled;
            if (self) self->_packingMigration = nil;
            UIViewController *host = self ? self->_host : nil;
            if (cancelled || !host || host.navigationController.topViewController != host || !host.viewIfLoaded.window ||
                UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
                if (file) [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
                return;
            }
            if (!file || !digest) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") message:error.localizedDescription];
                return;
            }
            [WQMBackupActionsPresenter presentMigrationScreen:[[WQMWiFiShareViewController alloc] initWithStagedFile:file migrationDigest:digest]
                                                         from:host];
        }];
    }];
}

#pragma mark Note and protection

- (void)editNoteForBackup:(WQMBackupRecord *)backup
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_EDIT_NOTE", @"编辑备注")
        message:WQML(@"BACKUP_NOTE_LIMIT", @"最多 300 字。备注随备份包导出；保护状态也会保留。")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = backup.note;
        field.placeholder = WQML(@"BACKUP_NOTE_PLACEHOLDER", @"例如：更新前、通关存档");
    }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"SAVE", @"保存") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf updateMetadataForBackup:backup note:weakAlert.textFields.firstObject.text ?: @"" protected:backup.protectedBackup];
    }]];
    [_host presentViewController:alert animated:YES completion:nil];
}

- (void)updateMetadataForBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_METADATA_SAVING", @"保存备份信息") status:nil cancelHandler:nil]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        BOOL saved = [WQMBackupStore updateBackup:backup note:note protected:protectedBackup error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                if (!saved) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_METADATA_FAILED", @"保存失败") message:error.localizedDescription];
                [self notifyChange];
            }];
        });
    });
}

#pragma mark Compare and details

- (void)chooseComparisonForBackup:(WQMBackupRecord *)backup among:(NSArray<WQMBackupRecord *> *)versions
{
    NSMutableArray<WQMBackupRecord *> *candidates = [NSMutableArray new];
    for (WQMBackupRecord *other in versions) {
        if ([other.path isEqual:backup.path] || ![other.bundleIdentifier isEqual:backup.bundleIdentifier] ||
            ![other.requestedParts isEqualToArray:backup.requestedParts]) continue;
        [candidates addObject:other];
    }
    UIViewController *host = _host;
    if (!candidates.count) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_COMPARE", @"备份对比")
            message:WQML(@"BACKUP_COMPARE_NEEDS_PAIR", @"需要同一 App、相同目录范围的另一份备份。这样新增和删除才有可比性。")];
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_COMPARE_PICK", @"选择另一份备份")
        message:WQML(@"BACKUP_COMPARE_PICK_HINT", @"列出最近 30 份相同范围的备份。") preferredStyle:UIAlertControllerStyleActionSheet];
    __weak UIViewController *weakHost = host;
    for (WQMBackupRecord *other in [candidates subarrayWithRange:NSMakeRange(0, MIN(candidates.count, 30))]) {
        NSString *date = [NSDateFormatter localizedStringFromDate:other.createdAt dateStyle:NSDateFormatterMediumStyle
                                                        timeStyle:NSDateFormatterShortStyle];
        NSString *name = other.note.length ? [NSString stringWithFormat:@"%@ · %@", other.note, date] : date;
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            BOOL selectedOlder = [backup.createdAt compare:other.createdAt] != NSOrderedDescending;
            [weakHost.navigationController pushViewController:[[WQMFilesViewController alloc]
                initComparingOlder:selectedOlder ? backup : other newer:selectedOlder ? other : backup] animated:YES];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = host.view;
    sheet.popoverPresentationController.sourceRect = host.view.bounds;
    [host presentViewController:sheet animated:YES completion:nil];
}

- (void)showDetailsForBackup:(WQMBackupRecord *)backup
{
    NSString *reason = WQMBackupIsSafety(backup) ? WQML(@"RESTORE_SAFETY_REASON", @"恢复前自动安全备份") : backup.reason;
    NSString *message = [NSString stringWithFormat:
                         WQML(@"BACKUP_DETAILS_MESSAGE",
                              @"Bundle ID: %@\n范围: %@\n原因: %@\n目录: %@\n系统: %@\n\n%@"),
                         backup.bundleIdentifier,
                         backup.scopeName,
                         reason.length ? reason : WQML(@"BACKUP_REASON_USER", @"用户备份"),
                         [backup.parts componentsJoinedByString:@", "],
                         backup.systemVersion,
                         backup.path];
    message = [message stringByAppendingFormat:@"\n\n%@\n%@", backup.note,
               backup.protectedBackup ? WQML(@"BACKUP_PROTECTED", @"重要备份已保护") : @""];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_DETAILS_TITLE", @"备份详情")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"COPY_PATH", @"复制路径") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = backup.path;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLOSE", @"关闭") style:UIAlertActionStyleCancel handler:nil]];
    [_host presentViewController:alert animated:YES completion:nil];
}

#pragma mark Export

- (void)exportBackup:(WQMBackupRecord *)backup
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"EXPORT_PROGRESS_TITLE", @"正在准备导出")
                                                  status:WQML(@"EXPORT_PROGRESS_MESSAGE", @"校验并复制备份包…")
                                           cancelHandler:nil]) return;
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    __weak UIViewController *weakHost = _host;
    [_archiveService prepareExportForBackup:backup completion:^(NSURL *exportURL, NSError *error) {
        [banner hideWithCompletion:^{
            if (!exportURL) {
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:WQML(@"EXPORT_FAILED_TITLE", @"导出失败")
                                     message:error.localizedDescription
                              preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault handler:nil]];
                [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
                return;
            }
            UIActivityViewController *share = [[UIActivityViewController alloc]
                initWithActivityItems:@[exportURL] applicationActivities:nil];
            UIView *anchor = weakHost.view;
            share.popoverPresentationController.sourceView = anchor;
            share.popoverPresentationController.sourceRect = anchor.bounds;
            share.completionWithItemsHandler = ^(UIActivityType __unused type, BOOL __unused completed,
                                                 NSArray *__unused items, NSError *__unused activityError) {
                [NSFileManager.defaultManager removeItemAtURL:exportURL.URLByDeletingLastPathComponent error:nil];
            };
            [WQMAlertPresenter presentViewController:share animated:YES completion:nil];
        }];
    }];
}

#pragma mark Delete

- (void)confirmDeleteBackup:(WQMBackupRecord *)backup
{
    if (backup.protectedBackup) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_PROTECTED", @"重要备份已保护")
                                         message:WQML(@"BACKUP_PROTECTED_DELETE", @"请先取消重要备份保护，再删除这份备份。")];
        return;
    }
    _deleteGate = [WQMConfirmationGate new];
    NSString *operation = [@"delete-backup:" stringByAppendingString:backup.path];
    if (![_deleteGate beginForOperation:operation]) return;
    UIAlertController *scope = [UIAlertController
        alertControllerWithTitle:WQML(@"DELETE_BACKUP", @"删除备份")
                         message:[NSString stringWithFormat:
                                  WQML(@"DELETE_BACKUP_MESSAGE",
                                       @"将永久删除 %@ 的 %@ 备份。\n\n删除后无法恢复。"),
                                  backup.displayName, backup.scopeName]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_deleteGate cancel];
    }]];
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"CONTINUE", @"继续") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_deleteGate acknowledgeScopeForOperation:operation]) return;
        [self showFinalDeleteConfirmation:backup operation:operation];
    }]];
    [_host presentViewController:scope animated:YES completion:nil];
}

- (void)showFinalDeleteConfirmation:(WQMBackupRecord *)backup operation:(NSString *)operation
{
    UIAlertController *final = [UIAlertController
        alertControllerWithTitle:WQML(@"DELETE_BACKUP_FINAL_TITLE", @"最终确认：删除备份")
                         message:WQML(@"DELETE_BACKUP_FINAL_MESSAGE", @"这是第二次确认。备份内容删除后无法恢复。")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [final addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_deleteGate cancel];
    }]];
    [final addAction:[UIAlertAction actionWithTitle:WQML(@"DELETE_PERMANENTLY", @"永久删除") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_deleteGate authorizeExecutionForOperation:operation]) return;
        NSString *standardized = backup.path.stringByStandardizingPath;
        for (NSString *pending in [WQMRestoreService pendingRecoveryBackupPaths]) {
            if ([pending.stringByStandardizingPath isEqualToString:standardized]) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"DELETE_BACKUP_REFERENCED_TITLE", @"无法删除")
                                                 message:WQML(@"DELETE_BACKUP_REFERENCED_MESSAGE",
                                                              @"该备份正被一次未完成的恢复引用，请先完成修复后再删除。")];
                return;
            }
        }
        if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"DELETE_PROGRESS_TITLE", @"正在删除")
                                                      status:nil
                                               cancelHandler:nil]) return;
        [self->_archiveService deleteBackup:backup completion:^(BOOL success, NSError *error) {
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                [self notifyChange];
                UIAlertController *result = [UIAlertController
                    alertControllerWithTitle:success ? WQML(@"DELETED_TITLE", @"已删除") : WQML(@"DELETE_FAILED_TITLE", @"删除失败")
                                     message:error.localizedDescription
                              preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault handler:nil]];
                [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
            }];
        }];
    }]];
    [_host presentViewController:final animated:YES completion:nil];
}

@end
