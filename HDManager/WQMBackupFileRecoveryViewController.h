#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupFileRecoveryViewController : UITableViewController
/// Opens with the search field already filled in, e.g. with one app's name.
- (instancetype)initWithQuery:(NSString *)query;
/// Searches only the files of this one backup.
- (instancetype)initWithBackup:(WQMBackupRecord *)backup;
@end

NS_ASSUME_NONNULL_END
