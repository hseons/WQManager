#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Where a backup came from (docs/BACKUP_ENCRYPTION_PLAN.md §9.3).
typedef NS_ENUM(NSInteger, WQMBackupOrigin) {
    /// Not in the registry, or changed since it was registered: treated as imported.
    WQMBackupOriginUnverified = 0,
    /// Made by this app on this device.
    WQMBackupOriginLocal,
    /// Made by this app on this device before a restore; the only kind a rollback uses.
    WQMBackupOriginSafety,
    /// Imported or received from another device.
    WQMBackupOriginImported,
    /// Moved in from 0.7.0's Documents/AppBackups: shown and restorable as usual, but
    /// never a rollback source and never a safety backup (decision 28).
    WQMBackupOriginLegacy,
};

/// What the list shows without decrypting anything (decision 29).
@interface WQMBackupRegistryEntry : NSObject
/// Relative to the library: "bundle/name" or "_encrypted/<BackupID>".
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic) WQMBackupOrigin origin;
@property (nonatomic, copy, nullable) NSString *safetyFor;
/// SHA-256 (hex) of manifest.plist, or of header.plist ‖ summary.enc when encrypted.
@property (nonatomic, copy) NSString *fingerprint;
@property (nonatomic) BOOL encrypted;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *scopeCode;
@property (nonatomic, copy) NSString *scopeName;
@property (nonatomic, copy) NSArray<NSString *> *requestedParts;
@property (nonatomic, strong) NSDate *createdAt;
@property (nonatomic) unsigned long long totalBytes;
@property (nonatomic, copy) NSString *note;
@property (nonatomic) BOOL protectedBackup;
/// WQMBackupRecord's changedDuringBackupCount, so an encrypted backup's listing can say
/// so before it is opened. Stored only when not 0.
@property (nonatomic) NSUInteger changedDuringBackupCount;
@end

/// The registry of backups this app wrote, in Application Support where neither the
/// Files app, computers nor same-certificate apps can write (§9.3). Each write goes to a
/// temporary file, is flushed and renamed in, and the previous version is kept.
@interface WQMBackupRegistry : NSObject

/// Both the current and the previous version were unreadable: every backup shows as
/// unverified until something is registered again.
@property (class, nonatomic, readonly) BOOL damaged;
/// What is loaded may lack recent entries: the current version was unreadable and the
/// previous one stood in (it predates the last write), or both were unreadable. A missing
/// entry then proves nothing; a rollback goes by the manifest and its place (decision 27).
@property (class, nonatomic, readonly) BOOL incomplete;
/// The last write reached the disk: what is loaded is what a relaunch will read.
@property (class, nonatomic, readonly) BOOL saved;

+ (nullable WQMBackupRegistryEntry *)entryForPath:(NSString *)path;
/// NO when the new version could not be written (the entry is still in memory).
+ (BOOL)registerEntry:(WQMBackupRegistryEntry *)entry;
+ (void)removeEntryForPath:(NSString *)path;
/// The registered origin when `fingerprint` still matches, else Unverified.
+ (WQMBackupOrigin)originForPath:(NSString *)path fingerprint:(nullable NSString *)fingerprint;
/// Every entry, for listing encrypted backups.
+ (NSArray<WQMBackupRegistryEntry *> *)allEntries;

/// The content SHA-256 out of a WQAppsSupportFileFingerprint string.
+ (nullable NSString *)contentDigestOfFingerprint:(nullable NSString *)fingerprint;

/// Tests: the registry file to use.
+ (void)setPathForTesting:(nullable NSString *)path;

@end

NS_ASSUME_NONNULL_END
