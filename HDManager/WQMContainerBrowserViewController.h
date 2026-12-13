//
//  WQMContainerBrowserViewController.h
//  WQManager
//
//  Read-only browser for one container folder. Lists and previews; the only
//  outward action is exporting a copy the user selected. Nothing is written
//  back into the container.
//

#import <UIKit/UIKit.h>

@class WQMSafeTrashContainer;

NS_ASSUME_NONNULL_BEGIN

@interface WQMContainerBrowserViewController : UITableViewController

/// YES only for a shared group this build is entitled to. Every other container
/// stays read-only: we cannot prove which apps read it, so moving files out of it
/// would be a guess rather than a cleanup.
@property (nonatomic) BOOL cleanupAllowed;
/// YES when the container belongs to another app. Cleanup is still possible
/// because the sandbox allows it, but the confirmation says so out loud.
@property (nonatomic) BOOL foreignContainer;
/// The container this level belongs to, as it was when the user opened it.
/// Moving to the bin re-checks against it; without it nothing can be moved.
@property (nonatomic, strong, nullable) WQMSafeTrashContainer *trashContainer;

- (instancetype)initWithRootPath:(NSString *)path title:(NSString *)title;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                         bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
