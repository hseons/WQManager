#import <Foundation/Foundation.h>
#import "WQMHousekeeping.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static NSString *WQMMakeDirectory(NSString *parent, NSString *name, NSTimeInterval age)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *path = [parent stringByAppendingPathComponent:name];
    [fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    if (age > 0) {
        [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-age]}
              ofItemAtPath:path error:nil];
    }
    return path;
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *backupRoot = [root stringByAppendingPathComponent:@"Staging"];
        NSString *recoveryRoot = [root stringByAppendingPathComponent:@"RestoreRecovery"];
        NSString *tempRoot = [root stringByAppendingPathComponent:@"tmp"];
        [fm createDirectoryAtPath:backupRoot withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:recoveryRoot withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:tempRoot withIntermediateDirectories:YES attributes:nil error:nil];

        NSString *oldStaging = WQMMakeDirectory(backupRoot, @".incomplete-old", 7200);
        NSString *freshStaging = WQMMakeDirectory(backupRoot, @".incomplete-new", 0);
        NSString *keptBackup = WQMMakeDirectory(backupRoot, @"com.example.app", 7200);
        NSString *oldDone = [recoveryRoot stringByAppendingPathComponent:@"old.plist.done"];
        NSString *freshDone = [recoveryRoot stringByAppendingPathComponent:@"new.plist.done"];
        NSString *activeJournal = [recoveryRoot stringByAppendingPathComponent:@"active.plist"];
        for (NSString *path in @[oldDone, freshDone, activeJournal]) {
            [@"x" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-7200]}
              ofItemAtPath:oldDone error:nil];
        NSString *oldJournalTemp = [recoveryRoot stringByAppendingPathComponent:@".abc.journal"];
        [@"x" writeToFile:oldJournalTemp atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [fm setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-7200]}
              ofItemAtPath:oldJournalTemp error:nil];
        NSString *oldImport = WQMMakeDirectory(tempRoot, @"WQMImport-old", 7200);
        NSString *freshImport = WQMMakeDirectory(tempRoot, @"WQMImport-new", 0);
        NSString *oldExport = WQMMakeDirectory(tempRoot, @"WQMExport-old", 7200);
        NSString *oldDataExport = WQMMakeDirectory(tempRoot, @"WQMDataExport-old", 7200);
        NSString *freshDataExport = WQMMakeDirectory(tempRoot, @"WQMDataExport-new", 0);
        NSString *unrelated = WQMMakeDirectory(tempRoot, @"unrelated", 7200);

        [WQMHousekeeping runWithStagingRoot:backupRoot
                              recoveryRoot:recoveryRoot
                             temporaryRoot:tempRoot
                                    maxAge:3600];

        WQMAssert(![fm fileExistsAtPath:oldStaging], @"old backup staging should be removed");
        WQMAssert([fm fileExistsAtPath:freshStaging], @"fresh backup staging should be kept");
        WQMAssert([fm fileExistsAtPath:keptBackup], @"published backups must be kept");
        WQMAssert(![fm fileExistsAtPath:oldDone], @"finished journals should be removed");
        WQMAssert([fm fileExistsAtPath:freshDone], @"fresh finished journals should be kept");
        WQMAssert([fm fileExistsAtPath:activeJournal], @"active journals must be kept");
        WQMAssert(![fm fileExistsAtPath:oldJournalTemp], @"stale journal temp should be removed");
        WQMAssert(![fm fileExistsAtPath:oldImport], @"old import dir should be removed");
        WQMAssert([fm fileExistsAtPath:freshImport], @"fresh import dir should be kept");
        WQMAssert(![fm fileExistsAtPath:oldExport], @"old export dir should be removed");
        WQMAssert(![fm fileExistsAtPath:oldDataExport], @"old data export dir should be removed");
        WQMAssert([fm fileExistsAtPath:freshDataExport], @"fresh data export dir should be kept");
        WQMAssert([fm fileExistsAtPath:unrelated], @"unrelated temp content must be kept");

        // At launch, staging left by earlier runs goes at once; work of this launch stays.
        NSString *staging = WQMMakeDirectory(root, @"StagingNow", 0);
        NSString *earlierCopy = WQMMakeDirectory(staging, @".incomplete-earlier", 60);
        NSString *earlierContainer = WQMMakeDirectory(staging, @"Encrypt-earlier", 60);
        NSDate *launched = [NSDate dateWithTimeIntervalSinceNow:-30];
        NSString *current = WQMMakeDirectory(staging, @".incomplete-current", 0);
        [WQMHousekeeping removeStagingIn:staging changedBefore:launched];
        WQMAssert(![fm fileExistsAtPath:earlierCopy] && ![fm fileExistsAtPath:earlierContainer],
                  @"staging from before this launch is cleared at once, whatever its age");
        WQMAssert([fm fileExistsAtPath:current], @"staging of this launch is kept");

        // Diagnostics left in Documents by 0.7.0 go; everything else stays.
        NSString *documents = WQMMakeDirectory(root, @"Documents", 0);
        for (NSString *name in @[@"perf-latest.log", @"scan-diag-latest.log", @"icon-diag-20261201.log",
                                 @"icon-dump-com.example.bin", @"icon-result-com.example.png", @"notes.txt", @"run-probe"]) {
            [@"x" writeToFile:[documents stringByAppendingPathComponent:name] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        [WQMHousekeeping removeLegacyDiagnosticsIn:documents];
        NSArray *left = [[fm contentsOfDirectoryAtPath:documents error:nil] sortedArrayUsingSelector:@selector(compare:)];
        WQMAssert([left isEqualToArray:@[@"notes.txt", @"run-probe"]], @"only 0.7.0 diagnostics are removed from Documents");

        [fm removeItemAtPath:root error:nil];

        if (gFailures == 0) fprintf(stdout, "WQMHousekeepingTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
