#import "WQMDataRefresh.h"
#import "WQMOperationStore.h"
#import "WQMAppModel.h"
#import "WQMCleanerViewController.h"
#import "WQMCacheService.h"
#import "WQMAppIconService.h"
#import "WQMBackupListCells.h"
#import "WQMCleanConfirmViewController.h"
#import "WQMLanguageManager.h"
#import "WQMPreferences.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"

/// Apps at or above this size are picked by "50 MB 以上".
static const unsigned long long kWQMCleanLargeBytes = 50ULL * 1024 * 1024;

/// The green of selection: the tab bar's selected colour.
static UIColor *WQMCleanAccentColor(void)
{
    return WQMTheme.highlightColor;
}

/// Text on the green: white in light mode, near black on the light green of dark mode.
static UIColor *WQMCleanOnAccentColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.02 green:0.08 blue:0.05 alpha:1] : UIColor.whiteColor;
    }];
}

/// The purple of the clean button: it also marks a clean in progress.
static UIColor *WQMCleanSweepColor(void)
{
    return [UIColor colorWithRed:163.0 / 255 green:112.0 / 255 blue:240.0 / 255 alpha:1];
}

/// Colours of the ring: the three apps with the most to clean, then the rest.
static NSArray<UIColor *> *WQMCleanSegmentColors(void)
{
    return @[
        [UIColor colorWithRed:1.00 green:0.35 blue:0.12 alpha:1],
        [UIColor colorWithRed:0.69 green:0.29 blue:1.00 alpha:1],
        [UIColor colorWithRed:0.24 green:0.55 blue:1.00 alpha:1],
        UIColor.systemGray3Color,
    ];
}

static BOOL WQMCleanLargeText(UITraitCollection *traits)
{
    return UIContentSizeCategoryIsAccessibilityCategory(traits.preferredContentSizeCategory);
}

static NSString *WQMCleanTargetName(WQMCleanTarget *target)
{
    if ([target.relativePath isEqualToString:@"Library/Caches"]) return WQML(@"CLEAN_CHIP_CACHE", @"缓存");
    if ([target.relativePath isEqualToString:@"tmp"]) return WQML(@"CLEAN_CHIP_TMP", @"临时");
    return target.relativePath.lastPathComponent ?: @"";
}

/// The places of an item worth showing: those that exist or hold data.
static NSArray<WQMCleanTarget *> *WQMCleanVisibleTargets(WQMCleanItem *item)
{
    NSMutableArray<WQMCleanTarget *> *targets = [NSMutableArray new];
    for (WQMCleanTarget *target in item.targets) {
        if (target.existed || target.bytes > 0) [targets addObject:target];
    }
    return targets;
}

typedef NS_ENUM(NSInteger, WQMCleanCheckState) {
    WQMCleanCheckOff,
    WQMCleanCheckOn,
    WQMCleanCheckPartial,
};

static WQMCleanCheckState WQMCleanItemCheckState(WQMCleanItem *item)
{
    NSUInteger selected = 0, count = 0;
    for (WQMCleanTarget *target in WQMCleanVisibleTargets(item)) {
        count++;
        if (target.selected) selected++;
    }
    if (!count) return item.selected ? WQMCleanCheckOn : WQMCleanCheckOff;
    if (!selected) return WQMCleanCheckOff;
    return selected == count ? WQMCleanCheckOn : WQMCleanCheckPartial;
}

#pragma mark - Check mark

/// A round check: empty ring, green with a tick, or green with a dash for part of an app.
@interface WQMCleanCheckView : UIView
- (instancetype)initWithDiameter:(CGFloat)diameter;
@property (nonatomic) WQMCleanCheckState state;
/// Cleaned: a green tick, whatever the state.
@property (nonatomic) BOOL done;
/// The circle bounces and the mark turns in: the state has just changed.
- (void)pop;
@end

@implementation WQMCleanCheckView {
    UIImageView *_mark;
    CGFloat _diameter;
}

- (instancetype)initWithDiameter:(CGFloat)diameter
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _diameter = diameter;
        self.layer.cornerRadius = diameter / 2;
        self.userInteractionEnabled = NO;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _mark = [UIImageView new];
        _mark.contentMode = UIViewContentModeCenter;
        _mark.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_mark];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:diameter],
            [self.heightAnchor constraintEqualToConstant:diameter],
            [_mark.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_mark.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanCheckView *view, __unused UITraitCollection *previous) {
            [view applyState];
        }];
        self.state = WQMCleanCheckOff;
    }
    return self;
}

- (void)setState:(WQMCleanCheckState)state
{
    _state = state;
    [self applyState];
}

- (void)setDone:(BOOL)done
{
    _done = done;
    [self applyState];
}

- (void)applyState
{
    BOOL filled = _done || _state != WQMCleanCheckOff;
    self.backgroundColor = _done ? UIColor.systemGreenColor : filled ? WQMCleanAccentColor() : UIColor.clearColor;
    self.layer.borderWidth = filled ? 0 : 1.6;
    self.layer.borderColor = [UIColor.systemGray3Color resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    NSString *symbol = _done || _state == WQMCleanCheckOn ? @"checkmark" : _state == WQMCleanCheckPartial ? @"minus" : nil;
    _mark.image = symbol ? [UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:_diameter * 0.46 weight:UIImageSymbolWeightBold]] : nil;
    _mark.tintColor = _done ? UIColor.whiteColor : WQMCleanOnAccentColor();
}

- (void)pop
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    UIView *mark = _mark;
    [UIView performWithoutAnimation:^{
        self.transform = CGAffineTransformMakeScale(0.6, 0.6);
        mark.transform = CGAffineTransformRotate(CGAffineTransformMakeScale(0.3, 0.3), -0.5);
        mark.alpha = 0;
    }];
    [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.transform = CGAffineTransformIdentity;
        mark.transform = CGAffineTransformIdentity;
        mark.alpha = 1;
    } completion:nil];
}

@end

#pragma mark - Ring

/// A ring of coloured segments, one per app (or "other"). A segment the user
/// has not picked fades; the centre shows how much is picked.
@interface WQMCleanRingView : UIView
- (instancetype)initWithDiameter:(CGFloat)diameter lineWidth:(CGFloat)lineWidth showsCenter:(BOOL)showsCenter;
- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors picked:(NSArray<NSNumber *> *)picked;
- (void)setCenterText:(nullable NSString *)text caption:(nullable NSString *)caption;
/// Draws the segments in, clockwise, one after another. Call after setFractions.
- (void)drawIn;
/// A segment gives up `fraction` of the ring: what it stood for has been cleaned.
- (void)shrinkSegmentAtIndex:(NSUInteger)index byFraction:(CGFloat)fraction duration:(NSTimeInterval)duration;
/// The clean is over: one full purple ring, a tick in the middle, and a few sparks.
- (void)showCompletionAnimated:(BOOL)animated;
- (void)hideCompletion;
@end

@implementation WQMCleanRingView {
    CGFloat _diameter;
    CGFloat _lineWidth;
    CAShapeLayer *_track;
    NSMutableArray<CAShapeLayer *> *_segments;
    NSArray<UIColor *> *_colors;
    UILabel *_valueLabel;
    UILabel *_captionLabel;
    UIStackView *_center;
    CAShapeLayer *_doneRing;
    CAShapeLayer *_tick;
}

- (instancetype)initWithDiameter:(CGFloat)diameter lineWidth:(CGFloat)lineWidth showsCenter:(BOOL)showsCenter
{
    self = [super initWithFrame:CGRectMake(0, 0, diameter, diameter)];
    if (self) {
        _diameter = diameter;
        _lineWidth = lineWidth;
        _segments = [NSMutableArray new];
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _track = [CAShapeLayer layer];
        _track.fillColor = UIColor.clearColor.CGColor;
        _track.lineWidth = lineWidth;
        [self.layer addSublayer:_track];
        if (showsCenter) {
            _valueLabel = [UILabel new];
            _valueLabel.font = WQMMotionTabularFont(WQMBackupFont(diameter > 100 ? 17 : 13, UIFontWeightBold, UIFontTextStyleHeadline, 22));
            _valueLabel.adjustsFontSizeToFitWidth = YES;
            _valueLabel.minimumScaleFactor = 0.6;
            _valueLabel.textAlignment = NSTextAlignmentCenter;
            _captionLabel = [UILabel new];
            _captionLabel.font = WQMBackupFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 16);
            _captionLabel.textColor = UIColor.secondaryLabelColor;
            _captionLabel.textAlignment = NSTextAlignmentCenter;
            UIStackView *center = [[UIStackView alloc] initWithArrangedSubviews:@[_valueLabel, _captionLabel]];
            center.axis = UILayoutConstraintAxisVertical;
            center.spacing = 1;
            center.translatesAutoresizingMaskIntoConstraints = NO;
            _center = center;
            [self addSubview:center];
            [NSLayoutConstraint activateConstraints:@[
                [center.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
                [center.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
                [center.widthAnchor constraintLessThanOrEqualToConstant:diameter - lineWidth * 2 - 10],
            ]];
        }
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:diameter],
            [self.heightAnchor constraintEqualToConstant:diameter],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanRingView *view, __unused UITraitCollection *previous) {
            [view applyColors];
        }];
        [self applyColors];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat radius = (_diameter - _lineWidth) / 2;
    CGPoint center = CGPointMake(_diameter / 2, _diameter / 2);
    UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:center radius:radius
                                                    startAngle:-M_PI_2 endAngle:-M_PI_2 + 2 * M_PI clockwise:YES];
    _track.frame = self.bounds;
    _track.path = path.CGPath;
    for (CAShapeLayer *segment in _segments) {
        segment.frame = self.bounds;
        segment.path = path.CGPath;
    }
}

- (void)applyColors
{
    UITraitCollection *traits = self.traitCollection;
    _track.strokeColor = [UIColor.tertiarySystemFillColor resolvedColorWithTraitCollection:traits].CGColor;
    for (NSUInteger index = 0; index < _segments.count && index < _colors.count; index++) {
        _segments[index].strokeColor = [_colors[index] resolvedColorWithTraitCollection:traits].CGColor;
    }
}

- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors picked:(NSArray<NSNumber *> *)picked
{
    while (_segments.count < fractions.count) {
        CAShapeLayer *segment = [CAShapeLayer layer];
        segment.fillColor = UIColor.clearColor.CGColor;
        segment.lineWidth = _lineWidth;
        segment.strokeStart = 0;
        segment.strokeEnd = 0;
        [self.layer addSublayer:segment];
        [_segments addObject:segment];
    }
    _colors = colors;
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [CATransaction begin];
    [CATransaction setDisableActions:WQMTheme.shouldReduceMotion || !self.window];
    [CATransaction setAnimationDuration:0.45];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithControlPoints:0.3 :0.8 :0.3 :1]];
    // A small gap between segments, when there is more than one.
    CGFloat gap = fractions.count > 1 ? MIN(0.012, 3 / (M_PI * _diameter)) : 0;
    CGFloat start = 0;
    for (NSUInteger index = 0; index < _segments.count; index++) {
        CAShapeLayer *segment = _segments[index];
        if (index >= fractions.count) {
            segment.strokeStart = segment.strokeEnd = 0;
            continue;
        }
        CGFloat length = MAX(0, MIN(1, fractions[index].doubleValue));
        segment.strokeStart = start;
        segment.strokeEnd = MAX(start, start + length - gap);
        segment.opacity = index < picked.count && picked[index].boolValue ? 1 : 0.22;
        start += length;
    }
    [CATransaction commit];
    [self applyColors];
}

- (void)setCenterText:(NSString *)text caption:(NSString *)caption
{
    _valueLabel.text = text;
    _captionLabel.text = caption;
    _captionLabel.hidden = caption.length == 0;
}

- (void)drawIn
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    CFTimeInterval begin = CACurrentMediaTime() + 0.16;
    for (CAShapeLayer *segment in _segments) {
        CGFloat length = segment.strokeEnd - segment.strokeStart;
        if (length <= 0) continue;
        // In place of the ordinary change: the segment starts empty at its own start.
        [segment removeAnimationForKey:@"strokeStart"];
        [segment removeAnimationForKey:@"strokeEnd"];
        NSTimeInterval duration = MAX(0.18, 0.9 * length);
        CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
        draw.fromValue = @(segment.strokeStart);
        draw.toValue = @(segment.strokeEnd);
        draw.duration = duration;
        draw.beginTime = begin;
        draw.fillMode = kCAFillModeBackwards;
        draw.timingFunction = WQMMotionEaseOutFunction();
        [segment addAnimation:draw forKey:@"wqm.draw"];
        begin += duration * 0.55;
    }
}

- (void)shrinkSegmentAtIndex:(NSUInteger)index byFraction:(CGFloat)fraction duration:(NSTimeInterval)duration
{
    if (index >= _segments.count) return;
    CAShapeLayer *segment = _segments[index];
    [CATransaction begin];
    [CATransaction setDisableActions:WQMTheme.shouldReduceMotion || !self.window];
    [CATransaction setAnimationDuration:duration];
    [CATransaction setAnimationTimingFunction:WQMMotionEaseOutFunction()];
    segment.strokeEnd = MAX(segment.strokeStart, segment.strokeEnd - fraction);
    [CATransaction commit];
}

- (void)showCompletionAnimated:(BOOL)animated
{
    animated = animated && !WQMTheme.shouldReduceMotion && self.window;
    [self hideCompletion];
    CGColorRef purple = WQMCleanSweepColor().CGColor;
    CGFloat radius = (_diameter - _lineWidth) / 2;
    CGPoint middle = CGPointMake(_diameter / 2, _diameter / 2);
    _doneRing = [CAShapeLayer layer];
    _doneRing.frame = self.bounds;
    _doneRing.path = [UIBezierPath bezierPathWithArcCenter:middle radius:radius
                                                startAngle:-M_PI_2 endAngle:-M_PI_2 + 2 * M_PI clockwise:YES].CGPath;
    _doneRing.fillColor = UIColor.clearColor.CGColor;
    _doneRing.strokeColor = purple;
    _doneRing.lineWidth = _lineWidth;
    _doneRing.lineCap = kCALineCapRound;
    [self.layer addSublayer:_doneRing];
    UIBezierPath *tick = [UIBezierPath bezierPath];
    [tick moveToPoint:CGPointMake(_diameter * 0.34, _diameter * 0.52)];
    [tick addLineToPoint:CGPointMake(_diameter * 0.455, _diameter * 0.635)];
    [tick addLineToPoint:CGPointMake(_diameter * 0.675, _diameter * 0.385)];
    _tick = [CAShapeLayer layer];
    _tick.frame = self.bounds;
    _tick.path = tick.CGPath;
    _tick.fillColor = UIColor.clearColor.CGColor;
    _tick.strokeColor = purple;
    _tick.lineWidth = MAX(3, _diameter * 0.058);
    _tick.lineCap = kCALineCapRound;
    _tick.lineJoin = kCALineJoinRound;
    [self.layer addSublayer:_tick];

    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    [CATransaction setAnimationDuration:0.3];
    for (CAShapeLayer *segment in _segments) segment.opacity = 0;
    [CATransaction commit];
    if (!animated) {
        _center.alpha = 0;
        return;
    }
    [UIView animateWithDuration:0.2 animations:^{ self->_center.alpha = 0; }];
    CFTimeInterval now = CACurrentMediaTime();
    CABasicAnimation *circle = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    circle.fromValue = @0;
    circle.toValue = @1;
    circle.duration = 0.62;
    circle.timingFunction = WQMMotionEaseOutFunction();
    [_doneRing addAnimation:circle forKey:@"wqm.draw"];
    CABasicAnimation *stroke = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    stroke.fromValue = @0;
    stroke.toValue = @1;
    stroke.duration = 0.42;
    stroke.beginTime = now + 0.3;
    stroke.fillMode = kCAFillModeBackwards;
    stroke.timingFunction = WQMMotionEaseOutFunction();
    [_tick addAnimation:stroke forKey:@"wqm.draw"];
    CASpringAnimation *pop = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.4;
    pop.toValue = @1;
    pop.stiffness = 260;
    pop.damping = 16;
    pop.duration = pop.settlingDuration;
    pop.beginTime = now + 0.26;
    pop.fillMode = kCAFillModeBackwards;
    [_tick addAnimation:pop forKey:@"wqm.pop"];

    // A few sparks leave the ring, in the ring's own colours.
    NSMutableArray<UIColor *> *palette = [WQMCleanSegmentColors() mutableCopy];
    palette[palette.count - 1] = WQMCleanSweepColor();
    NSUInteger count = 14;
    for (NSUInteger index = 0; index < count; index++) {
        CALayer *spark = [CALayer layer];
        spark.bounds = CGRectMake(0, 0, 7, 7);
        spark.cornerRadius = 3.5;
        spark.position = middle;
        spark.opacity = 0;
        spark.backgroundColor = palette[index % palette.count].CGColor;
        [self.layer addSublayer:spark];
        CGFloat angle = (CGFloat)index / count * 2 * M_PI + 0.3;
        CGFloat reach = _diameter * (0.54 + 0.14 * (index % 3));
        CGPoint end = CGPointMake(middle.x + cos(angle) * reach, middle.y + sin(angle) * reach);
        CABasicAnimation *fly = [CABasicAnimation animationWithKeyPath:@"position"];
        fly.fromValue = [NSValue valueWithCGPoint:middle];
        fly.toValue = [NSValue valueWithCGPoint:end];
        CAKeyframeAnimation *glow = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        glow.values = @[@0, @1, @0];
        glow.keyTimes = @[@0, @0.35, @1];
        CAKeyframeAnimation *size = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        size.values = @[@0.4, @1, @0.5];
        size.keyTimes = @[@0, @0.35, @1];
        CAAnimationGroup *burst = [CAAnimationGroup animation];
        burst.animations = @[fly, glow, size];
        burst.duration = 0.9;
        burst.beginTime = now + 0.38 + (index % 4) * 0.04;
        burst.timingFunction = WQMMotionEaseOutFunction();
        [CATransaction begin];
        [CATransaction setCompletionBlock:^{ [spark removeFromSuperlayer]; }];
        [spark addAnimation:burst forKey:@"wqm.burst"];
        [CATransaction commit];
    }
}

- (void)hideCompletion
{
    [_doneRing removeFromSuperlayer];
    [_tick removeFromSuperlayer];
    _doneRing = nil;
    _tick = nil;
    _center.alpha = 1;
}

@end

#pragma mark - Overview card

@interface WQMCleanerOverviewView : UIView
@property (nonatomic, strong, readonly) UIView *card;
@property (nonatomic, strong, readonly) UIButton *allButton;
@property (nonatomic, strong, readonly) UIButton *largeButton;
@property (nonatomic, strong, readonly) UIButton *noneButton;
- (void)updateWithItems:(NSArray<WQMCleanItem *> *)items scanning:(BOOL)scanning status:(NSString *)status interactive:(BOOL)interactive;
/// On, a figure that changes counts to its new value. Off until the first scan is in.
@property (nonatomic) BOOL animatesChanges;
/// The card and the list header rise in, the ring draws itself and the figures count up.
- (void)playEntrance;

/// While a clean runs the card is its progress: the centre of the ring counts
/// what has been freed, and the text beside it says which app, of how many.
/// updateWithItems does nothing until endCleaning.
- (void)beginCleaningCount:(NSUInteger)count name:(NSString *)name;
- (void)showCleaningIndex:(NSUInteger)index count:(NSUInteger)count name:(NSString *)name;
/// An app is done: its share of the ring drains away and the freed total counts up to `freed`.
- (void)drainItem:(WQMCleanItem *)item freed:(unsigned long long)freed duration:(NSTimeInterval)duration;
/// The same for several apps in one move: each segment loses their share and the freed total counts up once.
- (void)drainItems:(NSArray<WQMCleanItem *> *)items freed:(unsigned long long)freed duration:(NSTimeInterval)duration;
- (void)finishCleaningFreed:(unsigned long long)freed cleaned:(NSUInteger)cleaned failed:(NSUInteger)failed;
- (void)endCleaning;
@end

@implementation WQMCleanerOverviewView {
    WQMCleanRingView *_ring;
    UILabel *_captionLabel;
    UILabel *_totalLabel;
    UILabel *_countLabel;
    UIStackView *_legend;
    UIView *_legendRule;
    UILabel *_noteLabel;
    UILabel *_selectionLabel;
    UIStackView *_tokens;
    UIStackView *_listHeader;
    WQMMotionCounter *_pickedCounter;
    WQMMotionCounter *_totalCounter;
    double _pickedShown;
    double _pickedTarget;
    double _totalShown;
    double _totalTarget;
    NSString *_centerCaption;
    BOOL _cleaning;
    /// Which apps each segment of the ring stands for, and the bytes of the whole ring.
    NSArray<NSArray<WQMCleanItem *> *> *_segmentItems;
    unsigned long long _ringTotal;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        BOOL large = WQMCleanLargeText(self.traitCollection);
        _card = [WQMHeroCardView new];
        _card.layer.cornerRadius = 28;

        _ring = [[WQMCleanRingView alloc] initWithDiameter:116 lineWidth:14 showsCenter:YES];
        _ring.isAccessibilityElement = YES;
        _ring.accessibilityIdentifier = @"cleaner.ring";
        _captionLabel = [self labelWithFont:WQMBackupFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
        _totalLabel = [self labelWithFont:WQMMotionTabularFont(WQMBackupFont(26, UIFontWeightBold, UIFontTextStyleTitle1, 44)) color:UIColor.labelColor];
        _pickedCounter = [WQMMotionCounter new];
        _totalCounter = [WQMMotionCounter new];
        _pickedTarget = -1;
        _totalTarget = -1;
        _centerCaption = WQML(@"CLEAN_PICKED", @"已选");
        _countLabel = [self labelWithFont:WQMBackupFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26) color:UIColor.labelColor];
        UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _totalLabel, _countLabel]];
        summary.axis = UILayoutConstraintAxisVertical;
        summary.spacing = 3;
        [summary setCustomSpacing:6 afterView:_totalLabel];
        UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_ring, summary]];
        top.spacing = 18;
        top.alignment = UIStackViewAlignmentCenter;
        if (large) {
            top.axis = UILayoutConstraintAxisVertical;
            top.alignment = UIStackViewAlignmentLeading;
        }

        _legendRule = [UIView new];
        _legendRule.backgroundColor = WQMBackupHairlineColor();
        [_legendRule.heightAnchor constraintEqualToConstant:1].active = YES;
        _legend = [UIStackView new];
        _legend.axis = UILayoutConstraintAxisVertical;
        _legend.spacing = 8;
        _noteLabel = [self labelWithFont:WQMBackupFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];

        UIStackView *cardStack = [[UIStackView alloc] initWithArrangedSubviews:@[top, _legendRule, _legend, _noteLabel]];
        cardStack.axis = UILayoutConstraintAxisVertical;
        cardStack.spacing = 12;
        [cardStack setCustomSpacing:16 afterView:top];
        [cardStack setCustomSpacing:14 afterView:_legend];
        cardStack.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:cardStack];

        UILabel *listTitle = [self labelWithFont:WQMBackupFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 32) color:UIColor.labelColor];
        listTitle.text = WQML(@"APP_CACHES", @"App 缓存");
        listTitle.accessibilityTraits = UIAccessibilityTraitHeader;
        _selectionLabel = [self labelWithFont:WQMBackupFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
        _selectionLabel.textAlignment = NSTextAlignmentRight;
        _selectionLabel.accessibilityIdentifier = @"cleaner.selection";
        [_selectionLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *listHeader = [[UIStackView alloc] initWithArrangedSubviews:@[listTitle, _selectionLabel]];
        listHeader.spacing = 8;
        listHeader.alignment = UIStackViewAlignmentFirstBaseline;
        _listHeader = listHeader;
        if (large) {
            listHeader.axis = UILayoutConstraintAxisVertical;
            listHeader.alignment = UIStackViewAlignmentLeading;
            _selectionLabel.textAlignment = NSTextAlignmentLeft;
        }

        _allButton = [self tokenWithTitle:WQML(@"SELECT_ALL", @"全选") identifier:@"cleaner.select.all"];
        _largeButton = [self tokenWithTitle:WQML(@"CLEAN_SELECT_LARGE", @"50 MB 以上") identifier:@"cleaner.select.large"];
        _noneButton = [self tokenWithTitle:WQML(@"CLEAN_SELECT_NONE", @"清空选择") identifier:@"cleaner.select.none"];
        _tokens = [[UIStackView alloc] initWithArrangedSubviews:@[_allButton, _largeButton, _noneButton]];
        _tokens.spacing = 8;
        if (large) {
            _tokens.axis = UILayoutConstraintAxisVertical;
            _tokens.alignment = UIStackViewAlignmentLeading;
        } else {
            [_tokens addArrangedSubview:[UIView new]];
        }

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_card, listHeader, _tokens]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 12;
        [stack setCustomSpacing:24 afterView:_card];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [cardStack.topAnchor constraintEqualToAnchor:_card.topAnchor constant:18],
            [cardStack.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:18],
            [cardStack.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-18],
            [cardStack.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-16],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
        ]];
    }
    return self;
}

- (UILabel *)labelWithFont:(UIFont *)font color:(UIColor *)color
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    return label;
}

- (UIButton *)tokenWithTitle:(NSString *)title identifier:(NSString *)identifier
{
    UIButtonConfiguration *token = [UIButtonConfiguration plainButtonConfiguration];
    token.title = title;
    token.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    token.contentInsets = NSDirectionalEdgeInsetsMake(7, 13, 7, 13);
    token.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMBackupFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 26);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:token primaryAction:nil];
    button.accessibilityIdentifier = identifier;
    button.configurationUpdateHandler = ^(UIButton *sender) {
        UIButtonConfiguration *configuration = sender.configuration;
        BOOL on = sender.isSelected;
        configuration.baseForegroundColor = on ? WQMCleanAccentColor()
            : sender.isEnabled ? UIColor.labelColor : UIColor.tertiaryLabelColor;
        configuration.background.backgroundColor = on
            ? [WQMCleanAccentColor() colorWithAlphaComponent:0.14] : WQMBackupSoftColor();
        sender.configuration = configuration;
    };
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

- (UIView *)legendItemWithName:(NSString *)name size:(NSString *)size color:(UIColor *)color picked:(BOOL)picked
{
    UIView *dot = [UIView new];
    dot.backgroundColor = color;
    dot.layer.cornerRadius = 4;
    [dot.widthAnchor constraintEqualToConstant:8].active = YES;
    [dot.heightAnchor constraintEqualToConstant:8].active = YES;
    UILabel *nameLabel = [self labelWithFont:WQMBackupFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
    nameLabel.text = name;
    nameLabel.numberOfLines = 1;
    [nameLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *sizeLabel = [self labelWithFont:WQMBackupFont(12.5, UIFontWeightSemibold, UIFontTextStyleFootnote, 24) color:UIColor.labelColor];
    sizeLabel.numberOfLines = 1;
    // A part left out of the clean is struck through.
    sizeLabel.attributedText = [[NSAttributedString alloc] initWithString:size attributes:picked ? @{} : @{
        NSStrikethroughStyleAttributeName: @(NSUnderlineStyleSingle),
        NSStrikethroughColorAttributeName: UIColor.secondaryLabelColor}];
    [sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[dot, nameLabel, [UIView new], sizeLabel]];
    row.spacing = 7;
    row.alignment = UIStackViewAlignmentCenter;
    row.alpha = picked ? 1 : 0.45;
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", name, size,
                              picked ? WQML(@"SELECTED", @"已选择") : WQML(@"NOT_SELECTED", @"未选择")];
    return row;
}

- (void)updateWithItems:(NSArray<WQMCleanItem *> *)items scanning:(BOOL)scanning status:(NSString *)status interactive:(BOOL)interactive
{
    if (_cleaning) return;   // The card is showing a clean in progress.
    NSArray<WQMCleanItem *> *eligible = [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"eligible == YES"]];
    unsigned long long total = 0, picked = 0;
    NSUInteger pickedCount = 0;
    for (WQMCleanItem *item in eligible) {
        total += item.bytes;
        if (item.selected) {
            picked += item.selectedBytes;
            pickedCount++;
        }
    }
    NSString *pickedText = WQMFormatBytes(picked);
    _captionLabel.text = WQML(@"RECLAIMABLE", @"可清理空间");
    if (!eligible.count) {
        // Nothing to count: the figures are words or zero, set at once.
        [_pickedCounter stop];
        [_totalCounter stop];
        _pickedShown = _totalShown = 0;
        _pickedTarget = _totalTarget = -1;
    }
    if (scanning && !eligible.count) {
        _totalLabel.text = WQML(@"CLEAN_SCANNING_SHORT", @"正在扫描…");
        _countLabel.text = status;
        [_ring setCenterText:@"—" caption:nil];
    } else if (!eligible.count) {
        _totalLabel.text = WQMFormatBytes(0);
        _countLabel.text = status.length ? status : WQML(@"CLEAN_NO_ELIGIBLE_CACHES", @"没有可清理的 App 缓存");
        [_ring setCenterText:WQMFormatBytes(0) caption:WQML(@"CLEAN_PICKED", @"已选")];
    } else {
        BOOL animated = self.animatesChanges && self.window && !WQMTheme.shouldReduceMotion;
        _countLabel.text = [NSString stringWithFormat:WQML(@"CLEAN_PICKED_APPS", @"已选 %lu 个 App · 共 %lu 个"),
                            (unsigned long)pickedCount, (unsigned long)eligible.count];
        [self countPickedTo:(double)picked duration:0.52 animated:animated];
        [self countTotalTo:(double)total duration:0.52 animated:animated];
    }

    // The ring and legend: the three apps with the most to clean, then the rest.
    NSArray<WQMCleanItem *> *bySize = [eligible sortedArrayUsingComparator:^NSComparisonResult(WQMCleanItem *a, WQMCleanItem *b) {
        if (a.bytes == b.bytes) return NSOrderedSame;
        return a.bytes > b.bytes ? NSOrderedAscending : NSOrderedDescending;
    }];
    NSArray<UIColor *> *palette = WQMCleanSegmentColors();
    NSMutableArray<NSNumber *> *fractions = [NSMutableArray new];
    NSMutableArray<UIColor *> *colors = [NSMutableArray new];
    NSMutableArray<NSNumber *> *pickedFlags = [NSMutableArray new];
    NSMutableArray<UIView *> *legendItems = [NSMutableArray new];
    NSMutableArray<NSArray<WQMCleanItem *> *> *segmentItems = [NSMutableArray new];
    NSMutableArray<WQMCleanItem *> *rest = [NSMutableArray new];
    unsigned long long shown = 0;
    BOOL restPicked = NO;
    for (NSUInteger index = 0; index < bySize.count; index++) {
        WQMCleanItem *item = bySize[index];
        if (index < 3 && item.bytes > 0) [segmentItems addObject:@[item]];
        else [rest addObject:item];
        if (index < 3 && item.bytes > 0) {
            shown += item.bytes;
            [fractions addObject:@(total ? (double)item.bytes / total : 0)];
            [colors addObject:palette[index]];
            [pickedFlags addObject:@(item.selected)];
            [legendItems addObject:[self legendItemWithName:item.name ?: item.bundleIdentifier size:WQMFormatBytes(item.bytes)
                                                      color:palette[index] picked:item.selected]];
        } else if (item.selected) {
            restPicked = YES;
        }
    }
    if (total > shown) {
        [fractions addObject:@((double)(total - shown) / total)];
        [colors addObject:palette.lastObject];
        [pickedFlags addObject:@(restPicked)];
        [legendItems addObject:[self legendItemWithName:WQML(@"BACKUPS_OTHER_APPS", @"其他") size:WQMFormatBytes(total - shown)
                                                  color:palette.lastObject picked:restPicked]];
    }
    if (total > shown) [segmentItems addObject:rest];
    _segmentItems = segmentItems;
    _ringTotal = total;
    [_ring setFractions:fractions colors:colors picked:pickedFlags];
    _ring.accessibilityLabel = eligible.count
        ? [NSString stringWithFormat:WQML(@"CLEAN_RING_A11Y", @"已选 %@，可清理 %@"), pickedText, WQMFormatBytes(total)]
        : _totalLabel.text;

    for (UIView *view in _legend.arrangedSubviews) [view removeFromSuperview];
    BOOL large = WQMCleanLargeText(self.traitCollection);
    // Two columns; one at accessibility sizes.
    for (NSUInteger index = 0; index < legendItems.count; index += large ? 1 : 2) {
        if (large) {
            [_legend addArrangedSubview:legendItems[index]];
            continue;
        }
        UIView *second = index + 1 < legendItems.count ? legendItems[index + 1] : [UIView new];
        UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[legendItems[index], second]];
        line.spacing = 16;
        line.distribution = UIStackViewDistributionFillEqually;
        [_legend addArrangedSubview:line];
    }
    _legend.hidden = legendItems.count == 0;
    _legendRule.hidden = _legend.hidden;

    // A fresh font: once attributed text is set, the label's font is its first run's.
    UIFont *noteFont = WQMBackupFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    NSMutableAttributedString *note = [[NSMutableAttributedString alloc] initWithString:@"● " attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:noteFont.pointSize * 0.8],
        NSForegroundColorAttributeName: UIColor.systemOrangeColor}];
    [note appendAttributedString:[[NSAttributedString alloc] initWithString:WQML(@"CLEAN_NOTE_NO_BACKUP", @"缓存不会备份，部分内容 App 会重新下载")
        attributes:@{NSFontAttributeName: noteFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    _noteLabel.attributedText = note;
    _noteLabel.hidden = !eligible.count;

    _selectionLabel.text = eligible.count
        ? [NSString stringWithFormat:WQML(@"CLEAN_PICKED_SUMMARY", @"已选 %lu 个 · %@"), (unsigned long)pickedCount, pickedText]
        : nil;

    // Which quick pick matches the current selection.
    BOOL all = eligible.count > 0, none = YES, largeOnly = eligible.count > 0, anyLarge = NO;
    for (WQMCleanItem *item in eligible) {
        WQMCleanCheckState state = WQMCleanItemCheckState(item);
        BOOL isLarge = item.bytes >= kWQMCleanLargeBytes;
        anyLarge = anyLarge || isLarge;
        if (state != WQMCleanCheckOn) all = NO;
        if (state != WQMCleanCheckOff) none = NO;
        if (isLarge ? state != WQMCleanCheckOn : state != WQMCleanCheckOff) largeOnly = NO;
    }
    _allButton.selected = all;
    _noneButton.selected = none && eligible.count > 0;
    _largeButton.selected = largeOnly && !all && anyLarge;
    for (UIButton *button in @[_allButton, _largeButton, _noneButton]) {
        button.enabled = interactive && eligible.count > 0;
        [button setNeedsUpdateConfiguration];
    }
    _allButton.accessibilityValue = _allButton.selected ? WQML(@"SELECTED", @"已选择") : nil;
    _largeButton.accessibilityValue = _largeButton.selected ? WQML(@"SELECTED", @"已选择") : nil;
    _noneButton.accessibilityValue = _noneButton.selected ? WQML(@"SELECTED", @"已选择") : nil;
}

#pragma mark Figures

/// The centre of the ring: straight to its value, or counting there from what is on screen.
- (void)countPickedTo:(double)target duration:(NSTimeInterval)duration animated:(BOOL)animated
{
    if (target == _pickedTarget && _pickedCounter.running) return;
    _pickedTarget = target;
    WQMCleanRingView *ring = _ring;
    if (!animated || target == _pickedShown) {
        [_pickedCounter stop];
        _pickedShown = target;
        [ring setCenterText:WQMFormatBytes((unsigned long long)target) caption:_centerCaption];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_pickedCounter countFrom:_pickedShown to:target duration:duration update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_pickedShown = value;
        [ring setCenterText:WQMFormatBytes((unsigned long long)value) caption:self->_centerCaption];
    }];
}

- (void)countTotalTo:(double)target duration:(NSTimeInterval)duration animated:(BOOL)animated
{
    if (target == _totalTarget && _totalCounter.running) return;
    _totalTarget = target;
    UILabel *label = _totalLabel;
    if (!animated || target == _totalShown) {
        [_totalCounter stop];
        _totalShown = target;
        label.text = WQMFormatBytes((unsigned long long)target);
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_totalCounter countFrom:_totalShown to:target duration:duration update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_totalShown = value;
        label.text = WQMFormatBytes((unsigned long long)value);
    }];
}

- (void)playEntrance
{
    if (_cleaning || !self.window || WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_card, 0.56, 0);
    WQMMotionRiseIn(_listHeader, 0.56, 0.06);
    WQMMotionRiseIn(_tokens, 0.56, 0.12);
    [_ring drawIn];
    double picked = _pickedTarget, total = _totalTarget;
    if (picked >= 0) {
        _pickedShown = 0;
        _pickedTarget = -1;
        [self countPickedTo:picked duration:0.95 animated:YES];
    }
    if (total >= 0) {
        _totalShown = 0;
        _totalTarget = -1;
        [self countTotalTo:total duration:0.95 animated:YES];
    }
    // The legend comes in an item at a time.
    NSMutableArray<UIView *> *entries = [NSMutableArray new];
    for (UIView *line in _legend.arrangedSubviews) {
        if (line.isAccessibilityElement) {
            [entries addObject:line];
        } else if ([line isKindOfClass:UIStackView.class]) {
            for (UIView *entry in ((UIStackView *)line).arrangedSubviews) {
                if (entry.isAccessibilityElement) [entries addObject:entry];
            }
        }
    }
    CFTimeInterval now = CACurrentMediaTime();
    [entries enumerateObjectsUsingBlock:^(UIView *entry, NSUInteger index, __unused BOOL *stop) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0;
        fade.toValue = @(entry.alpha);
        CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        rise.fromValue = @6;
        rise.toValue = @0;
        CAAnimationGroup *enter = [CAAnimationGroup animation];
        enter.animations = @[fade, rise];
        enter.duration = 0.36;
        enter.beginTime = now + 0.42 + index * 0.07;
        enter.fillMode = kCAFillModeBackwards;
        enter.timingFunction = WQMMotionEaseOutFunction();
        [entry.layer addAnimation:enter forKey:@"wqm.enter"];
    }];
}

#pragma mark Cleaning

- (void)setStageText:(NSString *)text ofLabel:(UILabel *)label
{
    if ([label.text isEqualToString:text]) return;
    WQMMotionSwapText(label, ^{ label.text = text; });
}

- (void)beginCleaningCount:(NSUInteger)count name:(NSString *)name
{
    _cleaning = YES;
    [_ring hideCompletion];
    [_totalCounter stop];
    BOOL animated = self.window && !WQMTheme.shouldReduceMotion;
    // The centre turns from what is picked to what has been freed: it runs down to nothing first.
    _centerCaption = WQML(@"CLEAN_FREED", @"已释放");
    [self countPickedTo:0 duration:0.42 animated:animated];
    [self setStageText:WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理") ofLabel:_captionLabel];
    [self setStageText:[NSString stringWithFormat:@"1 / %lu", (unsigned long)count] ofLabel:_totalLabel];
    [self setStageText:name ?: @"" ofLabel:_countLabel];
    _ring.accessibilityLabel = WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理");
}

- (void)showCleaningIndex:(NSUInteger)index count:(NSUInteger)count name:(NSString *)name
{
    _totalLabel.text = [NSString stringWithFormat:@"%lu / %lu", (unsigned long)(index + 1), (unsigned long)count];
    [self setStageText:name ?: @"" ofLabel:_countLabel];
}

- (void)drainItem:(WQMCleanItem *)item freed:(unsigned long long)freed duration:(NSTimeInterval)duration
{
    [self drainItems:@[item] freed:freed duration:duration];
}

- (void)drainItems:(NSArray<WQMCleanItem *> *)drained freed:(unsigned long long)freed duration:(NSTimeInterval)duration
{
    [_segmentItems enumerateObjectsUsingBlock:^(NSArray<WQMCleanItem *> *items, NSUInteger index, __unused BOOL *stop) {
        unsigned long long bytes = 0;
        for (WQMCleanItem *item in drained) {
            if ([items indexOfObjectIdenticalTo:item] != NSNotFound) bytes += item.selectedBytes;
        }
        if (!bytes || !self->_ringTotal) return;
        [self->_ring shrinkSegmentAtIndex:index byFraction:(CGFloat)bytes / (CGFloat)self->_ringTotal duration:duration];
    }];
    [self countPickedTo:(double)freed duration:duration animated:self.window && !WQMTheme.shouldReduceMotion];
}

- (void)finishCleaningFreed:(unsigned long long)freed cleaned:(NSUInteger)cleaned failed:(NSUInteger)failed
{
    [_pickedCounter stop];
    [_ring showCompletionAnimated:YES];
    [self setStageText:WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成") ofLabel:_captionLabel];
    [self setStageText:WQMFormatBytes(freed) ofLabel:_totalLabel];
    [self setStageText:[NSString stringWithFormat:WQML(@"CLEAN_STAGE_COUNTS", @"成功 %lu 个 · 失败 %lu 个"),
                        (unsigned long)cleaned, (unsigned long)failed] ofLabel:_countLabel];
    // The legend told the ring's segments apart; there are none now.
    UIView *legend = _legend, *rule = _legendRule;
    void (^fade)(void) = ^{
        legend.alpha = 0;
        rule.alpha = 0;
    };
    if (WQMTheme.shouldReduceMotion || !self.window) fade();
    else [UIView animateWithDuration:0.24 animations:fade];
    _ring.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成"), WQMFormatBytes(freed)];
}

- (void)endCleaning
{
    if (!_cleaning) return;
    _cleaning = NO;
    [_ring hideCompletion];
    [_pickedCounter stop];
    [_totalCounter stop];
    _legend.alpha = 1;
    _legendRule.alpha = 1;
    _centerCaption = WQML(@"CLEAN_PICKED", @"已选");
    _pickedShown = _totalShown = 0;
    _pickedTarget = _totalTarget = -1;
}

@end

#pragma mark - App row

/// One app: tap the row to pick or drop it; the arrow opens its places
/// (缓存 / 临时) to pick them one by one.
typedef NS_ENUM(NSInteger, WQMCleanRowPhase) {
    WQMCleanRowPhaseIdle,
    /// Being cleaned now: a purple outline and a light sweeping across.
    WQMCleanRowPhaseWorking,
    /// Cleaned: a green tick, and "已清理" in place of the size.
    WQMCleanRowPhaseDone,
};

@interface WQMCleanerRowCell : UITableViewCell
@property (nonatomic, copy, nullable) dispatch_block_t changeHandler;
@property (nonatomic, copy, nullable) dispatch_block_t expandHandler;
- (void)configureWithItem:(WQMCleanItem *)item expanded:(BOOL)expanded interactive:(BOOL)interactive;
- (void)refreshIcon;
@property (nonatomic, readonly) WQMCleanCheckState checkState;
- (void)setPhase:(WQMCleanRowPhase)phase animated:(BOOL)animated;
/// The size counts down to what is left once the picked places are gone.
- (void)countSizeDownOver:(NSTimeInterval)duration;
/// The check has just changed: it pops, and the size capsule gives a little.
- (void)playCheckChange;
- (void)playEntranceWithDelay:(NSTimeInterval)delay;
@end

@interface WQMCleanerOptionControl : UIControl
@property (nonatomic, strong) WQMCleanTarget *target;
@property (nonatomic, strong, readonly) WQMCleanCheckView *check;
@end

@implementation WQMCleanerOptionControl {
    UILabel *_name;
    UILabel *_path;
    UILabel *_size;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.systemBackgroundColor;
        self.layer.cornerRadius = 16;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _check = [[WQMCleanCheckView alloc] initWithDiameter:20];
        _name = [UILabel new];
        _name.font = WQMBackupFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
        _name.adjustsFontForContentSizeCategory = YES;
        _path = [UILabel new];
        _path.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption2]
            scaledFontForFont:[UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular] maximumPointSize:20];
        _path.adjustsFontForContentSizeCategory = YES;
        _path.textColor = UIColor.secondaryLabelColor;
        _size = [UILabel new];
        _size.font = WQMBackupFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _size.adjustsFontForContentSizeCategory = YES;
        _size.textColor = UIColor.secondaryLabelColor;
        [_size setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_size setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _path]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_check, texts, _size]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        row.userInteractionEnabled = NO;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:9],
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-9],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:48],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"cleaner.item.option";
    }
    return self;
}

- (void)setTarget:(WQMCleanTarget *)target
{
    _target = target;
    _name.text = WQMCleanTargetName(target);
    _path.text = target.relativePath;
    _size.text = target.bytesKnown ? WQMFormatBytes(target.bytes) : WQML(@"UNKNOWN", @"未知");
    _check.state = target.selected ? WQMCleanCheckOn : WQMCleanCheckOff;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", _name.text, _size.text,
                               target.selected ? WQML(@"SELECTED", @"已选择") : WQML(@"NOT_SELECTED", @"未选择")];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [WQMTheme animatePress:self pressed:highlighted];
}

@end

/// The top of a row: check, icon, name and places, size. One button.
@interface WQMCleanerRowControl : UIControl
@end

@implementation WQMCleanerRowControl
@end

@implementation WQMCleanerRowCell {
    UIView *_card;
    WQMCleanerRowControl *_rowControl;
    WQMCleanCheckView *_check;
    WQMBackupIconDisc *_disc;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIView *_sizeCapsule;
    UIButton *_expandButton;
    UIStackView *_options;
    UIStackView *_topRow;
    WQMCleanItem *_item;
    BOOL _expanded;
    WQMCleanRowPhase _phase;
    CALayer *_sweepHost;
    CAGradientLayer *_sweep;
    WQMMotionCounter *_sizeCounter;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _card = [UIView new];
        _card.backgroundColor = WQMBackupSoftColor();
        _card.layer.cornerRadius = 30;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_card];

        _rowControl = [WQMCleanerRowControl new];
        _rowControl.isAccessibilityElement = YES;
        _rowControl.accessibilityTraits = UIAccessibilityTraitButton;
        _rowControl.accessibilityIdentifier = @"cleaner.item";
        [_rowControl addTarget:self action:@selector(rowTapped) forControlEvents:UIControlEventTouchUpInside];
        [_rowControl addTarget:self action:@selector(rowPressed) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
        [_rowControl addTarget:self action:@selector(rowReleased) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];

        _check = [[WQMCleanCheckView alloc] initWithDiameter:24];
        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:30];
        _nameLabel = [UILabel new];
        _nameLabel.font = WQMBackupFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30);
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.numberOfLines = 0;
        _detailLabel = [UILabel new];
        _detailLabel.font = WQMBackupFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 3;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        _sizeLabel = [UILabel new];
        _sizeLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold] maximumPointSize:26];
        _sizeLabel.adjustsFontForContentSizeCategory = YES;
        _sizeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sizeCapsule = [UIView new];
        _sizeCapsule.backgroundColor = UIColor.systemBackgroundColor;
        _sizeCapsule.layer.cornerRadius = 20;
        _sizeCapsule.layer.cornerCurve = kCACornerCurveContinuous;
        [_sizeCapsule addSubview:_sizeLabel];
        [_sizeCapsule setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeCapsule setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _topRow = [[UIStackView alloc] initWithArrangedSubviews:@[_check, _disc, texts, _sizeCapsule]];
        _topRow.spacing = 12;
        _topRow.alignment = UIStackViewAlignmentCenter;
        _topRow.userInteractionEnabled = NO;
        _topRow.translatesAutoresizingMaskIntoConstraints = NO;
        [_rowControl addSubview:_topRow];

        UIButtonConfiguration *expand = [UIButtonConfiguration plainButtonConfiguration];
        expand.image = [UIImage systemImageNamed:@"chevron.down"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]];
        expand.baseForegroundColor = UIColor.secondaryLabelColor;
        expand.contentInsets = NSDirectionalEdgeInsetsZero;
        _expandButton = [UIButton buttonWithConfiguration:expand primaryAction:nil];
        _expandButton.accessibilityIdentifier = @"cleaner.item.expand";
        [_expandButton addTarget:self action:@selector(expandTapped) forControlEvents:UIControlEventTouchUpInside];

        UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[_rowControl, _expandButton]];
        head.spacing = 0;
        head.alignment = UIStackViewAlignmentFill;
        _options = [UIStackView new];
        _options.axis = UILayoutConstraintAxisVertical;
        _options.spacing = 6;
        UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[head, _options]];
        body.axis = UILayoutConstraintAxisVertical;
        body.spacing = 6;
        body.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:body];

        NSLayoutConstraint *fill = [_card.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_card.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_card.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [body.topAnchor constraintEqualToAnchor:_card.topAnchor constant:9],
            [body.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:12],
            [body.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-6],
            [body.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-9],
            [_topRow.topAnchor constraintEqualToAnchor:_rowControl.topAnchor],
            [_topRow.leadingAnchor constraintEqualToAnchor:_rowControl.leadingAnchor],
            [_topRow.trailingAnchor constraintEqualToAnchor:_rowControl.trailingAnchor],
            [_topRow.bottomAnchor constraintEqualToAnchor:_rowControl.bottomAnchor],
            [_sizeLabel.topAnchor constraintEqualToAnchor:_sizeCapsule.topAnchor constant:11],
            [_sizeLabel.bottomAnchor constraintEqualToAnchor:_sizeCapsule.bottomAnchor constant:-11],
            [_sizeLabel.leadingAnchor constraintEqualToAnchor:_sizeCapsule.leadingAnchor constant:12],
            [_sizeLabel.trailingAnchor constraintEqualToAnchor:_sizeCapsule.trailingAnchor constant:-12],
            [_expandButton.widthAnchor constraintEqualToConstant:36],
            [_rowControl.heightAnchor constraintGreaterThanOrEqualToConstant:48],
        ]];
    }
    return self;
}

- (void)configureWithItem:(WQMCleanItem *)item expanded:(BOOL)expanded interactive:(BOOL)interactive
{
    [_sizeCounter stop];
    _item = item;
    _expanded = expanded;
    [self refreshIcon];
    _nameLabel.text = item.name ?: item.bundleIdentifier;
    NSArray<WQMCleanTarget *> *targets = WQMCleanVisibleTargets(item);
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    for (WQMCleanTarget *target in targets) {
        [parts addObject:[NSString stringWithFormat:@"%@ %@", WQMCleanTargetName(target),
                          target.bytesKnown ? WQMFormatBytes(target.bytes) : WQML(@"UNKNOWN", @"未知")]];
    }
    _detailLabel.text = parts.count ? [parts componentsJoinedByString:@" · "] : WQML(@"CLEAN_NO_CACHES_SHORT", @"暂无缓存");
    WQMCleanCheckState state = WQMCleanItemCheckState(item);
    _check.state = state;
    _sizeLabel.text = WQMFormatBytes(item.bytes);
    _sizeLabel.textColor = state == WQMCleanCheckOff ? UIColor.secondaryLabelColor : UIColor.labelColor;
    _rowControl.enabled = interactive;
    _expandButton.enabled = interactive;
    // The arrow only when there is more than one place to choose between.
    _expandButton.hidden = targets.count < 2;
    _expandButton.transform = expanded ? CGAffineTransformMakeRotation(M_PI) : CGAffineTransformIdentity;
    _expandButton.accessibilityLabel = expanded ? WQML(@"CLEAN_COLLAPSE", @"收起缓存与临时目录")
                                                : WQML(@"CLEAN_EXPAND", @"展开缓存与临时目录");

    for (UIView *view in _options.arrangedSubviews) [view removeFromSuperview];
    if (expanded && targets.count >= 2) {
        for (WQMCleanTarget *target in targets) {
            WQMCleanerOptionControl *option = [WQMCleanerOptionControl new];
            option.target = target;
            option.enabled = interactive;
            [option addTarget:self action:@selector(optionTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_options addArrangedSubview:option];
        }
    }
    _options.hidden = _options.arrangedSubviews.count == 0;

    BOOL large = WQMCleanLargeText(self.traitCollection);
    _topRow.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _topRow.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    _detailLabel.numberOfLines = large ? 0 : 1;

    NSString *stateText = state == WQMCleanCheckOn ? WQML(@"SELECTED", @"已选择")
        : state == WQMCleanCheckPartial ? WQML(@"CLEAN_PARTLY_SELECTED", @"部分选择") : WQML(@"NOT_SELECTED", @"未选择");
    _rowControl.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@，%@",
                                      _nameLabel.text, _sizeLabel.text, _detailLabel.text, stateText];
    _rowControl.accessibilityTraits = UIAccessibilityTraitButton | (state != WQMCleanCheckOff ? UIAccessibilityTraitSelected : 0);
    [self applyPhase];
}

- (void)refreshIcon
{
    [_disc setBundleIdentifier:_item.bundleIdentifier displayName:_item.name];
}

- (WQMCleanCheckState)checkState
{
    return _check.state;
}

#pragma mark Motion

- (void)layoutSubviews
{
    [super layoutSubviews];
    if (_sweepHost) [self layoutSweep];
}

- (void)setPhase:(WQMCleanRowPhase)phase animated:(BOOL)animated
{
    BOOL changed = _phase != phase;
    _phase = phase;
    [self applyPhase];
    if (!animated || !changed || phase != WQMCleanRowPhaseDone || WQMTheme.shouldReduceMotion || !self.window) return;
    [_check pop];
    UILabel *size = _sizeLabel;
    [UIView performWithoutAnimation:^{
        size.alpha = 0;
        size.transform = CGAffineTransformMakeTranslation(0, 5);
    }];
    WQMMotionAnimate(0.26, 0, ^{
        size.alpha = 1;
        size.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)applyPhase
{
    BOOL working = _phase == WQMCleanRowPhaseWorking, done = _phase == WQMCleanRowPhaseDone;
    _card.layer.borderWidth = working ? 1.5 : 0;
    _card.layer.borderColor = [WQMCleanSweepColor() colorWithAlphaComponent:0.55].CGColor;
    _check.done = done;
    // The capsule says "已清理" only while the row is done; a reused row gets its size back.
    if (done) {
        _sizeLabel.text = WQML(@"CLEAN_ROW_DONE", @"已清理");
        _sizeLabel.textColor = UIColor.systemGreenColor;
    } else if (_item) {
        _sizeLabel.text = WQMFormatBytes(_item.bytes);
        _sizeLabel.textColor = _check.state == WQMCleanCheckOff ? UIColor.secondaryLabelColor : UIColor.labelColor;
    }
    [self setSweeping:working];
}

/// A band of light crossing the card, over and over, for as long as the app is being cleaned.
- (void)setSweeping:(BOOL)sweeping
{
    if (!sweeping) {
        [_sweep removeAllAnimations];
        _sweepHost.hidden = YES;
        return;
    }
    if (WQMTheme.shouldReduceMotion) return;
    if (!_sweepHost) {
        _sweepHost = [CALayer layer];
        _sweepHost.masksToBounds = YES;
        _sweepHost.cornerRadius = _card.layer.cornerRadius;
        _sweepHost.cornerCurve = kCACornerCurveContinuous;
        _sweep = [CAGradientLayer layer];
        _sweep.startPoint = CGPointMake(0, 0.5);
        _sweep.endPoint = CGPointMake(1, 0.5);
        UIColor *light = [WQMCleanSweepColor() colorWithAlphaComponent:0.26];
        _sweep.colors = @[(id)[light colorWithAlphaComponent:0].CGColor, (id)light.CGColor,
                          (id)[light colorWithAlphaComponent:0].CGColor];
        [_sweepHost addSublayer:_sweep];
        // Under the row's text and icons, over the card's own grey.
        [_card.layer insertSublayer:_sweepHost atIndex:0];
    }
    _sweepHost.hidden = NO;
    [self layoutIfNeeded];
    [self layoutSweep];
}

- (void)layoutSweep
{
    CGRect bounds = _card.bounds;
    if (bounds.size.width <= 0) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _sweepHost.frame = bounds;
    CGFloat width = bounds.size.width * 0.46;
    _sweep.bounds = CGRectMake(0, 0, width, bounds.size.height);
    _sweep.position = CGPointMake(-width / 2, bounds.size.height / 2);
    [CATransaction commit];
    if (_sweepHost.hidden || [_sweep animationForKey:@"wqm.sweep"]) return;
    CABasicAnimation *cross = [CABasicAnimation animationWithKeyPath:@"position.x"];
    cross.fromValue = @(-width / 2);
    cross.toValue = @(bounds.size.width + width / 2);
    cross.duration = 0.76;
    cross.repeatCount = HUGE_VALF;
    cross.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_sweep addAnimation:cross forKey:@"wqm.sweep"];
}

- (void)countSizeDownOver:(NSTimeInterval)duration
{
    if (WQMTheme.shouldReduceMotion || !self.window || !_item) return;
    unsigned long long from = _item.bytes, cleaned = MIN(from, _item.selectedBytes);
    __weak UILabel *label = _sizeLabel;
    if (!_sizeCounter) _sizeCounter = [WQMMotionCounter new];
    [_sizeCounter countFrom:(double)from to:(double)(from - cleaned) duration:duration update:^(double value, __unused BOOL finished) {
        label.text = WQMFormatBytes((unsigned long long)value);
    }];
}

- (void)playCheckChange
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    [_check pop];
    UIView *capsule = _sizeCapsule;
    [UIView performWithoutAnimation:^{ capsule.transform = CGAffineTransformMakeScale(0.92, 0.92); }];
    [UIView animateWithDuration:0.36 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ capsule.transform = CGAffineTransformIdentity; } completion:nil];
}

- (void)playEntranceWithDelay:(NSTimeInterval)delay
{
    WQMMotionRiseIn(_card, 0.52, delay);
}

/// Listed explicitly so the places appear to VoiceOver as soon as the row opens.
- (NSArray *)accessibilityElements
{
    NSMutableArray *elements = [NSMutableArray arrayWithObject:_rowControl];
    if (!_expandButton.hidden) [elements addObject:_expandButton];
    if (!_options.hidden) [elements addObjectsFromArray:_options.arrangedSubviews];
    return elements;
}

- (void)rowPressed
{
    WQMMotionPress(_card, YES);
}

- (void)rowReleased
{
    WQMMotionPress(_card, NO);
}

- (void)rowTapped
{
    if (!_item.eligible) return;
    // Partly picked counts as picked: a tap drops the whole app.
    _item.selected = WQMCleanItemCheckState(_item) == WQMCleanCheckOff;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    if (self.changeHandler) self.changeHandler();
}

- (void)optionTapped:(WQMCleanerOptionControl *)option
{
    option.target.selected = !option.target.selected;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    if (self.changeHandler) self.changeHandler();
}

- (void)expandTapped
{
    if (self.expandHandler) self.expandHandler();
}

@end

#pragma mark - Apps that cannot be cleaned

@interface WQMCleanerLimitedCell : UITableViewCell
- (void)configureWithItems:(NSArray<WQMCleanItem *> *)items;
@end

@implementation WQMCleanerLimitedCell {
    UIView *_box;
    UIStackView *_icons;
    UILabel *_label;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _box = [UIView new];
        _box.layer.cornerRadius = 22;
        _box.layer.cornerCurve = kCACornerCurveContinuous;
        _box.layer.borderWidth = 1;
        _box.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_box];
        _icons = [UIStackView new];
        _icons.spacing = -4;
        [_icons setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        _label = [UILabel new];
        _label.numberOfLines = 0;
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_icons, _label, chevron]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [_box addSubview:row];
        NSLayoutConstraint *fill = [_box.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_box.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4],
            [_box.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_box.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [_box.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [row.topAnchor constraintEqualToAnchor:_box.topAnchor constant:12],
            [row.leadingAnchor constraintEqualToAnchor:_box.leadingAnchor constant:14],
            [row.trailingAnchor constraintEqualToAnchor:_box.trailingAnchor constant:-14],
            [row.bottomAnchor constraintEqualToAnchor:_box.bottomAnchor constant:-12],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanerLimitedCell *cell, __unused UITraitCollection *previous) {
            cell->_box.layer.borderColor = [WQMBackupHairlineColor() resolvedColorWithTraitCollection:cell.traitCollection].CGColor;
        }];
        _box.layer.borderColor = [WQMBackupHairlineColor() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"cleaner.limited";
    }
    return self;
}

- (void)configureWithItems:(NSArray<WQMCleanItem *> *)items
{
    for (UIView *view in _icons.arrangedSubviews) [view removeFromSuperview];
    for (WQMCleanItem *item in [items subarrayWithRange:NSMakeRange(0, MIN(items.count, 3))]) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:
            [WQMAppIconService iconForBundleIdentifier:item.bundleIdentifier displayName:item.name]];
        icon.layer.cornerRadius = 5;
        icon.layer.cornerCurve = kCACornerCurveContinuous;
        icon.clipsToBounds = YES;
        icon.alpha = 0.7;
        [icon.widthAnchor constraintEqualToConstant:22].active = YES;
        [icon.heightAnchor constraintEqualToConstant:22].active = YES;
        [_icons addArrangedSubview:icon];
    }
    NSString *title = [NSString stringWithFormat:WQML(@"CLEAN_LIMITED_COUNT", @"%lu 个 App 不可清理"), (unsigned long)items.count];
    NSMutableOrderedSet<NSString *> *reasons = [NSMutableOrderedSet new];
    for (WQMCleanItem *item in items) [reasons addObject:item.limitedReason ?: WQML(@"CLEAN_NOT_ELIGIBLE", @"不可清理")];
    NSString *detail = [reasons.array componentsJoinedByString:@"、"];
    UIFont *bold = WQMBackupFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
    UIFont *regular = WQMBackupFont(13.5, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: bold, NSForegroundColorAttributeName: UIColor.labelColor}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" · " stringByAppendingString:detail] attributes:@{
        NSFontAttributeName: regular, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    _label.attributedText = text;
    self.accessibilityLabel = text.string;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    [WQMTheme animatePress:_box pressed:highlighted];
}

@end

#pragma mark - Summary beside the title

/// A glass capsule beside the title once the overview scrolls away: a small
/// ring and "已选 / 可清理".
@interface WQMCleanerTitleSummary : UIView
@property (nonatomic, strong, readonly) WQMCleanRingView *ring;
- (void)setPicked:(NSString *)picked total:(NSString *)total;
@end

@implementation WQMCleanerTitleSummary {
    UILabel *_label;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:[UIGlassEffect new]];
        glass.layer.cornerRadius = 18;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.clipsToBounds = YES;
        glass.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:glass];
        _ring = [[WQMCleanRingView alloc] initWithDiameter:20 lineWidth:4 showsCenter:NO];
        _label = [UILabel new];
        _label.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_ring, _label]];
        row.spacing = 7;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [glass.contentView addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [glass.topAnchor constraintEqualToAnchor:self.topAnchor],
            [glass.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [glass.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [glass.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [glass.heightAnchor constraintEqualToConstant:36],
            [row.centerYAnchor constraintEqualToAnchor:glass.contentView.centerYAnchor],
            [row.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:9],
            [row.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-12],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityIdentifier = @"cleaner.title.summary";
    }
    return self;
}

- (void)setPicked:(NSString *)picked total:(NSString *)total
{
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:picked attributes:@{
        NSForegroundColorAttributeName: UIColor.labelColor}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" / " stringByAppendingString:total] attributes:@{
        NSForegroundColorAttributeName: UIColor.secondaryLabelColor,
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium]}]];
    _label.attributedText = text;
    self.accessibilityLabel = [NSString stringWithFormat:WQML(@"CLEAN_RING_A11Y", @"已选 %@，可清理 %@"), picked, total];
}

@end

#pragma mark - Table

/// The list keeps adding cells as it scrolls; this keeps the floating clean
/// bar above them, for touches as well as for drawing.
@interface WQMCleanerTableView : UITableView
/// Bottom to top: the fade, then the bar.
@property (nonatomic, copy) NSArray<UIView *> *floatingViews;
@end

@implementation WQMCleanerTableView

- (void)layoutSubviews
{
    [super layoutSubviews];
    if (!self.floatingViews.count || self.subviews.lastObject == self.floatingViews.lastObject) return;
    for (UIView *view in self.floatingViews) [self bringSubviewToFront:view];
}

@end

/// How far above the clean bar the list starts to fade.
static const CGFloat kWQMCleanFadeLead = 32;

/// Fades the list out towards the bottom so the clean bar sits on a calm background.
@interface WQMCleanerBottomFade : UIView
@end

@implementation WQMCleanerBottomFade

+ (Class)layerClass
{
    return CAGradientLayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMCleanerBottomFade *view, __unused UITraitCollection *previous) {
            [view applyColors];
        }];
        [self applyColors];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    // Clear at the top, solid from the bar's top edge down.
    CGFloat height = MAX(self.bounds.size.height, 1);
    ((CAGradientLayer *)self.layer).locations = @[@0, @(MIN(0.9, kWQMCleanFadeLead / height)), @1];
}

- (void)applyColors
{
    UIColor *base = [UIColor.systemBackgroundColor resolvedColorWithTraitCollection:self.traitCollection];
    ((CAGradientLayer *)self.layer).colors = @[(id)[base colorWithAlphaComponent:0].CGColor,
                                               (id)base.CGColor, (id)base.CGColor];
}

@end

#pragma mark - Clean bar

// The clean button: a purple capsule with the title on the left and the broom
// on a white disc at the trailing end. While a finger is down the disc opens
// across the whole button, and closes again on release. Every measure is a
// multiple of the title's point size, so the button grows with the text.

static UIColor *WQMSweepRGB(CGFloat red, CGFloat green, CGFloat blue)
{
    return [UIColor colorWithRed:red / 255 green:green / 255 blue:blue / 255 alpha:1];
}

/// How long the disc takes to open or close, and the least time it stays open.
static const NSTimeInterval kWQMSweepDuration = 0.3;

@interface WQMCleanSweepButton : UIControl
@property (nonatomic, copy) NSString *title;
/// A clean is running: the disc stays open and the broom sweeps from side to side. Not tappable.
@property (nonatomic) BOOL working;
/// The clean is over: a tick in place of the broom.
@property (nonatomic) BOOL done;
/// A small bounce: what the button would clean has just changed.
- (void)nudge;
@end

@implementation WQMCleanSweepButton {
    UILabel *_label;
    CAShapeLayer *_shade;
    UIView *_disc;
    UIImageView *_icon;
    CGSize _laidOutSize;
    BOOL _open;
    BOOL _pressed;
    CFTimeInterval _pressedAt;
    NSUInteger _pressGeneration;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        // The darker edge inside the purple.
        _shade = [CAShapeLayer new];
        _shade.fillRule = kCAFillRuleEvenOdd;
        _shade.shadowOffset = CGSizeZero;
        _shade.shadowOpacity = 1;
        [self.layer addSublayer:_shade];
        _label = [UILabel new];
        _label.userInteractionEnabled = NO;
        [self addSubview:_label];
        _disc = [UIView new];
        _disc.userInteractionEnabled = NO;
        _disc.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_disc];
        _icon = [[UIImageView alloc] initWithImage:[[UIImage imageNamed:@"Broom"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
                                                    ?: [UIImage systemImageNamed:@"trash"]];
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        [_disc addSubview:_icon];
        self.isAccessibilityElement = YES;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitPreferredContentSizeCategory.class]
                          withHandler:^(WQMCleanSweepButton *view, __unused UITraitCollection *previous) {
            [view applyTitle];
            [view applyColors];
        }];
        [self applyColors];
    }
    return self;
}

- (UIAccessibilityTraits)accessibilityTraits
{
    return UIAccessibilityTraitButton | (self.isEnabled && !_working ? 0 : UIAccessibilityTraitNotEnabled);
}

- (void)setWorking:(BOOL)working
{
    if (_working == working) return;
    _working = working;
    self.userInteractionEnabled = !working;
    _pressGeneration++;
    BOOL motion = !WQMTheme.shouldReduceMotion && self.window;
    UILabel *label = _label;
    if (!working) {
        [_icon.layer removeAnimationForKey:@"wqm.sweep"];
        self.alpha = 1;
        [self setOpen:NO pressed:NO animated:motion];
        if (motion) [UIView animateWithDuration:0.26 delay:0.16 options:0 animations:^{ label.alpha = 1; } completion:nil];
        else label.alpha = 1;
        return;
    }
    if (!motion) {
        self.alpha = 0.6;
        return;
    }
    [self setOpen:YES pressed:NO animated:YES];
    [UIView animateWithDuration:0.2 animations:^{ label.alpha = 0; }];
    // The broom sweeps from side to side, leaning into each stroke.
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
    slide.fromValue = @(-9);
    slide.toValue = @9;
    CABasicAnimation *lean = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    lean.fromValue = @(-0.28);
    lean.toValue = @0.28;
    CAAnimationGroup *sweep = [CAAnimationGroup animation];
    sweep.animations = @[slide, lean];
    sweep.duration = 0.52;
    sweep.autoreverses = YES;
    sweep.repeatCount = HUGE_VALF;
    sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_icon.layer addAnimation:sweep forKey:@"wqm.sweep"];
}

- (void)setDone:(BOOL)done
{
    if (_done == done) return;
    _done = done;
    _icon.image = done
        ? [UIImage systemImageNamed:@"checkmark" withConfiguration:
           [UIImageSymbolConfiguration configurationWithPointSize:self.unit * 0.8 weight:UIImageSymbolWeightBold]]
        : ([[UIImage imageNamed:@"Broom"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] ?: [UIImage systemImageNamed:@"trash"]);
    _icon.contentMode = done ? UIViewContentModeCenter : UIViewContentModeScaleAspectFit;
    if (done) WQMMotionPopIn(_icon, 0.3, 0.2);
}

- (void)nudge
{
    if (WQMTheme.shouldReduceMotion || !self.window || _working) return;
    [UIView performWithoutAnimation:^{ self.transform = CGAffineTransformMakeScale(0.95, 0.95); }];
    [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ self.transform = CGAffineTransformIdentity; } completion:nil];
}

- (void)setTitle:(NSString *)title
{
    if ([_title isEqualToString:title]) return;
    _title = [title copy];
    [self applyTitle];
}

- (void)applyTitle
{
    UIFont *font = WQMBackupFont(17, UIFontWeightMedium, UIFontTextStyleBody, 22);
    _label.attributedText = [[NSAttributedString alloc] initWithString:_title ?: @"" attributes:@{
        NSFontAttributeName: font, NSKernAttributeName: @(0.05 * font.pointSize)}];
    _label.textColor = self.isEnabled ? UIColor.whiteColor : UIColor.secondaryLabelColor;
    _laidOutSize = CGSizeZero;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (CGFloat)unit
{
    return WQMBackupFont(17, UIFontWeightMedium, UIFontTextStyleBody, 22).pointSize;
}

- (CGSize)intrinsicContentSize
{
    CGFloat unit = self.unit;
    return CGSizeMake(ceil(1.2 * unit + _label.intrinsicContentSize.width + 3.3 * unit), round(2.8 * unit));
}

- (void)applyColors
{
    BOOL enabled = self.isEnabled;
    UITraitCollection *traits = self.traitCollection;
    CGColorRef hairline = [WQMBackupHairlineColor() resolvedColorWithTraitCollection:traits].CGColor;
    self.backgroundColor = enabled ? WQMSweepRGB(163, 112, 240) : WQMBackupSoftColor();
    self.layer.borderColor = hairline;
    self.layer.borderWidth = enabled ? 0 : 1;
    _shade.hidden = !enabled;
    _shade.fillColor = WQMSweepRGB(113, 77, 166).CGColor;
    _shade.shadowColor = _shade.fillColor;
    _label.textColor = enabled ? UIColor.whiteColor : UIColor.secondaryLabelColor;
    _disc.backgroundColor = enabled ? UIColor.whiteColor : UIColor.systemBackgroundColor;
    _disc.layer.borderColor = hairline;
    _disc.layer.borderWidth = enabled ? 0 : 1;
    _disc.layer.shadowColor = WQMSweepRGB(123, 82, 185).CGColor;
    _disc.layer.shadowOpacity = enabled ? 1 : 0;
    _icon.tintColor = enabled ? WQMSweepRGB(123, 82, 185) : UIColor.secondaryLabelColor;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (CGSizeEqualToSize(size, _laidOutSize)) return;
    _laidOutSize = size;
    CGFloat unit = self.unit;
    self.layer.cornerRadius = size.height / 2;
    CGSize text = _label.intrinsicContentSize;
    _label.frame = CGRectMake(1.2 * unit, (size.height - text.height) / 2, text.width, text.height);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _shade.frame = self.bounds;
    UIBezierPath *shade = [UIBezierPath bezierPathWithRect:CGRectInset(self.bounds, -3 * unit, -3 * unit)];
    [shade appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, -0.6 * unit, -0.6 * unit)
                                                 cornerRadius:size.height / 2 + 0.6 * unit]];
    _shade.path = shade.CGPath;
    _shade.shadowRadius = 0.8 * unit;
    _disc.layer.shadowOffset = CGSizeMake(0.1 * unit, 0.1 * unit);
    _disc.layer.shadowRadius = 0.3 * unit;
    [CATransaction commit];
    [self setOpen:_open pressed:_pressed animated:NO];
}

/// The disc: a circle at the trailing end, or opened across the whole button.
- (void)setOpen:(BOOL)open pressed:(BOOL)pressed animated:(BOOL)animated
{
    _open = open;
    _pressed = pressed;
    CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    CGFloat unit = self.unit;
    CGFloat side = 2.2 * unit;
    CGFloat inset = (size.height - side) / 2;
    CGFloat width = open ? size.width - 2 * inset : side;
    CGRect bounds = CGRectMake(0, 0, width, side);
    CGPoint center = CGPointMake(size.width - inset - width / 2, size.height / 2);
    CGFloat spread = 0.2 * unit;
    CGPathRef glow = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, -spread, -spread)
                                                cornerRadius:side / 2 + spread].CGPath;
    UIView *disc = _disc;
    UIImageView *icon = _icon;
    void (^changes)(void) = ^{
        disc.transform = CGAffineTransformIdentity;
        disc.bounds = bounds;
        disc.center = center;
        disc.layer.cornerRadius = side / 2;
        disc.transform = pressed ? CGAffineTransformMakeScale(0.95, 0.95) : CGAffineTransformIdentity;
        icon.bounds = CGRectMake(0, 0, 1.1 * unit, 1.1 * unit);
        icon.center = CGPointMake(width / 2 + (open ? 0.1 * unit : 0), side / 2);
    };
    if (!animated) {
        [disc.layer removeAnimationForKey:@"shadowPath"];
        [UIView performWithoutAnimation:changes];
        disc.layer.shadowPath = glow;
        return;
    }
    // One ease curve for the disc and for its glow, so they move together.
    CABasicAnimation *glowing = [CABasicAnimation animationWithKeyPath:@"shadowPath"];
    CALayer *shown = disc.layer.presentationLayer ?: disc.layer;
    glowing.fromValue = (__bridge id)(shown.shadowPath ?: disc.layer.shadowPath);
    glowing.toValue = (__bridge id)glow;
    glowing.duration = kWQMSweepDuration;
    glowing.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.25 :0.1 :0.25 :1];
    [disc.layer addAnimation:glowing forKey:@"shadowPath"];
    disc.layer.shadowPath = glow;
    UICubicTimingParameters *ease = [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(0.25, 0.1)
                                                                             controlPoint2:CGPointMake(0.25, 1)];
    UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc] initWithDuration:kWQMSweepDuration timingParameters:ease];
    [animator addAnimations:changes];
    [animator startAnimation];
}

- (void)setHighlighted:(BOOL)highlighted
{
    BOOL was = self.isHighlighted;
    [super setHighlighted:highlighted];
    if (was == highlighted || !self.isEnabled || _working) return;
    if (WQMTheme.shouldReduceMotion) {
        self.alpha = highlighted ? 0.85 : 1;
        return;
    }
    NSUInteger generation = ++_pressGeneration;
    if (highlighted) {
        _pressedAt = CACurrentMediaTime();
        [self setOpen:YES pressed:YES animated:YES];
        return;
    }
    // A quick tap still shows the disc opening all the way before it closes.
    NSTimeInterval rest = kWQMSweepDuration - (CACurrentMediaTime() - _pressedAt);
    if (rest <= 0) {
        [self setOpen:NO pressed:NO animated:YES];
        return;
    }
    [self setOpen:YES pressed:NO animated:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(rest * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_pressGeneration != generation) return;
        [self setOpen:NO pressed:NO animated:YES];
    });
}

- (void)setEnabled:(BOOL)enabled
{
    BOOL was = self.isEnabled;
    [super setEnabled:enabled];
    if (was == enabled) return;
    [self applyColors];
    if (enabled) return;
    _pressGeneration++;
    self.alpha = 1;
    [self setOpen:NO pressed:NO animated:NO];
}

@end

/// What is picked on the left, the clean button on the right. It floats above the tab bar.
@interface WQMCleanerBar : UIView
@property (nonatomic, strong, readonly) WQMCleanSweepButton *button;
/// `format` wraps the figure ("已释放 %@"); nil shows the figure alone. Animated,
/// the figure counts to its new value over `duration` and a new caption slides in.
- (void)setCaption:(NSString *)caption bytes:(unsigned long long)bytes format:(nullable NSString *)format
            dimmed:(BOOL)dimmed animated:(BOOL)animated duration:(NSTimeInterval)duration;
@end

@implementation WQMCleanerBar {
    UILabel *_caption;
    UILabel *_amount;
    WQMMotionCounter *_counter;
    double _shownBytes;
    double _targetBytes;
    NSString *_format;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _caption = [UILabel new];
        _caption.font = WQMBackupFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _caption.textColor = UIColor.secondaryLabelColor;
        _caption.adjustsFontForContentSizeCategory = YES;
        _amount = [UILabel new];
        _amount.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2]
            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:24 weight:UIFontWeightBold] maximumPointSize:34];
        _amount.adjustsFontForContentSizeCategory = YES;
        _amount.adjustsFontSizeToFitWidth = YES;
        _amount.minimumScaleFactor = 0.7;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_caption, _amount]];
        text.axis = UILayoutConstraintAxisVertical;
        text.userInteractionEnabled = NO;
        // The button reads the same out loud, so the text is not read twice.
        text.accessibilityElementsHidden = YES;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self addSubview:text];
        _button = [WQMCleanSweepButton new];
        _button.translatesAutoresizingMaskIntoConstraints = NO;
        [_button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [self addSubview:_button];
        [NSLayoutConstraint activateConstraints:@[
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:56],
            [text.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
            [text.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [text.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor],
            [text.trailingAnchor constraintLessThanOrEqualToAnchor:_button.leadingAnchor constant:-12],
            [_button.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_button.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_button.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor],
        ]];
    }
    return self;
}

- (void)setCaption:(NSString *)caption bytes:(unsigned long long)bytes format:(NSString *)format
            dimmed:(BOOL)dimmed animated:(BOOL)animated duration:(NSTimeInterval)duration
{
    animated = animated && self.window && !WQMTheme.shouldReduceMotion;
    UILabel *captionLabel = _caption;
    if (animated && captionLabel.text.length && ![caption isEqualToString:captionLabel.text]) {
        WQMMotionSwapText(captionLabel, ^{ captionLabel.text = caption; });
    } else {
        captionLabel.text = caption;
    }
    _amount.textColor = dimmed ? UIColor.secondaryLabelColor : UIColor.labelColor;
    BOOL sameFormat = format == _format || [format isEqualToString:_format];
    _format = [format copy];
    double target = (double)bytes;
    if (!_counter) {
        _counter = [WQMMotionCounter new];
        _targetBytes = -1;
    }
    if (sameFormat && target == _targetBytes && _counter.running) return;   // Already on its way there.
    _targetBytes = target;
    if (!animated || target == _shownBytes) {
        [_counter stop];
        _shownBytes = target;
        [self showBytes:target];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_counter countFrom:_shownBytes to:target duration:duration update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_shownBytes = value;
        [self showBytes:value];
    }];
}

- (void)showBytes:(double)bytes
{
    NSString *figure = WQMFormatBytes((unsigned long long)bytes);
    _amount.text = _format ? [_format stringByReplacingOccurrencesOfString:@"%@" withString:figure] : figure;
}

@end

#pragma mark - Controller

typedef NS_ENUM(NSInteger, WQMCleanStage) {
    WQMCleanStageIdle,
    /// Apps are being cleaned one after another.
    WQMCleanStageRunning,
    /// All cleaned: the result stays on the card for a moment.
    WQMCleanStageDone,
};

@implementation WQMCleanerViewController {
    NSArray<WQMCleanItem *> *_items;
    NSArray<WQMCleanItem *> *_eligible;
    NSArray<WQMCleanItem *> *_limited;
    NSString *_status;
    WQScanCancellation *_scanCancellation;
    WQScanCancellation *_cleanCancellation;
    WQMCleanerOverviewView *_overview;
    WQMCleanerTitleSummary *_titleSummary;
    WQMCleanerBar *_cleanBar;
    NSLayoutConstraint *_cleanBarBottom;
    WQMConfirmationGate *_cleanGate;
    BOOL _scanning;
    BOOL _cleaning;
    NSUInteger _scanGeneration;
    NSMutableSet<NSString *> *_expandedKeys;
    CGFloat _dockProgress;
    /// The first results, and the results after a clean, make an entrance.
    BOOL _entrancePending;
    BOOL _hasResults;

    // A clean in progress, as the page shows it. The service reports each app
    // as it starts and ends; the page plays those reports in order, never
    // faster than the eye can follow, so it may run a little behind the disk.
    WQMCleanStage _stage;
    NSUInteger _stageGeneration;
    NSArray<WQMCleanItem *> *_cleanQueue;
    /// The app the page is on, and how many the service has started.
    NSUInteger _cleanIndex;
    NSUInteger _cleanStarted;
    /// Index → @[succeeded, freed] for every app the service has finished.
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *_cleanFinished;
    /// @[freed, cleaned, failed, cancelled] once the service is done with the whole queue.
    NSArray<NSNumber *> *_cleanResult;
    BOOL _cleanShowingWork;
    BOOL _cleanStepBusy;
    CFTimeInterval _cleanWorkSince;
    unsigned long long _cleanFreedShown;
    /// 1 for a handful of apps; smaller when there are many, so the whole clean stays a few seconds of show.
    CGFloat _cleanPace;
    /// The disk work is over: what is left to show plays out faster, or all at once.
    BOOL _cleanSettled;
    BOOL _cleanFlushPending;
    WQMCleanItem *_workingItem;
    NSHashTable<WQMCleanItem *> *_doneItems;

    /// Opened for one app: only it is selected, and the list starts at it.
    NSString *_focusedBundleIdentifier;
    NSString *_focusedDisplayName;
    /// Another screen changed app data; rescan once the page is visible and idle.
    BOOL _needsOperationRefresh;
    NSUInteger _operationRefreshToken;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (instancetype)initWithApp:(WQMAppModel *)app
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _focusedBundleIdentifier = [app.bundleIdentifier copy];
        _focusedDisplayName = [app.displayName copy];
    }
    return self;
}

- (void)loadView
{
    WQMCleanerTableView *table = [[WQMCleanerTableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    table.dataSource = self;
    table.delegate = self;
    self.tableView = table;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    // Opened for one app, the title says so: this page is about that app's cache.
    self.title = _focusedDisplayName.length
        ? [NSString stringWithFormat:WQML(@"CLEAN_FOCUS_TITLE", @"清理 · %@"), _focusedDisplayName]
        : WQML(@"TAB_CLEAN", @"清理");
    _items = @[];
    _eligible = @[];
    _limited = @[];
    _expandedKeys = [NSMutableSet new];
    _dockProgress = -1;
    _entrancePending = YES;
    _doneItems = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory];
    [self installNavigationBar];
    UITableView *table = self.tableView;
    table.accessibilityIdentifier = @"cleaner.table";
    table.backgroundColor = UIColor.systemBackgroundColor;
    table.separatorStyle = UITableViewCellSeparatorStyleNone;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 76;
    table.sectionHeaderTopPadding = 0;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self installOverview];
    [self installCleanBar];
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(scan) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appIconDidResolve:)
                                               name:WQMAppIconDidResolveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(contentSizeDidChange)
                                               name:UIContentSizeCategoryDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification object:nil];
    [self scan];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [WQMAppIconService cancelPendingRequests];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (!_scanning && !_items.count) [self scan];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    [self refreshAfterOperationIfNeeded];
    // Results that came in while the page was out of sight make their entrance now.
    if (_entrancePending && _hasResults && !_scanning) [self playEntrance];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [_scanCancellation cancel];
    [_cleanCancellation cancel];
}

/// The card and its figures, then the rows one after another, then the bar from below.
- (void)playEntrance
{
    _entrancePending = NO;
    if (WQMTheme.shouldReduceMotion || !self.view.window || _stage != WQMCleanStageIdle) return;
    UITableView *table = self.tableView;
    [table layoutIfNeeded];
    [_overview playEntrance];
    NSArray<UITableViewCell *> *cells = [table.visibleCells sortedArrayUsingComparator:
        ^NSComparisonResult(UITableViewCell *a, UITableViewCell *b) {
            return [@(CGRectGetMinY(a.frame)) compare:@(CGRectGetMinY(b.frame))];
        }];
    NSUInteger order = 0;
    for (UITableViewCell *cell in cells) {
        NSTimeInterval delay = 0.18 + MIN(order, 8) * 0.04;
        if ([cell isKindOfClass:WQMCleanerRowCell.class]) [(WQMCleanerRowCell *)cell playEntranceWithDelay:delay];
        else WQMMotionRiseIn(cell.contentView, 0.52, delay);
        order++;
    }
    UIView *bar = _cleanBar;
    if (bar.isHidden) return;
    [UIView performWithoutAnimation:^{
        bar.alpha = 0;
        bar.transform = CGAffineTransformMakeTranslation(0, 26);
    }];
    WQMMotionAnimate(0.56, 0.32, ^{
        bar.alpha = 1;
        bar.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    item.titleView = [UIView new];
    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMBackupFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;
    // The summary docks beside the title as the overview scrolls away.
    _titleSummary = [WQMCleanerTitleSummary new];
    _titleSummary.alpha = 0;
    _titleSummary.accessibilityElementsHidden = YES;
    UIBarButtonItem *summaryItem = [[UIBarButtonItem alloc] initWithCustomView:_titleSummary];
    summaryItem.hidesSharedBackground = YES;
    item.leftBarButtonItems = @[titleItem, summaryItem];

    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

    UIBarButtonItem *rescan = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                               style:UIBarButtonItemStylePlain
                                                              target:self action:@selector(rescanTapped)];
    rescan.accessibilityLabel = WQML(@"CLEAN_RESCAN", @"重新扫描");
    rescan.accessibilityIdentifier = @"cleaner.rescan";
    item.rightBarButtonItem = rescan;
}

- (void)installOverview
{
    _overview = [[WQMCleanerOverviewView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 400)];
    [_overview.allButton addTarget:self action:@selector(selectAll) forControlEvents:UIControlEventTouchUpInside];
    [_overview.largeButton addTarget:self action:@selector(selectLarge) forControlEvents:UIControlEventTouchUpInside];
    [_overview.noneButton addTarget:self action:@selector(selectNone) forControlEvents:UIControlEventTouchUpInside];
    _overview.animatesChanges = _hasResults;
    self.tableView.tableHeaderView = _overview;
    _dockProgress = -1;
}

/// The clean bar floats above the tab bar, wherever the list is scrolled.
- (void)installCleanBar
{
    _cleanBar = [WQMCleanerBar new];
    _cleanBar.translatesAutoresizingMaskIntoConstraints = NO;
    WQMCleanSweepButton *button = _cleanBar.button;
    button.title = WQML(@"CLEAN_BAR_ACTION", @"清理");
    button.accessibilityIdentifier = @"cleaner.clean";
    [button addTarget:self action:@selector(confirmClean) forControlEvents:UIControlEventTouchUpInside];
    UITableView *table = self.tableView;
    WQMCleanerBottomFade *fade = [WQMCleanerBottomFade new];
    fade.translatesAutoresizingMaskIntoConstraints = NO;
    [table addSubview:fade];
    [table addSubview:_cleanBar];
    ((WQMCleanerTableView *)table).floatingViews = @[fade, _cleanBar];
    UILayoutGuide *frame = table.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [fade.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor],
        [fade.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor],
        [fade.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor],
        [fade.topAnchor constraintEqualToAnchor:_cleanBar.topAnchor constant:-kWQMCleanFadeLead],
    ]];
    NSLayoutConstraint *fill = [_cleanBar.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-32];
    fill.priority = 999;
    _cleanBarBottom = [_cleanBar.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor constant:-100];
    [NSLayoutConstraint activateConstraints:@[
        [_cleanBar.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor],
        [_cleanBar.widthAnchor constraintLessThanOrEqualToConstant:560],
        fill,
        _cleanBarBottom,
    ]];
}

- (void)viewSafeAreaInsetsDidChange
{
    [super viewSafeAreaInsetsDidChange];
    [self updateCleanBarPosition];
}

- (void)updateCleanBarPosition
{
    UITableView *table = self.tableView;
    _cleanBarBottom.constant = -(table.safeAreaInsets.bottom + 12);
    CGFloat barHeight = MAX(56, [_cleanBar systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height);
    UIEdgeInsets insets = table.contentInset;
    insets.bottom = barHeight + 28;
    if (fabs(table.contentInset.bottom - insets.bottom) > 0.5) table.contentInset = insets;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    CGSize fitting = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(header.frame.size.height - fitting.height) > 0.5 || fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, fitting.height);
        self.tableView.tableHeaderView = header;
    }
    [self updateCleanBarPosition];
    [self updateTitleDocking];
}

- (void)contentSizeDidChange
{
    [self installOverview];
    [self updateSummary];
    [self.tableView reloadData];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    [self updateTitleDocking];
}

/// The summary beside the title follows the scroll: it fades in and settles
/// as the overview card slides under the bar, and back out on the way up.
- (void)updateTitleDocking
{
    UIView *card = _overview.card;
    if (!card.window || !_titleSummary) return;
    UITableView *table = self.tableView;
    CGRect frame = [table convertRect:card.bounds fromView:card];
    CGFloat barBottom = table.contentOffset.y + table.adjustedContentInset.top;
    CGFloat span = 56;
    CGFloat progress = MIN(1, MAX(0, (barBottom - (CGRectGetMaxY(frame) - span)) / span));
    if (fabs(progress - _dockProgress) < 0.001) return;
    _dockProgress = progress;
    BOOL reduceMotion = WQMTheme.shouldReduceMotion;
    _titleSummary.alpha = progress;
    CGFloat scale = reduceMotion ? 1 : 0.9 + 0.1 * progress;
    CGFloat lift = reduceMotion ? 0 : 8 * (1 - progress);
    _titleSummary.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, lift), scale, scale);
    _titleSummary.accessibilityElementsHidden = progress < 0.5;
}

#pragma mark Data

- (void)scan
{
    // Not while a clean is on the page: a scan swaps the rows the stage is working through.
    if (_cleaning || _stage != WQMCleanStageIdle) {
        [self.refreshControl endRefreshing];
        return;
    }
    [_scanCancellation cancel];
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _scanCancellation = cancellation;
    NSUInteger generation = ++_scanGeneration;
    _scanning = YES;
    _needsOperationRefresh = NO;
    _status = WQML(@"CLEAN_SCANNING_APPS", @"正在扫描 App 缓存…");
    [self updateSummary];
    [self.tableView reloadData];
    WQMCacheService *service = [WQMCacheService new];
    __weak typeof(self) weakSelf = self;
    [service scanWithCancellation:cancellation progress:^(NSString *status) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration) return;
        self->_status = status;
        [self updateSummary];
    } completion:^(NSArray<WQMCleanItem *> *items, NSString *status) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration) return;
        self->_scanCancellation = nil;
        self->_scanning = NO;
        self->_items = items;
        self->_eligible = [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"eligible == YES"]];
        self->_limited = [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"eligible == NO"]];
        [self->_expandedKeys removeAllObjects];
        if (self->_focusedBundleIdentifier.length) {
            // Opened for one app: only it is selected and open. Otherwise "清理 · 微信"
            // would clean every app's cache.
            for (WQMCleanItem *item in items) {
                BOOL mine = [item.bundleIdentifier isEqualToString:self->_focusedBundleIdentifier];
                item.selected = item.eligible && mine;
                if (mine && item.bundleIdentifier.length) [self->_expandedKeys addObject:item.bundleIdentifier];
            }
        }
        self->_status = status;
        [self.refreshControl endRefreshing];
        [self updateSummary];
        [self.tableView reloadData];
        [self scrollToFocusedAppIfNeeded];
        self->_hasResults = YES;
        if (self->_entrancePending && self.view.window) [self playEntrance];
        // From here on a figure that changes counts to its new value.
        self->_overview.animatesChanges = YES;
#if DEBUG
        NSString *fixtureOffset = NSProcessInfo.processInfo.environment[@"WQM_UI_CLEANER_SCROLL_OFFSET"];
        if (fixtureOffset.length) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CGFloat topInset = self.tableView.adjustedContentInset.top;
                [self.tableView setContentOffset:CGPointMake(0, -topInset + fixtureOffset.doubleValue) animated:YES];
            });
        }
#endif
    }];
}

/// Brings the focused app into view; leaves the list alone when it is already visible,
/// so the overview card is not pushed under the bar for nothing.
- (void)scrollToFocusedAppIfNeeded
{
    if (!_focusedBundleIdentifier.length) return;
    // The rows of apps that can be cleaned come first, one per entry of _eligible.
    NSUInteger index = [_eligible indexOfObjectPassingTest:^BOOL(WQMCleanItem *item, __unused NSUInteger i, __unused BOOL *stop) {
        return [item.bundleIdentifier isEqualToString:self->_focusedBundleIdentifier];
    }];
    if (index == NSNotFound) return;
    NSIndexPath *target = [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *table = self.tableView;
        if (target.section >= table.numberOfSections || target.row >= [table numberOfRowsInSection:target.section]) return;
        [table layoutIfNeeded];
        CGRect rect = [table rectForRowAtIndexPath:target];
        CGFloat top = table.contentOffset.y + table.adjustedContentInset.top;
        CGFloat bottom = CGRectGetMaxY(table.bounds) - table.adjustedContentInset.bottom;
        if (CGRectGetMinY(rect) >= top && CGRectGetMaxY(rect) <= bottom) return;
        [table scrollToRowAtIndexPath:target atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
    });
}

// Deleting, restoring or putting files back elsewhere changes the caches too: rescan.
// Busy or out of sight, the page keeps the flag and rescans once visible and idle.
- (void)operationStoreDidChange:(NSNotification *)notification
{
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record] : [WQMDataRefreshPlan planForRecord:nil];
    if (!(plan.scope & WQMDataRefreshScopeAppData)) return;
    if (_focusedBundleIdentifier.length && ![plan affectsAppWithBundleIdentifier:_focusedBundleIdentifier]) return;
    _needsOperationRefresh = YES;
    NSUInteger token = ++_operationRefreshToken;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || token != self->_operationRefreshToken) return;
        [self refreshAfterOperationIfNeeded];
    });
}

- (void)refreshAfterOperationIfNeeded
{
    if (!_needsOperationRefresh || _scanning || _cleaning || _stage != WQMCleanStageIdle || !self.viewIfLoaded.window) return;
    [self scan];
}

- (void)showHistoryTab
{
    UITabBarController *tabs = self.tabBarController;
    if (tabs.viewControllers.count < 4) return;
    tabs.selectedIndex = 3;
}

- (void)rescanTapped
{
    if (_cleaning) return;
    [self scan];
}

- (NSArray<WQMCleanItem *> *)selectedItems
{
    return [_eligible filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"selected == YES"]];
}

- (void)updateSummary
{
    BOOL interactive = !_scanning && !_cleaning;
    [_overview updateWithItems:_items scanning:_scanning status:_status ?: @"" interactive:interactive];
    BOOL animated = _overview.animatesChanges;
    unsigned long long picked = 0, total = 0;
    NSUInteger count = 0;
    for (WQMCleanItem *item in _eligible) {
        total += item.bytes;
        if (!item.selected) continue;
        picked += item.selectedBytes;
        count++;
    }
    [_titleSummary setPicked:WQMFormatBytes(picked) total:WQMFormatBytes(total)];
    // The small ring: picked against the rest.
    [_titleSummary.ring setFractions:total ? @[@((double)picked / total), @((double)(total - picked) / total)] : @[]
                              colors:@[WQMCleanAccentColor(), UIColor.clearColor]
                              picked:@[@YES, @NO]];

    // While a clean runs the bar shows what has been freed: see the stage methods.
    if (_stage != WQMCleanStageIdle) return;
    // The bar: what is picked on the left; the button carries the same for VoiceOver.
    WQMCleanSweepButton *button = _cleanBar.button;
    NSString *pickedText = WQMFormatBytes(picked);
    if (_scanning) {
        [_cleanBar setCaption:WQML(@"CLEAN_SCANNING_SHORT", @"正在扫描…") bytes:picked format:nil
                       dimmed:YES animated:animated duration:0.52];
        button.accessibilityLabel = WQML(@"CLEAN_SCANNING_SHORT", @"正在扫描…");
        button.accessibilityValue = nil;
    } else if (!count) {
        [_cleanBar setCaption:WQML(@"CLEAN_BAR_NONE", @"还没有选择 App") bytes:picked format:nil
                       dimmed:YES animated:animated duration:0.52];
        button.accessibilityLabel = WQML(@"CLEAN_PICK_FIRST", @"先选择要清理的 App");
        button.accessibilityValue = nil;
    } else {
        [_cleanBar setCaption:[NSString stringWithFormat:WQML(@"CLEAN_BAR_PICKED", @"已选 %lu 个 App"), (unsigned long)count]
                        bytes:picked format:nil dimmed:NO animated:animated duration:0.52];
        button.accessibilityLabel = [NSString stringWithFormat:WQML(@"CLEAN_SELECTED_ACTION_BYTES", @"清理已选 %@"), pickedText];
        button.accessibilityValue = [NSString stringWithFormat:WQML(@"CLEAN_SELECTED_COUNT_SHORT", @"%lu 个 App"), (unsigned long)count];
    }
    button.enabled = interactive && count > 0;
    _cleanBar.hidden = !_scanning && _eligible.count == 0;
}

- (void)selectionDidChange
{
    [self updateSummary];
    BOOL changed = NO;
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        if (indexPath.row >= (NSInteger)_eligible.count) continue;
        WQMCleanerRowCell *cell = (WQMCleanerRowCell *)[self.tableView cellForRowAtIndexPath:indexPath];
        WQMCleanItem *item = _eligible[(NSUInteger)indexPath.row];
        WQMCleanCheckState before = cell.checkState;
        [cell configureWithItem:item expanded:[_expandedKeys containsObject:item.bundleIdentifier ?: @""]
                    interactive:!_scanning && !_cleaning];
        // A check that changed pops, whether the row or a quick pick changed it.
        if (cell.checkState == before || _cleaning) continue;
        changed = YES;
        [cell playCheckChange];
    }
    if (changed) [_cleanBar.button nudge];
}

- (void)selectAll
{
    for (WQMCleanItem *item in _eligible) item.selected = YES;
    [self selectionDidChange];
}

- (void)selectLarge
{
    for (WQMCleanItem *item in _eligible) item.selected = item.bytes >= kWQMCleanLargeBytes;
    [self selectionDidChange];
}

- (void)selectNone
{
    for (WQMCleanItem *item in _eligible) item.selected = NO;
    [self selectionDidChange];
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (!_eligible.count && !_limited.count) return 1;
    return (NSInteger)_eligible.count + (_limited.count ? 1 : 0) + (!_eligible.count ? 1 : 0);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSInteger row = indexPath.row;
    // With nothing to clean, the empty state comes before the limited row.
    if (!_eligible.count && row == 0) {
        WQMBackupEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty"] ?:
            [[WQMBackupEmptyCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        if (_scanning) {
            [cell configureWithTitle:WQML(@"CLEAN_SCANNING_CACHES", @"正在扫描缓存") detail:_status ?: @"" symbol:@"hourglass"];
        } else {
            [cell configureWithTitle:WQML(@"CLEAN_NO_ELIGIBLE_CACHES", @"没有可清理的 App 缓存")
                              detail:WQML(@"CLEAN_EMPTY_RESCAN_HINT", @"点按此卡片可重新扫描") symbol:@"checkmark.circle"];
        }
        cell.accessibilityIdentifier = @"cleaner.empty";
        return cell;
    }
    if (row < (NSInteger)_eligible.count) {
        WQMCleanerRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"] ?:
            [[WQMCleanerRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"app"];
        WQMCleanItem *item = _eligible[(NSUInteger)row];
        NSString *key = item.bundleIdentifier ?: @"";
        // The phase first: a reused row must not carry the last row's into this one.
        [cell setPhase:WQMCleanRowPhaseIdle animated:NO];
        [cell configureWithItem:item expanded:[_expandedKeys containsObject:key] interactive:!_scanning && !_cleaning];
        [cell setPhase:item == _workingItem ? WQMCleanRowPhaseWorking
            : [_doneItems containsObject:item] ? WQMCleanRowPhaseDone : WQMCleanRowPhaseIdle animated:NO];
        __weak typeof(self) weakSelf = self;
        cell.changeHandler = ^{ [weakSelf selectionDidChange]; };
        cell.expandHandler = ^{ [weakSelf toggleExpansionForItem:item]; };
        return cell;
    }
    WQMCleanerLimitedCell *cell = [tableView dequeueReusableCellWithIdentifier:@"limited"] ?:
        [[WQMCleanerLimitedCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"limited"];
    [cell configureWithItems:_limited];
    return cell;
}

- (void)toggleExpansionForItem:(WQMCleanItem *)item
{
    NSString *key = item.bundleIdentifier ?: @"";
    if ([_expandedKeys containsObject:key]) [_expandedKeys removeObject:key];
    else [_expandedKeys addObject:key];
    NSUInteger index = [_eligible indexOfObject:item];
    if (index == NSNotFound) return;
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
    WQMCleanerRowCell *cell = (WQMCleanerRowCell *)[self.tableView cellForRowAtIndexPath:indexPath];
    void (^update)(void) = ^{
        [cell configureWithItem:item expanded:[self->_expandedKeys containsObject:key] interactive:!self->_scanning && !self->_cleaning];
        [cell layoutIfNeeded];
    };
    // The new places are new elements; tell VoiceOver the row changed.
    void (^announce)(BOOL) = ^(__unused BOOL finished) {
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, cell);
    };
    if (WQMTheme.shouldReduceMotion) {
        [UIView performWithoutAnimation:^{
            [self.tableView performBatchUpdates:update completion:announce];
        }];
    } else {
        [self.tableView performBatchUpdates:update completion:announce];
    }
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row >= (NSInteger)_eligible.count) return;
    WQMCleanItem *item = _eligible[(NSUInteger)indexPath.row];
    [WQMAppIconService requestIconForBundleIdentifier:item.bundleIdentifier displayName:item.name];
}

- (void)appIconDidResolve:(NSNotification *)notification
{
    NSString *bundleIdentifier = notification.userInfo[WQMAppIconBundleIdentifierKey];
    if (!bundleIdentifier.length) return;
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        if (indexPath.row >= (NSInteger)_eligible.count) continue;
        if (![_eligible[(NSUInteger)indexPath.row].bundleIdentifier isEqualToString:bundleIdentifier]) continue;
        [(WQMCleanerRowCell *)[self.tableView cellForRowAtIndexPath:indexPath] refreshIcon];
    }
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    // App rows handle their own taps; the limited and empty rows are tappable.
    return indexPath.row >= (NSInteger)_eligible.count;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < (NSInteger)_eligible.count) return;
    if (!_eligible.count && indexPath.row == 0) {
        if (!_scanning && !_cleaning) [self scan];
        return;
    }
    [self showLimitedApps];
}

- (void)showLimitedApps
{
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    for (WQMCleanItem *item in _limited) {
        [lines addObject:[NSString stringWithFormat:@"%@：%@", item.name ?: item.bundleIdentifier,
                          item.limitedReason ?: WQML(@"CLEAN_INCOMPLETE_INFO", @"缓存信息不完整")]];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:WQML(@"CLEAN_LIMITED_COUNT", @"%lu 个 App 不可清理"), (unsigned long)_limited.count]
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark Clean

- (void)confirmClean
{
    // The result of a clean is on screen: the button, now "完成", puts the page back.
    if (_stage == WQMCleanStageDone) {
        [self leaveCleanResult];
        return;
    }
    if (_scanning || _cleaning) return;
    NSArray<WQMCleanItem *> *selected = [self selectedItems];
    if (!selected.count) return;
    WQMConfirmationGate *gate = [WQMConfirmationGate new];
    NSString *operation = [@"clean:" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (![gate beginForOperation:operation]) return;
    _cleanGate = gate;
    WQMCleanConfirmViewController *confirm = [[WQMCleanConfirmViewController alloc]
        initWithItems:selected requiresHold:WQMCleanDoubleConfirmEnabled()];
    __weak typeof(self) weakSelf = self;
    // Holding the button is both steps at once: the scope seen, then the go-ahead.
    confirm.confirmHandler = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_cleanGate != gate) return;
        if (![gate acknowledgeScopeForOperation:operation] || ![gate authorizeExecutionForOperation:operation]) return;
        [self cleanItems:selected];
    };
    confirm.cancelHandler = ^{ [gate cancel]; };
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)cleanItems:(NSArray<WQMCleanItem *> *)items
{
    WQScanCancellation *cancellation = [WQScanCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理")
                                                  status:WQML(@"PREPARING", @"准备中…")
                                           cancelHandler:^{ [cancellation cancel]; }]) {
        return;
    }
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    _cleanCancellation = cancellation;
    _cleaning = YES;
    [self selectionDidChange];
    [self beginCleanStageWithItems:items];
    NSUInteger generation = _stageGeneration;
    WQMCacheService *service = [WQMCacheService new];
    __weak typeof(self) weakSelf = self;
    [service cleanItems:items cancellation:cancellation progress:^(NSString *status) {
        [banner updateStatus:status];
    } step:^(NSUInteger index, __unused WQMCleanItem *item, BOOL finished, BOOL succeeded, unsigned long long freed) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_stageGeneration) return;
        if (finished) self->_cleanFinished[@(index)] = @[@(succeeded), @(freed)];
        self->_cleanStarted = MAX(self->_cleanStarted, index + 1);
        [self advanceCleanStage];
    } completion:^(unsigned long long freed, NSUInteger cleanedCount, NSUInteger failedCount, BOOL cancelled) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_stageGeneration) {
            [banner hide];
            return;
        }
        self->_cleanResult = @[@(freed), @(cleanedCount), @(failedCount), @(cancelled)];
        // The disk work is over. The banner goes now, so nothing else waits on
        // the page catching up, and what is left to show gets a bounded time.
        [banner hide];
        [self settleCleanStage];
        [self advanceCleanStage];
    }];
}

#pragma mark Clean in progress

- (void)afterDelay:(NSTimeInterval)delay perform:(dispatch_block_t)block
{
    NSUInteger generation = _stageGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, delay) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self && generation == self->_stageGeneration) block();
    });
}

- (WQMCleanerRowCell *)cellForItem:(WQMCleanItem *)item
{
    NSUInteger index = [_eligible indexOfObjectIdenticalTo:item];
    if (index == NSNotFound) return nil;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)index inSection:0]];
    return [cell isKindOfClass:WQMCleanerRowCell.class] ? (WQMCleanerRowCell *)cell : nil;
}

- (NSString *)cleanStepTextForIndex:(NSUInteger)index
{
    return [NSString stringWithFormat:WQML(@"CLEAN_STAGE_STEP", @"正在清理 %lu / %lu · %@"),
            (unsigned long)(index + 1), (unsigned long)_cleanQueue.count, _cleanQueue[index].name ?: @""];
}

/// The page becomes the progress of the clean: the card, the rows and the bar.
- (void)beginCleanStageWithItems:(NSArray<WQMCleanItem *> *)items
{
    _stageGeneration++;
    _stage = WQMCleanStageRunning;
    _cleanQueue = [items copy];
    _cleanIndex = 0;
    _cleanStarted = 0;
    _cleanFinished = [NSMutableDictionary new];
    _cleanResult = nil;
    _cleanShowingWork = NO;
    _cleanStepBusy = NO;
    _cleanFreedShown = 0;
    _cleanSettled = NO;
    _cleanFlushPending = NO;
    _workingItem = nil;
    [_doneItems removeAllObjects];
    _cleanPace = MAX(0.22, MIN(1.0, 6.0 / MAX(1, (double)items.count)));
    // Back to the top: the card is where the progress shows.
    UITableView *table = self.tableView;
    [table setContentOffset:CGPointMake(0, -table.adjustedContentInset.top) animated:!WQMTheme.shouldReduceMotion];
    [_overview beginCleaningCount:items.count name:items.firstObject.name];
    WQMCleanSweepButton *button = _cleanBar.button;
    button.enabled = YES;
    button.working = YES;
    button.accessibilityLabel = WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理");
    button.accessibilityValue = nil;
    [_cleanBar setCaption:[self cleanStepTextForIndex:0] bytes:0 format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@")
                   dimmed:NO animated:YES duration:0.3];
}

/// Plays the next report, if it is in and the last one has had its time.
- (void)advanceCleanStage
{
    if (_stage != WQMCleanStageRunning || _cleanStepBusy) return;
    if (_cleanFlushPending) {
        [self flushCleanStage];
        return;
    }
    NSUInteger index = _cleanIndex;
    if (index >= _cleanQueue.count) {
        if (_cleanResult) [self finishCleanStage];
        return;
    }
    NSArray<NSNumber *> *finished = _cleanFinished[@(index)];
    if (_cleanStarted <= index && !finished) {
        // Not started. If the service is done, the clean was stopped before this app.
        if (_cleanResult) [self finishCleanStage];
        return;
    }
    WQMCleanItem *item = _cleanQueue[index];
    if (!_cleanShowingWork) {
        _cleanShowingWork = YES;
        _cleanWorkSince = CACurrentMediaTime();
        _workingItem = item;
        if (index) {
            [_overview showCleaningIndex:index count:_cleanQueue.count name:item.name];
            [_cleanBar setCaption:[self cleanStepTextForIndex:index] bytes:_cleanFreedShown
                           format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:NO duration:0];
        }
        [[self cellForItem:item] setPhase:WQMCleanRowPhaseWorking animated:YES];
    }
    if (!finished) {
        // Still on the disk; its report will call back here. If the service is
        // already done, no report is coming: the clean stopped inside this app.
        if (_cleanResult) [self finishCleanStage];
        return;
    }
    _cleanStepBusy = YES;
    BOOL succeeded = finished[0].boolValue;
    unsigned long long freed = finished[1].unsignedLongLongValue;
    // Every app is seen being worked on for a moment, however fast the disk was.
    [self afterDelay:0.38 * _cleanPace - (CACurrentMediaTime() - _cleanWorkSince) perform:^{
        [self playCleanedItem:item succeeded:succeeded freed:freed];
    }];
}

/// An app is done. Its size counts down, its share of the ring drains, the
/// freed total counts up; then the row shows a green tick and folds away.
- (void)playCleanedItem:(WQMCleanItem *)item succeeded:(BOOL)succeeded freed:(unsigned long long)freed
{
    NSTimeInterval drain = succeeded ? MAX(_cleanSettled ? 0.08 : 0.2, 0.72 * _cleanPace) : 0;
    if (succeeded) {
        _cleanFreedShown += freed;
        [_overview drainItem:item freed:_cleanFreedShown duration:drain];
        [_cleanBar setCaption:[self cleanStepTextForIndex:_cleanIndex] bytes:_cleanFreedShown
                       format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:YES duration:drain];
        [[self cellForItem:item] countSizeDownOver:drain];
    }
    [self afterDelay:drain + 0.04 perform:^{
        self->_workingItem = nil;
        if (succeeded) [self->_doneItems addObject:item];
        // An app that failed goes back to how it was; the result says so at the end.
        [[self cellForItem:item] setPhase:succeeded ? WQMCleanRowPhaseDone : WQMCleanRowPhaseIdle animated:YES];
        [self afterDelay:(succeeded ? 0.33 : 0.1) * self->_cleanPace perform:^{
            if (succeeded) [self removeCleanedItem:item];
            [self afterDelay:0.2 * self->_cleanPace perform:^{
                self->_cleanIndex++;
                self->_cleanShowingWork = NO;
                self->_cleanStepBusy = NO;
                [self advanceCleanStage];
            }];
        }];
    }];
}

/// The cleaned row folds away and the rows under it move up.
- (void)removeCleanedItem:(WQMCleanItem *)item
{
    [self removeCleanedItems:@[item]];
}

- (void)removeCleanedItems:(NSArray<WQMCleanItem *> *)items
{
    NSMutableIndexSet *indexes = [NSMutableIndexSet new];
    for (WQMCleanItem *item in items) {
        NSUInteger index = [_eligible indexOfObjectIdenticalTo:item];
        if (index != NSNotFound) [indexes addIndex:index];
    }
    if (!indexes.count) return;
    NSMutableArray<WQMCleanItem *> *eligible = [_eligible mutableCopy];
    [eligible removeObjectsAtIndexes:indexes];
    _eligible = eligible;
    NSMutableArray<NSIndexPath *> *paths = [NSMutableArray new];
    [indexes enumerateIndexesUsingBlock:^(NSUInteger index, __unused BOOL *stop) {
        [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)index inSection:0]];
    }];
    UITableView *table = self.tableView;
    void (^update)(void) = ^{
        [table deleteRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
        // The last app gone, the empty state takes the first row.
        if (!eligible.count) {
            [table insertRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:0 inSection:0]]
                         withRowAnimation:UITableViewRowAnimationFade];
        }
    };
    if (WQMTheme.shouldReduceMotion) {
        [UIView performWithoutAnimation:^{ [table performBatchUpdates:update completion:nil]; }];
    } else {
        [table performBatchUpdates:update completion:nil];
    }
    [self updateSummary];
}

/// How many apps may still play out one by one once the disk work is over, and
/// how long they get between them. More than that are shown in one move.
static const NSUInteger WQMCleanSettleLimit = 8;
static const NSTimeInterval WQMCleanSettleBudget = 2.5;

/// The disk work is over. Whatever the page has not shown yet gets a bounded
/// time: a few apps play out faster, many are shown at once.
- (void)settleCleanStage
{
    if (_stage != WQMCleanStageRunning) return;
    NSUInteger pending = 0;
    for (NSUInteger index = _cleanIndex; index < _cleanQueue.count; index++) {
        if (_cleanFinished[@(index)]) pending++;
    }
    _cleanSettled = YES;
    if (pending > WQMCleanSettleLimit) {
        // The step that is playing ends first; advanceCleanStage then shows the rest together.
        _cleanFlushPending = YES;
        return;
    }
    if (!pending) return;
    // One app takes about 1.63 × pace plus a fixed 0.04 s (see playCleanedItem).
    CGFloat pace = (CGFloat)((WQMCleanSettleBudget / (double)pending - 0.04) / 1.63);
    _cleanPace = MAX(0.05, MIN(_cleanPace, pace));
}

/// Shows every app that is still waiting in one move: their rows go together,
/// the ring loses their share and the freed total counts up once.
- (void)flushCleanStage
{
    _cleanFlushPending = NO;
    _cleanStepBusy = YES;
    NSMutableArray<WQMCleanItem *> *cleaned = [NSMutableArray new];
    for (NSUInteger index = _cleanIndex; index < _cleanQueue.count; index++) {
        NSArray<NSNumber *> *report = _cleanFinished[@(index)];
        if (!report || !report[0].boolValue) continue;
        WQMCleanItem *item = _cleanQueue[index];
        _cleanFreedShown += report[1].unsignedLongLongValue;
        [_doneItems addObject:item];
        [cleaned addObject:item];
    }
    WQMCleanItem *working = _workingItem;
    _workingItem = nil;
    if (working && ![_doneItems containsObject:working]) {
        [[self cellForItem:working] setPhase:WQMCleanRowPhaseIdle animated:NO];
    }
    NSUInteger last = _cleanQueue.count ? _cleanQueue.count - 1 : 0;
    _cleanIndex = _cleanQueue.count;
    _cleanShowingWork = NO;
    NSTimeInterval duration = WQMTheme.shouldReduceMotion ? 0 : 0.4;
    if (cleaned.count) {
        [_overview drainItems:cleaned freed:_cleanFreedShown duration:duration];
        if (_cleanQueue.count) {
            [_overview showCleaningIndex:last count:_cleanQueue.count name:_cleanQueue[last].name];
            [_cleanBar setCaption:[self cleanStepTextForIndex:last] bytes:_cleanFreedShown
                           format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:YES duration:duration];
        }
        [self removeCleanedItems:cleaned];
    }
    [self afterDelay:duration + 0.05 perform:^{
        self->_cleanStepBusy = NO;
        [self finishCleanStage];
    }];
}

/// The service is done and the page has shown every app it got to.
- (void)finishCleanStage
{
    unsigned long long freed = _cleanResult[0].unsignedLongLongValue;
    NSUInteger cleanedCount = _cleanResult[1].unsignedIntegerValue, failedCount = _cleanResult[2].unsignedIntegerValue;
    BOOL cancelled = _cleanResult[3].boolValue;
    _cleaning = NO;
    _cleanCancellation = nil;
    // The banner was released when the disk work ended; by now it may belong to another operation.
    if (!cancelled && !failedCount && cleanedCount) {
        // All of it worked: the card says so, and no alert gets in the way.
        _stage = WQMCleanStageDone;
        [_overview finishCleaningFreed:freed cleaned:cleanedCount failed:failedCount];
        WQMCleanSweepButton *button = _cleanBar.button;
        button.working = NO;
        button.title = WQML(@"DONE", @"完成");
        button.done = YES;
        button.accessibilityLabel = WQML(@"DONE", @"完成");
        [_cleanBar setCaption:WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成") bytes:freed
                       format:WQML(@"CLEAN_FREED_BYTES", @"已释放 %@") dimmed:NO animated:YES duration:0.3];
        [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
            [NSString stringWithFormat:@"%@。%@", WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成"),
             [NSString stringWithFormat:WQML(@"CLEAN_RESULT_MESSAGE", @"已释放约 %@。\n成功 %lu 个，失败 %lu 个。"),
              WQMFormatBytes(freed), (unsigned long)cleanedCount, (unsigned long)failedCount]]);
        // The result stays a moment, then the page goes back to what is left to clean.
        [self afterDelay:3.0 perform:^{
            if (self->_stage == WQMCleanStageDone) [self leaveCleanResult];
        }];
        return;
    }
    // Something failed, or the clean was stopped: say exactly what happened.
    [self endCleanStage];
    [self scan];
    UIAlertController *result = [UIAlertController
        alertControllerWithTitle:cancelled
            ? WQML(@"CLEAN_STOPPED_TITLE", @"清理已停止")
            : WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成")
                         message:[NSString stringWithFormat:
                                  WQML(@"CLEAN_RESULT_MESSAGE",
                                       @"已释放约 %@。\n成功 %lu 个，失败 %lu 个。"),
                                  WQMFormatBytes(freed),
                                  (unsigned long)cleanedCount, (unsigned long)failedCount]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [result addAction:[UIAlertAction actionWithTitle:WQML(@"VIEW_HISTORY", @"查看记录")
                                               style:UIAlertActionStyleDefault
                                             handler:^(__unused UIAlertAction *action) { [weakSelf showHistoryTab]; }]];
    UIAlertAction *ok = [UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                 style:UIAlertActionStyleDefault handler:nil];
    [result addAction:ok];
    result.preferredAction = ok;
    [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
}

/// Puts the card, the rows and the bar back to showing what can be cleaned.
- (void)endCleanStage
{
    _stageGeneration++;
    _stage = WQMCleanStageIdle;
    // What was cleaned is gone; the scan that follows will say what is really left.
    NSHashTable<WQMCleanItem *> *done = _doneItems;
    _items = [_items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
        ^BOOL(WQMCleanItem *item, __unused NSDictionary *bindings) { return ![done containsObject:item]; }]];
    WQMCleanItem *working = _workingItem;
    _workingItem = nil;
    [[self cellForItem:working] setPhase:WQMCleanRowPhaseIdle animated:NO];
    _cleanQueue = nil;
    _cleanFinished = nil;
    _cleanResult = nil;
    [_doneItems removeAllObjects];
    [_overview endCleaning];
    WQMCleanSweepButton *button = _cleanBar.button;
    button.working = NO;
    button.done = NO;
    button.title = WQML(@"CLEAN_BAR_ACTION", @"清理");
    [self updateSummary];
}

- (void)leaveCleanResult
{
    [self endCleanStage];
    _entrancePending = YES;
    [self scan];
}

@end
