#import <Foundation/Foundation.h>
@class WQMAppModel, WQMBackupRecord;
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, WQMBackupJobStatus) {
    WQMBackupJobPending, WQMBackupJobRunning, WQMBackupJobSucceeded, WQMBackupJobFailed, WQMBackupJobCancelled, WQMBackupJobInterrupted
};
@interface WQMBackupJob : NSObject
@property (nonatomic, strong) WQMAppModel *app;
@property (nonatomic) WQMBackupJobStatus status;
@property (nonatomic, copy) NSString *message;
/// A finished backup: its size, duration and files that kept changing while copied
/// (0 before, or for older records).
@property (nonatomic) unsigned long long bytes;
@property (nonatomic) NSTimeInterval seconds;
@property (nonatomic) NSUInteger changedDuringBackupCount;
@end
/// `completion`: whether it worked, a message, the backup's size, and changed-file count.
typedef void (^WQMBackupQueueExecutor)(WQMAppModel *app, NSInteger scope, void (^progress)(NSString *), void (^completion)(BOOL, NSString *, unsigned long long, NSUInteger));
/// Main-thread-owned serial queue. Stopping finishes the current atomic backup.
@interface WQMBackupQueue : NSObject
@property (nonatomic, copy, readonly) NSArray<WQMBackupJob *> *jobs;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly) NSInteger scope;
/// The whole batch encrypted or not (§5.3): chosen at the start, kept for resuming and retrying.
@property (nonatomic, readonly) BOOL encrypt;
@property (nonatomic) BOOL suspended;
@property (nonatomic, copy, readonly, nullable) NSString *persistenceError;
@property (nonatomic, copy, nullable) void (^didChange)(void);
@property (nonatomic, copy, nullable) void (^didFinish)(void);
- (instancetype)initWithExecutor:(WQMBackupQueueExecutor)executor;
- (instancetype)initWithExecutor:(WQMBackupQueueExecutor)executor storagePath:(nullable NSString *)path;
- (void)resolveApps:(NSArray<WQMAppModel *> *)apps;
- (BOOL)resumeRemaining;
- (BOOL)startApps:(NSArray<WQMAppModel *> *)apps scope:(NSInteger)scope;
- (BOOL)startApps:(NSArray<WQMAppModel *> *)apps scope:(NSInteger)scope encrypt:(BOOL)encrypt;
- (BOOL)retryFailures;
/// Only these failed jobs again (by bundle identifier).
- (BOOL)retryFailuresOf:(nullable NSSet<NSString *> *)bundleIdentifiers;
- (void)stopRemaining;
#if DEBUG
/// UI checks: a made-up round, nothing runs.
- (void)setJobsForUIChecks:(NSArray<WQMBackupJob *> *)jobs running:(BOOL)running suspended:(BOOL)suspended encrypt:(BOOL)encrypt;
#endif
@end
NS_ASSUME_NONNULL_END
