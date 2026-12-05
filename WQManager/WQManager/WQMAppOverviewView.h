//
//  WQMAppOverviewView.h
//  WQManager
//
//  应用操作面板顶部的「当前情况」：先让用户看到这个 App 现在怎么样，
//  再决定做什么，而不是一上来就是十个按钮。
//

#import <UIKit/UIKit.h>

@class WQMAppModel;
@class WQMAppPanelSummary;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMAppPanelRoute) {
    WQMAppPanelRouteSpace = 0,   // 空间透镜
    WQMAppPanelRouteGrowth,      // 最近变大的目录
    WQMAppPanelRouteBackups,     // 这个 App 的备份
    WQMAppPanelRouteCache,       // 已定位到这个 App 的清理页
    WQMAppPanelRouteTrash,       // 这个 App 的回收站内容
};

/// 面板头部右侧的紧凑版：2×2 个小瓦片，不占一整列，
/// 因此下面的备份/恢复按钮不会被概览推下去。
@interface WQMAppCompactOverviewView : UIView

@property (nonatomic, copy, nullable) void (^routeHandler)(WQMAppPanelRoute route);

- (void)updateWithSummary:(WQMAppPanelSummary *)summary;

@end

NS_ASSUME_NONNULL_END
