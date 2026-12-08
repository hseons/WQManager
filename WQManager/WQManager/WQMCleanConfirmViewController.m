#import "WQMCleanConfirmViewController.h"
#import "WQMAppIconService.h"
#import "WQMCacheService.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Hold button

@implementation WQMHoldButton {
    UIView *_fill;
    UILabel *_label;
    NSLayoutConstraint *_fillWidth;
    NSUInteger _holdGeneration;
    BOOL _fired;
    UIImpactFeedbackGenerator *_feedback;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _duration = 1.0;
        _requiresHold = YES;
        self.backgroundColor = UIColor.systemRedColor;
        self.layer.cornerRadius = 28;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _fill = [UIView new];
        _fill.backgroundColor = [UIColor colorWithWhite:1 alpha:0.28];
        _fill.userInteractionEnabled = NO;
        _fill.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_fill];
        _label = [UILabel new];
        _label.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30);
        _label.adjustsFontForContentSizeCategory = YES;
        _label.textColor = UIColor.whiteColor;
        _label.textAlignment = NSTextAlignmentCenter;
        _label.numberOfLines = 0;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];
        _fillWidth = [_fill.widthAnchor constraintEqualToConstant:0];
        [NSLayoutConstraint activateConstraints:@[
            [_fill.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_fill.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_fill.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            _fillWidth,
            [_label.topAnchor constraintEqualToAnchor:self.topAnchor constant:16],
            [_label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-16],
            [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-20],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:56],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        _feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    }
    return self;
}

- (void)setTitle:(NSString *)title
{
    _title = [title copy];
    _label.text = title;
    self.accessibilityLabel = title;
}

- (void)setRequiresHold:(BOOL)requiresHold
{
    _requiresHold = requiresHold;
    self.accessibilityHint = requiresHold
        ? WQML(@"CLEAN_HOLD_A11Y_HINT", @"双击后再确认一次，或双击并按住 1 秒")
        : nil;
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    [super beginTrackingWithTouch:touch withEvent:event];
    if (_fired) return NO;
    if (!self.requiresHold) return YES;
    NSUInteger generation = ++_holdGeneration;
    [_feedback prepare];
    [self layoutIfNeeded];
    _fillWidth.constant = self.bounds.size.width;
    [UIView animateWithDuration:self.duration delay:0 options:UIViewAnimationOptionCurveLinear
                     animations:^{ [self layoutIfNeeded]; } completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.duration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation != self->_holdGeneration || !self.isTracking) return;
        [self fire];
    });
    return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    // Sliding off the button lets go of it.
    CGPoint point = [touch locationInView:self];
    if (self.requiresHold && !CGRectContainsPoint(CGRectInset(self.bounds, -24, -24), point)) {
        [self releaseEarly];
        return NO;
    }
    return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
    [super endTrackingWithTouch:touch withEvent:event];
    if (_fired) return;
    if (!self.requiresHold) {
        if (CGRectContainsPoint(self.bounds, [touch locationInView:self])) [self fire];
        return;
    }
    [self releaseEarly];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event
{
    [super cancelTrackingWithEvent:event];
    if (!_fired) [self releaseEarly];
}

- (void)releaseEarly
{
    _holdGeneration++;
    [self.layer removeAllAnimations];
    [_fill.layer removeAllAnimations];
    _fillWidth.constant = 0;
    [UIView animateWithDuration:0.25 animations:^{ [self layoutIfNeeded]; }];
}

- (void)fire
{
    if (_fired) return;
    _fired = YES;
    [_feedback impactOccurred];
    if (self.completionHandler) self.completionHandler();
}

- (BOOL)accessibilityActivate
{
    if (!self.requiresHold) {
        [self fire];
        return YES;
    }
    // Only assistive technology gets here. VoiceOver users can still double
    // tap and hold, which arrives as a real touch; input that cannot hold is
    // asked to confirm once more instead.
    if (_fired || !self.assistiveActivationHandler) return NO;
    self.assistiveActivationHandler();
    return YES;
}

@end

#pragma mark - Sheet

@interface WQMCleanConfirmViewController () <UISheetPresentationControllerDelegate>
@end

@implementation WQMCleanConfirmViewController {
    NSArray<WQMCleanItem *> *_items;
    BOOL _requiresHold;
    BOOL _finished;
    UIStackView *_stack;
}

- (instancetype)initWithItems:(NSArray<WQMCleanItem *> *)items requiresHold:(BOOL)requiresHold
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _items = [items copy];
        _requiresHold = requiresHold;
        self.modalPresentationStyle = UIModalPresentationPageSheet;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.accessibilityIdentifier = @"cleaner.confirm";
    unsigned long long total = 0;
    for (WQMCleanItem *item in _items) total += item.selectedBytes;

    UILabel *title = [UILabel new];
    title.text = [NSString stringWithFormat:WQML(@"CLEAN_CONFIRM_SHEET_TITLE", @"清理 %lu 个 App"), (unsigned long)_items.count];
    title.font = WQMScaledFont(22, UIFontWeightBold, UIFontTextStyleTitle2, 40);
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *amount = [UILabel new];
    amount.text = WQMFormatBytes(total);
    amount.font = WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56);
    amount.adjustsFontForContentSizeCategory = YES;
    amount.accessibilityIdentifier = @"cleaner.confirm.amount";

    // The apps' icons, overlapping a little; more than six end in "+N".
    UIStackView *icons = [UIStackView new];
    icons.spacing = -6;
    icons.isAccessibilityElement = YES;
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSUInteger index = 0; index < _items.count; index++) {
        WQMCleanItem *item = _items[index];
        [names addObject:item.name ?: item.bundleIdentifier ?: @""];
        if (index >= 6) continue;
        UIImageView *icon = [[UIImageView alloc] initWithImage:
            [WQMAppIconService iconForBundleIdentifier:item.bundleIdentifier displayName:item.name]];
        icon.contentMode = UIViewContentModeScaleAspectFill;
        icon.layer.cornerRadius = 8;
        icon.layer.cornerCurve = kCACornerCurveContinuous;
        icon.layer.borderWidth = 2;
        icon.layer.borderColor = UIColor.systemBackgroundColor.CGColor;
        // The ring between icons follows the sheet's background when the appearance changes.
        [icon registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(UIImageView *view, __unused UITraitCollection *previous) {
            view.layer.borderColor = [UIColor.systemBackgroundColor resolvedColorWithTraitCollection:view.traitCollection].CGColor;
        }];
        icon.clipsToBounds = YES;
        [icon.widthAnchor constraintEqualToConstant:32].active = YES;
        [icon.heightAnchor constraintEqualToConstant:32].active = YES;
        [icons addArrangedSubview:icon];
    }
    if (_items.count > 6) {
        UILabel *more = [UILabel new];
        more.text = [NSString stringWithFormat:@"  +%lu", (unsigned long)(_items.count - 6)];
        more.font = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 24);
        more.textColor = UIColor.secondaryLabelColor;
        [icons addArrangedSubview:more];
    }
    [icons addArrangedSubview:[UIView new]];
    icons.accessibilityLabel = [names componentsJoinedByString:@"、"];

    UIStackView *notes = [UIStackView new];
    notes.axis = UILayoutConstraintAxisVertical;
    notes.spacing = 8;
    for (NSString *text in @[WQML(@"CLEAN_CONFIRM_NOTE_DELETE", @"缓存和临时文件会被删除，无法恢复"),
                             WQML(@"CLEAN_CONFIRM_NOTE_RELOAD", @"App 第一次打开时可能要重新加载内容"),
                             WQML(@"CLEAN_CONFIRM_NOTE_CLOSE", @"建议先关闭这些 App")]) {
        UIView *dot = [UIView new];
        dot.backgroundColor = UIColor.systemOrangeColor;
        dot.layer.cornerRadius = 3;
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *dotBox = [UIView new];
        [dotBox addSubview:dot];
        UILabel *label = [UILabel new];
        label.text = text;
        label.font = WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 28);
        label.adjustsFontForContentSizeCategory = YES;
        label.numberOfLines = 0;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[dotBox, label]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentFill;
        // The dot sits on the first line, whatever the text size; activated once both share the row.
        [NSLayoutConstraint activateConstraints:@[
            [dotBox.widthAnchor constraintEqualToConstant:6],
            [dot.widthAnchor constraintEqualToConstant:6],
            [dot.heightAnchor constraintEqualToConstant:6],
            [dot.leadingAnchor constraintEqualToAnchor:dotBox.leadingAnchor],
            [dot.centerYAnchor constraintEqualToAnchor:label.firstBaselineAnchor constant:-label.font.xHeight / 2],
        ]];
        [notes addArrangedSubview:row];
    }

    WQMHoldButton *hold = [WQMHoldButton new];
    hold.requiresHold = _requiresHold;
    hold.title = _requiresHold ? WQML(@"CLEAN_HOLD_ACTION", @"按住 1 秒开始清理")
                               : WQML(@"CLEAN_START_ACTION", @"开始清理");
    hold.accessibilityIdentifier = @"cleaner.confirm.hold";
    __weak typeof(self) weakSelf = self;
    hold.completionHandler = ^{ [weakSelf confirm]; };
    hold.assistiveActivationHandler = ^{ [weakSelf confirmWithoutHold]; };

    UIButtonConfiguration *cancelConfiguration = [UIButtonConfiguration plainButtonConfiguration];
    cancelConfiguration.title = WQML(@"CANCEL", @"取消");
    cancelConfiguration.baseForegroundColor = UIColor.labelColor;
    cancelConfiguration.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleBody, 30);
        return attributes;
    };
    UIButton *cancel = [UIButton buttonWithConfiguration:cancelConfiguration primaryAction:nil];
    cancel.accessibilityIdentifier = @"cleaner.confirm.cancel";
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [cancel.heightAnchor constraintGreaterThanOrEqualToConstant:46].active = YES;

    _stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, amount, icons, notes, hold, cancel]];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 6;
    [_stack setCustomSpacing:14 afterView:amount];
    [_stack setCustomSpacing:16 afterView:icons];
    [_stack setCustomSpacing:22 afterView:notes];
    [_stack setCustomSpacing:8 afterView:hold];
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = NO;
    [scroll addSubview:_stack];
    [self.view addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:28],
        [_stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:22],
        [_stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-22],
        [_stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
    ]];

    UISheetPresentationController *sheet = self.sheetPresentationController;
    sheet.delegate = self;
    sheet.prefersGrabberVisible = YES;
    sheet.preferredCornerRadius = 36;
    __weak UIStackView *weakStack = _stack;
    UISheetPresentationControllerDetent *fit = [UISheetPresentationControllerDetent
        customDetentWithIdentifier:@"fit"
                          resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        UIStackView *stack = weakStack;
        if (!stack) return context.maximumDetentValue * 0.55;
        CGFloat width = context.containerTraitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular ? 500 : 390;
        CGSize size = [stack systemLayoutSizeFittingSize:CGSizeMake(width - 44, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        return MIN(context.maximumDetentValue, size.height + 48);
    }];
    sheet.detents = @[fit, UISheetPresentationControllerDetent.largeDetent];
}

- (void)confirm
{
    if (_finished) return;
    _finished = YES;
    void (^handler)(void) = self.confirmHandler;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (handler) handler();
    }];
}

/// The second step for input that cannot hold the button: one more question,
/// then the same confirmation the completed hold gives.
- (void)confirmWithoutHold
{
    if (_finished || self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"CLEAN_HOLD_ASSIST_TITLE", @"开始清理？")
                         message:WQML(@"CLEAN_HOLD_ASSIST_MESSAGE", @"缓存和临时文件会被删除，无法恢复。")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLEAN_START_ACTION", @"开始清理")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf confirm];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)cancelTapped
{
    [self finishCancelled];
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)finishCancelled
{
    if (_finished) return;
    _finished = YES;
    if (self.cancelHandler) self.cancelHandler();
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
    [self finishCancelled];
}

@end
