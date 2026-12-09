//
//  SceneDelegate.m
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import "SceneDelegate.h"
#import "WQMBackupStorageViewController.h"
#import "WQMKeyResetViewController.h"
#import "WQMKeyChange.h"
#import "WQMConsentStore.h"
#import "WQMLegalViewController.h"
#import "WQMLanguageManager.h"
#import "WQMMainTabBarController.h"
#import "WQMMigrationTransfer.h"
#import "WQMSharedInbox.h"
#import "WQMTheme.h"
#import "WQMHousekeeping.h"
#import "WQMBackupStorage.h"
#import "WQMStorageMigration.h"
#import "WQMStorageMigrationViewController.h"
#import "WQMBackupFlowViewController.h"
#import "WQMRestoreFlowViewController.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMAppModel.h"
#import "WQMStorageViewController.h"
#import "WQMPreferences.h"
#import "WQMRestoreService.h"
#import "WQMStorageService.h"
#import "WQMBackupStore.h"
#if DEBUG
#import "WQMLongOperationBanner.h"
#endif

@interface SceneDelegate ()

@property (nonatomic, strong) NSURL *pendingImportURL;
@property (nonatomic, copy) NSString *pendingMigrationCode;
@property (nonatomic) BOOL processingSharedInbox;
@property (nonatomic) BOOL pendingManualImportPicker;
/// The 0.7.0 storage is being moved: imports wait (they write into the library).
@property (nonatomic) BOOL storagePreparing;

@end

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
        [WQMRestoreService finishCompletedRestoresAtLaunch];
        // A key reset interrupted earlier carries on, while nothing else runs.
        if (WQMKeyChange.canResumeWithoutAsking && [WQMLongOperationBanner tryClaimQuietOperation]) {
            [WQMKeyChange changeKeyWithContext:nil progress:nil completion:^(BOOL changed, NSUInteger skipped, NSError *error) {
                [WQMLongOperationBanner.shared releaseQuietOperation];
            }];
        }
        [self applyBackupRetentionPolicy];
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
        // UI checks of the backup sheet: WQM_UI_BACKUP_FLOW=first|running|choice|risk|progress|done.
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
    if (getenv("WQM_UI_KEY_SETTINGS")) {
        // UI checks of Settings › Backup Storage (state from WQM_UI_KEY_STATE), or of the reset
        // sheet: WQM_UI_KEY_SETTINGS=page | ok | lost | running | done | lost-done.
        NSString *page = @(getenv("WQM_UI_KEY_SETTINGS"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *root = self.window.rootViewController;
            while (root.presentedViewController) root = root.presentedViewController;
            if ([page isEqualToString:@"page"]) {
                UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:[WQMBackupStorageViewController new]];
                navigation.modalPresentationStyle = UIModalPresentationFullScreen;
                [root presentViewController:navigation animated:NO completion:nil];
            } else {
                [root presentViewController:[[WQMKeyResetViewController alloc] initForDebugPage:page] animated:YES completion:nil];
            }
        });
    }
    if (getenv("WQM_UI_RESTORE_FLOW")) {
        // UI checks of the restore sheet: WQM_UI_RESTORE_FLOW=confirm|running|unknown|progress|ok|back|no|repair.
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
            NSString *root = [WQMBackupStore.backupRoot stringByAppendingPathComponent:@"com.example.app"];
            NSArray *made = @[@[@"20261209-101000", @(-600), @"", @(WQMBackupOriginLocal), @"quick", @(98370000)],
                              @[@"20261209-084000", @(-6000), @"恢复前自动安全备份", @(WQMBackupOriginSafety), @"quick", @(97900000)],
                              @[@"20261202-211500", @(-7 * 86400), @"", @(WQMBackupOriginImported), @"full", @(1210000000)]];
            NSMutableArray<WQMBackupRecord *> *records = [NSMutableArray new];
            for (NSArray *one in made) {
                NSString *path = [root stringByAppendingPathComponent:one[0]];
                [NSFileManager.defaultManager createDirectoryAtPath:[path stringByAppendingPathComponent:@"Documents"]
                                        withIntermediateDirectories:YES attributes:nil error:nil];
                [@"x" writeToFile:[path stringByAppendingPathComponent:@"Documents/f.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                BOOL full = [one[4] isEqual:@"full"];
                [@{@"Complete": @YES, @"Format": @2, @"BundleID": @"com.example.app", @"DisplayName": @"示例 App",
                   @"Scope": full ? @"完整备份" : @"快速备份", @"ScopeCode": one[4], @"Reason": one[2],
                   @"Created": [NSDate dateWithTimeIntervalSinceNow:[one[1] doubleValue]], @"Parts": @[@"Documents"],
                   @"PartHashes": @{@"Documents": @"x"}, @"TotalBytes": one[5], @"SystemVersion": @"26.0"}
                    writeToFile:[path stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
                WQMBackupRecord *record = [WQMBackupRecord recordAtPath:path error:nil];
                if (!record) continue;
                if ([one[3] integerValue] != WQMBackupOriginImported) [WQMBackupStore registerBackup:record origin:[one[3] integerValue] safetyFor:nil];
                record = [WQMBackupRecord recordAtPath:path error:nil];
                if ([one[0] hasPrefix:@"20261209-1010"]) record.encrypted = YES;   // shows the mark
                [records addObject:record];
            }
            UIViewController *root2 = self.window.rootViewController;
            UINavigationController *navigation = [root2 isKindOfClass:UITabBarController.class]
                ? (UINavigationController *)((UITabBarController *)root2).selectedViewController : (UINavigationController *)root2;
            if (![navigation isKindOfClass:UINavigationController.class]) return;
            [navigation pushViewController:[[WQMRestoreWorkbenchViewController alloc] initWithBackups:records targetApp:nil
                                                                                              restore:^(WQMBackupRecord *backup) {}]
                                  animated:NO];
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
    if ([url.scheme caseInsensitiveCompare:@"wqmanager"] == NSOrderedSame) {
        if ([url.host caseInsensitiveCompare:@"receive"] == NSOrderedSame) {
            // 系统相机扫到的迁移码以 deep link 进来；只接受 WQMMigrationCode 能校验通过的，
            // 否则任意链接都能把接收页顶到用户面前。
            if (![WQMMigrationCode parse:url.absoluteString]) return NO;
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
