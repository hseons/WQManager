#import "WQMFlowKit.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// Turning an unencrypted backup into an encrypted one (mu/WQManager-加密备份查看与改为加密-demo.html
/// screen 3): what happens and the space it needs, the key (the protection question the first
/// time, or one verification), progress through the three steps, and the result.
@interface WQMEncryptExistingSheet : WQMFlowSheetViewController

- (instancetype)initWithBackup:(WQMBackupRecord *)backup;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// Called once after closing, with the encrypted backup when it was made.
@property (nonatomic, copy, nullable) void (^finishHandler)(WQMBackupRecord *_Nullable encrypted);

/// Whether "改为加密" is offered for `backup`: unencrypted, and a key can be had.
+ (BOOL)canOfferForBackup:(WQMBackupRecord *)backup;

#if DEBUG
/// UI checks: "confirm" | "running" | "done".
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

NS_ASSUME_NONNULL_END
