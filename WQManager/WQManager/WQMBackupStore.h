#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WQMBackupStoreDidChangeNotification;

@interface WQMBackupRecord : NSObject

@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *scopeName;
@property (nonatomic, copy) NSString *scopeCode;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, copy) NSString *note;
@property (nonatomic) BOOL protectedBackup;
@property (nonatomic) NSUInteger formatVersion;
@property (nonatomic, copy) NSArray<NSString *> *requestedParts;
@property (nonatomic, copy) NSArray<NSString *> *parts;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *partHashes;
@property (nonatomic, copy) NSString *systemVersion;
@property (nonatomic, strong) NSDate *createdAt;
@property (nonatomic) unsigned long long totalBytes;
// Size/mtime/inode/digest of the manifest captured when this record was loaded.
// Restore compares it against a fresh load to reuse the safety backup's hashes
// without re-reading every part.
@property (nonatomic, copy, nullable) NSString *manifestFingerprint;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
+ (nullable instancetype)recordAtPath:(NSString *)path error:(NSString *_Nullable *_Nullable)error;

@end

/// Every backup of one app, newest first. The backup screen lists one section
/// per group so several backups of the same app stay together.
@interface WQMBackupGroup : NSObject

@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSArray<WQMBackupRecord *> *backups;
@property (nonatomic, readonly) unsigned long long totalBytes;
@property (nonatomic, readonly) NSDate *latestAt;

@end

@interface WQMBackupStore : NSObject

+ (NSString *)backupRoot;
+ (NSArray<WQMBackupRecord *> *)allBackups;
+ (BOOL)updateBackup:(WQMBackupRecord *)backup note:(NSString *)note
          protected:(BOOL)protectedBackup error:(NSError *_Nullable *_Nullable)error;
+ (void)setBackupRootForTesting:(nullable NSString *)root;

/// Groups records by Bundle ID, keeping each group's records newest first and
/// ordering the groups by their most recent backup.
+ (NSArray<WQMBackupGroup *> *)groupsForRecords:(NSArray<WQMBackupRecord *> *)records;

/// 内容校验时间。校验只读地比对清单与内容，不改备份；结果写在备份目录之外的
/// sidecar（backupRoot/.verification/<bundle>/<备份目录>.plist），这样
/// WQMBackupSelection 的「不允许未登记内容」检查仍然成立，manifest 也不会变。
+ (nullable NSDate *)contentVerifiedAtForPath:(NSString *)path;
+ (BOOL)recordContentVerifiedForPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;
/// 最近一次检查失败时不再返回旧的通过状态；上次通过时间仍留在 sidecar 中。
+ (nullable NSDate *)contentVerificationFailedAtForPath:(NSString *)path;
+ (BOOL)recordContentVerificationFailedForPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;

/// 列出 backupRoot 下无法通过 WQMBackupRecord 清单检查的备份目录。
/// 每项包含 path / name / reason；目录读不出来时返回空数组，不抛异常。
/// allBackups 的返回值不受影响。
+ (NSArray<NSDictionary<NSString *, id> *> *)anomalousBackups;

@end

NS_ASSUME_NONNULL_END

