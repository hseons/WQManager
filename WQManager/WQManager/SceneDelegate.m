//
//  SceneDelegate.m
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import "SceneDelegate.h"
#import "AppDelegate.h"
#import "WQMAlertPresenter.h"
#import "WQAccess.h"
#import "WQMCrashRecorder.h"
#import "WQMOperationStore.h"
#import "WQMKeyStore.h"
#import "WQMEncryptedBackupReader.h"
#import "WQMRecoveryPasswordSheet.h"
#import "WQMExportSheet.h"
#import "WQMImportSheet.h"
#import "WQMBackupQueueViewController.h"
#import "WQMBatchBackupSheet.h"
#import "WQMBackupStorageViewController.h"
#import "WQMBackupEncryptionViewController.h"
#import "WQMKeyResetViewController.h"
#import "WQMKeyChange.h"
#import "WQMConsentStore.h"
#import "WQMLegalViewController.h"
#import "WQMLanguageManager.h"
#import "WQMMainTabBarController.h"
#import "WQMMigrationTransfer.h"
#import "WQMProjectLinks.h"
#import "WQMSharedInbox.h"
#import "WQMTheme.h"
#import "WQMHousekeeping.h"
#import "WQMBackupStorage.h"
#import "WQMStorageMigration.h"
#import "WQMStorageMigrationViewController.h"
#import "WQMBackupFlowViewController.h"
#import "WQMRestoreFlowViewController.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMAppBackupsViewController.h"
#import "WQMAppPickerViewController.h"
#import "WQMBackupDetailViewController.h"
#import "WQMAppModel.h"
#import "WQMStorageViewController.h"
#import "WQMPreferences.h"
#import "WQMRestoreService.h"
#import "WQMStorageService.h"
#import "WQMBackupStore.h"
#import "WQMLongOperationBanner.h"

@interface SceneDelegate ()

@property (nonatomic, strong) NSURL *pendingImportURL;
@property (nonatomic, copy) NSString *pendingMigrationCode;
@property (nonatomic) BOOL processingSharedInbox;
@property (nonatomic) BOOL pendingManualImportPicker;
/// The 0.7.0 storage is being moved: imports wait (they write into the library).
@property (nonatomic) BOOL storagePreparing;

@end

#if DEBUG
/// Made-up backups of 示例 App for UI checks, newest first: the newest, one saved before a
/// restore, an older one, one kept with a note, one whose source is not verified, one from
/// another device and an old one. `edge` gives the newest a long note and protection.
static NSArray<WQMBackupRecord *> *WQMDebugMakeExampleBackups(NSUInteger count, BOOL edge)
{
    NSString *root = [WQMBackupStore.backupRoot stringByAppendingPathComponent:@"com.example.app"];
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
    NSString *longNote = @"更新到 3.2 之前留的一份：里面有离线下载的三个合集、两个本地歌单和还没同步到云端的草稿；换手机之前别删，确认新设备上都在了再清理。";
    NSArray *made = @[@[@"20261209-191100", @(-480), @(WQMBackupOriginLocal), @"quick", @(98400000), edge ? longNote : @"", @(edge)],
                      @[@"20261209-191000", @(-540), @(WQMBackupOriginSafety), @"quick", @(98400000), @"", @NO],
                      @[@"20261209-180600", @(-4380), @(WQMBackupOriginLocal), @"quick", @(85300000), @"", @NO],
                      @[@"20261208-224000", @(-72000), @(WQMBackupOriginLocal), @"quick", @(84900000), @"更新到新版本前", @YES],
                      @[@"20261208-091500", @(-122400), @(WQMBackupOriginUnverified), @"quick", @(80200000), @"", @NO],
                      @[@"20261202-211500", @(-7 * 86400), @(WQMBackupOriginImported), @"full", @(1210000000), @"", @NO],
                      @[@"20261128-080200", @(-11 * 86400), @(WQMBackupOriginLocal), @"quick", @(76000000), @"", @NO]];
    NSMutableArray<WQMBackupRecord *> *records = [NSMutableArray new];
    for (NSArray *one in [made subarrayWithRange:NSMakeRange(0, MIN(count, made.count))]) {
        NSString *path = [root stringByAppendingPathComponent:one[0]];
        [NSFileManager.defaultManager createDirectoryAtPath:[path stringByAppendingPathComponent:@"Documents"]
                                withIntermediateDirectories:YES attributes:nil error:nil];
        [@"x" writeToFile:[path stringByAppendingPathComponent:@"Documents/f.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        BOOL full = [one[3] isEqual:@"full"];
        WQMBackupOrigin origin = [one[2] integerValue];
        [@{@"Complete": @YES, @"Format": @2, @"BundleID": @"com.example.app", @"DisplayName": @"示例 App",
           @"Scope": full ? @"完整备份" : @"快速备份", @"ScopeCode": one[3],
           @"Reason": origin == WQMBackupOriginSafety ? @"恢复前自动安全备份" : @"",
           @"Created": [NSDate dateWithTimeIntervalSinceNow:[one[1] doubleValue]], @"Parts": @[@"Documents"],
           @"PartHashes": @{@"Documents": @"x"}, @"TotalBytes": one[4], @"SystemVersion": @"26.1",
           @"Note": one[5], @"Protected": one[6]}
            writeToFile:[path stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
        WQMBackupRecord *record = [WQMBackupRecord recordAtPath:path error:nil];
        if (!record) continue;
        // Not registered: the source cannot be verified.
        if (origin != WQMBackupOriginUnverified) [WQMBackupStore registerBackup:record origin:origin safetyFor:nil];
        record = [WQMBackupRecord recordAtPath:path error:nil] ?: record;
        record.origin = origin;
        [records addObject:record];
    }
    return records;
}
#endif

@implementation SceneDelegate


- (void)applyBackupRetentionPolicy
{
    NSInteger limit = WQMBackupRetentionLimit();
    if (limit <= 0) return;
    NSSet<NSString *> *protectedPaths = [NSSet setWithArray:[WQMRestoreService pendingRecoveryBackupPaths]];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSUInteger removed = [WQMStorageService pruneBackupsKeeping:(NSUInteger)limit
                                                         excluding:protectedPaths
                                                      deletedBytes:NULL];
        if (!removed) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification
                                                             object:nil];
        });
    });
}

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:UIWindowScene.class]) return;

    UIWindow *window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window = window;
#if DEBUG
    NSString *appearance = NSProcessInfo.processInfo.environment[@"WQM_UI_APPEARANCE"];
    if ([appearance isEqualToString:@"light"]) {
        window.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    } else if ([appearance isEqualToString:@"dark"]) {
        window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }
#endif
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(languageDidChange:)
                                               name:WQMLanguageDidChangeNotification
                                             object:nil];
    [self showLegalGateIfNeeded];
    [window makeKeyAndVisible];
    NSSet<UIOpenURLContext *> *launchURLs = connectionOptions.URLContexts;
    [self prepareStorageThen:^{
        // 0.7.0 backups moved in are registered as legacy before anything relies on the registry.
        NSArray<NSString *> *legacy = WQMStorageMigration.movedLegacyBackups;
        if (legacy.count) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                [WQMBackupStore adoptLegacyBackups:legacy];
            });
        }
        [WQMHousekeeping runAtLaunch];
        // A key reset interrupted earlier carries on, while nothing else runs. Safety backups of
        // finished restores move into the library at launch only when no reset is pending (they
        // would be encrypted with the key being replaced); otherwise the next restore or repair
        // moves them. Each holds the long-operation lock, so they never overlap; the lock is taken
        // only when there is work, so a launch with nothing to finish never blocks the app scan.
        if (WQMKeyStore.hasPendingKeyChange) {
            if (WQMKeyChange.canResumeWithoutAsking && [WQMLongOperationBanner tryClaimQuietOperation]) {
                [WQMKeyChange changeKeyWithContext:nil progress:nil completion:^(BOOL changed, NSUInteger skipped, NSError *error) {
                    [WQMLongOperationBanner.shared releaseQuietOperation];
                }];
            }
        } else if (WQMRestoreService.hasCompletedRestoresToFinishAtLaunch
                   && [WQMLongOperationBanner tryClaimQuietOperation]) {
            [WQMRestoreService finishCompletedRestoresAtLaunchWithCompletion:^{
                [WQMLongOperationBanner.shared releaseQuietOperation];
            }];
        }
        // A reset that was committed but stopped before the old key's wraps were dropped.
        [WQMKeyChange removeSupersededWraps];
        // Encrypted backups the registry lost (or never had) come back with their app, when the
        // key opens without asking; with verification on, the next verified open does it.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            [WQMEncryptedBackupReader adoptUnregisteredBackupsWithDeviceKey:nil];
        });
        [self applyBackupRetentionPolicy];
        [self recordPreviousCrash];
        [self enqueueImportFromURLContexts:launchURLs];
        [self enqueuePendingSharedInbox];
    }];
#if DEBUG
    if (getenv("WQM_UI_STORAGE")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *root = self.window.rootViewController;
            if ([root isKindOfClass:UITabBarController.class]) {
                root = ((UITabBarController *)root).selectedViewController;
            }
            if ([root isKindOfClass:UINavigationController.class]) {
                [(UINavigationController *)root pushViewController:[WQMStorageViewController new]
                                                          animated:NO];
            }
        });
    }
    if (getenv("WQM_UI_BACKUP_FLOW")) {
        // UI checks of the backup sheet: WQM_UI_BACKUP_FLOW=first|running|choice|risk|progress|done|done-changed[-plain].
        NSString *page = @(getenv("WQM_UI_BACKUP_FLOW"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:@"com.example.app" displayName:@"示例 App"
                                                               containerPath:@"" dataSize:0];
            WQMBackupFlowViewController *flow = [[WQMBackupFlowViewController alloc] initWithApp:app
                scope:[WQMBackupScopeDescriptor descriptorForScope:WQMBackupScopeQuick]];
            flow.debugStartPage = page;
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            [root presentViewController:flow animated:YES completion:nil];
        });
    }
    if (getenv("WQM_UI_BATCH_RUN")) {
        // UI checks of the batch run page: WQM_UI_BATCH_RUN=run | done | fail | pause, "-16" for sixteen apps.
        NSString *page = @(getenv("WQM_UI_BATCH_RUN"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            WQMBackupQueueViewController *batch = [[WQMBackupQueueViewController alloc] initWithApps:@[]];
            UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:batch];
            navigation.modalPresentationStyle = UIModalPresentationFullScreen;
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            [root presentViewController:navigation animated:NO completion:^{ [batch showRunForUIChecks:page]; }];
        });
    }
    if (getenv("WQM_UI_BATCH_SHEET")) {
        // UI checks of the batch backup sheet: WQM_UI_BATCH_SHEET=choice | resume | risk.
        NSString *page = @(getenv("WQM_UI_BATCH_SHEET"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BOOL resume = [page isEqualToString:@"resume"];
            NSArray *names = @[@"示例 App", @"示例 App 2", @"示例 App 3", @"示例 App 4", @"示例 App 5", @"示例 App 6"];
            WQMBatchBackupSheet *sheet = [[WQMBatchBackupSheet alloc]
                initWithTitle:resume ? @"继续备份 2 个 App" : @"批量备份 6 个 App" subtitle:@"快速备份 · 约 1.8 GB"
                        names:resume ? [names subarrayWithRange:NSMakeRange(0, 2)] : names bytes:1800ULL * 1000 * 1000
                  actionTitle:resume ? @"继续备份" : @"开始批量备份" fixedEncrypt:resume ? @YES : nil];
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            [root presentViewController:sheet animated:YES completion:^{
                if ([page isEqualToString:@"risk"]) [sheet debugShowRisk];
            }];
        });
    }
    if (getenv("WQM_UI_KEY_SETTINGS")) {
        // UI checks of Settings › Backup Encryption (state from WQM_UI_KEY_STATE), or of the reset
        // sheet: WQM_UI_KEY_SETTINGS=page | ok | lost | running | done | lost-done.
        NSString *page = @(getenv("WQM_UI_KEY_SETTINGS"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            if ([page isEqualToString:@"page"]) {
                UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:[WQMBackupEncryptionViewController new]];
                navigation.modalPresentationStyle = UIModalPresentationFullScreen;
                [root presentViewController:navigation animated:NO completion:nil];
            } else {
                [root presentViewController:[[WQMKeyResetViewController alloc] initForDebugPage:page] animated:YES completion:nil];
            }
        });
    }
    if (getenv("WQM_UI_S6_SHEET")) {
        // UI checks of the recovery password, export and import sheets (S6):
        // WQM_UI_S6_SHEET=recovery-set|recovery-manage|recovery-offer|recovery-done|recover-enter|recover-wrong|
        // recover-running|recover-done|export-choice|export-password|export-risk|export-running|import-enter|
        // import-wrong|import-running.
        NSString *which = @(getenv("WQM_UI_S6_SHEET"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSRange dash = [which rangeOfString:@"-"];
            NSString *kind = dash.location == NSNotFound ? which : [which substringToIndex:dash.location];
            NSString *page = dash.location == NSNotFound ? @"" : [which substringFromIndex:dash.location + 1];
            UIViewController *sheet = [kind isEqualToString:@"recovery"] ? [[WQMRecoveryPasswordSheet alloc] initForDebugPage:page]
                : [kind isEqualToString:@"recover"] ? [[WQMKeyRecoverSheet alloc] initForDebugPage:page]
                : [kind isEqualToString:@"export"] ? [[WQMExportSheet alloc] initForDebugPage:page]
                : [[WQMImportSheet alloc] initForDebugPage:page];
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            [root presentViewController:sheet animated:YES completion:nil];
        });
    }
    if (getenv("WQM_UI_RESTORE_FLOW")) {
        // UI checks of the restore sheet: WQM_UI_RESTORE_FLOW=confirm|running|unknown|changed|progress|ok|back|no|repair.
        NSString *page = @(getenv("WQM_UI_RESTORE_FLOW"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            WQMRestoreFlowViewController *flow = [[WQMRestoreFlowViewController alloc] initForDebugWithAppName:@"示例 App" encrypted:YES];
            flow.debugStartPage = page;
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            [root presentViewController:flow animated:YES completion:nil];
        });
    }
    if (getenv("WQM_UI_WORKBENCH")) {
        // UI checks of the restore timeline: three made-up backups of 示例 App (latest,
        // saved before a restore, from another device), opened as the workbench.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSArray<WQMBackupRecord *> *made = WQMDebugMakeExampleBackups(6, NO);
            if (made.count < 6) return;
            NSArray<WQMBackupRecord *> *records = @[made[0], made[1], made[5]];
            made[0].encrypted = YES;   // shows the mark
            UINavigationController *navigation = [self debugNavigation];
            [navigation pushViewController:[[WQMRestoreWorkbenchViewController alloc] initWithBackups:records targetApp:nil
                                                                                              restore:^(__unused WQMBackupRecord *backup) {}]
                                  animated:NO];
        });
    }
    if (getenv("WQM_UI_APP_BACKUPS") || getenv("WQM_UI_BACKUP_DETAIL")) {
        // UI checks of one app's backup page and the backup detail page, with made-up backups of 示例 App:
        // WQM_UI_APP_BACKUPS=0|3|7 opens the page with that many; WQM_UI_BACKUP_DETAIL=<0–6> opens one of
        // seven; WQM_UI_BACKUP_EDGE=1 gives the newest a long note and protection. The pages themselves read
        // WQM_UI_BACKUP_PAGE_ENCRYPTED, WQM_UI_BACKUP_DETAIL_APP and WQM_UI_BACKUP_DETAIL_SCROLL.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            const char *detail = getenv("WQM_UI_BACKUP_DETAIL");
            NSUInteger count = detail ? 7 : (NSUInteger)MAX(0, atoi(getenv("WQM_UI_APP_BACKUPS")));
            NSArray<WQMBackupRecord *> *records = WQMDebugMakeExampleBackups(count, getenv("WQM_UI_BACKUP_EDGE") != NULL);
            UINavigationController *navigation = [self debugNavigation];
            [navigation pushViewController:[[WQMAppBackupsViewController alloc] initWithBundleIdentifier:@"com.example.app"
                                                                                             displayName:@"示例 App"] animated:NO];
            NSUInteger index = detail ? (NSUInteger)MAX(0, atoi(detail)) : NSNotFound;
            if (index < records.count) {
                [navigation pushViewController:[[WQMBackupDetailViewController alloc] initWithBackup:records[index] versions:records]
                                      animated:NO];
            }
        });
    }
    if (getenv("WQM_UI_PICKER_APPS")) {
        // UI checks of the new-backup app picker with made-up apps (WQMAppPickerViewController reads the count).
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            WQMAppPickerViewController *picker = [[WQMAppPickerViewController alloc] initWithCompletion:^(__unused WQMAppModel *app) {}];
            UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:picker];
            navigation.modalPresentationStyle = UIModalPresentationFormSheet;
            [WQMTheme configureNavigationBar:navigation.navigationBar];
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            [root presentViewController:navigation animated:NO completion:nil];
        });
    }
    if (getenv("WQM_UI_BACKUP_STORAGE")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *root = self.window.rootViewController;
            if ([root isKindOfClass:WQMMainTabBarController.class] && !root.presentedViewController) {
                [(WQMMainTabBarController *)root openBackupStorageSettings];
            }
        });
    }
    if (getenv("WQM_BANNER_DEMO")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared
                showWithTitle:WQML(@"RESTORE_PROGRESS_TITLE", @"正在恢复")
                       status:WQML(@"IMPORT_VERIFYING", @"校验备份包…")
                cancelHandler:^{}];
        });
    }
#endif
}

/// The report the last run left goes into History (after the storage is ready: records may
/// still be moving in from 0.7.0), and is offered once, ready to copy into a bug report.
- (void)recordPreviousCrash
{
    AppDelegate *delegate = (AppDelegate *)UIApplication.sharedApplication.delegate;
    if (![delegate isKindOfClass:AppDelegate.class]) return;
    NSString *report = delegate.previousCrashReport;
    if (!report.length) return;
    wq_log(@"previous run: %@", WQMCrashSummaryLine(report) ?: @"crash report without a summary line");
    NSDate *now = NSDate.date;
    WQMOperationRecord *record = [WQMOperationRecord new];
    record.identifier = NSUUID.UUID.UUIDString;
    record.kind = WQMOperationKindCrash;
    record.status = WQMOperationStatusFailure;
    record.appName = WQM_APP_NAME;
    record.bundleIdentifier = @"";
    record.scope = @"";
    record.reason = @"";
    record.message = WQML(@"CRASH_RECORD_MESSAGE", @"{APP} 上次意外退出。反馈问题时，复制下面的报告附上。");
    record.errorMessage = report;
    record.backupPath = @"";
    record.safetyBackupPath = @"";
    record.journalPath = @"";
    record.targetAppName = @"";
    record.targetBundleIdentifier = @"";
    record.startedAt = now;
    record.finishedAt = now;
    NSError *saveError = nil;
    BOOL saved = [WQMOperationStore recordCompletedOperation:record error:&saveError];
    if (saved) {
        // Only archive the pending report once History has durably written it to disk.
        delegate.previousCrashReport = nil;
        WQMCrashMarkRecorded(delegate.crashFolder);
    } else {
        wq_log(@"previous run: could not save crash report to History (%@); keeping pending report for retry",
               saveError.localizedDescription ?: @"unknown error");
    }
    if (![WQMConsentStore hasAcceptedCurrentDisclaimer]) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:WQML(@"CRASH_PROMPT_TITLE", @"{APP} 上次意外退出")
                             message:saved
                                     ? WQML(@"CRASH_PROMPT_MESSAGE",
                                            @"崩溃报告已放进「记录」。反馈问题时可以复制附上，报告里没有 App 名称和文件路径。")
                                     : WQML(@"CRASH_PROMPT_UNSAVED_MESSAGE",
                                            @"暂时未能将崩溃报告写入「记录」，下次打开会自动重试。你现在可以先复制报告，报告里没有 App 名称和文件路径。")
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CRASH_PROMPT_COPY", @"复制报告") style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) { UIPasteboard.generalPasteboard.string = report; }]];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleCancel handler:nil]];
        alert.view.accessibilityIdentifier = @"crashPrompt";
        [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
    });
}

#if DEBUG
/// The navigation stack of the selected tab, for the UI-check pages above.
- (nullable UINavigationController *)debugNavigation
{
    UIViewController *root = self.window.rootViewController;
    UIViewController *selected = [root isKindOfClass:UITabBarController.class] ? ((UITabBarController *)root).selectedViewController : root;
    return [selected isKindOfClass:UINavigationController.class] ? (UINavigationController *)selected : nil;
}
#endif

/// Moves 0.7.0's storage before anything else touches backups: cleanup,
/// retention and imports wait for it (docs/BACKUP_ENCRYPTION_PLAN.md §4.4).
- (void)prepareStorageThen:(void (^)(void))next
{
    BOOL needed = [WQMStorageMigration isNeeded];
    BOOL notice = !needed && [WQMStorageMigration shouldShowSummary];
    if (!needed) [WQMBackupStorage prepareDirectories];
    if (!needed && !notice) {
        next();
        return;
    }
    WQMStorageMigrationViewController *migration = [WQMStorageMigrationViewController new];
    migration.summaryOnly = notice;
    self.storagePreparing = YES;
    __weak typeof(self) weakSelf = self;
    migration.finishHandler = ^(BOOL openSettings) {
        weakSelf.storagePreparing = NO;
        next();
        // A file opened while the move ran.
        [weakSelf processPendingImport];
        UIViewController *root = weakSelf.window.rootViewController;
        if (openSettings && [root isKindOfClass:WQMMainTabBarController.class]) {
            [(WQMMainTabBarController *)root openBackupStorageSettings];
        }
    };
    // After the first layout pass, so the sheet has a window to come from.
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *root = weakSelf.window.rootViewController;
        while (root.presentedViewController) root = root.presentedViewController;
        if (root) {
            [root presentViewController:migration animated:YES completion:nil];
        } else {
            weakSelf.storagePreparing = NO;
            next();
        }
    });
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)languageDidChange:(__unused NSNotification *)notification
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self rebuildRootForCurrentLanguage]; });
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts
{
    [self enqueueImportFromURLContexts:URLContexts];
}

- (void)enqueueImportFromURLContexts:(NSSet<UIOpenURLContext *> *)contexts
{
    BOOL capturedMigrationCode = NO;
    for (UIOpenURLContext *context in contexts) {
        if ([self classifyOpenURL:context.URL]) {
            capturedMigrationCode = YES;
            break;
        }
    }
    if (capturedMigrationCode) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self processPendingImport]; });
        return;
    }
    if (!self.pendingImportURL && self.pendingManualImportPicker) {
        [self enqueuePendingSharedInbox];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self processPendingImport]; });
}

/// 记录一条外部链接的意图。返回 YES 表示它是迁移码，扫描应立即结束。
- (BOOL)classifyOpenURL:(NSURL *)url
{
    if ([url.scheme caseInsensitiveCompare:WQM_URL_SCHEME] == NSOrderedSame) {
        if ([url.host caseInsensitiveCompare:@"receive"] == NSOrderedSame) {
            // 系统相机扫到的迁移码以 deep link 进来；只接受 WQMMigrationCode 能校验通过的，
            // 否则任意链接都能把接收页顶到用户面前。
            if (![WQMMigrationCode parse:url.absoluteString] && ![WQMMigrationCode isLegacyCode:url.absoluteString]) return NO;
            self.pendingMigrationCode = url.absoluteString;
            self.pendingImportURL = nil;
            self.pendingManualImportPicker = NO;
            return YES;
        }
        if ([url.host caseInsensitiveCompare:@"import"] == NSOrderedSame) {
            self.pendingManualImportPicker = YES;
            self.pendingMigrationCode = nil;
            return NO;
        }
        return NO;
    }
    if (!url.isFileURL || [url.pathExtension caseInsensitiveCompare:@"wqbackup"] != NSOrderedSame) return NO;
    self.pendingManualImportPicker = NO;
    self.pendingMigrationCode = nil;
    self.pendingImportURL = url;
    return NO;
}

- (void)enqueuePendingSharedInbox
{
    if (self.pendingImportURL || self.pendingMigrationCode || self.processingSharedInbox) return;
    self.processingSharedInbox = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSURL *url = [WQMSharedInbox takeNextPendingURL:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.processingSharedInbox = NO;
            if (!url) {
                if (self.pendingManualImportPicker || self.pendingMigrationCode) [self processPendingImport];
                return;
            }
            self.pendingManualImportPicker = NO;
            self.pendingImportURL = url;
            [self processPendingImport];
        });
    });
}

- (void)processPendingImport
{
    NSURL *url = self.pendingImportURL;
    NSString *migrationCode = self.pendingMigrationCode;
    BOOL manualPicker = self.pendingManualImportPicker;
    if ((!url && !manualPicker && !migrationCode) || ![WQMConsentStore hasAcceptedCurrentDisclaimer]) return;
    if (self.storagePreparing) return;
    WQMMainTabBarController *main = nil;
    UIViewController *root = self.window.rootViewController;
    if ([root isKindOfClass:WQMMainTabBarController.class]) {
        main = (WQMMainTabBarController *)root;
    } else if ([root isKindOfClass:UINavigationController.class]) {
        UINavigationController *navigation = (UINavigationController *)root;
        if ([navigation.viewControllers.firstObject isKindOfClass:WQMLegalViewController.class]) {
            return;
        }
    }
    if (!main) {
        [self showLegalGateIfNeeded];
        root = self.window.rootViewController;
        if (![root isKindOfClass:WQMMainTabBarController.class]) return;
        main = (WQMMainTabBarController *)root;
    }
    if (migrationCode) {
        self.pendingMigrationCode = nil;
        [self.window makeKeyAndVisible];
        [main openMigrationCode:migrationCode];
        return;
    }
    if (!url && manualPicker) {
        self.pendingManualImportPicker = NO;
        [self.window makeKeyAndVisible];
        [main openImportPicker];
        return;
    }
    self.pendingImportURL = nil;
    [self.window makeKeyAndVisible];
    [main openSharedBackupAtURL:url];
}

- (void)showLegalGateIfNeeded
{
    if ([WQMConsentStore hasAcceptedCurrentDisclaimer]) {
        WQMMainTabBarController *main = [WQMMainTabBarController new];
        self.window.rootViewController = main;
        return;
    }

    WQMLegalViewController *legal = [WQMLegalViewController new];
    __weak typeof(self) weakSelf = self;
    legal.acceptanceHandler = ^{
        weakSelf.window.rootViewController = [WQMMainTabBarController new];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf processPendingImport]; });
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:legal];
    navigation.navigationBar.prefersLargeTitles = YES;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    self.window.rootViewController = navigation;
}

- (void)rebuildRootForCurrentLanguage
{
    NSInteger selectedIndex = 0;
    UIViewController *current = self.window.rootViewController;
    if ([current isKindOfClass:WQMMainTabBarController.class]) {
        selectedIndex = ((WQMMainTabBarController *)current).selectedIndex;
    }
    [self showLegalGateIfNeeded];
    UIViewController *rebuilt = self.window.rootViewController;
    if ([rebuilt isKindOfClass:WQMMainTabBarController.class]) {
        ((WQMMainTabBarController *)rebuilt).selectedIndex = selectedIndex;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self processPendingImport]; });
}


- (void)sceneDidDisconnect:(UIScene *)scene {
    // Called as the scene is being released by the system.
    // This occurs shortly after the scene enters the background, or when its session is discarded.
    // Release any resources associated with this scene that can be re-created the next time the scene connects.
    // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
}


- (void)sceneDidBecomeActive:(UIScene *)scene {
    [self enqueuePendingSharedInbox];
}


- (void)sceneWillResignActive:(UIScene *)scene {
    // Called when the scene will move from an active state to an inactive state.
    // This may occur due to temporary interruptions (ex. an incoming phone call).
}


- (void)sceneWillEnterForeground:(UIScene *)scene {
    // Called as the scene transitions from the background to the foreground.
    // Use this method to undo the changes made on entering the background.
}


- (void)sceneDidEnterBackground:(UIScene *)scene {
    // Called as the scene transitions from the foreground to the background.
    // Use this method to save data, release shared resources, and store enough scene-specific state information
    // to restore the scene back to its current state.
}


@end
