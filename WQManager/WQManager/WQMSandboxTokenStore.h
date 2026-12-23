#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const WQMSandboxTokensDidChangeNotification;

/// Persists sandbox-extension tokens issued by a hotd0g activation helper and
/// consumes them again on launch. A consumed root is enough to let normal POSIX
/// file operations proceed without reconnecting to siriactionsd.
@interface WQMSandboxTokenStore : NSObject

@property (class, nonatomic, readonly) WQMSandboxTokenStore *sharedStore;

@property (nonatomic, copy, readonly) NSArray<NSString *> *tokens;
@property (nonatomic, copy, readonly) NSArray<NSString *> *activePaths;

/// The roots consumed into this process. The token class is read-write so the
/// same set also covers Facet's Library and app-container edits.
@property (class, nonatomic, readonly) NSArray<NSString *> *activationRoots;

- (NSArray<NSString *> *)consumeSavedTokens;
- (NSDictionary<NSString *, id> *)importTokens:(NSString *)rawText;
- (NSDictionary<NSString *, id> *)issueActivationTokens;
- (void)clear;
- (BOOL)hasCoverageForPath:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
