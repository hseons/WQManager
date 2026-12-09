#import "WQMStorageService.h"
#import "WQMBackupStore.h"
#import "WQAppsSupport.h"
#import "WQMSharedInbox.h"
#import "WQMBackupStorage.h"

static NSString *gWQMStorageBackupRoot;
static NSString *gWQMStorageTemporaryRoot;

BOOL WQMStorageReasonIsSafetyBackup(NSString *reason)
{
    return [reason isEqualToString:@"恢复前自动安全备份"] ||
           [reason isEqualToString:@"Automatic safety backup before restore"];
}

@implementation WQMStorageBreakdown
@end

@implementation WQMStorageService

+ (void)setRootsForTesting:(NSString *)backupRoot temporaryRoot:(NSString *)temporaryRoot
{
    gWQMStorageBackupRoot = [backupRoot copy];
    gWQMStorageTemporaryRoot = [temporaryRoot copy];
}

+ (NSString *)backupRoot
{
    return gWQMStorageBackupRoot.length ? gWQMStorageBackupRoot : WQMBackupStore.backupRoot;
}

/// Copies of interrupted backups. Since 0.7.1 they are made here rather than
/// next to the published backups.
+ (NSArray<NSString *> *)stagingLeftovers
{
    NSString *staging = WQMBackupStorage.stagingPath;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:staging error:nil] ?: @[]) {
        if (([name hasPrefix:@"."] || [name hasPrefix:@"Encrypt-"]) && ![name isEqualToString:@".DS_Store"]) {
            [paths addObject:[staging stringByAppendingPathComponent:name]];
        }
    }
    return paths;
}

+ (NSString *)temporaryRoot
{
    return gWQMStorageTemporaryRoot.length ? gWQMStorageTemporaryRoot : NSTemporaryDirectory();
}

+ (NSString *)cacheRoot
{
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory,
                                                                     NSUserDomainMask, YES);
    return paths.firstObject;
}

+ (BOOL)isTemporaryDirectoryName:(NSString *)name
{
    return [name hasPrefix:@"WQMImport-"] || [name hasPrefix:@"WQMExport-"] ||
           [name hasPrefix:@"WQMSharedImport-"];
}

+ (WQMStorageBreakdown *)breakdown
{
    WQMStorageBreakdown *breakdown = [WQMStorageBreakdown new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [self backupRoot];

    NSArray<NSString *> *bundleNames = [fm contentsOfDirectoryAtPath:root error:nil] ?: @[];
    for (NSString *bundleName in bundleNames) {
        if ([bundleName hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleName]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleName];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:bundlePath isDirectory:&isDirectory] || !isDirectory) continue;

        NSArray<NSString *> *children = [fm contentsOfDirectoryAtPath:bundlePath error:nil] ?: @[];
        for (NSString *child in children) {
            NSString *path = [bundlePath stringByAppendingPathComponent:child];
            unsigned long long bytes = WQMAppsSupportTreeSize(path);
            if ([child hasPrefix:@"."]) {
                breakdown.incompleteBytes += bytes;
                breakdown.incompleteCount += 1;
                continue;
            }
            WQMBackupRecord *record = [WQMBackupRecord recordAtPath:path error:nil];
            if (!record) {
                breakdown.invalidBytes += bytes;
                breakdown.invalidCount += 1;
                continue;
            }
            breakdown.backupBytes += bytes;
            breakdown.backupCount += 1;
            // The registry says which are safety backups, not the manifest's wording (§9.3).
            if (record.origin == WQMBackupOriginSafety) {
                breakdown.safetyBytes += bytes;
                breakdown.safetyCount += 1;
            }
        }
    }

    for (NSString *path in [self stagingLeftovers]) {
        breakdown.incompleteBytes += WQMAppsSupportTreeSize(path);
        breakdown.incompleteCount += 1;
    }
    NSString *encrypted = [root stringByAppendingPathComponent:@"_encrypted"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:encrypted error:nil] ?: @[]) {
        NSString *path = [encrypted stringByAppendingPathComponent:name];
        if ([name hasPrefix:@"."] || ![WQMBackupStore isEncryptedBackupAtPath:path]) continue;
        unsigned long long bytes = WQMAppsSupportTreeSize(path);
        breakdown.backupBytes += bytes;
        breakdown.backupCount += 1;
        if ([WQMBackupRecord encryptedRecordAtPath:path].origin == WQMBackupOriginSafety) {
            breakdown.safetyBytes += bytes;
            breakdown.safetyCount += 1;
        }
    }

    NSString *temporaryRoot = [self temporaryRoot];
    NSArray<NSString *> *temporaryNames = [fm contentsOfDirectoryAtPath:temporaryRoot error:nil] ?: @[];
    for (NSString *name in temporaryNames) {
        if (![self isTemporaryDirectoryName:name]) continue;
        NSString *path = [temporaryRoot stringByAppendingPathComponent:name];
        breakdown.temporaryBytes += WQMAppsSupportTreeSize(path);
        breakdown.temporaryCount += 1;
    }

    NSString *inbox = [WQMSharedInbox inboxPath];
    if (inbox.length) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:inbox error:nil] ?: @[]) {
            BOOL isBackup = [name.pathExtension caseInsensitiveCompare:@"wqbackup"] == NSOrderedSame;
            BOOL isIncoming = [name hasPrefix:@"."] && [name hasSuffix:@".incoming"];
            if (!isBackup && !isIncoming) continue;
            breakdown.temporaryBytes += WQMAppsSupportTreeSize(
                [inbox stringByAppendingPathComponent:name]);
            breakdown.temporaryCount += 1;
        }
    }

    NSString *cacheRoot = [self cacheRoot];
    if (cacheRoot.length) breakdown.cacheBytes = WQMAppsSupportTreeSize(cacheRoot);
    return breakdown;
}

+ (BOOL)cleanupWithOptions:(WQMStorageCleanupOptions)options
                   excluding:(NSSet<NSString *> *)protectedPaths
                  freedBytes:(unsigned long long *)freedBytes
                       error:(NSError **)error
{
    (void)error;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableSet<NSString *> *protected = [NSMutableSet set];
    for (NSString *path in protectedPaths) {
        if ([path isKindOfClass:NSString.class] && path.length) {
            [protected addObject:path.stringByStandardizingPath];
        }
    }

    unsigned long long freed = 0;
    NSString *root = [self backupRoot];
    NSArray<NSString *> *bundleNames = [fm contentsOfDirectoryAtPath:root error:nil] ?: @[];
    for (NSString *bundleName in bundleNames) {
        if ([bundleName hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleName]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleName];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:bundlePath isDirectory:&isDirectory] || !isDirectory) continue;

        NSArray<NSString *> *children = [fm contentsOfDirectoryAtPath:bundlePath error:nil] ?: @[];
        for (NSString *child in children) {
            NSString *path = [bundlePath stringByAppendingPathComponent:child];
            if ([protected containsObject:path.stringByStandardizingPath]) continue;
            BOOL remove = NO;
            if ([child hasPrefix:@"."]) {
                remove = (options & WQMStorageCleanupIncomplete) != 0;
            } else if (![WQMBackupRecord recordAtPath:path error:nil]) {
                remove = (options & WQMStorageCleanupInvalid) != 0;
            }
            if (!remove) continue;
            freed += WQMAppsSupportTreeSize(path);
            [fm removeItemAtPath:path error:nil];
        }
        if (options != 0 &&
            [fm contentsOfDirectoryAtPath:bundlePath error:nil].count == 0) {
            [fm removeItemAtPath:bundlePath error:nil];
        }
    }

    if (options & WQMStorageCleanupIncomplete) {
        for (NSString *path in [self stagingLeftovers]) {
            if ([protected containsObject:path.stringByStandardizingPath]) continue;
            freed += WQMAppsSupportTreeSize(path);
            [fm removeItemAtPath:path error:nil];
        }
    }

    NSString *temporaryRoot = [self temporaryRoot];
    if (temporaryRoot.length && (options & WQMStorageCleanupTemporary)) {
        NSArray<NSString *> *temporaryNames = [fm contentsOfDirectoryAtPath:temporaryRoot error:nil] ?: @[];
        for (NSString *name in temporaryNames) {
            if (![self isTemporaryDirectoryName:name]) continue;
            NSString *path = [temporaryRoot stringByAppendingPathComponent:name];
            if ([protected containsObject:path.stringByStandardizingPath]) continue;
            if ([name hasPrefix:@"WQMSharedImport-"]) {
                NSDate *modified = [fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
                if (![modified isKindOfClass:NSDate.class] ||
                    -modified.timeIntervalSinceNow < 300) {
                    continue;
                }
            }
            freed += WQMAppsSupportTreeSize(path);
            [fm removeItemAtPath:path error:nil];
        }
        unsigned long long inboxFreed = 0;
        [WQMSharedInbox purgeStaleItemsOlderThan:3600 freedBytes:&inboxFreed];
        freed += inboxFreed;
    }

    if (freedBytes) *freedBytes = freed;
    return YES;
}

+ (NSArray<WQMBackupRecord *> *)recordsInBackupRoot
{
    NSMutableArray<WQMBackupRecord *> *records = [NSMutableArray new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [self backupRoot];
    for (NSString *bundleName in [fm contentsOfDirectoryAtPath:root error:nil] ?: @[]) {
        if ([bundleName hasPrefix:@"."] || [@[@"_encrypted", @"_keys"] containsObject:bundleName]) continue;  // not bundles
        NSString *bundlePath = [root stringByAppendingPathComponent:bundleName];
        BOOL isDirectory = NO;
        if (![fm fileExistsAtPath:bundlePath isDirectory:&isDirectory] || !isDirectory) continue;
        for (NSString *child in [fm contentsOfDirectoryAtPath:bundlePath error:nil] ?: @[]) {
            if ([child hasPrefix:@"."]) continue;
            WQMBackupRecord *record = [WQMBackupRecord
                recordAtPath:[bundlePath stringByAppendingPathComponent:child] error:nil];
            if (record) [records addObject:record];
        }
    }
    // Encrypted backups count too: retention applies to them, from the registry.
    NSString *encrypted = [root stringByAppendingPathComponent:@"_encrypted"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:encrypted error:nil] ?: @[]) {
        if ([name hasPrefix:@"."]) continue;
        WQMBackupRecord *record = [WQMBackupRecord encryptedRecordAtPath:[encrypted stringByAppendingPathComponent:name]];
        // A placeholder (unregistered) has no app or scope to group by: never pruned.
        if (record.bundleIdentifier.length) [records addObject:record];
    }
    return records;
}

+ (NSUInteger)pruneSafetyBackupsKeeping:(NSUInteger)keep
                              excluding:(NSSet<NSString *> *)protectedPaths
                            deletedBytes:(unsigned long long *)deletedBytes
{
    @synchronized(WQMBackupStore.class) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSMutableSet<NSString *> *protected = [NSMutableSet set];
        for (NSString *path in protectedPaths) {
            if ([path isKindOfClass:NSString.class] && path.length) {
                [protected addObject:path.stringByStandardizingPath];
            }
        }

        NSMutableDictionary<NSString *, NSMutableArray<WQMBackupRecord *> *> *groups = [NSMutableDictionary new];
        for (WQMBackupRecord *record in [self recordsInBackupRoot]) {
            // Only what the registry holds as this device's safety backups: an imported backup
            // carrying the same wording (and a future date) neither counts nor pushes one out.
            if (record.origin != WQMBackupOriginSafety || record.protectedBackup) continue;
            NSMutableArray *group = groups[record.bundleIdentifier];
            if (!group) {
                group = [NSMutableArray new];
                groups[record.bundleIdentifier] = group;
            }
            [group addObject:record];
        }

        NSUInteger removed = 0;
        unsigned long long freed = 0;
        for (NSMutableArray<WQMBackupRecord *> *group in groups.allValues) {
            [group sortUsingComparator:^NSComparisonResult(WQMBackupRecord *a, WQMBackupRecord *b) {
                return [b.createdAt compare:a.createdAt];
            }];
            for (NSUInteger index = keep; index < group.count; index++) {
                WQMBackupRecord *record = group[index];
                if ([protected containsObject:record.path.stringByStandardizingPath]) continue;
                freed += WQMAppsSupportTreeSize(record.path);
                if ([fm removeItemAtPath:record.path error:nil]) {
                    removed += 1;
                    [WQMBackupRegistry removeEntryForPath:record.path];
                }
            }
        }
        if (deletedBytes) *deletedBytes = freed;
        return removed;
    }
}


+ (NSUInteger)pruneBackupsKeeping:(NSUInteger)keep
                        excluding:(NSSet<NSString *> *)protectedPaths
                     deletedBytes:(unsigned long long *)deletedBytes
{
    @synchronized(WQMBackupStore.class) {
        if (keep == 0) return 0;
        NSFileManager *fm = NSFileManager.defaultManager;
        NSMutableSet<NSString *> *protected = [NSMutableSet set];
        for (NSString *path in protectedPaths) {
            if ([path isKindOfClass:NSString.class] && path.length) {
                [protected addObject:path.stringByStandardizingPath];
            }
        }

        NSMutableDictionary<NSString *, NSMutableArray<WQMBackupRecord *> *> *groups = [NSMutableDictionary new];
        for (WQMBackupRecord *record in [self recordsInBackupRoot]) {
            // Safety backups have their own limit; anything worded as one is left alone here too.
            if (record.origin == WQMBackupOriginSafety || WQMStorageReasonIsSafetyBackup(record.reason) ||
                record.protectedBackup) continue;
            NSData *selection = [NSPropertyListSerialization dataWithPropertyList:record.requestedParts
                format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
            NSString *key = [NSString stringWithFormat:@"%@|%@|%@", record.bundleIdentifier ?: @"",
                             record.scopeCode ?: @"", [selection base64EncodedStringWithOptions:0] ?: @""];
            NSMutableArray *group = groups[key];
            if (!group) {
                group = [NSMutableArray new];
                groups[key] = group;
            }
            [group addObject:record];
        }

        NSUInteger removed = 0;
        unsigned long long freed = 0;
        for (NSMutableArray<WQMBackupRecord *> *group in groups.allValues) {
            [group sortUsingComparator:^NSComparisonResult(WQMBackupRecord *a, WQMBackupRecord *b) {
                return [b.createdAt compare:a.createdAt];
            }];
            for (NSUInteger index = keep; index < group.count; index++) {
                WQMBackupRecord *record = group[index];
                if ([protected containsObject:record.path.stringByStandardizingPath]) continue;
                freed += WQMAppsSupportTreeSize(record.path);
                if ([fm removeItemAtPath:record.path error:nil]) {
                    removed += 1;
                    [WQMBackupRegistry removeEntryForPath:record.path];
                }
            }
        }
        if (deletedBytes) *deletedBytes = freed;
        return removed;
    }
}

@end
