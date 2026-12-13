#import <UIKit/UIKit.h>
#import "WQMKeyAuthenticator.h"

@class WQMFlowSheetViewController;

NS_ASSUME_NONNULL_BEGIN

/// Making the encryption key, wherever it is first needed (an encrypted backup, the safety
/// backup a restore keeps, a lost key replaced in Settings): the protection question
/// (mu/WQManager-面容ID保护与密钥设置-demo.html screens 1–2), the verification, the key.
@interface WQMKeySetup : NSObject

/// There is no key to use (none yet, or lost with no encrypted backup left), so the next
/// thing that encrypts makes one.
@property (class, nonatomic, readonly) BOOL needsKey;
/// The key was lost while encrypted backups remain: only Settings may replace it.
@property (class, nonatomic, readonly) BOOL keyLostWithBackups;

/// The protection question as a page for `sheet` (shown by the caller). "暂不使用" asks once
/// more in a system alert. `choice` gets whether opening encrypted backups needs verification.
+ (UIView *)protectionPageInSheet:(WQMFlowSheetViewController *)sheet
                            proof:(WQMDeviceProof)proof
                             name:(NSString *)proofName
                           choice:(void (^)(BOOL verification))choice;

/// Verifies first when `verification` (that verification then covers the operation that asked
/// for the key), then makes the key, or replaces a lost one when `replacingLost`. Completion on
/// the main queue; `made` NO with a nil error when the person cancelled the verification.
+ (void)makeKeyWithVerification:(BOOL)verification
                  replacingLost:(BOOL)replacingLost
                     completion:(void (^)(BOOL made, NSError *_Nullable error))completion;

/// This device's key for an operation that keeps something encrypted with it (a password
/// import, a received migration, a recovery): made after the protection question when there is
/// none yet (a sheet over `host`), else verified once when verification is on. Completion on the
/// main queue with the key (the caller wipes it) and its version; a nil key with a nil error
/// when the person cancelled. The operation's verification ends once the key is in hand.
+ (void)obtainKeyFrom:(UIViewController *)host
               reason:(NSString *)reason
           completion:(void (^)(NSMutableData *_Nullable key, NSUInteger keyVersion, NSError *_Nullable error))completion;

/// A plain sentence for a key that could not be made or opened.
+ (NSString *)messageForKeyError:(nullable NSError *)error;

@end

NS_ASSUME_NONNULL_END
