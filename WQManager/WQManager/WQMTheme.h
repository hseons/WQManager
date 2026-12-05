#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMTheme : NSObject

+ (UIColor *)canvasColor;
+ (UIColor *)surfaceColor;
+ (UIColor *)raisedSurfaceColor;
+ (UIColor *)textPrimaryColor;
+ (UIColor *)textSecondaryColor;
+ (UIColor *)separatorColor;
+ (UIColor *)inverseSurfaceColor;
+ (UIColor *)inverseTextColor;
+ (UIColor *)dangerColor;
+ (UIColor *)accentColor;
+ (UIColor *)highlightColor;
+ (UIColor *)warningColor;

+ (CGFloat)smallRadius;
+ (CGFloat)mediumRadius;
+ (CGFloat)largeRadius;

+ (UIFont *)displayNumberFont;
+ (UIFont *)titleFont;
+ (UIFont *)sectionTitleFont;

+ (BOOL)shouldReduceMotion;
+ (void)configureNavigationBar:(UINavigationBar *)navigationBar;
+ (void)animateLabelChange:(UILabel *)label update:(void (^)(void))update;
+ (void)animateEntrance:(UIView *)view delay:(NSTimeInterval)delay;
+ (void)animatePress:(UIView *)view pressed:(BOOL)pressed;

/// 统一下拉刷新的颜色，避免各页各自设置。
+ (void)styleRefreshControl:(UIRefreshControl *)control;
/// 统一触觉反馈：新建 generator 前先 prepare，避免首次触发延迟。
+ (void)impactHaptic:(UIImpactFeedbackStyle)style;
+ (void)notifyHaptic:(UINotificationFeedbackType)type;
/// tab 页滚动视图统一的底部留白，给 tab bar 让位。
+ (UIEdgeInsets)tabContentInset;

@end

@interface WQMSoftSurfaceView : UIView

@property (nonatomic, getter=isElevated) BOOL elevated;

- (instancetype)initWithElevated:(BOOL)elevated NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

