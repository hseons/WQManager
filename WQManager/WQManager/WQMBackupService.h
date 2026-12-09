#import <Foundation/Foundation.h>
#import "WQMBackupRegistry.h"

@class WQMAppModel;
@class WQMBackupRecord;
@class WQMBackupScopeDescriptor;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupService : NSObject

/// Write the backup as an encrypted container (docs/BACKUP_ENCRYPTION_PLAN.md §6.7).
/// Off by default; on in WQM_S0 test builds until the choice UI (S5) exists.
@property (nonatomic) BOOL encrypt;
/// How the new backup is registered (§9.3): Local, or Safety before a restore.
@property (nonatomic) WQMBackupOrigin origin;

- (void)backupApp:(WQMAppModel *)app
            scope:(NSInteger)scope
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

- (void)backupApp:(WQMAppModel *)app
        selection:(WQMBackupScopeDescriptor *)selection
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

