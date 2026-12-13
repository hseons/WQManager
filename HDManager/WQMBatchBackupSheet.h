#import "WQMFlowKit.h"

NS_ASSUME_NONNULL_BEGIN

/// Before a batch backup (mu/WQManager-面容ID保护与密钥设置-demo.html screen 6): the whole batch
/// encrypted or not, remembered as the next batch's default; not encrypting goes through the
/// same three confirmations as a single backup, encrypting through the protection question
/// (first time) or one verification for the whole batch (docs/BACKUP_ENCRYPTION_PLAN.md §5.3, §5.4).
@interface WQMBatchBackupSheet : WQMFlowSheetViewController

/// `fixedEncrypt`: nil to choose (a new batch); the batch's own choice when resuming or retrying,
/// which is shown, not asked again.
- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                        names:(NSArray<NSString *> *)names
                        bytes:(unsigned long long)bytes
                  actionTitle:(NSString *)actionTitle
                 fixedEncrypt:(nullable NSNumber *)fixedEncrypt;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// Once everything is confirmed (and the key ready): the sheet closes, then this runs.
@property (nonatomic, copy, nullable) void (^startHandler)(BOOL encrypt);

#if DEBUG
/// UI checks: straight to the risk page of not encrypting.
- (void)debugShowRisk;
#endif

/// The default for the next new batch: encrypted unless the last batch was not.
@property (class, nonatomic, readonly) BOOL defaultEncrypt;

@end

NS_ASSUME_NONNULL_END
