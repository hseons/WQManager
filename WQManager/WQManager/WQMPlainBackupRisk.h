#import <UIKit/UIKit.h>

@class WQMFlowSheetViewController;

NS_ASSUME_NONNULL_BEGIN

/// The three confirmations before a backup is written unencrypted (docs/BACKUP_ENCRYPTION_PLAN.md
/// §5.3): what the risk is, "I understand" then hold for 3 seconds, then a system alert.
/// Shared by the single backup sheet and the batch backup sheet.
@interface WQMPlainBackupRisk : NSObject

/// The risk page for `sheet` (shown by the caller). `dataLine` says whose data it is;
/// `alertMessage` is the last alert's text. `confirmed` runs after the alert; `useEncryption`
/// when the person goes back to encrypting.
+ (UIView *)pageInSheet:(WQMFlowSheetViewController *)sheet
                  title:(NSString *)title
               dataLine:(NSString *)dataLine
           alertMessage:(NSString *)alertMessage
              confirmed:(void (^)(void))confirmed
          useEncryption:(void (^)(void))useEncryption;

/// The same three confirmations for something other than a backup (an export): its own risks,
/// hold button, alert title and button, and way back to encrypting.
+ (UIView *)pageInSheet:(WQMFlowSheetViewController *)sheet
                  title:(NSString *)title
               dataLine:(NSString *)dataLine
                  risks:(NSArray<NSString *> *)risks
              holdTitle:(NSString *)holdTitle
             alertTitle:(NSString *)alertTitle
           alertMessage:(NSString *)alertMessage
            alertAction:(NSString *)alertAction
              backTitle:(NSString *)backTitle
              confirmed:(void (^)(void))confirmed
          useEncryption:(void (^)(void))useEncryption;

@end

NS_ASSUME_NONNULL_END
