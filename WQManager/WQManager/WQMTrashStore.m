//
//  WQMTrashStore.m
//  WQManager
//

#import "WQMTrashStore.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"
#import "WQMSharedInbox.h"
#include <stdio.h>
#include <unistd.h>

NSString *const WQMTrashStoreErrorDomain = @"WQMTrash";

static NSString *const kWQMTrashFolder = @"SpaceLensTrash";
static NSString *const kWQMTrashManifest = @"manifest.plist";
static NSString *const kWQMTrashManifestSource = @"Source";
static NSString *const kWQMTrashManifestCreated = @"Created";
static NSString *const kWQMTrashManifestItems = @"Items";
static NSString *const kWQMTrashItemName = @"Name";
static NSString *const kWQMTrashItemDisplayName = @"DisplayName";
static NSString *const kWQMTrashItemOriginalPath = @"OriginalPath";
static NSString *const kWQMTrashItemBundleIdentifier = @"BundleID";
static NSString *const kWQMTrashItemContainerPath = @"Container";
static NSString *const kWQMTrashItemContainerDevice = @"ContainerDevice";
static NSString *const kWQMTrashItemContainerInode = @"ContainerInode";
static NSString *const kWQMTrashItemBytes = @"Bytes";
static NSString *const kWQMTrashItemDirectory = @"Directory";
static NSString *const kWQMTrashItemOwners = @"Owners";

/// One name inside a folder: never a path, so it cannot lead out of the folder.
static BOOL WQMTrashLeafValid(NSString *leaf)
{
    return leaf.length && ![leaf isEqualToString:@"."] && ![leaf isEqualToString:@".."] &&
        [leaf rangeOfString:@"/"].location == NSNotFound && [leaf rangeOfString:@"\0"].location == NSNotFound;
}

@implementation WQMTrashItem
@end

@implementation WQMTrashSession
@end

@implementation WQMTrashStore

+ (NSString *)rootPath
{
    // Tests point the bin at a scratch directory so they never touch the real
    // library or the App Group.
    NSString *override = NSProcessInfo.processInfo.environment[@"WQM_TRASH_ROOT"];
    if (override.length) return override;
    NSURL *group = [NSFileManager.defaultManager
                    containerURLForSecurityApplicationGroupIdentifier:WQMSharedAppGroupIdentifier()];
    NSString *library = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    if (!group.path.length) return [library stringByAppendingPathComponent:kWQMTrashFolder];
    NSString *root = [group.path stringByAppendingPathComponent:kWQMTrashFolder];
    // A build signed with a group of its own used to fall back to the app's
    // Library, because only the default group was looked up. Bring that bin along.
    static dispatch_once_t adopted;
    dispatch_once(&adopted, ^{
        [self adoptSessionsFromLegacyRoot:[library stringByAppendingPathComponent:kWQMTrashFolder] intoRoot:root];
    });
    return root;
}

/// Moves every session of `legacyRoot` into `root` by rename, never replacing
/// one that is already there. What cannot be moved stays where it is.
+ (void)adoptSessionsFromLegacyRoot:(NSString *)legacyRoot intoRoot:(NSString *)root
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:legacyRoot error:NULL];
    if (!names.count || [legacyRoot isEqualToString:root]) return;
    if (![manager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]) return;
    for (NSString *name in names) {
        NSString *source = [legacyRoot stringByAppendingPathComponent:name];
        NSString *target = [root stringByAppendingPathComponent:name];
        for (NSInteger suffix = 2; [manager fileExistsAtPath:target] && suffix < 100; suffix++) {
            target = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%ld", name, (long)suffix]];
        }
        (void)renamex_np(source.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_EXCL);
    }
    (void)rmdir(legacyRoot.fileSystemRepresentation);
}

+ (nullable NSString *)createSessionForLevel:(nullable NSString *)level
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *root = [self rootPath];
    [manager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];

    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    stamp.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *leaf = level.lastPathComponent.length ? level.lastPathComponent : @"container";
    NSString *name = [NSString stringWithFormat:@"%@-%@", [stamp stringFromDate:NSDate.date], leaf];
    NSString *path = [root stringByAppendingPathComponent:name];
    NSInteger suffix = 2;
    while ([manager fileExistsAtPath:path]) {
        path = [root stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@-%ld", name, (long)suffix]];
        suffix += 1;
    }
    if (![manager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL]) {
        return nil;
    }
    return path;
}

+ (BOOL)recordSession:(NSString *)sessionPath
               source:(nullable NSString *)sourcePath
                items:(NSArray<NSDictionary<NSString *, id> *> *)items
{
    if (!sessionPath.length) return NO;
    NSDictionary *manifest = @{
        kWQMTrashManifestSource: sourcePath ?: @"",
        kWQMTrashManifestCreated: [NSDate date],
        kWQMTrashManifestItems: items ?: @[],
    };
    return [manifest writeToFile:[sessionPath stringByAppendingPathComponent:kWQMTrashManifest]
                       atomically:YES];
}

+ (nullable NSString *)prepareSessionForLevel:(nullable NSString *)level
                                       source:(nullable NSString *)sourcePath
                                        items:(NSArray<NSDictionary<NSString *, id> *> *)items
{
    if (!items.count) return nil;
    NSString *session = [self createSessionForLevel:level];
    if (!session) return nil;
    if (![self recordSession:session source:sourcePath items:items]) {
        [self discardEmptySessionAtPath:session];
        return nil;
    }
    return session;
}

+ (void)discardEmptySessionAtPath:(NSString *)sessionPath
{
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:sessionPath error:NULL];
    if (!entries) return;
    if ([entries isEqualToArray:@[kWQMTrashManifest]]) {
        NSString *manifest = [sessionPath stringByAppendingPathComponent:kWQMTrashManifest];
        if (unlink(manifest.fileSystemRepresentation) != 0) return;
    } else if (entries.count) {
        return;
    }
    (void)rmdir(sessionPath.fileSystemRepresentation);
}

+ (NSArray<WQMTrashSession *> *)sessions
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *root = [self rootPath];
    NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:root error:NULL] ?: @[];
    NSMutableArray<WQMTrashSession *> *sessions = [NSMutableArray new];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) continue;
        NSString *path = [root stringByAppendingPathComponent:name];
        BOOL directory = NO;
        if (![manager fileExistsAtPath:path isDirectory:&directory] || !directory) continue;

        WQMTrashSession *session = [WQMTrashSession new];
        session.name = name;
        session.path = path;
        NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
        session.createdAt = attributes[NSFileCreationDate] ?: attributes[NSFileModificationDate] ?: NSDate.date;

        NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:
                                  [path stringByAppendingPathComponent:kWQMTrashManifest]];
        NSString *source = manifest[kWQMTrashManifestSource];
        session.sourcePath = [source isKindOfClass:NSString.class] && [source length] ? source : nil;
        NSArray *entries = [manifest[kWQMTrashManifestItems] isKindOfClass:NSArray.class]
            ? manifest[kWQMTrashManifestItems] : nil;

        NSMutableArray<WQMTrashItem *> *items = [NSMutableArray new];
        unsigned long long total = 0;
        if (entries) {
            for (id entry in entries) {
                if (![entry isKindOfClass:NSDictionary.class]) continue;
                NSString *itemName = entry[kWQMTrashItemName];
                // The manifest sits in a container the share extension can also
                // write to. A name that is a path could point outside the bin.
                if (![itemName isKindOfClass:NSString.class] || !WQMTrashLeafValid(itemName)) continue;
                WQMTrashItem *item = [WQMTrashItem new];
                NSString *displayName = entry[kWQMTrashItemDisplayName];
                item.name = [displayName isKindOfClass:NSString.class] && displayName.length ? displayName : itemName;
                item.path = [path stringByAppendingPathComponent:itemName];
                item.directory = [entry[kWQMTrashItemDirectory] boolValue];
                item.bytes = [entry[kWQMTrashItemBytes] unsignedLongLongValue];
                NSString *original = entry[kWQMTrashItemOriginalPath];
                item.originalPath = [original isKindOfClass:NSString.class] && original.length
                    ? original
                    : session.sourcePath ? [session.sourcePath stringByAppendingPathComponent:itemName] : nil;
                NSString *bundleIdentifier = entry[kWQMTrashItemBundleIdentifier];
                NSString *container = entry[kWQMTrashItemContainerPath];
                item.bundleIdentifier = [bundleIdentifier isKindOfClass:NSString.class] ? bundleIdentifier : nil;
                item.containerPath = [container isKindOfClass:NSString.class] && container.isAbsolutePath ? container : nil;
                item.containerDevice = (dev_t)[entry[kWQMTrashItemContainerDevice] unsignedLongLongValue];
                item.containerInode = (ino_t)[entry[kWQMTrashItemContainerInode] unsignedLongLongValue];
                id ownerList = entry[kWQMTrashItemOwners];
                if ([ownerList isKindOfClass:NSArray.class]) {
                    NSMutableArray<NSString *> *owners = [NSMutableArray new];
                    for (id owner in ownerList) {
                        if ([owner isKindOfClass:NSString.class] && [owner length]) [owners addObject:owner];
                    }
                    item.owners = owners;
                }
                if (![manager fileExistsAtPath:item.path]) continue;
                total += item.bytes;
                [items addObject:item];
            }
        } else {
            // Session recorded before manifests existed: list whatever is there
            // and let the user delete it, but do not guess where it came from.
            NSArray<NSString *> *children = [manager contentsOfDirectoryAtPath:path error:NULL] ?: @[];
            for (NSString *child in children) {
                if ([child isEqualToString:kWQMTrashManifest] || [child hasPrefix:@"."]) continue;
                WQMTrashItem *item = [WQMTrashItem new];
                item.name = child;
                item.path = [path stringByAppendingPathComponent:child];
                BOOL childDirectory = NO;
                if (![manager fileExistsAtPath:item.path isDirectory:&childDirectory]) continue;
                item.directory = childDirectory;
                item.bytes = childDirectory
                    ? WQMAppsSupportTreeSize(item.path)
                    : [[manager attributesOfItemAtPath:item.path error:NULL][NSFileSize]
                       unsignedLongLongValue];
                total += item.bytes;
                [items addObject:item];
            }
        }
        if (!items.count) continue;
        session.items = items;
        session.totalBytes = total;
        [sessions addObject:session];
    }
    [sessions sortUsingComparator:^NSComparisonResult(WQMTrashSession *a, WQMTrashSession *b) {
        return [b.createdAt compare:a.createdAt];
    }];
    return sessions;
}

+ (NSUInteger)itemCount
{
    NSUInteger count = 0;
    for (WQMTrashSession *session in [self sessions]) count += session.items.count;
    return count;
}

+ (unsigned long long)totalBytes
{
    unsigned long long total = 0;
    for (WQMTrashSession *session in [self sessions]) total += session.totalBytes;
    return total;
}

static BOOL WQMTrashFail(NSError *_Nullable *_Nullable error, WQMTrashRestoreError code, NSString *reason)
{
    if (error) {
        *error = [NSError errorWithDomain:WQMTrashStoreErrorDomain
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey: reason}];
    }
    return NO;
}

+ (BOOL)restoreItem:(WQMTrashItem *)item error:(NSError *_Nullable *_Nullable)error
{
    if (!item.originalPath.length || !item.originalPath.isAbsolutePath) {
        return WQMTrashFail(error, WQMTrashRestoreErrorUnknownDestination, @"unknown destination");
    }
    NSString *leaf = item.originalPath.lastPathComponent;
    NSString *storedLeaf = item.path.lastPathComponent;
    if (!WQMTrashLeafValid(leaf) || !WQMTrashLeafValid(storedLeaf)) {
        return WQMTrashFail(error, WQMTrashRestoreErrorUnknownDestination, @"unknown destination");
    }
    NSString *folder = item.originalPath.stringByDeletingLastPathComponent;

    // The destination folder is opened, never created: a folder that is gone
    // was deleted on purpose, and rebuilding it would put data where no app
    // expects it.
    int parent = -1;
    if (item.containerPath.length) {
        int root = WQOpenDirectoryNoLinks(item.containerPath);
        struct stat st;
        if (root < 0 || fstat(root, &st) != 0 || !S_ISDIR(st.st_mode) ||
            st.st_dev != item.containerDevice || st.st_ino != item.containerInode) {
            if (root >= 0) close(root);
            return WQMTrashFail(error, WQMTrashRestoreErrorContainerChanged, @"container changed");
        }
        NSString *relative = WQRelativePathInside(item.containerPath, folder);
        parent = relative ? WQOpenDirectoryBelow(root, relative) : -1;
        close(root);
    } else {
        parent = WQOpenDirectoryNoLinks(folder);
    }
    if (parent < 0) {
        return WQMTrashFail(error, WQMTrashRestoreErrorDestinationFolderUnavailable, @"destination folder unavailable");
    }
    struct stat existing;
    if (fstatat(parent, leaf.fileSystemRepresentation, &existing, AT_SYMLINK_NOFOLLOW) == 0) {
        close(parent);
        return WQMTrashFail(error, WQMTrashRestoreErrorDestinationExists, @"destination exists");
    }
    int session = WQOpenDirectoryNoLinks(item.path.stringByDeletingLastPathComponent);
    if (session < 0) {
        close(parent);
        return WQMTrashFail(error, WQMTrashRestoreErrorItemMissing, @"item missing");
    }
    // RENAME_EXCL closes the window between the check above and the move.
    if (renameatx_np(session, storedLeaf.fileSystemRepresentation,
                     parent, leaf.fileSystemRepresentation, RENAME_EXCL) != 0) {
        int err = errno;
        close(session);
        close(parent);
        if (err == EEXIST) return WQMTrashFail(error, WQMTrashRestoreErrorDestinationExists, @"destination exists");
        if (err == ENOENT) return WQMTrashFail(error, WQMTrashRestoreErrorItemMissing, @"item missing");
        if (err == EXDEV) return WQMTrashFail(error, WQMTrashRestoreErrorCrossDevice, @"cross device");
        return WQMTrashFail(error, WQMTrashRestoreErrorFailed, [NSString stringWithUTF8String:strerror(err)] ?: @"failed");
    }
    WQSyncDirectory(parent);
    close(session);
    close(parent);
    [self removeEmptySessionDirectoriesForItem:item];
    return YES;
}

+ (void)removeEmptySessionDirectoriesForItem:(WQMTrashItem *)item
{
    NSString *directory = [item.path stringByDeletingLastPathComponent];
    NSArray<NSString *> *left = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory
                                                                                 error:NULL] ?: @[];
    NSMutableArray<NSString *> *real = [NSMutableArray new];
    for (NSString *name in left) {
        if (![name hasPrefix:@"."]) [real addObject:name];
    }
    if (real.count == 1 && [real.firstObject isEqualToString:kWQMTrashManifest]) {
        [NSFileManager.defaultManager removeItemAtPath:directory error:NULL];
    }
}

+ (BOOL)removeItem:(WQMTrashItem *)item
{
    if (!item.path.length) return NO;
    struct stat st;
    BOOL removed = [NSFileManager.defaultManager removeItemAtPath:item.path error:NULL] ||
        (lstat(item.path.fileSystemRepresentation, &st) != 0 && errno == ENOENT);
    if (removed) [self removeEmptySessionDirectoriesForItem:item];
    return removed;
}

+ (BOOL)emptyAll
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *root = [self rootPath];
    NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:root error:NULL] ?: @[];
    BOOL emptied = YES;
    for (NSString *name in names) {
        NSString *path = [root stringByAppendingPathComponent:name];
        struct stat st;
        if (![manager removeItemAtPath:path error:NULL] &&
            !(lstat(path.fileSystemRepresentation, &st) != 0 && errno == ENOENT)) emptied = NO;
    }
    return emptied;
}

@end
