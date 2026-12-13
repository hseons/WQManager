#import "WQMFlowKit.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// Importing a package sealed with an export password (mu/WQManager-带密码导出与导入-demo.html
/// screens 5–7): the password (a wrong one imports nothing, and each further try waits twice as
/// long), this phone's key (the first-time question when there is none), then every block
/// checked before it is kept.
@interface WQMImportSheet : WQMFlowSheetViewController

/// `completion` after the sheet closed: the imported backup, or nil (cancelled or failed; a
/// failure was shown).
+ (void)importPackageAtURL:(NSURL *)url from:(UIViewController *)host
                completion:(void (^)(WQMBackupRecord *_Nullable backup))completion;

- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

#if DEBUG
/// UI checks: "enter" | "wrong" | "running".
- (instancetype)initForDebugPage:(NSString *)page;
#endif

@end

NS_ASSUME_NONNULL_END
