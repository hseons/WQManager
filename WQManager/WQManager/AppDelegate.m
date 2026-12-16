//
//  AppDelegate.m
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import "AppDelegate.h"
#import "WQMFixtureNames.h"
#import "WQMBackupStore.h"
#import "WQMBackupStorage.h"
#import "WQMContainerOverviewService.h"
#import "WQMCrashRecorder.h"
#import "WQMOperationStore.h"
#import "WQMPerfProbe.h"
#import "WQMMoveCopyProbe.h"
#import "WQMMoveCopyService.h"
#import "WQMSecurityProbe.h"
#ifdef HD_MANAGER
#import "WQMSandboxTokenStore.h"
#endif
#if DEBUG
#import "WQAppsSupport.h"
#endif

@interface AppDelegate ()

@end

@implementation AppDelegate


- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // First, so a crash in anything after it is recorded too. An earlier run's report is
    // read before the next one starts (WQMCrashRecorder.h).
    _crashFolder = [WQMBackupStorage.supportRoot stringByAppendingPathComponent:@"Crash"];
    self.previousCrashReport = WQMCrashUnrecordedReport(_crashFolder);
    WQMCrashInstall(_crashFolder, WQMCrashDefaultHeader());
#if DEBUG
    // Crashes on purpose a moment after launch, to check the report on the next launch:
    // exception (uncaught NSException) or signal (bad memory access).
    NSString *crashTest = NSProcessInfo.processInfo.environment[@"WQM_UI_CRASH"];
    if (crashTest.length) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([crashTest isEqualToString:@"signal"]) {
                volatile int *nowhere = (volatile int *)(uintptr_t)8;
                *nowhere = 1;
            }
            @throw [NSException exceptionWithName:@"WQMDebugCrash" reason:@"WQM_UI_CRASH" userInfo:nil];
        });
    }
#endif
#ifdef HD_MANAGER
    // Tokens issued by a hotd0g activation helper are process-wide and must be
    // consumed before the first container scan.
    [WQMSandboxTokenStore.sharedStore consumeSavedTokens];
#endif
    // Scan experiments, only in timing builds and only when asked for (docs/SCAN_INDEX_PLAN.md §8).
    WQMPerfProbeRunIfRequested();
    // Move and copy checks, same conditions (docs/SPACE_LENS_MOVE_COPY_PLAN.md §6).
    WQMMoveCopyProbeRunIfRequested();
    // Keychain, Secure Enclave and file protection checks, only in S0 test builds.
    WQMSecurityProbeRunIfBuilt();
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        [WQMOperationStore allOperations].count == 0) {
        NSArray<NSArray *> *fixtures = @[
            @[@"社交", @"com.example.social", @(WQMOperationKindBackup), @(WQMOperationStatusSuccess), @"快速备份", @(6442450944ULL)],
            @[@"社交", @"com.example.social", @(WQMOperationKindSafetyBackup), @(WQMOperationStatusSuccess), @"恢复前自动安全备份", @(6186598400ULL)],
            @[@"剪辑", @"com.example.editor", @(WQMOperationKindRestore), @(WQMOperationStatusRolledBack), @"完整备份", @(4939212390ULL)],
            @[@"短视频", @"com.example.video", @(WQMOperationKindBackup), @(WQMOperationStatusFailure), @"快速备份", @(0)],
        ];
        for (NSArray *fixture in fixtures) {
            WQMOperationRecord *record = [WQMOperationStore beginOperation:[fixture[2] integerValue]
                                                                  appName:WQMFixtureName(fixture[0])
                                                         bundleIdentifier:fixture[1]];
            record.status = [fixture[3] integerValue];
            record.scope = fixture[4];
            record.bytes = [fixture[5] unsignedLongLongValue];
            record.finishedAt = NSDate.date;
            if (record.status == WQMOperationStatusFailure) {
                record.errorMessage = @"目标 App 未完全关闭";
            }
            [WQMOperationStore updateRecord:record];
        }
    }
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        ([WQMBackupStore allBackups].count == 0 || getenv("WQM_UI_RESEED_BACKUPS"))) {
        [self seedBackupFixtures];
    }
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        [NSProcessInfo.processInfo.environment[@"WQM_UI_HISTORY_BACKUP"] boolValue]) {
        WQMBackupRecord *backup = [[WQMBackupStore allBackups] filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"bundleIdentifier == %@", @"com.example.social"]].firstObject;
        if (backup) {
            WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindBackup
                appName:@"恢复入口回归" bundleIdentifier:backup.bundleIdentifier];
            record.backupPath = backup.path;
            record.scope = backup.scopeName;
            record.status = WQMOperationStatusSuccess;
            record.finishedAt = NSDate.date;
            [WQMOperationStore updateRecord:record];
        }
    }
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        [NSProcessInfo.processInfo.environment[@"WQM_UI_HISTORY_CACHE"] boolValue]) {
        WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindCleanCache
            appName:@"缓存入口回归" bundleIdentifier:@"com.example.social"];
        record.scope = @"Library/Caches、tmp";
        record.status = WQMOperationStatusSuccess;
        record.finishedAt = NSDate.date;
        [WQMOperationStore updateRecord:record];
    }
    NSString *deleteFixtureName = NSProcessInfo.processInfo.environment[@"WQM_UI_HISTORY_DELETE_NAME"];
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] && deleteFixtureName.length) {
        WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindBackup
            appName:deleteFixtureName bundleIdentifier:@"com.example.social"];
        record.backupPath = [WQMBackupStore allBackups].firstObject.path ?: @"";
        record.errorMessage = @"Synthetic history swipe fixture";
        record.status = WQMOperationStatusFailure;
        record.finishedAt = NSDate.date;
        [WQMOperationStore updateRecord:record];
    }
#endif
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"WQMContainerReport"]) {
        // Evidence probe for a signed device install: builds the container
        // overview once at launch so Caches/container-report.json exists even if
        // the screen was never opened. No effect unless the key is set.
        [[WQMContainerOverviewService new] buildWithCancellation:nil progress:nil
                                                      completion:^(WQMContainerOverviewResult *result) {}];
    }
    // A copy into an app's container that was killed midway left a hidden
    // staging folder there (docs/SPACE_LENS_MOVE_COPY_PLAN.md §3.4).
    NSDate *launched = NSDate.date;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [WQMMoveCopyService cleanUpInterruptedCopiesRecordedBefore:launched];
    });
    return YES;
}


#if DEBUG
- (void)seedBackupFixtures
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [WQMBackupStore backupRoot];
    NSDate *now = NSDate.date;
    NSMutableArray<NSArray *> *fixtures = [@[
        @[@"社交", @"com.example.social", @"快速备份", @"quick", @(6442450944ULL), @0, @(-2)],
        @[@"社交", @"com.example.social", @"快速备份", @"quick", @(6442450944ULL), @4, @(-14)],
        @[@"社交", @"com.example.social", @"完整备份", @"full", @(12884901888ULL), @1, @(-26)],
        @[@"剪辑", @"com.example.editor", @"快速备份", @"quick", @(4939212390ULL), @2, @(-50)],
        @[@"短视频", @"com.example.video", @"恢复前自动安全备份", @"safety", @(3758096384ULL), @3, @(-74)],
    ] mutableCopy];
    // Older backups so a list is taller than the screen whatever an earlier run left behind.
    NSInteger extra = [NSProcessInfo.processInfo.environment[@"WQM_UI_EXTRA_BACKUPS"] integerValue];
    for (NSInteger index = 0; index < MIN(extra, 50); index++) {
        [fixtures addObject:@[@"社交", @"com.example.social", @"快速备份", @"quick", @(1073741824ULL),
                              @(5 + index), @(-(100 + index * 24))]];
    }
    for (NSArray *fixture in fixtures) {
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyyMMdd-HHmmss";
        NSDate *created = [now dateByAddingTimeInterval:[fixture[6] doubleValue] * 3600];
        NSString *directory = [[root stringByAppendingPathComponent:fixture[1]]
                               stringByAppendingPathComponent:[formatter stringFromDate:created]];
        NSString *documents = [directory stringByAppendingPathComponent:@"Documents"];
        [fm createDirectoryAtPath:documents withIntermediateDirectories:YES attributes:nil error:nil];
        [@"fixture" writeToFile:[documents stringByAppendingPathComponent:@"note.txt"]
                     atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *hash = WQAppsSupportTreeContentSignature(documents, NULL, NULL);
        if (!hash) continue;
        NSDictionary *manifest = @{
            @"Complete": @YES,
            @"Format": @2,
            @"BundleID": fixture[1],
            @"DisplayName": WQMFixtureName(fixture[0]),
            @"Scope": fixture[2],
            @"ScopeCode": fixture[3],
            @"Reason": fixture[2],
            @"Created": created,
            @"Parts": @[@"Documents"],
            @"PartHashes": @{@"Documents": hash},
            @"TotalBytes": fixture[4],
            @"SystemVersion": @"26.0",
        };
        [manifest writeToFile:[directory stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
        if ([NSProcessInfo.processInfo.environment[@"WQM_UI_BACKUP_CORRUPT_AFTER_VERIFY"] boolValue] &&
            [fixture[5] integerValue] == 0) {
            [WQMBackupStore recordContentVerifiedForPath:directory error:nil];
            [@"fixture-corrupted" writeToFile:[documents stringByAppendingPathComponent:@"note.txt"]
                                  atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
    }
}
#endif

#pragma mark - UISceneSession lifecycle


- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    // Called when a new scene session is being created.
    // Use this method to select a configuration to create the new scene with.
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}


- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
    // Called when the user discards a scene session.
    // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
    // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
}


@end
