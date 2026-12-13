#import <Foundation/Foundation.h>

@class LAContext;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const WQMKeyChangeErrorDomain;
typedef NS_ENUM(NSInteger, WQMKeyChangeError) {
    /// Some backups that the key in use opens could not be given the new key: nothing was
    /// switched, and every backup still opens. The description says how many.
    WQMKeyChangeErrorHandover = 1,
};

/// Resetting the encryption key (docs/BACKUP_ENCRYPTION_PLAN.md §5.6): a new key is made; every
/// encrypted backup in the library gets its content key K sealed with it *beside* the wrap of
/// the key in use (the data is not touched, the registry follows the new fingerprints); only
/// when every backup the key in use opens has both does the new key replace the old; then the
/// old wraps go. At every moment each backup opens with the key in use. Stopped halfway, or
/// with a backup that could not be rewritten (a full disk), nothing is lost: it carries on
/// next time from where it was.
@interface WQMKeyChange : NSObject

/// `context`: already evaluated when verification is on. `progress` and `completion` on the main
/// queue. `skipped` counts backups that the key in use never opened (sealed with another key,
/// or a wrap that does not authenticate): they are as unopenable after as before. When a
/// backup it does open cannot be handed over, `changed` is NO with WQMKeyChangeErrorHandover.
+ (void)changeKeyWithContext:(nullable LAContext *)context
                    progress:(nullable void (^)(NSUInteger done, NSUInteger total))progress
                  completion:(void (^)(BOOL changed, NSUInteger skipped, NSError *_Nullable error))completion;

/// A reset interrupted earlier can carry on without asking: one is pending and the key opens
/// without verification (the app does it at launch; otherwise Settings offers to finish it).
@property (class, nonatomic, readonly) BOOL canResumeWithoutAsking;

/// After a reset that was committed but stopped before the old wraps were dropped: drops them
/// (in the background, without the key). Does nothing while a reset is pending.
+ (void)removeSupersededWraps;

@end

NS_ASSUME_NONNULL_END
