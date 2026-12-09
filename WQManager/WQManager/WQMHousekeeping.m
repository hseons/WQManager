#import "WQMHousekeeping.h"
#import "WQMSharedInbox.h"
#import "WQMBackupStorage.h"

@implementation WQMHousekeeping

+ (void)runAtLaunch
{
    NSString *stagingRoot = WQMBackupStorage.stagingPath;
    NSString *recoveryRoot = WQMBackupStorage.recoveryPath;
    NSString *temporaryRoot = NSTemporaryDirectory();
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSDate *launched = NSDate.date;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self removeLegacyDiagnosticsIn:documents];
        [self removeStagingIn:stagingRoot changedBefore:launched];
        [self runWithStagingRoot:stagingRoot
                    recoveryRoot:recoveryRoot
                   temporaryRoot:temporaryRoot
                          maxAge:3600.0];
    });
}

+ (void)runWithStagingRoot:(NSString *)stagingRoot
              recoveryRoot:(NSString *)recoveryRoot
             temporaryRoot:(NSString *)temporaryRoot
                    maxAge:(NSTimeInterval)maxAge
{
    if (maxAge < 0) maxAge = 0;
    // Interrupted backups leave their copy in the staging area, and the upgrade
    // from 0.7.0 moved the ones it found there too.
    [self sweepDirectory:stagingRoot prefix:@"." suffix:nil maxAge:maxAge];
    // Interrupted journal writes and finished-but-unremoved journals.
    [self sweepDirectory:recoveryRoot prefix:@"." suffix:@".journal" maxAge:maxAge];
    [self sweepDirectory:recoveryRoot prefix:nil suffix:@".done" maxAge:maxAge];
    // Import/export work directories in the app's temporary directory.
    [self sweepDirectory:temporaryRoot prefix:@"WQMImport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMExport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMDataExport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMSharedImport-" suffix:nil maxAge:maxAge];
    [self sweepDirectory:temporaryRoot prefix:@"WQMInspect-" suffix:nil maxAge:maxAge];
    [WQMSharedInbox purgeStaleItemsOlderThan:maxAge freedBytes:NULL];
}

+ (void)removeStagingIn:(NSString *)stagingRoot changedBefore:(NSDate *)cutoff
{
    if (!stagingRoot.length || !cutoff) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:stagingRoot error:nil] ?: @[]) {
        NSString *path = [stagingRoot stringByAppendingPathComponent:name];
        NSDate *modified = [fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
        if ([modified isKindOfClass:NSDate.class] && [modified compare:cutoff] == NSOrderedAscending) {
            [fm removeItemAtPath:path error:nil];
        }
    }
}

+ (void)removeLegacyDiagnosticsIn:(NSString *)documents
{
    if (!documents.length) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:documents error:nil] ?: @[]) {
        BOOL diagnostic = [name isEqualToString:@"perf-latest.log"] || [name isEqualToString:@"scan-diag-latest.log"] ||
            [name isEqualToString:@"icon-cache-sample.isdata"] ||
            ([name hasPrefix:@"icon-diag-"] && [name hasSuffix:@".log"]) ||
            ([name hasPrefix:@"icon-dump-"] && [name hasSuffix:@".bin"]) ||
            ([name hasPrefix:@"icon-result-"] && [name hasSuffix:@".png"]);
        if (diagnostic) [fm removeItemAtPath:[documents stringByAppendingPathComponent:name] error:nil];
    }
}

+ (void)sweepDirectory:(NSString *)directory
                prefix:(NSString *)prefix
                suffix:(NSString *)suffix
                maxAge:(NSTimeInterval)maxAge
{
    if (!directory.length || (!prefix.length && !suffix.length)) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:directory error:nil] ?: @[];
    for (NSString *name in names) {
        if (prefix.length && ![name hasPrefix:prefix]) continue;
        if (suffix.length && ![name hasSuffix:suffix]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDictionary<NSFileAttributeKey, id> *attributes = [fm attributesOfItemAtPath:path error:nil];
        NSDate *modified = attributes[NSFileModificationDate];
        if (![modified isKindOfClass:NSDate.class]) continue;
        if (-modified.timeIntervalSinceNow < maxAge) continue;
        [fm removeItemAtPath:path error:nil];
    }
}

@end
