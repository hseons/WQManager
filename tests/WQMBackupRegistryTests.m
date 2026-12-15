#import <Foundation/Foundation.h>
#import "WQMBackupRegistry.h"
#import "WQMBackupStorage.h"

// The row form the registry file keeps (private to WQMBackupRegistry.m).
@interface WQMBackupRegistryEntry (Testing)
- (NSDictionary *)dictionary;
+ (instancetype)entryWithKey:(NSString *)key dictionary:(NSDictionary *)row;
@end

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static WQMBackupRegistryEntry *WQMEntry(NSString *path, WQMBackupOrigin origin, NSString *fingerprint)
{
    WQMBackupRegistryEntry *entry = [WQMBackupRegistryEntry new];
    entry.relativePath = path;
    entry.origin = origin;
    entry.fingerprint = fingerprint;
    entry.bundleIdentifier = @"com.example.app";
    entry.displayName = @"示例 App";
    entry.scopeCode = @"quick";
    entry.requestedParts = @[@"Documents", @"Library"];
    entry.createdAt = [NSDate dateWithTimeIntervalSince1970:1700000000];
    entry.totalBytes = 4096;
    return entry;
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [WQMBackupStorage setHomeForTesting:home];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        [WQMBackupStorage prepareDirectories];
        [WQMBackupRegistry setPathForTesting:nil];
        NSString *registry = WQMBackupStorage.registryPath;
        NSString *previous = [[registry stringByDeletingPathExtension] stringByAppendingString:@".previous.plist"];
        NSString *library = WQMBackupStorage.libraryPath;
        NSString *one = [library stringByAppendingPathComponent:@"com.example.app/20261201-100000-000"];
        NSString *two = [library stringByAppendingPathComponent:@"_encrypted/0B5E7C2A-0000-4000-8000-000000000001"];

        WQMAssert(!WQMBackupRegistry.damaged && ![WQMBackupRegistry entryForPath:one], @"a new registry is empty, not damaged");
        WQMAssert([WQMBackupRegistry originForPath:one fingerprint:@"aa"] == WQMBackupOriginUnverified,
                  @"an unregistered backup is unverified");

        [WQMBackupRegistry registerEntry:WQMEntry(one, WQMBackupOriginLocal, @"aa")];
        [WQMBackupRegistry registerEntry:WQMEntry(two, WQMBackupOriginSafety, @"bb")];
        WQMAssert([WQMBackupRegistry originForPath:one fingerprint:@"aa"] == WQMBackupOriginLocal &&
                  [WQMBackupRegistry originForPath:two fingerprint:@"bb"] == WQMBackupOriginSafety,
                  @"registered origins come back");
        WQMAssert([WQMBackupRegistry originForPath:one fingerprint:@"changed"] == WQMBackupOriginUnverified &&
                  [WQMBackupRegistry originForPath:one fingerprint:nil] == WQMBackupOriginUnverified,
                  @"a changed fingerprint makes a backup unverified");
        WQMAssert([[WQMBackupRegistry entryForPath:one].requestedParts isEqualToArray:@[@"Documents", @"Library"]] &&
                  [[WQMBackupRegistry entryForPath:one].displayName isEqualToString:@"示例 App"],
                  @"display fields are kept");
        WQMAssert([[WQMBackupRegistry entryForPath:one].relativePath isEqualToString:@"com.example.app/20261201-100000-000"],
                  @"entries are keyed relative to the library");
        // Files that kept changing during the backup: kept, and absent when there were none.
        WQMBackupRegistryEntry *changing = WQMEntry(two, WQMBackupOriginLocal, @"cc");
        changing.changedDuringBackupCount = 3;
        WQMAssert(![WQMEntry(one, WQMBackupOriginLocal, @"aa").dictionary objectForKey:@"ChangedDuringBackup"],
                  @"no changed-file count is written when there was none");
        WQMBackupRegistryEntry *back = [WQMBackupRegistryEntry entryWithKey:@"k" dictionary:changing.dictionary];
        WQMAssert(back.changedDuringBackupCount == 3, @"the changed-file count survives a round trip");
        NSMutableDictionary *odd = [changing.dictionary mutableCopy];
        odd[@"ChangedDuringBackup"] = @"3";
        WQMAssert([WQMBackupRegistryEntry entryWithKey:@"k" dictionary:odd].changedDuringBackupCount == 0,
                  @"a changed-file count that is not a number reads as none");

        // Read again from disk.
        [WQMBackupRegistry setPathForTesting:nil];
        WQMAssert([WQMBackupRegistry originForPath:two fingerprint:@"bb"] == WQMBackupOriginSafety, @"the registry survives a relaunch");
        NSNumber *excluded = nil;
        [[NSURL fileURLWithPath:registry] getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:NULL];
        WQMAssert(excluded.boolValue, @"the registry stays out of system backups");
        WQMAssert([fm fileExistsAtPath:previous], @"the previous version is kept");

        // The library moved into Files: entries follow it.
        WQMAssert([WQMBackupStorage setShowsInFiles:YES error:NULL], @"the library can be shown");
        NSString *moved = [WQMBackupStorage.libraryPath stringByAppendingPathComponent:@"com.example.app/20261201-100000-000"];
        WQMAssert([WQMBackupRegistry originForPath:moved fingerprint:@"aa"] == WQMBackupOriginLocal, @"entries follow the library");
        [WQMBackupStorage setShowsInFiles:NO error:NULL];

        // Current version damaged: the previous one is used.
        [WQMBackupRegistry registerEntry:WQMEntry([library stringByAppendingPathComponent:@"com.example.app/3"], WQMBackupOriginImported, @"cc")];
        [@"garbage" writeToFile:registry atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [WQMBackupRegistry setPathForTesting:nil];
        WQMAssert(!WQMBackupRegistry.damaged && [WQMBackupRegistry originForPath:one fingerprint:@"aa"] == WQMBackupOriginLocal,
                  @"a damaged current version falls back to the previous one");

        // Both damaged: everything unverified, and the state is reported.
        [@"garbage" writeToFile:previous atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [WQMBackupRegistry setPathForTesting:nil];
        WQMAssert(WQMBackupRegistry.damaged && [WQMBackupRegistry originForPath:one fingerprint:@"aa"] == WQMBackupOriginUnverified,
                  @"with both versions unreadable every backup is unverified");

        // Removal.
        [WQMBackupRegistry registerEntry:WQMEntry(one, WQMBackupOriginLocal, @"aa")];
        [WQMBackupRegistry removeEntryForPath:one];
        WQMAssert(![WQMBackupRegistry entryForPath:one], @"entries can be removed");

        [fm removeItemAtPath:home error:NULL];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        if (gFailures == 0) fprintf(stdout, "WQMBackupRegistryTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
