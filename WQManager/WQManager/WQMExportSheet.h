#import "WQMFlowKit.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// Exporting a backup (mu/WQManager-带密码导出与导入-demo.html screens 2–4): an encrypted one
/// with an export password; a plain one asks first, encrypting with a password by default, or
/// leaving it plain after the three confirmations. Ends in the system share sheet; the
/// temporary package goes when sharing ends.
@interface WQMExportSheet : WQMFlowSheetViewController

+ (void)exportBackup:(WQMBackupRecord *)backup from:(UIViewController *)host sourceView:(nullable UIView *)sourceView;

- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

#if DEBUG
/// UI checks: "choice" | "password" | "risk" | "running", for a made-up backup.
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

NS_ASSUME_NONNULL_END
