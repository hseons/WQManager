//
//  WQMMoveCopyDestinationViewController.h
//  WQManager
//
//  Where Space Lens' "Move to…" and "Copy to…" put the items: first an app
//  (the one they come from first), then a folder in its data container, one
//  level at a time, with "New Folder". Only app data containers are offered
//  (docs/SPACE_LENS_MOVE_COPY_PLAN.md §3.1, §3.2, §3.9).
//

#import <UIKit/UIKit.h>
#import "WQMMoveCopyService.h"

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

/// The app and the folder below its container, or both nil when cancelled.
typedef void (^WQMMoveCopyDestinationCompletion)(WQMAppModel *_Nullable app, NSString *_Nullable relative);
/// Whether the items may go into `relative` of that app's container.
typedef WQMMoveCopyDestinationProblem (^WQMMoveCopyDestinationCheck)(WQMMoveCopyEndpoint *destination,
                                                                    NSString *relative);

@interface WQMMoveCopyDestinationViewController : UITableViewController

/// The first page, the apps. Present it inside a navigation controller; it
/// dismisses that itself before `completion` runs.
- (instancetype)initWithMode:(WQMMoveCopyMode)mode
                   sourceApp:(WQMAppModel *)sourceApp
                       check:(WQMMoveCopyDestinationCheck)check
                  completion:(WQMMoveCopyDestinationCompletion)completion;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

/// The localized reason a folder cannot take the items; nil for None.
+ (nullable NSString *)reasonForProblem:(WQMMoveCopyDestinationProblem)problem mode:(WQMMoveCopyMode)mode;

@end

NS_ASSUME_NONNULL_END
