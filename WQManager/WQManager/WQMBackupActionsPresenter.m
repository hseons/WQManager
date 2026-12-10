#import "WQMBackupFlowViewController.h"
#import "WQMEncryptedBackupReader.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeyStore.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMAlertPresenter.h"
#import "WQMAppLocator.h"
#import "WQMAppModel.h"
#import "WQMAppPickerViewController.h"
#import "WQMBackupSelectionViewController.h"
#import "WQMBackupService.h"
#import "WQMNextSteps.h"
#import "WQMRestoreConfirmationPresenter.h"
#import "WQAccess.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupCapability.h"
#import "WQMBackupDetailViewController.h"
#import "WQMBackupListCells.h"
#import "WQMBackupStore.h"
#import "WQMFilesViewController.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMRestoreService.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import "WQMTwoStepConfirmation.h"
#import "WQMWiFiShareViewController.h"
#import "WQMSealedPackage.h"

@implementation WQMBackupActionsPresenter {
    __weak UIViewController *_host;
    WQMBackupArchiveService *_archiveService;
    NSProgress *_packingMigration;
    WQMRestoreConfirmationPresenter *_restorePresenter;
    WQScanCancellation *_locateCancellation;
}

/// Failures whose state could not be written this session: the list must not
/// keep showing an older pass for them.
static NSMutableDictionary<NSString *, NSDate *> *WQMUnsavedVerificationFailures(void)
{
    static NSMutableDictionary *failures;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ failures = [NSMutableDictionary new]; });
    return failures;
}

NSDictionary<NSString *, NSArray *> *WQMBackupVerificationStates(NSArray<WQMBackupRecord *> *backups)
{
    NSDictionary *unsaved;
    @synchronized (WQMUnsavedVerificationFailures()) { unsaved = [WQMUnsavedVerificationFailures() copy]; }
    NSMutableDictionary<NSString *, NSArray *> *states = [NSMutableDictionary new];
    for (WQMBackupRecord *backup in backups) {
        if (!backup.path.length) continue;
        NSDate *failed = unsaved[backup.path] ?: [WQMBackupStore contentVerificationFailedAtForPath:backup.path];
        NSDate *verified = failed ? nil : [WQMBackupStore contentVerifiedAtForPath:backup.path];
        if (!failed && !verified) continue;
        states[backup.path] = @[verified ?: (id)NSNull.null, failed ?: (id)NSNull.null];
    }
    return states;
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

- (void)openDetailForBackup:(WQMBackupRecord *)backup versions:(NSArray<WQMBackupRecord *> *)versions
{
    UIViewController *host = _host;
    if (!host.navigationController) return;
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    [host.navigationController pushViewController:[[WQMBackupDetailViewController alloc] initWithBackup:backup versions:versions]
                                         animated:YES];
}

#pragma mark Restore from the Backups tab

- (void)openWorkbenchForBackups:(NSArray<WQMBackupRecord *> *)versions
{
    WQMBackupRecord *backup = versions.firstObject;
    if (!_host || !backup) return;
    [_locateCancellation cancel];
    WQScanCancellation *token = [WQScanCancellation new];
    _locateCancellation = token;
    BOOL bannerShown = [WQMLongOperationBanner
        tryStartOperationWithTitle:WQML(@"RESTORE_LOCATE_TITLE", @"正在查找 App")
                            status:backup.displayName
                     cancelHandler:^{ [token cancel]; }];
    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:backup.bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel *_Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_locateCancellation != token || token.isCancelled) return;
        self->_locateCancellation = nil;
        void (^push)(void) = ^{
            UIViewController *host = self->_host;
            if (!host || host.navigationController.topViewController != host || !host.viewIfLoaded.window) return;
            WQMRestoreWorkbenchViewController *workbench = app
                ? [[WQMRestoreWorkbenchViewController alloc] initWithBackups:versions targetApp:app
                                                                    restore:^(WQMBackupRecord *selected) {
                      [weakSelf beginRestoreForBackup:selected app:app];
                  }]
                // No writable app on the device: the contents can still be read, and the page says why it cannot restore.
                : [[WQMRestoreWorkbenchViewController alloc] initWithBackups:versions targetApp:nil restore:nil];
            [host.navigationController pushViewController:workbench animated:YES];
        };
        if (bannerShown) [WQMLongOperationBanner.shared hideWithCompletion:push];
        else push();
    }];
}

- (void)beginRestoreForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app
{
    // The same two confirmations as a restore started from the Apps tab.
    _restorePresenter = [[WQMRestoreConfirmationPresenter alloc]
        initWithNavigationController:_host.navigationController];
    __weak typeof(self) weakSelf = self;
    [_restorePresenter beginForBackup:backup app:app completion:^(BOOL restored) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self notifyChange];
        if (restored) [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    }];
}

#pragma mark Content check

- (void)verifyContentForBackup:(WQMBackupRecord *)backup
{
    if (!backup.path.length) return;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_VERIFY_TITLE", @"正在校验备份内容")
                                                  status:WQML(@"IMPORT_VERIFYING", @"校验备份包…")
                                           cancelHandler:nil]) return;
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    __weak typeof(self) weakSelf = self;
    [WQMRestoreService inspectBackup:backup targetApp:nil
                          completion:^(BOOL verified, __unused NSDictionary<NSString *, NSNumber *> *impacts,
                                       NSString *_Nullable message) {
        // Writing the state touches the file system.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSError *error = nil;
            BOOL saved = verified
                ? [WQMBackupStore recordContentVerifiedForPath:backup.path error:&error]
                : [WQMBackupStore recordContentVerificationFailedForPath:backup.path error:&error];
            @synchronized (WQMUnsavedVerificationFailures()) {
                // A failure that could not be saved must still hide the older pass this session.
                if (!verified && !saved) WQMUnsavedVerificationFailures()[backup.path] = NSDate.date;
                else if (saved) [WQMUnsavedVerificationFailures() removeObjectForKey:backup.path];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [banner hideWithCompletion:^{
                    __strong typeof(weakSelf) self = weakSelf;
                    [self notifyChange];
                    if (!verified) {
                        NSString *failure = message ?: WQML(@"BACKUP_VERIFY_FAILED_MESSAGE",
                                                            @"备份内容与清单不一致，请重新备份或导入。");
                        if (!saved) failure = [failure stringByAppendingFormat:@"\n\n%@",
                            WQML(@"BACKUP_VERIFY_FAILURE_SAVE_FAILED", @"未能保存本次校验失败状态，请勿依据旧的通过时间判断备份有效。")];
                        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_VERIFY_FAILED_TITLE", @"内容校验未通过")
                                                         message:failure];
                        return;
                    }
                    if (!saved) {
                        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_VERIFY_SAVE_FAILED", @"校验通过，但没能记下时间")
                                                         message:error.localizedDescription];
                        return;
                    }
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                    [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_VERIFY_PASSED_TITLE", @"内容校验通过")
                                                     message:WQML(@"BACKUP_VERIFY_PASSED_MESSAGE",
                                                                  @"备份内容与清单一致，校验时间已记录。")];
                }];
            });
        });
    }];
}

#pragma mark New backups

- (void)presentNewBackupPicker
{
    UIViewController *host = _host;
    if (!host || host.presentedViewController) return;
    __weak typeof(self) weakSelf = self;
    WQMAppPickerViewController *picker = [[WQMAppPickerViewController alloc]
        initWithCompletion:^(WQMAppModel *_Nullable app) {
            if (app) [weakSelf beginBackupFlowForApp:app];
        }];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:picker];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    [host presentViewController:navigation animated:YES completion:nil];
}

- (void)backupCurrentDataForBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    // A backup only records a bundle identifier: find the container on the device before writing.
    if (!bundleIdentifier.length || _locateCancellation) return;
    WQScanCancellation *token = [WQScanCancellation new];
    _locateCancellation = token;
    BOOL bannerShown = [WQMLongOperationBanner
        tryStartOperationWithTitle:WQML(@"BACKUP_LOCATE_APP", @"正在查找 App")
                            status:displayName ?: bundleIdentifier
                     cancelHandler:^{ [token cancel]; }];
    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel *_Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_locateCancellation != token || token.isCancelled) return;
        self->_locateCancellation = nil;
        void (^next)(void) = ^{
            if (!app) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_APP_MISSING_TITLE", @"这个 App 已不在设备上")
                                                 message:WQML(@"BACKUP_APP_MISSING_MESSAGE",
                                                              @"可能是被卸载或容器发生了变化。可在应用页刷新列表，或改为导入已有备份。")];
                return;
            }
            [self beginBackupFlowForApp:app];
        };
        if (bannerShown) [WQMLongOperationBanner.shared hideWithCompletion:next];
        else next();
    }];
}

- (void)beginBackupFlowForApp:(WQMAppModel *)app
{
    UIViewController *host = _host;
    // The picker pops itself before calling back; only go on while the host is on top,
    // so a confirmation never appears over another screen.
    if (!host || host.navigationController.topViewController != host) return;
    __weak typeof(self) weakSelf = self;
    WQMBackupSelectionViewController *selection = [[WQMBackupSelectionViewController alloc]
        initWithApp:app completion:^(WQMBackupScopeDescriptor *descriptor) {
            if (descriptor) [weakSelf confirmBackupForApp:app scope:descriptor];
        }];
    [host.navigationController pushViewController:selection animated:YES];
}

- (void)confirmBackupForApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope
{
    // Closing the app, choosing encryption, progress and the result, in one sheet.
    WQMBackupFlowViewController *flow = [[WQMBackupFlowViewController alloc] initWithApp:app scope:scope];
    __weak typeof(self) weakSelf = self;
    flow.finishHandler = ^(WQMBackupRecord *backup) {
        if (backup) [weakSelf notifyChange];
    };
    flow.viewBackupHandler = ^(WQMBackupRecord *backup) {
        __strong typeof(weakSelf) self = weakSelf;
        UIViewController *host = self ? self->_host : nil;
        // Only while the page that started the backup is on top: never over another screen.
        if (!host || host.navigationController.topViewController != host) return;
        [self openDetailForBackup:backup versions:@[backup]];
    };
    [WQMAlertPresenter presentViewController:flow animated:YES completion:nil];
}

- (void)presentImportNextStepsForBackup:(WQMBackupRecord *)backup
{
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [WQMNextSteps
        alertWithTitle:WQML(@"IMPORT_COMPLETE_TITLE", @"导入完成")
               message:[NSString stringWithFormat:@"%@ · %@", backup.displayName, backup.scopeName]
          primaryTitle:WQML(@"RESTORE_ENTER_WORKBENCH", @"进入恢复工作台")
        // An import may come from another device: the workbench looks the app up
        // and stays read-only when this device does not have it.
        primaryHandler:^{ [weakSelf openWorkbenchForBackups:@[backup]]; }
      secondaryTitle:WQML(@"EXPORT_BACKUP", @"导出备份包")
    secondaryHandler:^{ [weakSelf exportBackup:backup]; }];
    [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

#pragma mark Wi‑Fi transfer

- (void)shareMigrationForBackup:(WQMBackupRecord *)backup
{
    if (_packingMigration) return;
    if (!backup.encrypted) {
        [self packMigrationForBackup:backup deviceKey:nil];
        return;
    }
    // An encrypted backup leaves with its key wrapped for the transfer key: opened here first,
    // verified once when verification is on.
    [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_SEND", @"发送加密的备份")
                                       completion:^(BOOL allowed, NSError *error) {
        if (!allowed) {
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
            return;
        }
        NSError *keyError = nil;
        NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&keyError];
        [WQMKeyAuthenticator endOperation];
        if (!key) {
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") message:[WQMEncryptedBackupReader messageForError:keyError]];
            return;
        }
        [self packMigrationForBackup:backup deviceKey:key];
        [key resetBytesInRange:NSMakeRange(0, key.length)];
    }];
}

- (void)packMigrationForBackup:(WQMBackupRecord *)backup deviceKey:(NSData *)deviceKey
{
    __weak typeof(self) weakSelf = self;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"MIGRATION_PACKING", @"正在准备迁移包…")
        status:WQML(@"IMPORT_VERIFYING", @"校验备份包…") cancelHandler:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self) [self->_packingMigration cancel];
        }]) return;
    _packingMigration = [_archiveService prepareSealedMigrationForBackup:backup deviceKey:deviceKey
                                                              completion:^(NSURL *file, NSString *digest, NSData *transferKey, NSError *error) {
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
            if (!file || !digest || !transferKey) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") message:[WQMSealedPackage messageForError:error]];
                return;
            }
            [WQMBackupActionsPresenter presentMigrationScreen:[[WQMWiFiShareViewController alloc] initWithStagedFile:file migrationDigest:digest
                                                                                                         transferKey:transferKey]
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
    // An encrypted backup keeps its note and mark in its encrypted summary: written with the key,
    // so the owner verifies first when verification is on.
    if (backup.encrypted && WQMKeyStore.verificationEnabled && !WQMKeyAuthenticator.operationActive) {
        [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_EDIT", @"修改加密的备份")
                                           completion:^(BOOL allowed, NSError *error) {
            if (!allowed) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
                [self notifyChange];
                return;
            }
            [self saveMetadataForBackup:backup note:note protected:protectedBackup endingVerification:YES];
        }];
        return;
    }
    [self saveMetadataForBackup:backup note:note protected:protectedBackup endingVerification:NO];
}

- (void)saveMetadataForBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup
           endingVerification:(BOOL)endingVerification
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_METADATA_SAVING", @"保存备份信息") status:nil cancelHandler:nil]) {
        if (endingVerification) [WQMKeyAuthenticator endOperation];
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        BOOL saved = backup.encrypted
            ? [WQMEncryptedBackupReader updateBackup:backup note:note protected:protectedBackup error:&error]
            : [WQMBackupStore updateBackup:backup note:note protected:protectedBackup error:&error];
        NSString *message = backup.encrypted ? [WQMEncryptedBackupReader messageForError:error] : error.localizedDescription;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (endingVerification) [WQMKeyAuthenticator endOperation];
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                if (!saved) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_METADATA_FAILED", @"保存失败") message:message];
                [self notifyChange];
            }];
        });
    });
}

#pragma mark Compare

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
        NSString *date = WQMFormatDate(other.createdAt, NSDateFormatterMediumStyle, NSDateFormatterShortStyle);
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
    // The same rule as the greyed row: protection blocks it unless the backup can no longer be opened.
    NSString *reason = WQMBackupCannotDoReason(backup, WQMBackupActionDelete);
    if (reason) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_PROTECTED", @"重要备份已保护") message:reason];
        return;
    }
    NSString *operation = [@"delete-backup:" stringByAppendingString:backup.path];
    WQMTwoStepConfirmation *confirmation = [WQMTwoStepConfirmation new];
    confirmation.host = _host;
    confirmation.scopeTitle = WQML(@"DELETE_BACKUP", @"删除备份");
    confirmation.scopeMessage = [NSString stringWithFormat:
                                 WQML(@"DELETE_BACKUP_MESSAGE",
                                      @"将永久删除 %@ 的 %@ 备份。\n\n删除后无法恢复。"),
                                 backup.displayName, backup.scopeName];
    if (backup.protectedBackup) {
        // Only an encrypted backup whose key is lost gets here while protected: say so.
        confirmation.scopeMessage = [confirmation.scopeMessage stringByAppendingFormat:@"\n\n%@",
            WQML(@"DELETE_BACKUP_PROTECTED_UNOPENABLE", @"这份备份设为了重要备份，但加密密钥已丢失，已经打不开了。")];
    }
    confirmation.continueTitle = WQML(@"CONTINUE", @"继续");
    confirmation.continueStyle = UIAlertActionStyleDestructive;
    confirmation.finalTitle = WQML(@"DELETE_BACKUP_FINAL_TITLE", @"最终确认：删除备份");
    confirmation.finalMessage = WQML(@"DELETE_BACKUP_FINAL_MESSAGE", @"这是第二次确认。备份内容删除后无法恢复。");
    confirmation.finalActionTitle = WQML(@"DELETE_PERMANENTLY", @"永久删除");
    __weak typeof(self) weakSelf = self;
    [confirmation beginForOperation:operation execute:^{ [weakSelf deleteBackupNow:backup]; }];
}

- (void)deleteBackupNow:(WQMBackupRecord *)backup
{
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
    [_archiveService deleteBackup:backup completion:^(BOOL success, NSError *error) {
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
}

@end
