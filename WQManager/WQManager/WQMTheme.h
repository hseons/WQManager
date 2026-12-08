#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMTheme : NSObject

+ (UIColor *)canvasColor;
+ (UIColor *)surfaceColor;
+ (UIColor *)raisedSurfaceColor;
/// Fill of the white card at the top of a page; one step above the soft rows in dark.
+ (UIColor *)heroCardColor;
+ (UIColor *)textPrimaryColor;
+ (UIColor *)textSecondaryColor;
+ (UIColor *)separatorColor;
+ (UIColor *)inverseSurfaceColor;
+ (UIColor *)inverseTextColor;
+ (UIColor *)dangerColor;
+ (UIColor *)accentColor;
+ (UIColor *)highlightColor;

+ (CGFloat)smallRadius;
+ (CGFloat)mediumRadius;
+ (CGFloat)largeRadius;

+ (UIFont *)titleFont;

+ (BOOL)shouldReduceMotion;
+ (void)configureNavigationBar:(UINavigationBar *)navigationBar;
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

#pragma mark - Shared styling

/// A system font of `size` and `weight` that follows Dynamic Type as `style`
/// does, up to `maximum` points.
FOUNDATION_EXPORT UIFont *WQMScaledFont(CGFloat size, UIFontWeight weight, UIFontTextStyle style, CGFloat maximum);
/// The soft grey of list rows, capsules and the idle search field.
FOUNDATION_EXPORT UIColor *WQMSoftFillColor(void);
/// The hairline around cards and between rows.
FOUNDATION_EXPORT UIColor *WQMHairlineColor(void);
/// A label that follows Dynamic Type. `lines` is numberOfLines (0 for no limit).
FOUNDATION_EXPORT UILabel *WQMMakeLabel(UIFont *font, UIColor *color, NSInteger lines);
/// A circle of `diameter` filled with `fill`, with an SF Symbol centred in it.
/// `pointSize` above 0 sets the symbol's size and `weight`; `symbol` may be nil
/// when the image is set later through `imageOut`.
FOUNDATION_EXPORT UIView *WQMMakeSymbolDisc(CGFloat diameter, UIColor *_Nullable fill, NSString *_Nullable symbol,
                                            CGFloat pointSize, UIImageSymbolWeight weight,
                                            UIImageView *_Nullable __strong *_Nullable imageOut);
/// The capsule button of cards and sheets: Liquid Glass when `primary`, plain
/// otherwise (the caller gives a plain pill its background). Label-coloured,
/// with a semibold title of `titleSize` that follows Dynamic Type as `style`
/// up to `maximum`. Image, padding and insets are the caller's.
FOUNDATION_EXPORT UIButtonConfiguration *WQMPillConfiguration(BOOL primary, NSString *title, CGFloat titleSize,
                                                              UIFontTextStyle style, CGFloat maximum);
/// A plain pill on a grey page: the page's background with a hairline around it.
FOUNDATION_EXPORT void WQMPillApplyOutline(UIButtonConfiguration *pill);

#pragma mark - Motion

/// The curve of the app's moves: quick off the mark, a long soft landing.
FOUNDATION_EXPORT UICubicTimingParameters *WQMMotionEaseOut(void);
FOUNDATION_EXPORT CAMediaTimingFunction *WQMMotionEaseOutFunction(void);
/// Runs `changes` on that curve. Does not look at Reduce Motion: the caller decides.
FOUNDATION_EXPORT void WQMMotionAnimate(NSTimeInterval duration, NSTimeInterval delay,
                                        void (^changes)(void), void (^_Nullable completion)(void));
/// Fades a view in while it rises into place. Nothing happens under Reduce Motion.
FOUNDATION_EXPORT void WQMMotionRiseIn(UIView *_Nullable view, NSTimeInterval duration, NSTimeInterval delay);
/// Pops a view in from `scale`, a little past its size and back.
FOUNDATION_EXPORT void WQMMotionPopIn(UIView *_Nullable view, CGFloat scale, NSTimeInterval delay);
/// Changes a label's text: the old text slides up and out, the new one comes up from below.
FOUNDATION_EXPORT void WQMMotionSwapText(UILabel *label, void (^update)(void));
/// Uncovers a view from its leading edge: a bar that grows to its length.
FOUNDATION_EXPORT void WQMMotionReveal(UIView *view, NSTimeInterval duration, NSTimeInterval delay);
/// A press on a card: down to 96.5%, and back with a small bounce.
FOUNDATION_EXPORT void WQMMotionPress(UIView *_Nullable view, BOOL pressed);
/// The same font with digits of one width, so a figure that is counting does not push its neighbours about.
FOUNDATION_EXPORT UIFont *WQMMotionTabularFont(UIFont *font);

/// Counts a figure from one value to another, a frame at a time.
@interface WQMMotionCounter : NSObject
@property (nonatomic, readonly) BOOL running;
- (void)countFrom:(double)from to:(double)to duration:(NSTimeInterval)duration
           update:(void (^)(double value, BOOL finished))update;
- (void)stop;
@end

@interface WQMSoftSurfaceView : UIView

@property (nonatomic, getter=isElevated) BOOL elevated;

- (instancetype)initWithElevated:(BOOL)elevated NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

/// The card at the top of a page: white with a hairline and a barely visible
/// shadow, so it reads as the overview above the soft grey rows. Set the
/// corner radius on its layer; it does not clip its subviews.
@interface WQMHeroCardView : UIView
@end

NS_ASSUME_NONNULL_END

