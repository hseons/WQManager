#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMAppsViewController : UITableViewController
- (UIViewController *)restorePreviewForImportedBackup:(WQMBackupRecord *)backup;
@end

NS_ASSUME_NONNULL_END

