#import "WQMBackupFlowViewController.h"
#import "WQMAppModel.h"
#import "WQMBackupSelection.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMBackupSecurityViewController.h"
#import "WQMCloseAppGuideView.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMTheme.h"
#import "WQAccess.h"

static NSString *const kWQMCloseGuideSeenKey = @"WQMBackupCloseGuideSeen";

typedef NS_ENUM(NSInteger, WQMGuideState) {
    WQMGuideStateFirst = 0,
    WQMGuideStateRunning,
};

#pragma mark - Small views

static UILabel *WQMFlowLabel(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color)
{
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = WQMScaledFont(size, weight, UIFontTextStyleBody, size + 8);
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    return label;
}

static UIButton *WQMFlowButton(NSString *title, BOOL primary, void (^handler)(void))
{
    UIButtonConfiguration *configuration = primary ? [UIButtonConfiguration filledButtonConfiguration]
                                                   : [UIButtonConfiguration plainButtonConfiguration];
    configuration.title = title;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.baseBackgroundColor = WQMTheme.inverseSurfaceColor;
    configuration.baseForegroundColor = primary ? WQMTheme.inverseTextColor : UIColor.labelColor;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(primary ? 16 : 11, 20, primary ? 16 : 11, 20);
    configuration.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = WQMScaledFont(primary ? 17 : 15, UIFontWeightSemibold, UIFontTextStyleBody, 24);
        return result;
    };
    return [UIButton buttonWithConfiguration:configuration primaryAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
        handler();
    }]];
}

/// A tinted notice: a round mark, a line, a smaller line.
static UIView *WQMFlowChip(UIColor *tint, NSString *mark, NSString *title, NSString *detail)
{
    UIView *chip = [UIView new];
    chip.backgroundColor = [tint colorWithAlphaComponent:0.14];
    chip.layer.cornerRadius = 14;
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *badge = WQMFlowLabel(mark, 13, UIFontWeightBold, UIColor.whiteColor);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.backgroundColor = tint;
    badge.layer.cornerRadius = 11;
    badge.clipsToBounds = YES;
    UILabel *line = WQMFlowLabel(title, 14, UIFontWeightSemibold, UIColor.labelColor);
    UILabel *small = WQMFlowLabel(detail, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[line, small]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    for (UIView *view in @[badge, texts]) { view.translatesAutoresizingMaskIntoConstraints = NO; [chip addSubview:view]; }
    [NSLayoutConstraint activateConstraints:@[
        [badge.widthAnchor constraintEqualToConstant:22], [badge.heightAnchor constraintEqualToConstant:22],
        [badge.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:13], [badge.centerYAnchor constraintEqualToAnchor:chip.centerYAnchor],
        [texts.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:9], [texts.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-13],
        [texts.topAnchor constraintEqualToAnchor:chip.topAnchor constant:10], [texts.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-10],
    ]];
    return chip;
}

/// One choice (encrypt or not): an icon, a title, one line, a smaller cost line, a radio.
@interface WQMFlowOption : UIControl
@property (nonatomic) BOOL chosen;
@end

@implementation WQMFlowOption {
    UIView *_icon;
    UIView *_radio;
    UIView *_dot;
}

- (instancetype)initWithSymbol:(NSString *)symbol title:(NSString *)title tag:(nullable NSString *)tag
                          line:(NSString *)line cost:(NSString *)cost
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.layer.cornerRadius = 20;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 2;
    _icon = [UIView new];
    _icon.layer.cornerRadius = 20;
    _icon.userInteractionEnabled = NO;
    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]]];
    image.tintColor = UIColor.labelColor;
    image.translatesAutoresizingMaskIntoConstraints = NO;
    [_icon addSubview:image];
    UILabel *name = WQMFlowLabel(title, 16, UIFontWeightSemibold, UIColor.labelColor);
    UIStackView *titleRow = [[UIStackView alloc] initWithArrangedSubviews:@[name]];
    titleRow.spacing = 6;
    titleRow.alignment = UIStackViewAlignmentCenter;
    if (tag) {
        UILabel *badge = WQMFlowLabel([NSString stringWithFormat:@" %@ ", tag], 11, UIFontWeightSemibold, UIColor.systemGreenColor);
        badge.backgroundColor = [UIColor.systemGreenColor colorWithAlphaComponent:0.16];
        badge.layer.cornerRadius = 8;
        badge.clipsToBounds = YES;
        [titleRow addArrangedSubview:badge];
    }
    UIView *filler = [UIView new];
    [titleRow addArrangedSubview:filler];
    UILabel *lineLabel = WQMFlowLabel(line, 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UILabel *costLabel = WQMFlowLabel(cost, 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[titleRow, lineLabel, costLabel]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    [texts setCustomSpacing:5 afterView:lineLabel];
    texts.userInteractionEnabled = NO;
    _radio = [UIView new];
    _radio.layer.cornerRadius = 11;
    _radio.layer.borderWidth = 2;
    _radio.userInteractionEnabled = NO;
    _dot = [UIView new];
    _dot.layer.cornerRadius = 4;
    _dot.backgroundColor = UIColor.systemBackgroundColor;
    _dot.translatesAutoresizingMaskIntoConstraints = NO;
    [_radio addSubview:_dot];
    for (UIView *view in @[_icon, texts, _radio]) { view.translatesAutoresizingMaskIntoConstraints = NO; [self addSubview:view]; }
    [NSLayoutConstraint activateConstraints:@[
        [_icon.widthAnchor constraintEqualToConstant:40], [_icon.heightAnchor constraintEqualToConstant:40],
        [_icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14], [_icon.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],
        [image.centerXAnchor constraintEqualToAnchor:_icon.centerXAnchor], [image.centerYAnchor constraintEqualToAnchor:_icon.centerYAnchor],
        [texts.leadingAnchor constraintEqualToAnchor:_icon.trailingAnchor constant:12], [texts.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],
        [texts.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-14],
        [_radio.leadingAnchor constraintEqualToAnchor:texts.trailingAnchor constant:10], [_radio.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [_radio.widthAnchor constraintEqualToConstant:22], [_radio.heightAnchor constraintEqualToConstant:22],
        [_radio.centerYAnchor constraintEqualToAnchor:_icon.centerYAnchor],
        [_dot.widthAnchor constraintEqualToConstant:8], [_dot.heightAnchor constraintEqualToConstant:8],
        [_dot.centerXAnchor constraintEqualToAnchor:_radio.centerXAnchor], [_dot.centerYAnchor constraintEqualToAnchor:_radio.centerYAnchor],
    ]];
    self.chosen = NO;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", title, line, cost];
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.isAccessibilityElement = YES;
    return self;
}

- (void)setChosen:(BOOL)chosen
{
    _chosen = chosen;
    [UIView animateWithDuration:WQMTheme.shouldReduceMotion ? 0 : 0.2 animations:^{
        self.backgroundColor = chosen ? UIColor.systemBackgroundColor : UIColor.tertiarySystemFillColor;
        self.layer.borderColor = (chosen ? UIColor.labelColor : UIColor.clearColor).CGColor;
        self->_icon.backgroundColor = chosen ? UIColor.tertiarySystemFillColor : UIColor.systemBackgroundColor;
        self->_radio.backgroundColor = chosen ? UIColor.labelColor : UIColor.clearColor;
        self->_radio.layer.borderColor = (chosen ? UIColor.labelColor : UIColor.tertiaryLabelColor).CGColor;
        self->_dot.alpha = chosen ? 1 : 0;
    }];
    self.accessibilityTraits = chosen ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12 animations:^{ self.transform = highlighted ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity; }];
}

@end

/// "Hold for 3 seconds": fills from the left while held, starts over when let go.
@interface WQMFlowHoldButton : UIControl
@property (nonatomic, copy) void (^completed)(void);
- (void)reset;
@end

@implementation WQMFlowHoldButton {
    UIView *_fill;
    UILabel *_label;
    CADisplayLink *_link;
    CFTimeInterval _start;
    NSString *_title;
}

- (instancetype)initWithTitle:(NSString *)title
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _title = [title copy];
    self.layer.cornerRadius = 28;
    self.clipsToBounds = YES;
    self.backgroundColor = [UIColor.systemRedColor colorWithAlphaComponent:0.14];
    _fill = [UIView new];
    _fill.backgroundColor = UIColor.systemRedColor;
    _fill.layer.anchorPoint = CGPointMake(0, 0.5);
    _fill.userInteractionEnabled = NO;
    _label = WQMFlowLabel(title, 16, UIFontWeightSemibold, UIColor.systemRedColor);
    _label.textAlignment = NSTextAlignmentCenter;
    _label.userInteractionEnabled = NO;
    for (UIView *view in @[_fill, _label]) { view.translatesAutoresizingMaskIntoConstraints = NO; [self addSubview:view]; }
    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:56],
        [_fill.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [_fill.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_fill.bottomAnchor constraintEqualToAnchor:self.bottomAnchor], [_fill.widthAnchor constraintEqualToAnchor:self.widthAnchor],
        [_label.centerXAnchor constraintEqualToAnchor:self.centerXAnchor], [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_label.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:16],
    ]];
    self.accessibilityLabel = title;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.isAccessibilityElement = YES;
    [self reset];
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _fill.layer.position = CGPointMake(0, CGRectGetMidY(self.bounds));
}

- (void)setEnabled:(BOOL)enabled
{
    [super setEnabled:enabled];
    self.alpha = enabled ? 1 : 0.38;
}

- (void)reset
{
    [_link invalidate];
    _link = nil;
    _fill.transform = CGAffineTransformMakeScale(0.0001, 1);
    _label.textColor = UIColor.systemRedColor;
    _label.text = _title;
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    if (!self.enabled) return NO;
    _start = CACurrentMediaTime();
    [_link invalidate];
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    _label.textColor = UIColor.whiteColor;
    return YES;
}

- (void)tick
{
    double progress = MIN(1, (CACurrentMediaTime() - _start) / 3.0);
    _fill.transform = CGAffineTransformMakeScale(MAX(progress, 0.0001), 1);
    _label.text = progress < 1 ? [NSString stringWithFormat:WQML(@"BACKUP_FLOW_HOLD_LEFT", @"继续按住… %.1f 秒"), 3 - progress * 3]
                               : WQML(@"BACKUP_FLOW_HOLD_RELEASE", @"松开");
    if (progress >= 1) {
        [_link invalidate];
        _link = nil;
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeWarning];
        if (self.completed) self.completed();
    }
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    if (_link) [self reset];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
    if (_link) [self reset];
}

@end

/// A thin track whose fill grows from the leading edge.
@interface WQMFlowBar : UIView
@property (nonatomic) double fraction;
@property (nonatomic, strong) UIColor *fillColor;
@end

@implementation WQMFlowBar {
    UIView *_fill;
}

- (instancetype)init
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.backgroundColor = UIColor.tertiarySystemFillColor;
    self.layer.cornerRadius = 2.5;
    self.clipsToBounds = YES;
    _fill = [UIView new];
    _fill.layer.cornerRadius = 2.5;
    _fill.backgroundColor = UIColor.labelColor;
    [self addSubview:_fill];
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 5);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds) * MAX(0, MIN(1, self.fraction));
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _fill.frame = CGRectMake(rtl ? CGRectGetWidth(self.bounds) - width : 0, 0, width, CGRectGetHeight(self.bounds));
}

- (void)setFraction:(double)fraction
{
    _fraction = fraction;
    [self setNeedsLayout];
    [UIView animateWithDuration:WQMTheme.shouldReduceMotion ? 0 : 0.25 animations:^{ [self layoutIfNeeded]; }];
}

- (void)setFillColor:(UIColor *)fillColor
{
    _fillColor = fillColor;
    _fill.backgroundColor = fillColor;
}

@end

#pragma mark - Flow

@interface WQMBackupFlowViewController () <UIAdaptivePresentationControllerDelegate>
@end

@implementation WQMBackupFlowViewController {
    WQMAppModel *_app;
    WQMBackupScopeDescriptor *_scope;
    UIView *_page;
    WQMCloseAppGuideView *_guide;
    UIScrollView *_scroll;
    NSLayoutConstraint *_pageBottom;
    BOOL _encrypt;
    WQMFlowOption *_encryptOption, *_plainOption;
    // running
    CAShapeLayer *_ring;
    UILabel *_percent, *_nowLine;
    NSArray<UIView *> *_segmentBars;
    NSArray<UILabel *> *_segmentNames;
    NSArray<NSNumber *> *_segmentPhases;
    NSMutableDictionary<NSNumber *, NSNumber *> *_phaseFractions;
    NSArray<UIView *> *_tips;
    NSTimer *_tipTimer;
    NSInteger _tip;
    NSDate *_started;
    BOOL _running;
    WQMBackupRecord *_result;
}

- (instancetype)initWithApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _app = app;
    _scope = scope;
    _encrypt = YES;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    self.presentationController.delegate = self;
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    // The sheet is as tall as the page it shows; a page taller than the screen scrolls.
    _scroll = [UIScrollView new];
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_scroll];
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
    ]];
    UISheetPresentationController *sheet = self.sheetPresentationController;
    __weak typeof(self) weakSelf = self;
    sheet.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"fit"
        resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            return [weakSelf fittingHeightWithin:context.maximumDetentValue];
        }]];
    sheet.prefersGrabberVisible = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appBecameActive)
                                               name:UIApplicationDidBecomeActiveNotification object:nil];
    [self decideStart];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_tipTimer invalidate];
}

#pragma mark Pages

static const CGFloat kWQMFlowTop = 24, kWQMFlowBottom = 14, kWQMFlowSide = 20;

/// The current page's height plus its margins, at most what the screen allows.
- (CGFloat)fittingHeightWithin:(CGFloat)maximum
{
    if (!_page) return MIN(380, maximum);
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) width = CGRectGetWidth(self.presentingViewController.view.bounds);
    width -= self.view.safeAreaInsets.left + self.view.safeAreaInsets.right + kWQMFlowSide * 2;
    CGFloat height = [_page systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                          withHorizontalFittingPriority:UILayoutPriorityRequired
                                verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
    return MIN(ceil(height + kWQMFlowTop + kWQMFlowBottom), maximum);
}

/// The sheet follows the page's height, animated.
- (void)fitSheet
{
    UISheetPresentationController *sheet = self.sheetPresentationController;
    if (!sheet) return;
    if (WQMTheme.shouldReduceMotion || !self.view.window) { [sheet invalidateDetents]; return; }
    [sheet animateChanges:^{ [sheet invalidateDetents]; }];
}

/// Puts `page` in place of the current one: it rises a little and fades in.
- (void)showPage:(UIView *)page
{
    UIView *old = _page;
    _page = page;
    page.translatesAutoresizingMaskIntoConstraints = NO;
    [_scroll addSubview:page];
    _pageBottom.active = NO;   // the old page keeps its place while it fades
    _pageBottom = [page.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-kWQMFlowBottom];
    [NSLayoutConstraint activateConstraints:@[
        [page.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:kWQMFlowSide],
        [page.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-kWQMFlowSide * 2],
        [page.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:kWQMFlowTop],
        _pageBottom,
    ]];
    _scroll.contentOffset = CGPointZero;
    [self fitSheet];
    if (!old || WQMTheme.shouldReduceMotion) {
        [old removeFromSuperview];
        return;
    }
    page.alpha = 0;
    page.transform = CGAffineTransformMakeTranslation(0, 28);
    [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0.3 options:0 animations:^{
        page.alpha = 1;
        page.transform = CGAffineTransformIdentity;
        old.alpha = 0;
    } completion:^(BOOL finished) { [old removeFromSuperview]; }];
}

/// Title, one line under it, and a close button.
- (UIView *)headerWithTitle:(NSString *)title subtitle:(nullable NSString *)subtitle closable:(BOOL)closable
{
    UILabel *heading = WQMFlowLabel(title, 22, UIFontWeightBold, UIColor.labelColor);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[heading]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    if (subtitle.length) [texts addArrangedSubview:WQMFlowLabel(subtitle, 13.5, UIFontWeightRegular, UIColor.secondaryLabelColor)];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[texts]];
    row.alignment = UIStackViewAlignmentTop;
    row.spacing = 12;
    if (closable) {
        UIButton *close = [UIButton systemButtonWithImage:[UIImage systemImageNamed:@"xmark"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]
                                                   target:self action:@selector(cancel)];
        close.tintColor = UIColor.secondaryLabelColor;
        close.backgroundColor = UIColor.tertiarySystemFillColor;
        close.layer.cornerRadius = 18;
        close.accessibilityLabel = WQML(@"CLOSE", @"关闭");
        [close.widthAnchor constraintEqualToConstant:36].active = YES;
        [close.heightAnchor constraintEqualToConstant:36].active = YES;
        [row addArrangedSubview:close];
    }
    return row;
}

- (UIStackView *)column:(NSArray<UIView *> *)views
{
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    return stack;
}

/// A gap before the buttons (the stack's spacing on both sides adds to it).
- (UIView *)spacer
{
    UIView *spacer = [UIView new];
    [spacer.heightAnchor constraintEqualToConstant:4].active = YES;
    return spacer;
}

- (UILabel *)note:(NSString *)text
{
    UILabel *label = WQMFlowLabel(text, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

#pragma mark Start: close the app first when needed

- (void)decideStart
{
#if DEBUG
    if (self.debugStartPage.length) { [self debugStart]; return; }
#endif
    __weak typeof(self) weakSelf = self;
    NSString *bundleID = _app.bundleIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQAppRunState state = wq_app_run_state(bundleID);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            if (state == WQAppRunStateRunning) [self showGuide:WQMGuideStateRunning];
            else if (![NSUserDefaults.standardUserDefaults boolForKey:kWQMCloseGuideSeenKey]) [self showGuide:WQMGuideStateFirst];
            else [self showChoice];
        });
    });
}

- (void)showGuide:(WQMGuideState)state
{
    NSString *name = _app.displayName ?: _app.bundleIdentifier;
    UIView *header = [self headerWithTitle:[NSString stringWithFormat:WQML(@"BACKUP_FLOW_CLOSE_TITLE", @"先关闭%@"), name]
                                  subtitle:WQML(@"BACKUP_FLOW_CLOSE_SUBTITLE", @"运行中的数据可能只写了一半") closable:YES];
    _guide = [[WQMCloseAppGuideView alloc] initWithAppName:name];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    __weak typeof(self) weakSelf = self;
    if (state == WQMGuideStateRunning) {
        UIView *chip = WQMFlowChip(UIColor.systemRedColor, @"!", [NSString stringWithFormat:WQML(@"BACKUP_FLOW_RUNNING", @"%@ 正在运行"), name],
                                   WQML(@"BACKUP_FLOW_RUNNING_DETAIL", @"关闭后回到这里会自动继续"));
        chip.accessibilityIdentifier = @"backupFlow.running";
        [views addObject:chip];
    }
    [views addObject:_guide];
    [views addObject:self.spacer];
    if (state == WQMGuideStateFirst) {
        [views addObject:WQMFlowButton(WQML(@"BACKUP_FLOW_CLOSED_CONTINUE", @"已关闭，继续"), YES, ^{ [weakSelf closedTapped]; })];
    } else {
        [views addObject:WQMFlowButton(WQML(@"BACKUP_FLOW_RECHECK", @"重新检查"), YES, ^{ [weakSelf recheck]; })];
    }
    [views addObject:WQMFlowButton(WQML(@"CANCEL", @"取消"), NO, ^{ [weakSelf cancel]; })];
    UIStackView *page = [self column:views];
    page.accessibilityIdentifier = state == WQMGuideStateRunning ? @"backupFlow.guide.running" : @"backupFlow.guide.first";
    [self showPage:page];
    [_guide startAnimating];
}

- (void)closedTapped
{
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kWQMCloseGuideSeenKey];
    [self recheck];
}

/// Still running: the guide stays (with the red notice). Closed: on to the choice.
- (void)recheck
{
    __weak typeof(self) weakSelf = self;
    NSString *bundleID = _app.bundleIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQAppRunState state = wq_app_run_state(bundleID);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self->_running) return;
            if (state == WQAppRunStateRunning) {
                if ([self->_page.accessibilityIdentifier isEqualToString:@"backupFlow.guide.running"]) {
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeError];
                    [UIView animateWithDuration:0.08 animations:^{ self->_page.transform = CGAffineTransformMakeTranslation(8, 0); }
                                     completion:^(BOOL finished) {
                        [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.3 initialSpringVelocity:1 options:0
                                         animations:^{ self->_page.transform = CGAffineTransformIdentity; } completion:nil];
                    }];
                } else {
                    [self showGuide:WQMGuideStateRunning];
                }
                return;
            }
            [self showClosedThenChoice];
        });
    });
}

- (void)showClosedThenChoice
{
    if ([_page.accessibilityIdentifier isEqualToString:@"backupFlow.guide.running"]) {
        NSString *name = _app.displayName ?: _app.bundleIdentifier;
        UIView *chip = WQMFlowChip(UIColor.systemGreenColor, @"✓", [NSString stringWithFormat:WQML(@"BACKUP_FLOW_CLOSED", @"%@ 已关闭"), name],
                                   WQML(@"BACKUP_FLOW_CONTINUING", @"正在继续…"));
        UIStackView *stack = (UIStackView *)_page;
        for (UIView *view in stack.arrangedSubviews) {
            if (![view.accessibilityIdentifier isEqualToString:@"backupFlow.running"]) continue;
            NSUInteger index = [stack.arrangedSubviews indexOfObject:view];
            [view removeFromSuperview];
            [stack insertArrangedSubview:chip atIndex:index];
            break;
        }
        [self fitSheet];
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self showChoice]; });
        return;
    }
    [self showChoice];
}

/// Back from the app switcher: check again without a tap.
- (void)appBecameActive
{
    if ([_page.accessibilityIdentifier isEqualToString:@"backupFlow.guide.running"]) [self recheck];
}

#pragma mark Choice

- (void)showChoice
{
    [_guide stopAnimating];
    _guide = nil;
    NSString *name = _app.displayName ?: _app.bundleIdentifier;
    UIView *header = [self headerWithTitle:_scope.title subtitle:name closable:YES];
    _encryptOption = [[WQMFlowOption alloc] initWithSymbol:@"lock.fill" title:WQML(@"BACKUP_FLOW_ENCRYPT", @"加密")
                                                       tag:WQML(@"BACKUP_FLOW_RECOMMENDED", @"推荐")
                                                      line:WQML(@"BACKUP_FLOW_ENCRYPT_LINE", @"只有这台手机能打开")
                                                      cost:WQML(@"BACKUP_FLOW_ENCRYPT_COST", @"占用与数据一样大 · 稍慢一些")];
    _plainOption = [[WQMFlowOption alloc] initWithSymbol:@"lock.open" title:WQML(@"BACKUP_FLOW_PLAIN", @"不加密") tag:nil
                                                    line:WQML(@"BACKUP_FLOW_PLAIN_LINE", @"拿到备份文件就能读")
                                                    cost:WQML(@"BACKUP_FLOW_PLAIN_COST", @"几乎不占空间 · 最快")];
    _encryptOption.accessibilityIdentifier = @"backupFlow.encrypt";
    _plainOption.accessibilityIdentifier = @"backupFlow.plain";
    [_encryptOption addTarget:self action:@selector(choseEncrypt) forControlEvents:UIControlEventTouchUpInside];
    [_plainOption addTarget:self action:@selector(chosePlain) forControlEvents:UIControlEventTouchUpInside];
    [self setEncrypt:_encrypt];
    UIButton *learn = [UIButton buttonWithType:UIButtonTypeSystem];
    [learn setTitle:WQML(@"BACKUP_FLOW_LEARN", @"加密如何保护数据 ›") forState:UIControlStateNormal];
    learn.titleLabel.font = WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 22);
    [learn addTarget:self action:@selector(openSecurity) forControlEvents:UIControlEventTouchUpInside];
    __weak typeof(self) weakSelf = self;
    UIButton *start = WQMFlowButton(WQML(@"BACKUP_START", @"开始备份"), YES, ^{ [weakSelf startTapped]; });
    start.accessibilityIdentifier = @"backupFlow.start";
    UIStackView *page = [self column:@[header, _encryptOption, _plainOption, learn, self.spacer, start]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"backupFlow.choice";
    [self showPage:page];
}

- (void)setEncrypt:(BOOL)encrypt
{
    _encrypt = encrypt;
    _encryptOption.chosen = encrypt;
    _plainOption.chosen = !encrypt;
}

- (void)choseEncrypt { [WQMTheme impactHaptic:UIImpactFeedbackStyleLight]; [self setEncrypt:YES]; }
- (void)chosePlain { [WQMTheme impactHaptic:UIImpactFeedbackStyleLight]; [self setEncrypt:NO]; }

- (void)openSecurity
{
    [self presentViewController:[WQMBackupSecurityViewController new] animated:YES completion:nil];
}

- (void)startTapped
{
    if (_encrypt) [self run];
    else [self showRisk];
}

#pragma mark Not encrypting: three confirmations

- (void)showRisk
{
    NSString *name = _app.displayName ?: _app.bundleIdentifier;
    UIView *header = [self headerWithTitle:WQML(@"BACKUP_FLOW_RISK_TITLE", @"不加密这份备份？") subtitle:nil closable:YES];
    UIView *warning = WQMFlowChip(UIColor.systemOrangeColor, @"!",
                                  [NSString stringWithFormat:WQML(@"BACKUP_FLOW_RISK_DATA", @"备份里是%@的原始数据"), name],
                                  WQML(@"BACKUP_FLOW_RISK_DATA_DETAIL", @"可能有聊天记录、登录状态和照片"));
    NSArray<NSString *> *risks = @[WQML(@"BACKUP_FLOW_RISK_1", @"在「文件」App 中显示时，拿到手机或连接电脑就能拷走"),
                                   WQML(@"BACKUP_FLOW_RISK_2", @"导出或发给别人的副本，谁拿到都能读"),
                                   WQML(@"BACKUP_FLOW_RISK_3", @"被改动后无法察觉")];
    UIStackView *list = [UIStackView new];
    list.axis = UILayoutConstraintAxisVertical;
    list.spacing = 10;
    list.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    list.layoutMarginsRelativeArrangement = YES;
    list.backgroundColor = UIColor.tertiarySystemFillColor;
    list.layer.cornerRadius = 20;
    [risks enumerateObjectsUsingBlock:^(NSString *risk, NSUInteger index, BOOL *stop) {
        UILabel *number = WQMFlowLabel([NSString stringWithFormat:@"%lu", (unsigned long)index + 1], 12, UIFontWeightBold, UIColor.secondaryLabelColor);
        number.textAlignment = NSTextAlignmentCenter;
        number.backgroundColor = UIColor.systemBackgroundColor;
        number.layer.cornerRadius = 11;
        number.clipsToBounds = YES;
        [number.widthAnchor constraintEqualToConstant:22].active = YES;
        [number.heightAnchor constraintEqualToConstant:22].active = YES;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[number, WQMFlowLabel(risk, 14, UIFontWeightRegular, UIColor.labelColor)]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentTop;
        [list addArrangedSubview:row];
    }];

    WQMFlowHoldButton *hold = [[WQMFlowHoldButton alloc] initWithTitle:WQML(@"BACKUP_FLOW_HOLD", @"按住 3 秒，不加密备份")];
    hold.enabled = NO;
    hold.accessibilityIdentifier = @"backupFlow.hold";
    UIButtonConfiguration *checkConfiguration = [UIButtonConfiguration grayButtonConfiguration];
    checkConfiguration.title = WQML(@"BACKUP_FLOW_RISK_ACK", @"我已了解不加密的风险");
    checkConfiguration.image = [UIImage systemImageNamed:@"square"];
    checkConfiguration.imagePadding = 10;
    checkConfiguration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    checkConfiguration.baseForegroundColor = UIColor.labelColor;
    checkConfiguration.contentInsets = NSDirectionalEdgeInsetsMake(13, 14, 13, 14);
    UIButton *check = [UIButton buttonWithConfiguration:checkConfiguration primaryAction:nil];
    check.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    check.accessibilityIdentifier = @"backupFlow.ack";
    __weak UIButton *weakCheck = check;
    __weak WQMFlowHoldButton *weakHold = hold;
    [check addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        UIButton *button = weakCheck;
        BOOL on = !weakHold.enabled;
        UIButtonConfiguration *configuration = button.configuration;
        configuration.image = [UIImage systemImageNamed:on ? @"checkmark.square.fill" : @"square"];
        button.configuration = configuration;
        weakHold.enabled = on;
        [weakHold reset];
        [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    }] forControlEvents:UIControlEventPrimaryActionTriggered];
    __weak typeof(self) weakSelf = self;
    hold.completed = ^{ [weakSelf confirmPlain:weakHold]; };
    UIButton *back = WQMFlowButton(WQML(@"BACKUP_FLOW_USE_ENCRYPTION", @"改为加密备份"), NO, ^{
        [weakSelf setEncrypt:YES];
        [weakSelf showChoice];
    });
    UIStackView *page = [self column:@[header, warning, list, self.spacer, check, hold, back]];
    page.accessibilityIdentifier = @"backupFlow.risk";
    [self showPage:page];
}

- (void)confirmPlain:(WQMFlowHoldButton *)hold
{
    NSString *name = _app.displayName ?: _app.bundleIdentifier;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"BACKUP_FLOW_PLAIN_CONFIRM_TITLE", @"确认不加密备份？")
                         message:[NSString stringWithFormat:WQML(@"BACKUP_FLOW_PLAIN_CONFIRM_MESSAGE",
                                                                 @"这份备份以明文保存，能访问备份文件的人都能读取%@的数据。"), name]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { [hold reset]; }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_FLOW_PLAIN_CONFIRM", @"不加密备份") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) { [weakSelf run]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark Running

- (UIView *)tipWithText:(NSString *)text
{
    UIImageView *shield = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.shield.fill"]];
    shield.tintColor = UIColor.systemGreenColor;
    [shield setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[shield, WQMFlowLabel(text, 14, UIFontWeightSemibold, UIColor.labelColor)]];
    row.spacing = 9;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

- (void)run
{
    if (_running) return;
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                         message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return;
    }
    _running = YES;
    self.modalInPresentation = YES;
    _started = NSDate.date;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    [self showRunningPage];

    WQMBackupService *service = [WQMBackupService new];
    service.encrypt = _encrypt;
    __weak typeof(self) weakSelf = self;
    service.phaseHandler = ^(WQMBackupPhase phase, double fraction) { [weakSelf phase:phase fraction:fraction]; };
    [service backupApp:_app selection:_scope reason:@"" progress:nil completion:^(WQMBackupRecord *backup, NSError *error) {
        [weakSelf finishedWithBackup:backup error:error];
    }];
}

/// Ring with the percentage, the current step, one segment per phase, a rotating line.
- (void)showRunningPage
{
    UIView *ring = [UIView new];
    [ring.widthAnchor constraintEqualToConstant:84].active = YES;
    [ring.heightAnchor constraintEqualToConstant:84].active = YES;
    CAShapeLayer *track = [CAShapeLayer layer];
    UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(42, 42) radius:38 startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES];
    track.path = circle.CGPath;
    track.fillColor = UIColor.clearColor.CGColor;
    track.strokeColor = UIColor.tertiarySystemFillColor.CGColor;
    track.lineWidth = 8;
    _ring = [CAShapeLayer layer];
    _ring.path = circle.CGPath;
    _ring.fillColor = UIColor.clearColor.CGColor;
    _ring.strokeColor = UIColor.labelColor.CGColor;
    _ring.lineWidth = 8;
    _ring.lineCap = kCALineCapRound;
    _ring.strokeEnd = 0;
    [ring.layer addSublayer:track];
    [ring.layer addSublayer:_ring];
    _percent = WQMFlowLabel(@"0%", 19, UIFontWeightBold, UIColor.labelColor);
    _percent.font = [UIFont monospacedDigitSystemFontOfSize:19 weight:UIFontWeightBold];
    _percent.textAlignment = NSTextAlignmentCenter;
    _percent.translatesAutoresizingMaskIntoConstraints = NO;
    [ring addSubview:_percent];
    [NSLayoutConstraint activateConstraints:@[[_percent.centerXAnchor constraintEqualToAnchor:ring.centerXAnchor],
                                              [_percent.centerYAnchor constraintEqualToAnchor:ring.centerYAnchor]]];
    UILabel *title = WQMFlowLabel(WQML(@"BACKUP_PROGRESS_TITLE", @"正在备份"), 22, UIFontWeightBold, UIColor.labelColor);
    _nowLine = WQMFlowLabel(WQML(@"BACKUP_FLOW_NOW_COPY", @"复制数据…"), 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[title, _nowLine]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[ring, texts]];
    top.spacing = 16;
    top.alignment = UIStackViewAlignmentCenter;

    _segmentPhases = _encrypt ? @[@(WQMBackupPhaseCopy), @(WQMBackupPhaseCheck), @(WQMBackupPhaseEncrypt), @(WQMBackupPhaseVerify)]
                              : @[@(WQMBackupPhaseCopy), @(WQMBackupPhaseCheck)];
    NSArray<NSString *> *names = _encrypt
        ? @[WQML(@"BACKUP_FLOW_SEG_COPY", @"复制"), WQML(@"BACKUP_FLOW_SEG_CHECK", @"核对"),
            WQML(@"BACKUP_FLOW_SEG_ENCRYPT", @"加密"), WQML(@"BACKUP_FLOW_SEG_VERIFY", @"校验")]
        : @[WQML(@"BACKUP_FLOW_SEG_COPY", @"复制"), WQML(@"BACKUP_FLOW_SEG_CHECK", @"核对")];
    NSMutableArray *bars = [NSMutableArray new], *labels = [NSMutableArray new];
    UIStackView *segments = [UIStackView new];
    segments.distribution = UIStackViewDistributionFillEqually;
    segments.spacing = 6;
    for (NSString *name in names) {
        WQMFlowBar *track = [WQMFlowBar new];
        [track.heightAnchor constraintEqualToConstant:5].active = YES;
        WQMFlowBar *bar = track;
        UILabel *label = WQMFlowLabel(name, 12.5, UIFontWeightSemibold, UIColor.tertiaryLabelColor);
        label.textAlignment = NSTextAlignmentCenter;
        UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[track, label]];
        column.axis = UILayoutConstraintAxisVertical;
        column.spacing = 7;
        [segments addArrangedSubview:column];
        [bars addObject:bar];
        [labels addObject:label];
    }
    _segmentBars = bars;   // WQMFlowBar
    _segmentNames = labels;
    _phaseFractions = [NSMutableDictionary new];

    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:top, segments, nil];
    if (_encrypt) {
        UIView *tipBox = [UIView new];
        tipBox.backgroundColor = UIColor.tertiarySystemFillColor;
        tipBox.layer.cornerRadius = 16;
        tipBox.layer.cornerCurve = kCACornerCurveContinuous;
        tipBox.clipsToBounds = YES;
        [tipBox.heightAnchor constraintEqualToConstant:48].active = YES;
        NSArray<NSString *> *lines = @[WQML(@"BACKUP_FLOW_TIP_1", @"只有这台手机能打开"), WQML(@"BACKUP_FLOW_TIP_2", @"改动一个字节也会被发现"),
                                       WQML(@"BACKUP_FLOW_TIP_3", @"不出现在「文件」App"), WQML(@"BACKUP_FLOW_TIP_4", @"恢复前会先自动留底")];
        NSMutableArray *tips = [NSMutableArray new];
        for (NSString *line in lines) {
            UIView *tip = [self tipWithText:line];
            tip.translatesAutoresizingMaskIntoConstraints = NO;
            [tipBox addSubview:tip];
            [NSLayoutConstraint activateConstraints:@[[tip.leadingAnchor constraintEqualToAnchor:tipBox.leadingAnchor constant:14],
                                                      [tip.trailingAnchor constraintLessThanOrEqualToAnchor:tipBox.trailingAnchor constant:-14],
                                                      [tip.centerYAnchor constraintEqualToAnchor:tipBox.centerYAnchor]]];
            tip.alpha = tips.count ? 0 : 1;
            [tips addObject:tip];
        }
        _tips = tips;
        _tip = 0;
        [views addObject:tipBox];
        __weak typeof(self) weakSelf = self;
        _tipTimer = [NSTimer scheduledTimerWithTimeInterval:2.6 repeats:YES block:^(__unused NSTimer *timer) { [weakSelf nextTip]; }];
    }
    [views addObject:self.spacer];
    [views addObject:[self note:WQML(@"BACKUP_FLOW_KEEP_OPEN", @"保持在前台 · 锁屏会暂停")]];
    UIStackView *page = [self column:views];
    [page setCustomSpacing:22 afterView:top];
    [page setCustomSpacing:18 afterView:segments];
    page.accessibilityIdentifier = @"backupFlow.running";
    [self showPage:page];
}

- (void)nextTip
{
    if (_tips.count < 2) return;
    UIView *old = _tips[(NSUInteger)_tip];
    _tip = (_tip + 1) % (NSInteger)_tips.count;
    UIView *next = _tips[(NSUInteger)_tip];
    if (WQMTheme.shouldReduceMotion) { old.alpha = 0; next.alpha = 1; return; }
    next.transform = CGAffineTransformMakeTranslation(0, 14);
    [UIView animateWithDuration:0.45 animations:^{
        old.alpha = 0;
        old.transform = CGAffineTransformMakeTranslation(0, -14);
        next.alpha = 1;
        next.transform = CGAffineTransformIdentity;
    }];
}

- (void)phase:(WQMBackupPhase)phase fraction:(double)fraction
{
    NSNumber *key = @(phase);
    if (fraction < _phaseFractions[key].doubleValue) return;   // only ever forward
    _phaseFractions[key] = @(fraction);
    NSArray<NSNumber *> *weights = _encrypt ? @[@0.3, @0.2, @0.3, @0.2] : @[@0.6, @0.4];
    double total = 0;
    NSNumber *current = nil;
    for (NSUInteger index = 0; index < _segmentPhases.count; index++) {
        double value = _phaseFractions[_segmentPhases[index]].doubleValue;
        total += value * weights[index].doubleValue;
        WQMFlowBar *bar = (WQMFlowBar *)_segmentBars[index];
        bar.fillColor = value >= 1 ? UIColor.systemGreenColor : UIColor.labelColor;
        if (fabs(bar.fraction - value) > 0.001) bar.fraction = value;
        _segmentNames[index].textColor = value > 0 ? UIColor.labelColor : UIColor.tertiaryLabelColor;
        // The step in progress: the last one started and not finished.
        if (value > 0 && value < 1) current = _segmentPhases[index];
    }
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.25];
    _ring.strokeEnd = total;
    [CATransaction commit];
    _percent.text = [NSString stringWithFormat:@"%.0f%%", MIN(total * 100, 99)];
    NSDictionary<NSNumber *, NSString *> *lines = @{
        @(WQMBackupPhaseCopy): WQML(@"BACKUP_FLOW_NOW_COPY", @"复制数据…"),
        @(WQMBackupPhaseCheck): WQML(@"BACKUP_FLOW_NOW_CHECK", @"核对有没有变化…"),
        @(WQMBackupPhaseEncrypt): WQML(@"BACKUP_FLOW_NOW_ENCRYPT", @"加密写入…"),
        @(WQMBackupPhaseVerify): WQML(@"BACKUP_FLOW_NOW_VERIFY", @"读回来核对…")};
    if (current && lines[current]) _nowLine.text = lines[current];
}

- (void)finishedWithBackup:(WQMBackupRecord *)backup error:(NSError *)error
{
    _running = NO;
    [_tipTimer invalidate];
    _tipTimer = nil;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    [WQMLongOperationBanner.shared releaseQuietOperation];
    if (!backup) {
        self.modalInPresentation = NO;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:WQML(@"BACKUP_FAILED_TITLE", @"备份失败")
                             message:error.localizedDescription ?: WQML(@"BACKUP_FAILED_UNKNOWN", @"备份没有完成，请重试。")
                      preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) { [weakSelf closeWith:nil view:NO]; }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    _result = backup;
    [self showDone:backup];
}

#pragma mark Done

- (UIView *)fact:(NSString *)symbol tint:(UIColor *)tint title:(NSString *)title detail:(NSString *)detail
{
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    icon.tintColor = tint;
    icon.contentMode = UIViewContentModeCenter;
    [icon.widthAnchor constraintEqualToConstant:24].active = YES;   // texts line up whatever the symbol
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[WQMFlowLabel(title, 15, UIFontWeightSemibold, UIColor.labelColor),
                                                                         WQMFlowLabel(detail, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.spacing = 11;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

- (void)showDone:(WQMBackupRecord *)backup
{
    [self showDoneWithBytes:backup.totalBytes encrypted:backup.encrypted backup:backup];
}

- (void)showDoneWithBytes:(unsigned long long)bytes encrypted:(BOOL)encrypted backup:(nullable WQMBackupRecord *)backup
{
    UIView *mark = [UIView new];
    [mark.widthAnchor constraintEqualToConstant:76].active = YES;
    [mark.heightAnchor constraintEqualToConstant:76].active = YES;
    CAShapeLayer *disc = [CAShapeLayer layer];
    disc.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 76, 76)].CGPath;
    disc.fillColor = UIColor.systemGreenColor.CGColor;
    disc.frame = CGRectMake(0, 0, 76, 76);
    CAShapeLayer *tick = [CAShapeLayer layer];
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(24, 39)];
    [path addLineToPoint:CGPointMake(34, 49)];
    [path addLineToPoint:CGPointMake(53, 28)];
    tick.path = path.CGPath;
    tick.strokeColor = UIColor.whiteColor.CGColor;
    tick.fillColor = UIColor.clearColor.CGColor;
    tick.lineWidth = 5;
    tick.lineCap = kCALineCapRound;
    tick.lineJoin = kCALineJoinRound;
    [mark.layer addSublayer:disc];
    [mark.layer addSublayer:tick];
    UIView *markRow = [UIView new];
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    [markRow addSubview:mark];
    [NSLayoutConstraint activateConstraints:@[[mark.centerXAnchor constraintEqualToAnchor:markRow.centerXAnchor],
                                              [mark.topAnchor constraintEqualToAnchor:markRow.topAnchor constant:10],
                                              [mark.bottomAnchor constraintEqualToAnchor:markRow.bottomAnchor]]];

    UILabel *title = WQMFlowLabel(WQML(@"BACKUP_COMPLETE_TITLE", @"备份完成"), 23, UIFontWeightBold, UIColor.labelColor);
    title.textAlignment = NSTextAlignmentCenter;
    NSInteger seconds = MAX(1, (NSInteger)lround(-_started.timeIntervalSinceNow));
    NSString *took = seconds < 60 ? [NSString stringWithFormat:WQML(@"BACKUP_FLOW_TOOK_SECONDS", @"用时 %ld 秒"), (long)seconds]
                                  : [NSString stringWithFormat:WQML(@"BACKUP_FLOW_TOOK_MINUTES", @"用时 %ld 分 %ld 秒"), (long)seconds / 60, (long)seconds % 60];
    UILabel *subtitle = WQMFlowLabel([NSString stringWithFormat:@"%@ · %@", WQMFormatBytes(bytes), took],
                                     14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    subtitle.textAlignment = NSTextAlignmentCenter;
    UIStackView *facts = [UIStackView new];
    facts.axis = UILayoutConstraintAxisVertical;
    facts.spacing = 12;
    facts.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    facts.layoutMarginsRelativeArrangement = YES;
    facts.backgroundColor = UIColor.tertiarySystemFillColor;
    facts.layer.cornerRadius = 20;
    if (encrypted) {
        [facts addArrangedSubview:[self fact:@"lock.fill" tint:UIColor.systemGreenColor title:WQML(@"BACKUP_FLOW_DONE_ENCRYPTED", @"已加密")
                                      detail:WQML(@"BACKUP_FLOW_DONE_ENCRYPTED_DETAIL", @"只有这台手机能打开")]];
        [facts addArrangedSubview:[self fact:@"checkmark.circle.fill" tint:UIColor.systemGreenColor title:WQML(@"BACKUP_FLOW_DONE_VERIFIED", @"已校验")
                                      detail:WQML(@"BACKUP_FLOW_DONE_VERIFIED_DETAIL", @"能完整恢复")]];
    } else {
        [facts addArrangedSubview:[self fact:@"exclamationmark.circle" tint:UIColor.systemOrangeColor title:WQML(@"BACKUP_FLOW_DONE_PLAIN", @"未加密")
                                      detail:WQML(@"BACKUP_FLOW_PLAIN_LINE", @"拿到备份文件就能读")]];
        [facts addArrangedSubview:[self fact:@"checkmark.circle.fill" tint:UIColor.systemGreenColor title:WQML(@"BACKUP_FLOW_DONE_CHECKED", @"已核对")
                                      detail:WQML(@"BACKUP_FLOW_DONE_CHECKED_DETAIL", @"与 App 中的数据一致")]];
    }
    __weak typeof(self) weakSelf = self;
    UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeWith:backup view:NO]; });
    UIButton *view = WQMFlowButton(WQML(@"BACKUP_FLOW_VIEW", @"查看备份"), NO, ^{ [weakSelf closeWith:backup view:YES]; });
    UIStackView *page = [self column:@[markRow, title, subtitle, facts, self.spacer, done, view]];
    [page setCustomSpacing:4 afterView:title];
    [page setCustomSpacing:20 afterView:subtitle];
    page.accessibilityIdentifier = @"backupFlow.done";
    [self showPage:page];
    self.modalInPresentation = NO;
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    _percent.text = @"100%";

    if (WQMTheme.shouldReduceMotion) return;
    CABasicAnimation *pop = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.3;
    pop.toValue = @1;
    pop.duration = 0.45;
    pop.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :1.4 :0.4 :1];
    [disc addAnimation:pop forKey:@"pop"];
    CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    draw.fromValue = @0;
    draw.toValue = @1;
    draw.beginTime = CACurrentMediaTime() + 0.3;
    draw.duration = 0.35;
    draw.fillMode = kCAFillModeBackwards;
    [tick addAnimation:draw forKey:@"draw"];
}

#if DEBUG
#pragma mark UI checks

- (void)debugStart
{
    NSString *page = self.debugStartPage;
    if ([page isEqualToString:@"first"]) [self showGuide:WQMGuideStateFirst];
    else if ([page isEqualToString:@"running"]) [self showGuide:WQMGuideStateRunning];
    else if ([page isEqualToString:@"risk"]) { [self setEncrypt:NO]; [self showRisk]; }
    else if ([page isEqualToString:@"progress"] || [page isEqualToString:@"done"]) [self debugProgressEndingInDone:[page isEqualToString:@"done"]];
    else if ([page hasPrefix:@"security"]) {
        [self showChoice];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self openSecurity]; });
    }
    else [self showChoice];
}

/// The running page with the phases advancing on a timer, without any backup.
- (void)debugProgressEndingInDone:(BOOL)toDone
{
    _started = [NSDate dateWithTimeIntervalSinceNow:-10];
    [self showRunningPage];
    __block double step = 0;
    __weak typeof(self) weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        typeof(self) self = weakSelf;
        if (!self) { [timer invalidate]; return; }
        step += 0.01;
        [self phase:WQMBackupPhaseCopy fraction:MIN(1, step / 0.6)];
        [self phase:WQMBackupPhaseCheck fraction:MIN(1, MAX(0, (step - 0.3) / 0.5))];
        [self phase:WQMBackupPhaseEncrypt fraction:MIN(1, MAX(0, (step - 0.8) / 1.2))];
        double verify = MIN(1, MAX(0, (step - 2.0) / 0.6));
        [self phase:WQMBackupPhaseVerify fraction:verify];
        if (verify >= 1 || (!toDone && step >= 1.4)) {
            [timer invalidate];
            if (toDone) {
                [self->_tipTimer invalidate];
                [self showDoneWithBytes:1210000000 encrypted:YES backup:nil];
            }
        }
    }];
}
#endif

#pragma mark Leaving

- (void)cancel
{
    if (_running) return;
    [self closeWith:nil view:NO];
}

- (void)closeWith:(WQMBackupRecord *)backup view:(BOOL)view
{
    [_guide stopAnimating];
    void (^finish)(WQMBackupRecord *) = self.finishHandler;
    void (^viewBackup)(WQMBackupRecord *) = self.viewBackupHandler;
    WQMBackupRecord *made = backup ?: _result;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (finish) finish(made);
        if (view && made && viewBackup) viewBackup(made);
    }];
}

/// Swiped down (only possible while nothing is running).
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
    [_guide stopAnimating];
    if (self.finishHandler) self.finishHandler(_result);
}

@end
