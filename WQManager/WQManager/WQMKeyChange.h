#import <Foundation/Foundation.h>

@class LAContext;

NS_ASSUME_NONNULL_BEGIN

/// Resetting the encryption key (docs/BACKUP_ENCRYPTION_PLAN.md §5.6): a new key is made, every
/// encrypted backup in the library is handed over to it (its content key K is wrapped again;
/// the data is not touched), the registry follows the new fingerprints, and only then the new
/// key replaces the old. Stopped halfway, it carries on next time from where it was: backups
/// already on the new key are left as they are.
@interface WQMKeyChange : NSObject

/// `context`: already evaluated when verification is on. `progress` and `completion` on the main
/// queue; `skipped` counts backups that the old key does not open (damaged, another key).
+ (void)changeKeyWithContext:(nullable LAContext *)context
                    progress:(nullable void (^)(NSUInteger done, NSUInteger total))progress
                  completion:(void (^)(BOOL changed, NSUInteger skipped, NSError *_Nullable error))completion;

/// A reset interrupted earlier can carry on without asking: one is pending and the key opens
/// without verification (the app does it at launch; otherwise Settings offers to finish it).
@property (class, nonatomic, readonly) BOOL canResumeWithoutAsking;

@end

NS_ASSUME_NONNULL_END
