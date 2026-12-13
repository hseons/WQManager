#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The one rule for a recovery or export password (docs/BACKUP_ENCRYPTION_PLAN.md §8.4): at least
/// eight characters, any characters. No estimate of how long it would hold is shown.
@interface WQMPasswordStrength : NSObject

@property (class, nonatomic, readonly) NSUInteger minimumLength;

/// Characters as a person counts them (a composed character is one).
+ (NSUInteger)lengthOfPassword:(NSString *)password;
+ (BOOL)isAcceptable:(NSString *)password;

@end

NS_ASSUME_NONNULL_END
