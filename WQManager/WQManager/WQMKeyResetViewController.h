#import "WQMFlowKit.h"

NS_ASSUME_NONNULL_BEGIN

/// Settings › Backup Storage › reset the encryption key (mu/WQManager-面容ID保护与密钥设置-demo.html
/// screen 5). With the key in place: a new key, every encrypted backup handed over to it, the
/// old one gone (docs/BACKUP_ENCRYPTION_PLAN.md §5.6); it also finishes a reset that was
/// interrupted. With the key lost: a new key after a 2-second hold, the encrypted backups the
/// old one sealed staying unopenable.
@interface WQMKeyResetViewController : WQMFlowSheetViewController

/// Called once, when the key changed.
@property (nonatomic, copy, nullable) void (^finishHandler)(void);

- (instancetype)init;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

#if DEBUG
/// UI checks: "ok" | "lost" | "running" | "done" | "lost-done", with made-up numbers.
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

NS_ASSUME_NONNULL_END
