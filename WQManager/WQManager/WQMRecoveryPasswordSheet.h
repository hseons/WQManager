#import "WQMFlowKit.h"

NS_ASSUME_NONNULL_BEGIN

/// The recovery password (mu/WQManager-恢复密码与找回-demo.html screens 2–5): set it, change or
/// remove it, and the one offer after the first encrypted backup.
@interface WQMRecoveryPasswordSheet : WQMFlowSheetViewController

/// Settings: the owner verifies first (whatever the verification setting: the password opens
/// the key), then sets one, or changes or removes the one there is. `finish` after closing.
+ (void)presentFrom:(UIViewController *)host finish:(nullable void (^)(void))finish;

/// After an encrypted backup finished: offers to set one, once ever, when none is set.
+ (void)offerAfterFirstEncryptionFrom:(UIViewController *)host;

- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

#if DEBUG
/// UI checks: "set" | "manage" | "offer" | "done".
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

/// The key was lost (or replaced) and the library holds a recovery password (demo screens 6–9):
/// the password, then this phone's key (the first-time question when there is none), then every
/// backup the old key sealed handed over, and what came back.
@interface WQMKeyRecoverSheet : WQMFlowSheetViewController

+ (void)presentFrom:(UIViewController *)host finish:(nullable void (^)(void))finish;

- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

#if DEBUG
/// UI checks: "enter" | "wrong" | "running" | "done".
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

NS_ASSUME_NONNULL_END
