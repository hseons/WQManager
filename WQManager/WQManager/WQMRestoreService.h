#import <Foundation/Foundation.h>

@class WQMAppModel;
@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMRestorePartImpact) {
    WQMRestorePartImpactUnknown,
    WQMRestorePartImpactUnchanged,
    WQMRestorePartImpactAdd,
    WQMRestorePartImpactReplace,
    WQMRestorePartImpactClear,
    WQMRestorePartImpactEmpty,
};

@interface WQMRestoreService : NSObject

/// Cancel the returned progress to abandon an inspection. Completion is suppressed when cancelled.
+ (NSProgress *)inspectBackup:(WQMBackupRecord *)backup
             targetApp:(nullable WQMAppModel *)app
            completion:(void (^)(BOOL verified, NSDictionary<NSString *, NSNumber *> *impacts,
                                 NSString *_Nullable message))completion;

/// An app seen running always stops the restore. When the system will not say
/// whether it runs, the restore stops too, unless `targetConfirmedClosed`
/// carries the user's word that the app is closed.
- (void)restoreBackup:(WQMBackupRecord *)backup
                toApp:(WQMAppModel *)app
targetConfirmedClosed:(BOOL)targetConfirmedClosed
             progress:(nullable void (^)(NSString *status))progress
           completion:(void (^)(BOOL success, NSString *message, NSError *_Nullable error))completion;

+ (void)setRecoveryRootForTesting:(nullable NSString *)root;
+ (nullable NSString *)activeRecoverySummary;
+ (NSArray<NSString *> *)pendingRecoveryBackupPaths;
/// Bundle id of the app an interrupted restore was writing to. Nil when no
/// restore is waiting to be repaired.
+ (nullable NSString *)activeRecoveryBundleIdentifier;
/// `targetConfirmedClosed` as in -restoreBackup:toApp:targetConfirmedClosed:progress:completion:.
+ (void)recoverActiveRecoveryWithTargetConfirmedClosed:(BOOL)targetConfirmedClosed
                                              progress:(nullable void (^)(NSString *status))progress
                                            completion:(void (^)(BOOL success, NSString *message,
                                                                 NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

