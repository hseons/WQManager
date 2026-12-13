#import <UIKit/UIKit.h>
#import "WQMKeyAuthenticator.h"

NS_ASSUME_NONNULL_BEGIN

/// The picture of the first-time protection question (mu/WQManager-面容ID保护与密钥设置-demo.html):
/// the phone's own way of recognising its owner (Face ID: the face glances, a ring of dots
/// turns; Touch ID: the ridges light up from the middle; passcode: six dots fill), a check,
/// and then a lock that snaps shut. Six seconds, over and over; with Reduce Motion, the lock.
@interface WQMKeyProtectionArtView : UIView

- (instancetype)initWithProof:(WQMDeviceProof)proof;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

- (void)startAnimating;
- (void)stopAnimating;

@end

NS_ASSUME_NONNULL_END
