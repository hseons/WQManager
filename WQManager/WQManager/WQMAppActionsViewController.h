#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMAppAction) {
    WQMAppActionQuickBackup = 0,
    WQMAppActionFullBackup,
    WQMAppActionRestore,
    WQMAppActionInspectSpace,
    WQMAppActionCopyBundleID,
    WQMAppActionFindFiles,
    WQMAppActionCustomBackup,
    WQMAppActionExportCenter,
    WQMAppActionRefresh,
    WQMAppActionDiagnose,
};

@interface WQMAppActionsViewController : UIViewController

@property (nonatomic, copy, nullable) void (^actionHandler)(WQMAppAction action);
/// Runs after the close button has dismissed the panel; a swipe down is
/// reported through the presentation controller's delegate instead.
@property (nonatomic, copy, nullable) dispatch_block_t closeHandler;
/// Runs as the panel starts to close itself, with the transition to animate beside.
@property (nonatomic, copy, nullable) void (^willDismissHandler)(id<UIViewControllerTransitionCoordinator> _Nullable coordinator);
/// Bytes gained since the last comparable scan; 0 hides the growth capsule.
@property (nonatomic) long long growth;
/// Shows "系统" rather than "第三方" in the header.
@property (nonatomic) BOOL systemApp;

- (instancetype)initWithApp:(WQMAppModel *)app NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                        bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

