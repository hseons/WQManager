#import "WQMBackupStorage.h"
#include <TargetConditionals.h>
#include <stdio.h>
#include <sys/stat.h>

NSNotificationName const WQMBackupStorageDidChangeNotification = @"WQMBackupStorageDidChangeNotification";
NSErrorDomain const WQMBackupStorageErrorDomain = @"WQMBackupStorage";

/// The user's choice. The folder carrying the marker wins over it after a crash
/// between saving the choice and the rename (see +libraryPath).
static NSString *const kWQMShowsInFilesKey = @"WQMBackupsShowInFiles";
/// Whether the library goes into system backups. Off unless the user turns it
/// on; applied to the folder on every launch, whoever created the folder.
static NSString *const kWQMSystemBackupKey = @"WQMBackupsInSystemBackup";
/// Put in every library WQManager creates, so a folder of the same name made
/// by the user in the Files app is never taken for one.
static NSString *const kWQMLibraryMarker = @".wqmanager-library";
static NSString *gWQMStorageHome;

static BOOL WQMIsDirectory(NSString *path)
{
    struct stat info;
    return lstat(path.fileSystemRepresentation, &info) == 0 && S_ISDIR(info.st_mode);
}

static BOOL WQMIsLibrary(NSString *path)
{
    return WQMIsDirectory(path) &&
        [NSFileManager.defaultManager fileExistsAtPath:[path stringByAppendingPathComponent:kWQMLibraryMarker]];
}

/// A relative path that stays inside its folder.
static BOOL WQMRelativeValid(NSString *relative)
{
    if (!relative.length || [relative hasPrefix:@"/"]) return NO;
    for (NSString *component in relative.pathComponents) {
        if ([component isEqualToString:@".."] || [component isEqualToString:@"."]) return NO;
    }
    return [relative rangeOfString:@"\0"].location == NSNotFound;
}

static NSString *WQMStandardized(NSString *path)
{
    NSString *standard = path.stringByStandardizingPath;
    // NSHomeDirectory() and URLs disagree about /private on iOS.
    if ([standard hasPrefix:@"/private/var/"]) standard = [standard substringFromIndex:@"/private".length];
    return standard;
}

@implementation WQMBackupStorage

+ (void)setHomeForTesting:(NSString *)home
{
    gWQMStorageHome = [home copy];
}

+ (NSString *)home
{
    if (gWQMStorageHome.length) return gWQMStorageHome;
#if !TARGET_OS_IPHONE || TARGET_OS_SIMULATOR
    // For tests run on a Mac or in the simulator; an app on a device keeps to its own home
    // whatever environment it is launched with.
    NSString *environment = NSProcessInfo.processInfo.environment[@"WQM_STORAGE_HOME"];
    if (environment.length) return environment;
#endif
    return NSHomeDirectory();
}

+ (NSString *)documentsPath
{
    return [self.home stringByAppendingPathComponent:@"Documents"];
}

+ (NSString *)supportRoot
{
    return [[self.home stringByAppendingPathComponent:@"Library/Application Support"]
            stringByAppendingPathComponent:@"WQManager"];
}

+ (NSString *)hiddenLibraryPath { return [self.supportRoot stringByAppendingPathComponent:@"Backups"]; }
+ (NSString *)visibleLibraryPath { return [self.documentsPath stringByAppendingPathComponent:@"WQManager Backups"]; }
+ (NSString *)recoveryPath { return [self.supportRoot stringByAppendingPathComponent:@"RestoreRecovery"]; }
+ (NSString *)stagingPath { return [self.supportRoot stringByAppendingPathComponent:@"Staging"]; }
+ (NSString *)registryPath { return [self.supportRoot stringByAppendingPathComponent:@"BackupRegistry.plist"]; }
+ (NSString *)trashPath { return [self.supportRoot stringByAppendingPathComponent:@"Trash"]; }
+ (NSString *)keysPath { return [self.supportRoot stringByAppendingPathComponent:@"Keys"]; }
+ (NSString *)legacyLibraryPath { return [self.documentsPath stringByAppendingPathComponent:@"AppBackups"]; }
+ (NSString *)legacyRecoveryPath { return [self.documentsPath stringByAppendingPathComponent:@"RestoreRecovery"]; }

+ (NSString *)libraryPath
{
    BOOL wantsVisible = [NSUserDefaults.standardUserDefaults boolForKey:kWQMShowsInFilesKey];
    NSString *wanted = wantsVisible ? self.visibleLibraryPath : self.hiddenLibraryPath;
    NSString *other = wantsVisible ? self.hiddenLibraryPath : self.visibleLibraryPath;
    if (WQMIsDirectory(wanted)) return wanted;
    // Interrupted between saving the choice and moving the folder: the library
    // is still where it was.
    if (WQMIsLibrary(other)) return other;
    return wanted;
}

+ (NSArray<NSString *> *)protectedRoots
{
    return @[self.supportRoot, self.visibleLibraryPath, self.legacyLibraryPath, self.legacyRecoveryPath];
}

+ (BOOL)showsInFiles
{
    return [self.libraryPath isEqualToString:self.visibleLibraryPath];
}

+ (BOOL)includedInSystemBackup
{
    return [NSUserDefaults.standardUserDefaults boolForKey:kWQMSystemBackupKey];
}

+ (NSError *)errorWithCode:(WQMBackupStorageError)code underlying:(nullable NSError *)underlying
{
    NSMutableDictionary *info = [NSMutableDictionary new];
    if (underlying) info[NSUnderlyingErrorKey] = underlying;
    return [NSError errorWithDomain:WQMBackupStorageErrorDomain code:code userInfo:info];
}

+ (void)postChange
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStorageDidChangeNotification object:nil];
    });
}

+ (BOOL)setShowsInFiles:(BOOL)shows error:(NSError **)error
{
    @synchronized (self) {
        [self prepareDirectories];
        NSString *from = self.libraryPath;
        NSString *to = shows ? self.visibleLibraryPath : self.hiddenLibraryPath;
        if ([from isEqualToString:to]) {
            [NSUserDefaults.standardUserDefaults setBool:shows forKey:kWQMShowsInFilesKey];
            return YES;
        }
        NSFileManager *manager = NSFileManager.defaultManager;
        if (WQMIsDirectory(to)) {
            // Left empty by an earlier move: take its place. Anything else there
            // belongs to the user.
            NSArray *contents = [manager contentsOfDirectoryAtPath:to error:NULL];
            BOOL empty = contents && (contents.count == 0 ||
                (contents.count == 1 && [contents.firstObject isEqualToString:kWQMLibraryMarker]));
            if (!empty || ![manager removeItemAtPath:to error:NULL]) {
                if (error) *error = [self errorWithCode:WQMBackupStorageErrorVisibleFolderExists underlying:nil];
                return NO;
            }
        } else if ([manager fileExistsAtPath:to]) {
            if (error) *error = [self errorWithCode:WQMBackupStorageErrorVisibleFolderExists underlying:nil];
            return NO;
        }
        [manager createDirectoryAtPath:to.stringByDeletingLastPathComponent
           withIntermediateDirectories:YES attributes:nil error:NULL];
        // The choice first, then the move: +libraryPath finds the folder by its
        // marker if the app stops in between.
        [NSUserDefaults.standardUserDefaults setBool:shows forKey:kWQMShowsInFilesKey];
        if (renamex_np(from.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) != 0) {
            int code = errno;
            [NSUserDefaults.standardUserDefaults setBool:!shows forKey:kWQMShowsInFilesKey];
            if (error) *error = [self errorWithCode:WQMBackupStorageErrorMoveFailed
                                         underlying:[NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil]];
            return NO;
        }
        [self postChange];
        return YES;
    }
}

+ (BOOL)setIncludedInSystemBackup:(BOOL)included error:(NSError **)error
{
    @synchronized (self) {
        [self prepareDirectories];
        NSURL *url = [NSURL fileURLWithPath:self.libraryPath isDirectory:YES];
        NSError *underlying = nil;
        if (![url setResourceValue:@(!included) forKey:NSURLIsExcludedFromBackupKey error:&underlying]) {
            if (error) *error = [self errorWithCode:WQMBackupStorageErrorAttributeFailed underlying:underlying];
            return NO;
        }
        [NSUserDefaults.standardUserDefaults setBool:included forKey:kWQMSystemBackupKey];
        [self postChange];
        return YES;
    }
}

/// Creates `path` if missing, in protection class C (until first unlock), which new
/// files inside inherit; files cloned in keep their own (§12.1). Not class B: creating
/// each file there costs about 40 ms on a device (docs/BACKUP_ENCRYPTION_PLAN.md §12.5),
/// and backups pause when the phone locks anyway (§12.2). Folders made B by an earlier
/// 0.7.1 build are set back to C here.
+ (BOOL)ensureDirectory:(NSString *)path excluded:(BOOL)excluded
{
    NSFileManager *manager = NSFileManager.defaultManager;
    if (!WQMIsDirectory(path) &&
        ![manager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL]) {
        return NO;
    }
    [manager setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication} ofItemAtPath:path error:NULL];
    if (excluded) {
        [[NSURL fileURLWithPath:path isDirectory:YES] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    }
    return YES;
}

+ (void)prepareDirectories
{
    @synchronized (self) {
        NSString *library = self.libraryPath;
        if ([self ensureDirectory:library excluded:NO]) {
            [[NSURL fileURLWithPath:library isDirectory:YES] setResourceValue:@(!self.includedInSystemBackup)
                                                                      forKey:NSURLIsExcludedFromBackupKey error:NULL];
            NSString *marker = [library stringByAppendingPathComponent:kWQMLibraryMarker];
            if (![NSFileManager.defaultManager fileExistsAtPath:marker]) {
                [NSData.data writeToFile:marker options:NSDataWritingAtomic error:NULL];
            }
        }
        for (NSString *path in @[self.recoveryPath, self.stagingPath, self.trashPath]) {
            [self ensureDirectory:path excluded:YES];
        }
    }
}

+ (NSArray<NSArray<NSString *> *> *)storedPrefixes
{
    return @[@[@"backups:", self.hiddenLibraryPath], @[@"backups:", self.visibleLibraryPath],
             @[@"recovery:", self.recoveryPath], @[@"staging:", self.stagingPath], @[@"trash:", self.trashPath]];
}

+ (NSString *)storedPathForPath:(NSString *)path
{
    if (![path hasPrefix:@"/"]) return path ?: @"";
    NSString *standard = WQMStandardized(path);
    for (NSArray<NSString *> *pair in self.storedPrefixes) {
        NSString *root = [WQMStandardized(pair[1]) stringByAppendingString:@"/"];
        if (![standard hasPrefix:root]) continue;
        NSString *relative = [standard substringFromIndex:root.length];
        if (WQMRelativeValid(relative)) return [pair[0] stringByAppendingString:relative];
    }
    return path;
}

+ (NSString *)resolvedPathForStoredPath:(NSString *)stored
{
    if (!stored.length) return @"";
    NSDictionary<NSString *, NSString *> *roots = @{
        @"backups:": self.libraryPath, @"recovery:": self.recoveryPath,
        @"staging:": self.stagingPath, @"trash:": self.trashPath,
    };
    for (NSString *prefix in roots) {
        if (![stored hasPrefix:prefix]) continue;
        NSString *relative = [stored substringFromIndex:prefix.length];
        return WQMRelativeValid(relative) ? [roots[prefix] stringByAppendingPathComponent:relative] : @"";
    }
    if (![stored hasPrefix:@"/"]) return stored;
    // Absolute paths from 0.7.0, or from before the container moved.
    NSArray<NSArray<NSString *> *> *legacy = @[
        @[@"/Documents/AppBackups/", self.libraryPath],
        @[@"/Documents/WQManager Backups/", self.libraryPath],
        @[@"/Library/Application Support/WQManager/Backups/", self.libraryPath],
        @[@"/Documents/RestoreRecovery/", self.recoveryPath],
        @[@"/Library/Application Support/WQManager/RestoreRecovery/", self.recoveryPath],
        @[@"/Library/Application Support/WQManager/Staging/", self.stagingPath],
        @[@"/Library/Application Support/WQManager/Trash/", self.trashPath],
        @[@"/SpaceLensTrash/", self.trashPath],
    ];
    for (NSArray<NSString *> *pair in legacy) {
        NSRange range = [stored rangeOfString:pair[0] options:NSBackwardsSearch];
        if (range.location == NSNotFound) continue;
        NSString *relative = [stored substringFromIndex:NSMaxRange(range)];
        if (WQMRelativeValid(relative)) return [pair[1] stringByAppendingPathComponent:relative];
    }
    return stored;
}

@end
