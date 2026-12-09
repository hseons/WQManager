#import "WQMBackupFileRecovery.h"
#import "WQMBackupStore.h"

static const NSUInteger WQMRecoveryBackupLimit = 100;
static const NSUInteger WQMRecoveryFileLimit = 60000;

@interface WQMBackupFileVersion ()
@property (nonatomic, strong, readwrite) WQMBackupRecord *backup;
@property (nonatomic, strong, readwrite) WQMFileEntry *entry;
@end

@implementation WQMBackupFileVersion
@end

@interface WQMBackupFileRecovery ()
@property (nonatomic, readwrite) BOOL partial;
@property (nonatomic, readwrite) NSUInteger backupCount;
@property (nonatomic, copy) NSArray<NSArray<WQMBackupFileVersion *> *> *groups;
@end

/// Encrypted backups are read through WQMEncryptedCatalog, looked up by name so this index (and
/// its tests) does not depend on the encryption code.
@protocol WQMRecoveryEncryptedSource
+ (nullable WQMFileCatalog *)catalogForBackup:(WQMBackupRecord *)backup error:(NSString **)error;
+ (BOOL)copyFile:(NSString *)relativePath ofBackup:(WQMBackupRecord *)backup toURL:(NSURL *)destination error:(NSString **)error;
@end

static Class<WQMRecoveryEncryptedSource> WQMRecoveryEncrypted(void)
{
    return (Class<WQMRecoveryEncryptedSource>)NSClassFromString(@"WQMEncryptedCatalog");
}

static BOOL WQMRecoveryContainsFile(WQMBackupRecord *backup, NSString *path)
{
    for (NSString *part in backup.parts) {
        if ([path hasPrefix:[part stringByAppendingString:@"/"]]) return YES;
    }
    return NO;
}

@implementation WQMBackupFileRecovery

+ (instancetype)indexBackups:(NSArray<WQMBackupRecord *> *)backups
                cancellation:(WQMFileCatalogCancellation *)cancellation
{
    WQMBackupFileRecovery *index = [self new];
    NSArray<WQMBackupRecord *> *ordered = [backups sortedArrayUsingComparator:
        ^NSComparisonResult(WQMBackupRecord *a, WQMBackupRecord *b) {
            NSComparisonResult dateOrder = [b.createdAt compare:a.createdAt];
            return dateOrder == NSOrderedSame ? [a.path compare:b.path] : dateOrder;
        }];
    NSMutableDictionary<NSArray<NSString *> *, NSMutableArray<WQMBackupFileVersion *> *> *groups = [NSMutableDictionary new];
    NSMutableArray<NSArray<WQMBackupFileVersion *> *> *result = [NSMutableArray new];
    NSUInteger count = 0;
    for (WQMBackupRecord *backup in ordered) {
        if (cancellation.cancelled || index.backupCount >= WQMRecoveryBackupLimit || count >= WQMRecoveryFileLimit) {
            index.partial = YES;
            break;
        }
        @autoreleasepool {
            index.backupCount++;
            WQMFileCatalog *catalog = backup.encrypted ? [WQMRecoveryEncrypted() catalogForBackup:backup error:NULL]
                                                       : [WQMFileCatalog scanRoot:backup.path cancellation:cancellation];
            index.partial = index.partial || !catalog.complete;
            for (WQMFileEntry *entry in catalog.files) {
                if (cancellation.cancelled) break;
                if (!WQMRecoveryContainsFile(backup, entry.relativePath)) continue;
                if (count >= WQMRecoveryFileLimit) { index.partial = YES; break; }
                NSArray *key = @[backup.bundleIdentifier, entry.relativePath];
                NSMutableArray<WQMBackupFileVersion *> *versions = groups[key];
                if (!versions) {
                    versions = [NSMutableArray new];
                    groups[key] = versions;
                    [result addObject:versions];
                }
                WQMBackupFileVersion *version = [WQMBackupFileVersion new];
                version.backup = backup;
                version.entry = entry;
                [versions addObject:version];
                count++;
            }
        }
    }
    index.groups = result;
    return index;
}

- (NSArray<NSArray<WQMBackupFileVersion *> *> *)groupsMatchingQuery:(NSString *)query
                                                           category:(WQMFileCategory)category
                                                              limit:(NSUInteger)limit
                                                            hasMore:(BOOL *)hasMore
{
    *hasMore = NO;
    NSMutableArray *matches = [NSMutableArray new];
    NSArray<NSString *> *terms = [query componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    for (NSArray<WQMBackupFileVersion *> *group in self.groups) {
        WQMBackupFileVersion *latest = group.firstObject;
        NSString *path = latest.entry.relativePath;
        if (category != WQMFileCategoryAll && [WQMFileAudit categoryForPath:path] != category) continue;
        NSString *text = [NSString stringWithFormat:@"%@ %@ %@", latest.backup.displayName, latest.backup.bundleIdentifier, path];
        BOOL matched = YES;
        for (NSString *term in terms) {
            if (term.length && [text rangeOfString:term options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location == NSNotFound) {
                matched = NO;
                break;
            }
        }
        if (!matched) continue;
        if (matches.count == limit) { *hasMore = YES; break; }
        [matches addObject:group];
    }
    return matches;
}

+ (NSURL *)stageVersion:(WQMBackupFileVersion *)version cancellation:(WQMFileCatalogCancellation *)cancellation
{
    if (cancellation.cancelled || !WQMRecoveryContainsFile(version.backup, version.entry.relativePath)) return nil;
    NSString *scope = [@"WQMExport-Recovery-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSURL *folder = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
                     URLByAppendingPathComponent:scope isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:NO
                                                attributes:@{NSFilePosixPermissions:@0700} error:NULL]) return nil;
    NSURL *file = [folder URLByAppendingPathComponent:version.entry.relativePath.lastPathComponent isDirectory:NO];
    BOOL copied = version.backup.encrypted
        ? [WQMRecoveryEncrypted() copyFile:version.entry.relativePath ofBackup:version.backup toURL:file error:NULL]
        : [WQMFileCatalog copyEntry:version.entry root:version.backup.path toURL:file cancellation:cancellation];
    if (copied) return file;
    [self removeStagedFile:file];
    return nil;
}

+ (void)removeStagedFile:(NSURL *)file
{
    if (file) [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:NULL];
}
@end
