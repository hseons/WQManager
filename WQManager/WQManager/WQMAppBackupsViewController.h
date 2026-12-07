#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Every backup of one app, by day, with the app's restore center and file recovery.
@interface WQMAppBackupsViewController : UITableViewController
- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier
                             displayName:(nullable NSString *)displayName NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
