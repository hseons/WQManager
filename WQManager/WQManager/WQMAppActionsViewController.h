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
/// 「当前情况」概览被点按后要跳去哪一屏。面板自己先关闭，再回调。
@property (nonatomic, copy, nullable) void (^overviewHandler)(NSInteger route);
/// 菜单完全关闭时通知宿主，包含点按跳转和手势关闭。
@property (nonatomic, copy, nullable) dispatch_block_t dismissalHandler;

- (instancetype)initWithApp:(WQMAppModel *)app NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil
                        bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

