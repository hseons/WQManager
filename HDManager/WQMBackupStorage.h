#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted on the main queue after the backup library moved or its system-backup
/// setting changed.
FOUNDATION_EXPORT NSNotificationName const WQMBackupStorageDidChangeNotification;

FOUNDATION_EXPORT NSErrorDomain const WQMBackupStorageErrorDomain;

typedef NS_ENUM(NSInteger, WQMBackupStorageError) {
    /// "WQManager Backups" already exists in Documents and is not ours to replace.
    WQMBackupStorageErrorVisibleFolderExists = 1,
    WQMBackupStorageErrorMoveFailed,
    WQMBackupStorageErrorAttributeFailed,
};

/// Where WQManager keeps backups and everything that belongs to them
/// (docs/BACKUP_ENCRYPTION_PLAN.md §4). Every other part of the app asks here
/// instead of building paths of its own.
///
/// - The backup library is hidden in Application Support by default, or in
///   Documents as "WQManager Backups" when the user shows it in the Files app.
/// - Restore journals, staging, the registry, the recycle bin and device keys
///   stay hidden and out of system backups whatever the two settings say.
/// - Paths saved to disk (journals, operation records) go through
///   +storedPathForPath: so they survive a library move and a new container path.
@interface WQMBackupStorage : NSObject

/// Library/Application Support/WQManager.
@property (class, nonatomic, readonly) NSString *supportRoot;
/// The backup library as it is now: hidden or visible.
@property (class, nonatomic, readonly) NSString *libraryPath;
@property (class, nonatomic, readonly) NSString *hiddenLibraryPath;
@property (class, nonatomic, readonly) NSString *visibleLibraryPath;
@property (class, nonatomic, readonly) NSString *recoveryPath;
@property (class, nonatomic, readonly) NSString *stagingPath;
@property (class, nonatomic, readonly) NSString *registryPath;
@property (class, nonatomic, readonly) NSString *trashPath;
@property (class, nonatomic, readonly) NSString *keysPath;

/// Where 0.7.0 kept backups and restore journals (Documents/AppBackups and
/// Documents/RestoreRecovery). Only the upgrade reads them.
@property (class, nonatomic, readonly) NSString *legacyLibraryPath;
@property (class, nonatomic, readonly) NSString *legacyRecoveryPath;

/// Every folder the file browser must not write into.
@property (class, nonatomic, readonly) NSArray<NSString *> *protectedRoots;

/// Whether the library is in Documents, where the Files app and computers see it.
@property (class, nonatomic, readonly) BOOL showsInFiles;
/// Whether the library goes into iCloud and computer backups.
@property (class, nonatomic, readonly) BOOL includedInSystemBackup;

/// Moves the library between its hidden and visible place: one rename on the
/// same volume. The caller makes sure no backup, restore or export is running.
+ (BOOL)setShowsInFiles:(BOOL)shows error:(NSError *_Nullable *_Nullable)error;
+ (BOOL)setIncludedInSystemBackup:(BOOL)included error:(NSError *_Nullable *_Nullable)error;

/// Creates the fixed folders and gives each its protection class and backup
/// exclusion. Cheap; safe to call on every launch.
+ (void)prepareDirectories;

/// A path to save: "backups:<relative>", "recovery:…", "staging:…" or "trash:…"
/// for anything inside those places; any other path unchanged.
+ (NSString *)storedPathForPath:(NSString *)path;
/// The current absolute path of a saved one. Also reads the absolute paths
/// 0.7.0 saved under Documents/AppBackups, Documents/RestoreRecovery and the
/// recycle bin's old SpaceLensTrash folder.
+ (NSString *)resolvedPathForStoredPath:(NSString *)stored;

/// Tests: a folder standing in for the app's home (holding Documents and
/// Library). The environment variable WQM_STORAGE_HOME does the same.
+ (void)setHomeForTesting:(nullable NSString *)home;

@end

NS_ASSUME_NONNULL_END
