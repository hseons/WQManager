#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WQMOperationStoreDidChangeNotification;

/// `userInfo` key carrying the record that changed, when the change belongs to
/// one record. `clear` posts without it; readers then reload everything.
extern NSString *const WQMOperationStoreRecordKey;

typedef NS_ENUM(NSInteger, WQMOperationKind) {
    WQMOperationKindBackup = 0,
    WQMOperationKindSafetyBackup,
    WQMOperationKindRestore,
    WQMOperationKindRollback,
    WQMOperationKindRecovery,
    WQMOperationKindExport,
    WQMOperationKindImport,
    WQMOperationKindDeleteBackup,
    WQMOperationKindCleanCache,
    WQMOperationKindDeleteFiles,
    WQMOperationKindRestoreFiles,
    /// Space Lens "Move to…": items of one app's container into a folder of the same or another app.
    WQMOperationKindMoveFiles,
    /// Space Lens "Copy to…".
    WQMOperationKindCopyFiles,
    /// WQManager itself quit unexpectedly last time: the crash report, recorded at the
    /// next launch (WQMCrashRecorder). Not an operation on an app. A value of its own,
    /// apart from the operations that follow RestoreFiles (records keep the number).
    WQMOperationKindCrash = 100,
};

typedef NS_ENUM(NSInteger, WQMOperationStatus) {
    WQMOperationStatusRunning = 0,
    WQMOperationStatusSuccess,
    WQMOperationStatusFailure,
    WQMOperationStatusRolledBack,
    WQMOperationStatusInterrupted,
    WQMOperationStatusCancelled,
};

/// 这个操作是否会改写 App 容器里的内容。
/// 首页的体积缓存靠它判断「哪些记录让缓存的体积失效」，
/// 所以新增写入型操作时必须一起更新这里，否则体积会停在旧值。
FOUNDATION_EXPORT BOOL WQMOperationWritesContainer(WQMOperationKind kind);

/// A plain value. The store keeps its own copies and hands out copies, so a
/// record a worker is still filling in is never read by another thread.
@interface WQMOperationRecord : NSObject <NSCopying>

@property (nonatomic, copy) NSString *identifier;
@property (nonatomic) WQMOperationKind kind;
@property (nonatomic) WQMOperationStatus status;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *scope;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, copy) NSString *errorMessage;
@property (nonatomic, copy) NSString *backupPath;
@property (nonatomic, copy) NSString *safetyBackupPath;
/// Space Lens recycle bin sessions created by delete, move or copy replacements.
/// Kept distinct from `safetyBackupPath` (pre-restore safety backups).
@property (nonatomic, copy) NSArray<NSString *> *trashSessionPaths;
@property (nonatomic, copy) NSString *journalPath;
/// The other app a move or copy wrote into; empty for every other operation
/// and when it stayed inside one app.
@property (nonatomic, copy) NSString *targetAppName;
@property (nonatomic, copy) NSString *targetBundleIdentifier;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic, strong) NSDate *startedAt;
@property (nonatomic, strong, nullable) NSDate *finishedAt;

+ (NSString *)displayNameForKind:(WQMOperationKind)kind;
+ (NSString *)displayNameForStatus:(WQMOperationStatus)status;

@end

@interface WQMOperationStore : NSObject

+ (WQMOperationRecord *)beginOperation:(WQMOperationKind)kind
                               appName:(NSString *)appName
                      bundleIdentifier:(NSString *)bundleIdentifier;
+ (void)updateRecord:(WQMOperationRecord *)record;
/// Updates `record` and returns whether it was durably written to disk.
+ (BOOL)updateRecord:(WQMOperationRecord *)record error:(NSError * _Nullable * _Nullable)error;
/// Persists a finished operation atomically: only added to in-memory history after disk write
/// succeeds. For WQMOperationKindCrash, deduplicates identical crash reports already on disk.
+ (BOOL)recordCompletedOperation:(WQMOperationRecord *)record error:(NSError * _Nullable * _Nullable)error;
+ (NSArray<WQMOperationRecord *> *)allOperations;
/// 仅删除已结束的历史记录，保留备份、回收站文件和恢复日志；写入失败时保留原记录。
+ (BOOL)removeRecordWithIdentifier:(NSString *)identifier error:(NSError * _Nullable * _Nullable)error;
+ (void)clear;

/// Comma separated export of the given records, UTF-8 with a byte order mark so
/// spreadsheet apps on both macOS and Windows open the Chinese columns directly.
+ (NSString *)CSVExportForRecords:(NSArray<WQMOperationRecord *> *)records;
/// Suggested file name for an export taken at `date`, e.g. WQManager-history-20261113-104100.csv
+ (NSString *)CSVExportFileNameForDate:(NSDate *)date;

+ (void)setStorageRootForTesting:(nullable NSString *)root;

@end

NS_ASSUME_NONNULL_END

