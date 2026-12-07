#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupFileRecoveryViewController : UITableViewController
/// Opens with the search field already filled in, e.g. with one app's name.
- (instancetype)initWithQuery:(NSString *)query;
@end

NS_ASSUME_NONNULL_END
