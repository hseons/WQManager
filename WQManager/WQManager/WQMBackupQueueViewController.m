#import "WQMAppIconService.h"
#import "WQMBatchBackupSheet.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeyStore.h"
#import "WQMBackupQueueViewController.h"
#import "WQMBackupQueue.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMBackupListCells.h"
#import "WQMAppModel.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import "WQMNavigationTitle.h"
#import "WQMSlidingSegmentView.h"
#import "WQMTheme.h"

#pragma mark - Helpers

/// The empty part of the progress ring and of the step bar.
static UIColor *WQMBatchTrackColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:1 alpha:0.14]
            : [UIColor colorWithRed:0.47 green:0.47 blue:0.5 alpha:0.16];
    }];
}

/// Only an app with a known, reachable container can be backed up.
static BOOL WQMBatchAppAvailable(WQMAppModel *app)
{
    return app.accessAvailable && app.identityKnown && app.bundleIdentifier.length > 0;
}

static NSString *WQMBatchStatusName(WQMBackupJobStatus status)
{
    switch (status) {
        case WQMBackupJobPending: return WQML(@"BATCH_PENDING", @"等待");
        case WQMBackupJobRunning: return WQML(@"BATCH_RUNNING", @"进行中");
        case WQMBackupJobSucceeded: return WQML(@"BATCH_SUCCEEDED", @"已完成");
        case WQMBackupJobFailed: return WQML(@"BATCH_FAILED", @"失败");
        case WQMBackupJobCancelled: return WQML(@"BATCH_CANCELLED", @"已停止");
        case WQMBackupJobInterrupted: return WQML(@"STATUS_INTERRUPTED", @"已中断");
    }
    return @"";
}

static BOOL WQMBatchJobFinished(WQMBackupJob *job)
{
    return job.status == WQMBackupJobSucceeded || job.status == WQMBackupJobFailed || job.status == WQMBackupJobCancelled;
}

/// "正在打包 · 42%" → 0.42; nil when the message carries no percentage.
static NSNumber *WQMBatchPercentInMessage(NSString *message)
{
    if (!message.length) return nil;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pattern = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,3})\\s*%" options:0 error:nil]; });
    NSTextCheckingResult *match = [pattern firstMatchInString:message options:0 range:NSMakeRange(0, message.length)];
    if (!match) return nil;
    double value = [[message substringWithRange:[match rangeAtIndex:1]] doubleValue];
    return @(MIN(MAX(value / 100.0, 0), 1));
}

/// A white tick on an accent disc; the tick can draw itself in.
@interface WQMBatchTickView : UIView
- (void)drawTickAnimated:(BOOL)animated;
@end

@implementation WQMBatchTickView {
    CAShapeLayer *_tick;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = WQMTheme.accentColor;
        _tick = [CAShapeLayer layer];
        _tick.fillColor = UIColor.clearColor.CGColor;
        _tick.strokeColor = UIColor.whiteColor.CGColor;
        _tick.lineWidth = 2.2;
        _tick.lineCap = kCALineCapRound;
        _tick.lineJoin = kCALineJoinRound;
        [self.layer addSublayer:_tick];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    self.layer.cornerRadius = side / 2;
    CGFloat unit = side / 22.0;
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(6.5 * unit, 11.2 * unit)];
    [path addLineToPoint:CGPointMake(9.7 * unit, 14.4 * unit)];
    [path addLineToPoint:CGPointMake(15.5 * unit, 8.0 * unit)];
    _tick.frame = self.bounds;
    _tick.lineWidth = MAX(2, 2.2 * unit);
    _tick.path = path.CGPath;
}

- (void)drawTickAnimated:(BOOL)animated
{
    [_tick removeAnimationForKey:@"wqm.tick"];
    if (!animated || WQMTheme.shouldReduceMotion) return;
    CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    draw.fromValue = @0;
    draw.toValue = @1;
    draw.duration = 0.4;
    draw.beginTime = CACurrentMediaTime() + 0.05;
    draw.fillMode = kCAFillModeBackwards;
    draw.timingFunction = WQMMotionEaseOutFunction();
    [_tick addAnimation:draw forKey:@"wqm.tick"];
}

@end

#pragma mark - Tile

/// One app in the grid: icon on a disc, name, size and a round check.
@interface WQMBatchTile : UIControl
@property (nonatomic, copy, nullable) NSString *appKey;
@property (nonatomic, readonly) BOOL checked;
@property (nonatomic, readonly) BOOL available;
- (void)configureWithApp:(nullable WQMAppModel *)app checked:(BOOL)checked available:(BOOL)available;
- (void)setChecked:(BOOL)checked animated:(BOOL)animated;
/// The icon came in: replace the skeleton (or keep the final letter tile).
- (void)refreshIcon;
@end

@implementation WQMBatchTile {
    WQMBackupIconDisc *_disc;
    NSString *_displayName;
    UILabel *_nameLabel;
    UILabel *_sizeLabel;
    UIView *_checkRing;
    UIImageView *_checkMark;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 22;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.isAccessibilityElement = YES;

        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:32];
        _nameLabel = WQMMakeLabel(WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 20), UIColor.labelColor, 1);
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sizeLabel = WQMMakeLabel(WQMScaledFont(11, UIFontWeightRegular, UIFontTextStyleCaption2, 18), UIColor.secondaryLabelColor, 1);
        _sizeLabel.textAlignment = NSTextAlignmentCenter;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, _nameLabel, _sizeLabel]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 7;
        [stack setCustomSpacing:2 afterView:_nameLabel];
        stack.userInteractionEnabled = NO;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];

        _checkRing = [UIView new];
        _checkRing.userInteractionEnabled = NO;
        _checkRing.layer.cornerRadius = 11;
        _checkRing.translatesAutoresizingMaskIntoConstraints = NO;
        _checkMark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold]]];
        _checkMark.tintColor = UIColor.whiteColor;
        _checkMark.contentMode = UIViewContentModeCenter;
        _checkMark.translatesAutoresizingMaskIntoConstraints = NO;
        [_checkRing addSubview:_checkMark];
        [self addSubview:_checkRing];

        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:6],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-6],
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_nameLabel.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor constant:-12],
            [_checkRing.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
            [_checkRing.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_checkRing.widthAnchor constraintEqualToConstant:22],
            [_checkRing.heightAnchor constraintEqualToConstant:22],
            [_checkMark.centerXAnchor constraintEqualToAnchor:_checkRing.centerXAnchor],
            [_checkMark.centerYAnchor constraintEqualToAnchor:_checkRing.centerYAnchor],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMBatchTile *tile, __unused UITraitCollection *previous) { [tile updateColors]; }];
    }
    return self;
}

- (void)refreshIcon
{
    if (!self.appKey.length) return;
    [_disc showIconForBundleIdentifier:self.appKey displayName:_displayName animated:YES];
}

- (void)configureWithApp:(WQMAppModel *)app checked:(BOOL)checked available:(BOOL)available
{
    self.transform = CGAffineTransformIdentity;
    [self.layer removeAllAnimations];
    self.appKey = app.bundleIdentifier;
    self.hidden = NO;
    if (!app) {
        // An empty slot at the end of the last row keeps the columns even.
        self.alpha = 0;
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        return;
    }
    _available = available;
    self.alpha = available ? 1 : 0.4;
    self.userInteractionEnabled = available;
    self.isAccessibilityElement = YES;
    _displayName = [app.displayName copy];
    // The grid asks for its own icons: apps never shown on the Apps tab had none
    // cached and stayed letter tiles. Loading shows a skeleton; the icon pops in.
    [_disc showIconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName animated:NO];
    [WQMAppIconService requestIconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    _nameLabel.text = app.displayName;
    _sizeLabel.text = !WQMBatchAppAvailable(app) ? WQML(@"BATCH_RESTRICTED", @"受限")
        : (app.sizeKnown ? WQMFormatBytes(app.dataSize) : (app.formattedSize ?: @"—"));
    self.accessibilityIdentifier = [NSString stringWithFormat:@"backup.queue.app.%@", app.bundleIdentifier ?: @""];
    [self setChecked:checked animated:NO];
}

- (void)setChecked:(BOOL)checked animated:(BOOL)animated
{
    _checked = checked;
    [self updateColors];
    BOOL motion = animated && !WQMTheme.shouldReduceMotion && self.window;
    if (checked) {
        _checkMark.alpha = 1;
        if (motion) {
            _checkMark.transform = CGAffineTransformMakeScale(0.01, 0.01);
            [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0
                                options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                             animations:^{ self->_checkMark.transform = CGAffineTransformIdentity; } completion:nil];
        } else {
            _checkMark.transform = CGAffineTransformIdentity;
        }
    } else if (motion) {
        [UIView animateWithDuration:0.15 animations:^{ self->_checkMark.alpha = 0; }];
    } else {
        _checkMark.alpha = 0;
    }
    if (!self.isAccessibilityElement) return;
    self.accessibilityLabel = _nameLabel.text;
    if (!_available) {
        self.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitNotEnabled;
        self.accessibilityValue = WQML(@"BATCH_RESTRICTED", @"受限");
    } else {
        self.accessibilityTraits = checked ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
        self.accessibilityValue = [NSString stringWithFormat:@"%@，%@",
            checked ? WQML(@"BATCH_SELECTED_A11Y", @"已选择") : WQML(@"BATCH_UNSELECTED_A11Y", @"未选择"),
            _sizeLabel.text ?: @""];
    }
}

- (void)updateColors
{
    UITraitCollection *traits = self.traitCollection;
    CGColorRef accent = [WQMTheme.accentColor resolvedColorWithTraitCollection:traits].CGColor;
    self.backgroundColor = _checked ? WQMTheme.heroCardColor : WQMSoftFillColor();
    self.layer.borderWidth = _checked ? 2 : 0;
    self.layer.borderColor = accent;
    _checkRing.backgroundColor = _checked ? WQMTheme.accentColor : UIColor.clearColor;
    _checkRing.layer.borderWidth = _checked ? 0 : 1.5;
    _checkRing.layer.borderColor = [UIColor.tertiaryLabelColor resolvedColorWithTraitCollection:traits].CGColor;
    _checkMark.tintColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.016 green:0.078 blue:0.047 alpha:1]
                                                               : UIColor.whiteColor;
    }];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    if (_available) WQMMotionPress(self, highlighted);
}

@end

#pragma mark - Grid row

/// Three tiles side by side.
@interface WQMBatchGridCell : UITableViewCell
@property (nonatomic, copy, readonly) NSArray<WQMBatchTile *> *tiles;
@property (nonatomic, copy, nullable) void (^tileTapped)(WQMBatchTile *tile);
@end

@implementation WQMBatchGridCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        NSMutableArray<WQMBatchTile *> *tiles = [NSMutableArray new];
        for (NSUInteger index = 0; index < 3; index++) {
            WQMBatchTile *tile = [WQMBatchTile new];
            [tile addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
            [tiles addObject:tile];
        }
        _tiles = tiles;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:tiles];
        row.distribution = UIStackViewDistributionFillEqually;
        row.alignment = UIStackViewAlignmentFill;
        row.spacing = 10;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        ]];
        self.accessibilityElements = tiles;
    }
    return self;
}

- (void)tapped:(WQMBatchTile *)tile
{
    if (self.tileTapped) self.tileTapped(tile);
}

@end

#pragma mark - Queue row

/// One job of the round: icon, name, state and the last message.
@interface WQMBatchJobCell : UITableViewCell
- (void)configureWithJob:(WQMBackupJob *)job animated:(BOOL)animated;
@end

@implementation WQMBatchJobCell {
    WQMBackupIconDisc *_disc;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    WQMBatchTickView *_tick;
    UIImageView *_mark;
    UIActivityIndicatorView *_spinner;
    UIStackView *_row;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:34 iconSide:26];
        _disc.backgroundColor = WQMSoftFillColor();
        _nameLabel = WQMMakeLabel(WQMScaledFont(14.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor, 1);
        _detailLabel = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 2);
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;

        UIView *badge = [UIView new];
        badge.translatesAutoresizingMaskIntoConstraints = NO;
        _tick = [WQMBatchTickView new];
        _mark = [UIImageView new];
        _mark.contentMode = UIViewContentModeCenter;
        _mark.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        for (UIView *view in @[_tick, _mark, _spinner]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [badge addSubview:view];
            [NSLayoutConstraint activateConstraints:@[
                [view.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
                [view.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
            ]];
        }
        [NSLayoutConstraint activateConstraints:@[
            [badge.widthAnchor constraintEqualToConstant:26],
            [badge.heightAnchor constraintEqualToConstant:26],
            [_tick.widthAnchor constraintEqualToConstant:22],
            [_tick.heightAnchor constraintEqualToConstant:22],
        ]];

        _row = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, texts, badge]];
        _row.spacing = 12;
        _row.alignment = UIStackViewAlignmentCenter;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_row];
        UIView *rule = [UIView new];
        rule.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithWhite:1 alpha:0.12]
                                                                         : [UIColor colorWithWhite:0 alpha:0.08];
        }];
        rule.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:rule];
        [NSLayoutConstraint activateConstraints:@[
            [_row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:9],
            [_row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-9],
            [_row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [_row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [rule.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [rule.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [rule.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
            [rule.heightAnchor constraintEqualToConstant:1],
        ]];
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)configureWithJob:(WQMBackupJob *)job animated:(BOOL)animated
{
    [_disc setBundleIdentifier:job.app.bundleIdentifier displayName:job.app.displayName];
    _nameLabel.text = job.app.displayName;
    NSString *state = WQMBatchStatusName(job.status);
    _detailLabel.text = job.message.length ? [NSString stringWithFormat:@"%@ · %@", state, job.message] : state;
    _detailLabel.textColor = job.status == WQMBackupJobFailed ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
    _row.alpha = job.status == WQMBackupJobPending ? 0.45 : 1;

    _tick.hidden = job.status != WQMBackupJobSucceeded;
    _mark.hidden = YES;
    if (job.status == WQMBackupJobRunning) {
        [_spinner startAnimating];
    } else {
        [_spinner stopAnimating];
    }
    if (job.status == WQMBackupJobSucceeded) {
        [_tick drawTickAnimated:animated];
        if (animated && !WQMTheme.shouldReduceMotion) WQMMotionPopIn(_tick, 0.6, 0);
    } else if (job.status == WQMBackupJobFailed) {
        _mark.hidden = NO;
        _mark.image = [UIImage systemImageNamed:@"exclamationmark.circle.fill"];
        _mark.tintColor = UIColor.systemRedColor;
    } else if (job.status == WQMBackupJobCancelled || job.status == WQMBackupJobInterrupted) {
        _mark.hidden = NO;
        _mark.image = [UIImage systemImageNamed:@"minus.circle.fill"];
        _mark.tintColor = UIColor.tertiaryLabelColor;
    }
    self.accessibilityLabel = job.app.displayName;
    self.accessibilityValue = _detailLabel.text;
}

@end

#pragma mark - Progress ring

/// The ring of the running card, with the current app (or a tick) in its middle.
@interface WQMBatchRingView : UIView
@property (nonatomic, strong, readonly) WQMBatchTickView *doneBadge;
- (void)setProgress:(CGFloat)progress animated:(BOOL)animated;
- (void)showApp:(WQMAppModel *)app;
- (void)showDone;
@end

@implementation WQMBatchRingView {
    CAShapeLayer *_track;
    CAShapeLayer *_fill;
    WQMBackupIconDisc *_disc;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        _track = [CAShapeLayer layer];
        _fill = [CAShapeLayer layer];
        for (CAShapeLayer *layer in @[_track, _fill]) {
            layer.fillColor = UIColor.clearColor.CGColor;
            layer.lineWidth = 7;
            layer.lineCap = kCALineCapRound;
            [self.layer addSublayer:layer];
        }
        _fill.strokeEnd = 0;
        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:46 iconSide:34];
        _disc.backgroundColor = UIColor.clearColor;
        _doneBadge = [WQMBatchTickView new];
        _doneBadge.translatesAutoresizingMaskIntoConstraints = NO;
        _doneBadge.hidden = YES;
        [self addSubview:_disc];
        [self addSubview:_doneBadge];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:78],
            [self.heightAnchor constraintEqualToConstant:78],
            [_disc.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_disc.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_doneBadge.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_doneBadge.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_doneBadge.widthAnchor constraintEqualToConstant:44],
            [_doneBadge.heightAnchor constraintEqualToConstant:44],
        ]];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMBatchRingView *view, __unused UITraitCollection *previous) { [view updateColors]; }];
        [self updateColors];
    }
    return self;
}

- (void)updateColors
{
    _track.strokeColor = [WQMBatchTrackColor() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    _fill.strokeColor = [WQMTheme.accentColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGPoint center = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:center radius:33 startAngle:-M_PI_2
                                                      endAngle:-M_PI_2 + 2 * M_PI clockwise:YES];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _track.frame = bounds;
    _fill.frame = bounds;
    _track.path = circle.CGPath;
    _fill.path = circle.CGPath;
    [CATransaction commit];
}

- (void)setProgress:(CGFloat)progress animated:(BOOL)animated
{
    progress = MIN(MAX(progress, 0), 1);
    [CATransaction begin];
    if (!animated || WQMTheme.shouldReduceMotion) {
        [CATransaction setDisableActions:YES];
    } else {
        [CATransaction setAnimationDuration:0.4];
        [CATransaction setAnimationTimingFunction:WQMMotionEaseOutFunction()];
    }
    _fill.strokeEnd = progress;
    [CATransaction commit];
}

- (void)showApp:(WQMAppModel *)app
{
    _doneBadge.hidden = YES;
    _disc.hidden = NO;
    [_disc setBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
}

- (void)showDone
{
    _disc.hidden = YES;
    _doneBadge.hidden = NO;
}

@end

#pragma mark - Controller

@implementation WQMBackupQueueViewController {
    NSArray<WQMAppModel *> *_apps;
    /// The apps in grid order: those that can be backed up first.
    NSArray<WQMAppModel *> *_gridApps;
    NSMutableSet<NSString *> *_selected;
    WQMBackupQueue *_queue;
    BOOL _previousIdleTimerDisabled;
    UIBackgroundTaskIdentifier _backgroundTask;
    BOOL _ownsOperation;

    /// The page shows the round's progress instead of the grid.
    BOOL _showingRun;
    /// Which of the two the table was last loaded for.
    BOOL _renderedRun;
    /// The tiles are flying off: the run view waits for them.
    BOOL _launching;
    BOOL _wasRunning;
    /// Status each queue row was last drawn with, to draw a tick only when a job just finished.
    NSMutableDictionary<NSNumber *, NSNumber *> *_drawnStatus;
    NSInteger _ringJob;

    UIStackView *_selectHeader;
    UILabel *_summaryLabel;
    UILabel *_restrictedLabel;
    UIView *_resumeNotice;
    UILabel *_resumeLabel;
    UIView *_retryNotice;
    UILabel *_retryLabel;

    UIStackView *_runHeader;
    WQMHeroCardView *_runCard;
    WQMBatchRingView *_ring;
    UILabel *_runTitle;
    UILabel *_runDetail;
    UIStackView *_steps;
    UIButton *_finishButton;
    UILabel *_queueProgress;

    UIVisualEffectView *_dock;
    NSLayoutConstraint *_dockBottom;
    WQMSlidingSegmentView *_scopeControl;
    UIButton *_startButton;
    NSString *_barTitle;
}

- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _apps = apps; _backgroundTask = UIBackgroundTaskInvalid;
        _selected = [NSMutableSet new];
        _drawnStatus = [NSMutableDictionary new];
        _ringJob = -1;
        [self rebuildGridApps];
        __weak typeof(self) weakQueueOwner = self;
        _queue = [[WQMBackupQueue alloc] initWithExecutor:^(WQMAppModel *app, NSInteger scope, void (^progress)(NSString *), void (^completion)(BOOL, NSString *)) {
            // The whole batch encrypted or not, as chosen when it started (§5.3).
            WQMBackupService *service = [WQMBackupService new];
            __strong typeof(weakQueueOwner) owner = weakQueueOwner;
            service.encrypt = owner ? owner->_queue.encrypt : NO;
            [service backupApp:app scope:scope reason:@"" progress:progress completion:^(WQMBackupRecord *backup, NSError *error) { completion(backup != nil, error.localizedDescription ?: WQML(@"BACKUP_COMPLETE_TITLE", @"备份完成")); }];
        } storagePath:[[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"WQManager"] stringByAppendingPathComponent:@"BackupQueue.plist"]];
        [_queue resolveApps:apps];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(enteredBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(enteredForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
        __weak typeof(self) weakSelf = self;
        _queue.didChange = ^{ [weakSelf updateQueue]; };
        _queue.didFinish = ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (self->_ownsOperation) {
                UIApplication.sharedApplication.idleTimerDisabled = self->_previousIdleTimerDisabled;
                self->_ownsOperation = NO; [WQMLongOperationBanner.shared hide];
            }
            // The batch's one verification ends with it.
            [WQMKeyAuthenticator endOperation];
            [self endBackgroundTask];
            if (self->_queue.persistenceError) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BATCH_SAVE_FAILED", @"任务记录保存失败") message:self->_queue.persistenceError];
            [self updateQueue];
        };
    }
    return self;
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (void)endBackgroundTask
{
    if (_backgroundTask != UIBackgroundTaskInvalid) { [UIApplication.sharedApplication endBackgroundTask:_backgroundTask]; _backgroundTask = UIBackgroundTaskInvalid; }
}

- (void)enteredBackground
{
    if (!_queue.running) return;
    _queue.suspended = YES;
    __weak typeof(self) weakSelf = self;
    _backgroundTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"WQMBackupQueue" expirationHandler:^{ [weakSelf endBackgroundTask]; }];
    [self updateQueue];
}

- (void)enteredForeground
{
    [self endBackgroundTask];
    // Leaving the foreground ended the batch's verification: an encrypted batch asks again
    // before it goes on, and stops what is left when the owner does not confirm.
    if (_queue.running && _queue.encrypt && WQMKeyStore.verificationEnabled && !WQMKeyAuthenticator.operationActive) {
        __weak typeof(self) weakSelf = self;
        [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_BATCH_CONTINUE", @"继续加密的批量备份")
                                           completion:^(BOOL allowed, NSError *error) {
            typeof(self) self = weakSelf;
            if (!self) return;
            if (allowed) {
                self->_queue.suspended = NO;
            } else {
                [self->_queue stopRemaining];
                self->_queue.suspended = NO;
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证")
                                                 message:WQML(@"BATCH_VERIFY_STOPPED", @"没有验证，剩下的 App 没有继续备份。可以稍后点「继续」。")];
            }
            [self updateQueue];
        }];
        [self updateQueue];
        return;
    }
    _queue.suspended = NO;
    [self updateQueue];
}

- (void)rebuildGridApps
{
    NSMutableArray<WQMAppModel *> *open = [NSMutableArray new], *closed = [NSMutableArray new];
    for (WQMAppModel *app in _apps) [(WQMBatchAppAvailable(app) ? open : closed) addObject:app];
    _gridApps = [open arrayByAddingObjectsFromArray:closed];
}

- (void)updateApps:(NSArray<WQMAppModel *> *)apps
{
    if (_queue.running) return;
    _apps = apps;
    [_queue resolveApps:apps];
    NSMutableSet *available = [NSMutableSet new];
    for (WQMAppModel *app in apps) if (WQMBatchAppAvailable(app)) [available addObject:app.bundleIdentifier];
    [_selected intersectSet:available];
    [self rebuildGridApps];
    if (self.isViewLoaded) {
        [self updateSelectHeader];
        [self updateNavigationItem];
        [self updateStartButton];
        if (!_showingRun) [self.tableView reloadData];
    }
}

#pragma mark View

/// Only the tiles on screen that show this app change; the grid is not reloaded.
- (void)iconDidResolve:(NSNotification *)notification
{
    NSString *bundleIdentifier = notification.userInfo[WQMAppIconBundleIdentifierKey];
    if (!bundleIdentifier.length || !self.isViewLoaded || _showingRun) return;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        if (![cell isKindOfClass:WQMBatchGridCell.class]) continue;
        for (WQMBatchTile *tile in ((WQMBatchGridCell *)cell).tiles) {
            if ([tile.appKey isEqualToString:bundleIdentifier]) [tile refreshIcon];
        }
    }
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(iconDidResolve:)
                                               name:WQMAppIconDidResolveNotification object:nil];
    self.title = WQML(@"BATCH_BACKUP", @"批量备份");
    WQMInstallLeadingTitle(self);
    self.view.tintColor = WQMTheme.accentColor;
    UITableView *table = self.tableView;
    table.backgroundColor = UIColor.systemBackgroundColor;
    table.separatorStyle = UITableViewCellSeparatorStyleNone;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 130;
    table.sectionHeaderTopPadding = 0;
    table.accessibilityIdentifier = @"backup.queue.table";
    [table registerClass:WQMBatchGridCell.class forCellReuseIdentifier:@"grid"];
    [table registerClass:WQMBatchJobCell.class forCellReuseIdentifier:@"job"];

    [self buildSelectHeader];
    [self buildRunHeader];
    [self buildDock];

    _showingRun = _queue.running;
    _wasRunning = _queue.running;
    [self updateQueue];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    [self refitHeader];
    _dockBottom.constant = -(self.tableView.safeAreaInsets.bottom + 10);
    [self.tableView bringSubviewToFront:_dock];
    [self updateInsets];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    [scrollView bringSubviewToFront:_dock];
}

/// The header is a stack sized by hand: tables do not size their headers themselves.
- (void)refitHeader
{
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    if (!header || width <= 0) return;
    CGSize size = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                       withHorizontalFittingPriority:UILayoutPriorityRequired
                             verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = ceil(size.height);
    if (fabs(header.frame.size.width - width) > 0.5 || fabs(header.frame.size.height - height) > 0.5) {
        header.frame = CGRectMake(0, 0, width, height);
        self.tableView.tableHeaderView = header;
    }
}

- (void)updateInsets
{
    CGFloat bottom = _dock.hidden ? 24 : CGRectGetHeight(_dock.bounds) + 24;
    UIEdgeInsets insets = self.tableView.contentInset;
    if (fabs(insets.bottom - bottom) < 0.5) return;
    insets.bottom = bottom;
    self.tableView.contentInset = insets;
    UIEdgeInsets indicators = self.tableView.verticalScrollIndicatorInsets;
    indicators.bottom = bottom;
    self.tableView.verticalScrollIndicatorInsets = indicators;
}

#pragma mark Selection header

- (UIView *)noticeWithLabel:(UILabel *__strong *)labelOut button:(NSString *)title action:(SEL)action identifier:(NSString *)identifier
{
    UIView *notice = [UIView new];
    notice.backgroundColor = WQMSoftFillColor();
    notice.layer.cornerRadius = 20;
    notice.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *label = WQMMakeLabel(WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24), UIColor.labelColor, 0);
    UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseBackgroundColor = WQMTheme.accentColor;
    config.baseForegroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.016 green:0.078 blue:0.047 alpha:1]
                                                               : UIColor.whiteColor;
    }];
    config.title = title;
    config.contentInsets = NSDirectionalEdgeInsetsMake(7, 14, 7, 14);
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    button.accessibilityIdentifier = identifier;
    [button addTarget:self action:action forControlEvents:UIControlEventPrimaryActionTriggered];
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, button]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [notice addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:notice.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:notice.bottomAnchor constant:-8],
        [row.leadingAnchor constraintEqualToAnchor:notice.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:notice.trailingAnchor constant:-8],
    ]];
    if (labelOut) *labelOut = label;
    return notice;
}

- (void)buildSelectHeader
{
    UILabel *resumeLabel = nil, *retryLabel = nil;
    _resumeNotice = [self noticeWithLabel:&resumeLabel button:WQML(@"BATCH_RESUME_SHORT", @"继续")
                                   action:@selector(resumeTapped) identifier:@"backup.queue.resume"];
    _resumeLabel = resumeLabel;
    _retryNotice = [self noticeWithLabel:&retryLabel button:WQML(@"BATCH_RETRY_SHORT", @"重试")
                                  action:@selector(retryTapped) identifier:@"backup.queue.retry"];
    _retryLabel = retryLabel;

    _summaryLabel = WQMMakeLabel(WQMScaledFont(13.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24), UIColor.secondaryLabelColor, 0);
    _summaryLabel.accessibilityIdentifier = @"backup.queue.summary";
    _restrictedLabel = WQMMakeLabel(WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.tertiaryLabelColor, 0);
    _restrictedLabel.text = WQML(@"BATCH_RESTRICTED_HINT", @"受限的 App 不能选");
    _restrictedLabel.textAlignment = NSTextAlignmentRight;
    [_summaryLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:@[_summaryLabel, _restrictedLabel]];
    summary.spacing = 8;
    summary.alignment = UIStackViewAlignmentFirstBaseline;
    summary.layoutMarginsRelativeArrangement = YES;
    summary.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 4, 0, 4);

    _selectHeader = [[UIStackView alloc] initWithArrangedSubviews:@[_resumeNotice, _retryNotice, summary]];
    _selectHeader.axis = UILayoutConstraintAxisVertical;
    _selectHeader.spacing = 8;
    [_selectHeader setCustomSpacing:14 afterView:_retryNotice];
    _selectHeader.layoutMarginsRelativeArrangement = YES;
    _selectHeader.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(4, 16, 12, 16);
    _selectHeader.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 40);
}

- (void)updateSelectHeader
{
    if (!_selectHeader) return;
    unsigned long long bytes = 0;
    NSUInteger count = 0;
    for (WQMAppModel *app in _apps) {
        if (![_selected containsObject:app.bundleIdentifier]) continue;
        count++;
        if (app.sizeKnown) bytes += app.dataSize;
    }
    if (count) {
        NSString *countText = [NSString stringWithFormat:@"%lu", (unsigned long)count];
        NSString *sizeText = WQMFormatBytes(bytes);
        NSString *text = [NSString stringWithFormat:WQML(@"BATCH_SUMMARY_SELECTED", @"已选 %@ 个 · 约 %@"), countText, sizeText];
        NSMutableAttributedString *attributed = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: _summaryLabel.font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
        UIFont *bold = WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleFootnote, 24);
        NSRange first = [text rangeOfString:countText];
        if (first.location != NSNotFound) [attributed addAttributes:@{NSFontAttributeName: bold, NSForegroundColorAttributeName: UIColor.labelColor} range:first];
        NSRange second = [text rangeOfString:sizeText options:NSBackwardsSearch];
        if (second.location != NSNotFound) [attributed addAttributes:@{NSFontAttributeName: bold, NSForegroundColorAttributeName: UIColor.labelColor} range:second];
        _summaryLabel.attributedText = attributed;
    } else {
        _summaryLabel.attributedText = nil;
        _summaryLabel.text = WQML(@"BATCH_SUMMARY_NONE", @"点选要备份的 App");
    }

    BOOL restricted = NO;
    for (WQMAppModel *app in _apps) if (!WQMBatchAppAvailable(app)) { restricted = YES; break; }
    _restrictedLabel.hidden = !restricted;

    NSUInteger remaining = 0, failed = 0;
    for (WQMBackupJob *job in _queue.jobs) {
        if (job.status == WQMBackupJobPending || job.status == WQMBackupJobInterrupted) remaining++;
        if (job.status == WQMBackupJobFailed) failed++;
    }
    BOOL idle = !_queue.running;
    BOOL showResume = idle && remaining > 0, showRetry = idle && failed > 0;
    _resumeLabel.text = [NSString stringWithFormat:WQML(@"BATCH_RESUME_NOTICE", @"上次还有 %lu 个没做完"), (unsigned long)remaining];
    _retryLabel.text = [NSString stringWithFormat:WQML(@"BATCH_FAILED_NOTICE", @"%lu 个失败"), (unsigned long)failed];
    BOOL changed = _resumeNotice.hidden == showResume || _retryNotice.hidden == showRetry;
    _resumeNotice.hidden = !showResume;
    _retryNotice.hidden = !showRetry;
    if (changed && self.tableView.tableHeaderView == _selectHeader) [self.view setNeedsLayout];
}

#pragma mark Run header

- (void)buildRunHeader
{
    _runCard = [WQMHeroCardView new];
    _runCard.layer.cornerRadius = 24;
    _ring = [WQMBatchRingView new];
    _runTitle = WQMMakeLabel(WQMScaledFont(18, UIFontWeightBold, UIFontTextStyleTitle3, 30), UIColor.labelColor, 2);
    _runTitle.accessibilityIdentifier = @"backup.queue.current";
    _runDetail = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 3);
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_runTitle, _runDetail]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    UIStackView *cardRow = [[UIStackView alloc] initWithArrangedSubviews:@[_ring, texts]];
    cardRow.spacing = 16;
    cardRow.alignment = UIStackViewAlignmentCenter;
    cardRow.translatesAutoresizingMaskIntoConstraints = NO;
    [_runCard addSubview:cardRow];
    [NSLayoutConstraint activateConstraints:@[
        [cardRow.topAnchor constraintEqualToAnchor:_runCard.topAnchor constant:16],
        [cardRow.bottomAnchor constraintEqualToAnchor:_runCard.bottomAnchor constant:-16],
        [cardRow.leadingAnchor constraintEqualToAnchor:_runCard.leadingAnchor constant:16],
        [cardRow.trailingAnchor constraintEqualToAnchor:_runCard.trailingAnchor constant:-16],
    ]];

    _steps = [UIStackView new];
    _steps.distribution = UIStackViewDistributionFillEqually;
    _steps.spacing = 3;
    [_steps.heightAnchor constraintEqualToConstant:6].active = YES;
    _steps.isAccessibilityElement = NO;

    UIButtonConfiguration *finish = [UIButtonConfiguration filledButtonConfiguration];
    finish.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    finish.baseBackgroundColor = WQMSoftFillColor();
    finish.baseForegroundColor = UIColor.labelColor;
    finish.title = WQML(@"BATCH_FINISH", @"完成");
    finish.contentInsets = NSDirectionalEdgeInsetsMake(12, 20, 12, 20);
    finish.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 28);
        return attributes;
    };
    _finishButton = [UIButton buttonWithConfiguration:finish primaryAction:nil];
    _finishButton.accessibilityIdentifier = @"backup.queue.finish";
    [_finishButton addTarget:self action:@selector(finishRun) forControlEvents:UIControlEventPrimaryActionTriggered];
    _finishButton.hidden = YES;

    UILabel *queueTitle = WQMMakeLabel(WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34), UIColor.labelColor, 1);
    queueTitle.text = WQML(@"BATCH_QUEUE", @"队列");
    queueTitle.accessibilityTraits = UIAccessibilityTraitHeader;
    _queueProgress = WQMMakeLabel(WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.secondaryLabelColor, 1);
    [_queueProgress setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *queueRow = [[UIStackView alloc] initWithArrangedSubviews:@[queueTitle, _queueProgress]];
    queueRow.alignment = UIStackViewAlignmentFirstBaseline;
    queueRow.layoutMarginsRelativeArrangement = YES;
    queueRow.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(8, 4, 0, 4);

    _runHeader = [[UIStackView alloc] initWithArrangedSubviews:@[_runCard, _steps, _finishButton, queueRow]];
    _runHeader.axis = UILayoutConstraintAxisVertical;
    _runHeader.spacing = 14;
    _runHeader.layoutMarginsRelativeArrangement = YES;
    _runHeader.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(4, 16, 2, 16);
    _runHeader.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 200);
}

- (void)updateRunHeader
{
    NSArray<WQMBackupJob *> *jobs = _queue.jobs;
    NSUInteger total = jobs.count, done = 0, failed = 0;
    NSInteger currentIndex = -1;
    for (NSUInteger index = 0; index < total; index++) {
        WQMBackupJob *job = jobs[index];
        if (WQMBatchJobFinished(job)) done++;
        if (job.status == WQMBackupJobFailed) failed++;
        if (job.status == WQMBackupJobRunning) currentIndex = (NSInteger)index;
    }

    // The step bar: one segment per job, the current one breathing.
    if (_steps.arrangedSubviews.count != total) {
        for (UIView *view in _steps.arrangedSubviews.copy) [view removeFromSuperview];
        for (NSUInteger index = 0; index < total; index++) {
            UIView *segment = [UIView new];
            segment.layer.cornerRadius = 3;
            segment.layer.cornerCurve = kCACornerCurveContinuous;
            [_steps addArrangedSubview:segment];
        }
    }
    for (NSUInteger index = 0; index < total; index++) {
        UIView *segment = _steps.arrangedSubviews[index];
        WQMBackupJobStatus status = jobs[index].status;
        UIColor *color = status == WQMBackupJobSucceeded || status == WQMBackupJobRunning ? WQMTheme.accentColor
            : status == WQMBackupJobFailed ? UIColor.systemRedColor
            : status == WQMBackupJobCancelled || status == WQMBackupJobInterrupted ? UIColor.tertiaryLabelColor
            : WQMBatchTrackColor();
        segment.backgroundColor = color;
        BOOL breathing = status == WQMBackupJobRunning && !WQMTheme.shouldReduceMotion;
        if (breathing && ![segment.layer animationForKey:@"wqm.breathe"]) {
            CABasicAnimation *breathe = [CABasicAnimation animationWithKeyPath:@"opacity"];
            breathe.fromValue = @0.45;
            breathe.toValue = @1;
            breathe.duration = 1.0;
            breathe.autoreverses = YES;
            breathe.repeatCount = HUGE_VALF;
            breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [segment.layer addAnimation:breathe forKey:@"wqm.breathe"];
        } else if (!breathing) {
            [segment.layer removeAnimationForKey:@"wqm.breathe"];
        }
    }
    _queueProgress.text = [NSString stringWithFormat:WQML(@"BATCH_QUEUE_PROGRESS", @"%lu/%lu 完成"),
                           (unsigned long)done, (unsigned long)total];

    double overall = total ? (double)done / (double)total : 0;
    BOOL finished = !_queue.running;
    if (currentIndex >= 0) {
        WQMBackupJob *job = jobs[(NSUInteger)currentIndex];
        NSNumber *percent = WQMBatchPercentInMessage(job.message);
        if (currentIndex != _ringJob) {
            [_ring showApp:job.app];
            // A new app starts its own ring from empty when the service reports percentages.
            if (percent) [_ring setProgress:0 animated:NO];
            _ringJob = currentIndex;
        }
        [_ring setProgress:percent ? percent.doubleValue : overall animated:YES];
        _runTitle.text = job.app.displayName;
        _runDetail.text = job.message.length ? job.message
            : [NSString stringWithFormat:@"%@ · %@", WQML(@"BATCH_RUNNING", @"进行中"),
               [NSString stringWithFormat:WQML(@"BATCH_QUEUE_PROGRESS", @"%lu/%lu 完成"), (unsigned long)done, (unsigned long)total]];
    } else if (finished) {
        [_ring showDone];
        [_ring setProgress:1 animated:YES];
        _ringJob = -1;
        _runTitle.text = failed
            ? [NSString stringWithFormat:WQML(@"BATCH_DONE_WITH_FAILURES", @"完成 · %lu 个失败"), (unsigned long)failed]
            : WQML(@"BATCH_ALL_DONE", @"全部完成");
        NSString *scope = [WQMBackupScopeDescriptor descriptorForScope:(WQMBackupScope)_queue.scope].title ?: @"";
        _runDetail.text = [NSString stringWithFormat:WQML(@"BATCH_DONE_SUMMARY", @"%lu 个 App · %@"), (unsigned long)total, scope];
    } else {
        // Running, but between jobs: held back while the app is in the background.
        [_ring setProgress:overall animated:YES];
        _runTitle.text = WQML(@"BATCH_BACKUP", @"批量备份");
        _runDetail.text = _queue.suspended ? WQML(@"BATCH_PAUSED", @"已暂停 · 回到前台后继续")
                                           : WQML(@"PREPARING", @"准备中…");
    }
    _runCard.isAccessibilityElement = YES;
    _runCard.accessibilityLabel = _runTitle.text;
    _runCard.accessibilityValue = [NSString stringWithFormat:@"%@，%@", _runDetail.text ?: @"", _queueProgress.text];
    if (_finishButton.hidden == finished) {
        _finishButton.hidden = !finished;
        [self.view setNeedsLayout];
    }
}

#pragma mark Dock

- (void)buildDock
{
    _dock = [[UIVisualEffectView alloc] initWithEffect:[UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular]];
    _dock.layer.cornerRadius = 28;
    _dock.layer.cornerCurve = kCACornerCurveContinuous;
    _dock.clipsToBounds = YES;
    _dock.layer.zPosition = 1000;
    _dock.translatesAutoresizingMaskIntoConstraints = NO;

    _scopeControl = [[WQMSlidingSegmentView alloc] initWithTitles:@[
        WQML(@"BATCH_SCOPE_QUICK", @"快速"), WQML(@"BATCH_SCOPE_FULL", @"完整")]];
    _scopeControl.accessibilityIdentifier = @"backup.queue.scope";

    UIButtonConfiguration *start = [UIButtonConfiguration filledButtonConfiguration];
    start.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    start.baseBackgroundColor = WQMTheme.accentColor;
    start.baseForegroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.016 green:0.078 blue:0.047 alpha:1]
                                                               : UIColor.whiteColor;
    }];
    start.title = WQML(@"BATCH_START", @"开始");
    start.image = [UIImage systemImageNamed:@"play.fill"];
    start.imagePadding = 6;
    start.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleSmall];
    start.contentInsets = NSDirectionalEdgeInsetsMake(0, 20, 0, 22);
    start.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 26);
        return attributes;
    };
    _startButton = [UIButton buttonWithConfiguration:start primaryAction:nil];
    _startButton.accessibilityIdentifier = @"backup.queue.start";
    [_startButton addTarget:self action:@selector(startTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
    [_startButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_startButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_startButton.heightAnchor constraintGreaterThanOrEqualToConstant:46].active = YES;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_scopeControl, _startButton]];
    row.spacing = 8;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [_dock.contentView addSubview:row];

    UITableView *table = self.tableView;
    [table addSubview:_dock];
    UILayoutGuide *frame = table.frameLayoutGuide;
    _dockBottom = [_dock.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor constant:-10];
    NSLayoutConstraint *fill = [_dock.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-32];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:_dock.contentView.topAnchor constant:8],
        [row.bottomAnchor constraintEqualToAnchor:_dock.contentView.bottomAnchor constant:-8],
        [row.leadingAnchor constraintEqualToAnchor:_dock.contentView.leadingAnchor constant:8],
        [row.trailingAnchor constraintEqualToAnchor:_dock.contentView.trailingAnchor constant:-8],
        [_dock.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor],
        [_dock.widthAnchor constraintLessThanOrEqualToConstant:560],
        fill, _dockBottom,
    ]];
}

- (void)updateStartButton
{
    BOOL enabled = _selected.count > 0 && !_queue.running;
    _startButton.enabled = enabled;
    _startButton.alpha = enabled ? 1 : 0.35;
}

- (void)setDockShown:(BOOL)shown animated:(BOOL)animated
{
    if (!_dock) return;
    BOOL motion = animated && !WQMTheme.shouldReduceMotion && self.view.window;
    if (shown) {
        if (!_dock.hidden && CGAffineTransformIsIdentity(_dock.transform)) return;
        _dock.hidden = NO;
        if (motion) {
            _dock.transform = CGAffineTransformMakeTranslation(0, 40);
            _dock.alpha = 0;
            [UIView animateWithDuration:0.5 delay:0.1 usingSpringWithDamping:0.8 initialSpringVelocity:0
                                options:UIViewAnimationOptionAllowUserInteraction animations:^{
                self->_dock.transform = CGAffineTransformIdentity;
                self->_dock.alpha = 1;
            } completion:nil];
        } else {
            _dock.transform = CGAffineTransformIdentity;
            _dock.alpha = 1;
        }
    } else {
        if (_dock.hidden) return;
        if (motion) {
            [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
                self->_dock.transform = CGAffineTransformMakeTranslation(0, 40);
                self->_dock.alpha = 0;
            } completion:^(__unused BOOL finished) {
                if (self->_showingRun || self->_launching) self->_dock.hidden = YES;
            }];
        } else {
            _dock.hidden = YES;
        }
    }
    [self updateInsets];
}

#pragma mark State

- (void)updateQueue
{
    if (_queue.running) {
        NSUInteger finished = 0;
        NSString *current = @"";
        for (WQMBackupJob *job in _queue.jobs) {
            if (WQMBatchJobFinished(job)) finished++;
            if (job.status == WQMBackupJobRunning) current = [NSString stringWithFormat:@"%@ · %@", job.app.displayName, job.message];
        }
        [WQMLongOperationBanner.shared updateStatus:[NSString stringWithFormat:@"%lu/%lu · %@", (unsigned long)finished, (unsigned long)_queue.jobs.count, current]];
    }
    if (!self.isViewLoaded) return;

    // A round running when the page opens (or started elsewhere) shows its progress.
    if (_queue.running && !_showingRun && !_launching) _showingRun = YES;
    BOOL justFinished = _wasRunning && !_queue.running && _showingRun;
    _wasRunning = _queue.running;

    [self updateNavigationItem];
    [self updateStartButton];
    if (_launching) return;
    [self applyMode];
    if (justFinished) {
        if (!WQMTheme.shouldReduceMotion) WQMMotionPopIn(_ring.doneBadge, 0.5, 0);
        [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    }
}

- (void)applyMode
{
    UIView *header = _showingRun ? _runHeader : _selectHeader;
    if (_showingRun) [self updateRunHeader]; else [self updateSelectHeader];
    if (self.tableView.tableHeaderView != header) {
        header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, header.frame.size.height);
        self.tableView.tableHeaderView = header;
        [self refitHeader];
    }
    [self setDockShown:!_showingRun animated:YES];
    if (_renderedRun != _showingRun) {
        _renderedRun = _showingRun;
        [_drawnStatus removeAllObjects];
        [self.tableView reloadData];
        return;
    }
    if (!_showingRun) return;
    // While running, rows change in place so a tick being drawn is not cut short by a reload.
    if ((NSUInteger)[self.tableView numberOfRowsInSection:0] != _queue.jobs.count) {
        [_drawnStatus removeAllObjects];
        [self.tableView reloadData];
        return;
    }
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        WQMBatchJobCell *cell = (WQMBatchJobCell *)[self.tableView cellForRowAtIndexPath:path];
        if ([cell isKindOfClass:WQMBatchJobCell.class]) [self configureJobCell:cell row:path.row];
    }
}

- (void)updateNavigationItem
{
    NSString *title = nil;
    BOOL danger = NO, enabled = YES;
    if (_queue.running) {
        title = WQML(@"BATCH_STOP_REMAINING", @"停止剩余");
        danger = YES;
    } else if (!_showingRun) {
        NSUInteger available = 0, chosen = 0;
        for (WQMAppModel *app in _apps) {
            if (!WQMBatchAppAvailable(app)) continue;
            available++;
            if ([_selected containsObject:app.bundleIdentifier]) chosen++;
        }
        BOOL all = available > 0 && chosen == available;
        title = all ? WQML(@"BATCH_DESELECT", @"取消全选") : WQML(@"BATCH_SELECT_ALL_SHORT", @"全选");
        enabled = available > 0;
    }
    NSString *key = title ? [NSString stringWithFormat:@"%@|%d|%d", title, danger, enabled] : nil;
    if ((key == nil && _barTitle == nil) || [key isEqualToString:_barTitle]) return;
    _barTitle = key;
    if (!title) {
        self.navigationItem.rightBarButtonItem = nil;
        return;
    }
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:title style:UIBarButtonItemStylePlain
                                                            target:self action:@selector(barButtonTapped)];
    item.tintColor = danger ? UIColor.systemRedColor : UIColor.labelColor;
    item.enabled = enabled;
    item.accessibilityIdentifier = danger ? @"backup.queue.stop" : @"backup.queue.select-all";
    self.navigationItem.rightBarButtonItem = item;
}

- (void)barButtonTapped
{
    if (_queue.running) { [_queue stopRemaining]; return; }
    if (_showingRun) return;
    NSMutableArray<NSString *> *available = [NSMutableArray new];
    for (WQMAppModel *app in _gridApps) if (WQMBatchAppAvailable(app)) [available addObject:app.bundleIdentifier];
    BOOL all = available.count > 0 && [[NSSet setWithArray:available] isSubsetOfSet:_selected];
    if (all) {
        [_selected removeAllObjects];
    } else {
        [_selected addObjectsFromArray:available];
    }
    // Visible tiles follow one after another; the rest pick it up when they scroll in.
    NSUInteger step = 0;
    BOOL motion = !WQMTheme.shouldReduceMotion;
    for (NSIndexPath *path in [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
        WQMBatchGridCell *cell = (WQMBatchGridCell *)[self.tableView cellForRowAtIndexPath:path];
        if (![cell isKindOfClass:WQMBatchGridCell.class]) continue;
        for (WQMBatchTile *tile in cell.tiles) {
            if (!tile.appKey || !tile.available) continue;
            BOOL checked = [_selected containsObject:tile.appKey];
            if (tile.checked == checked) continue;
            if (motion && checked) {
                NSTimeInterval delay = 0.045 * step++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [tile setChecked:checked animated:YES];
                });
            } else {
                [tile setChecked:checked animated:motion];
            }
        }
    }
    [[UISelectionFeedbackGenerator new] selectionChanged];
    [self updateSelectHeader];
    [self updateNavigationItem];
    [self updateStartButton];
}

- (void)toggleTile:(WQMBatchTile *)tile
{
    if (_queue.running || _showingRun || !tile.appKey || !tile.available) return;
    BOOL checked = ![_selected containsObject:tile.appKey];
    if (checked) [_selected addObject:tile.appKey]; else [_selected removeObject:tile.appKey];
    [tile setChecked:checked animated:YES];
    [[UISelectionFeedbackGenerator new] selectionChanged];
    [self updateSelectHeader];
    [self updateNavigationItem];
    [self updateStartButton];
}

- (void)startTapped
{
    if (!_selected.count || _queue.running) return;
    NSInteger scope = _scopeControl.selectedIndex == 1 ? WQMBackupScopeFull : WQMBackupScopeQuick;
    [self confirmScope:scope retry:NO];
}

- (void)resumeTapped { [self confirmScope:-1 retry:NO]; }
- (void)retryTapped { [self confirmScope:0 retry:YES]; }

- (void)confirmScope:(NSInteger)scope retry:(BOOL)retry
{
    NSMutableArray *apps = [NSMutableArray new], *names = [NSMutableArray new];
    unsigned long long bytes = 0;
    for (WQMAppModel *app in _apps) if ([_selected containsObject:app.bundleIdentifier]) { [apps addObject:app]; [names addObject:app.displayName]; bytes += app.dataSize; }
    BOOL resume = scope == -1;
    if (retry || resume) {
        [names removeAllObjects];
        bytes = 0;
        for (WQMBackupJob *job in _queue.jobs) {
            BOOL wanted = retry ? job.status == WQMBackupJobFailed
                                : (job.status == WQMBackupJobPending || job.status == WQMBackupJobInterrupted);
            if (!wanted) continue;
            [names addObject:job.app.displayName];
            bytes += job.app.dataSize;
        }
    }
    NSInteger effectiveScope = (resume || retry) ? _queue.scope : scope;
    NSString *scopeTitle = [WQMBackupScopeDescriptor descriptorForScope:(WQMBackupScope)effectiveScope].title ?: @"";
    NSString *title = resume ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_TITLE_RESUME", @"继续备份 %lu 个 App"), (unsigned long)names.count]
                    : retry ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_TITLE_RETRY", @"重新备份 %lu 个 App"), (unsigned long)names.count]
                            : [NSString stringWithFormat:WQML(@"BATCH_SHEET_TITLE", @"批量备份 %lu 个 App"), (unsigned long)names.count];
    NSString *subtitle = bytes ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_SUBTITLE", @"%@ · 约 %@"), scopeTitle, WQMFormatBytes(bytes)] : scopeTitle;
    NSString *action = resume ? WQML(@"BATCH_SHEET_ACTION_RESUME", @"继续备份") : retry ? WQML(@"BATCH_SHEET_ACTION_RETRY", @"重新备份")
                              : WQML(@"BATCH_SHEET_ACTION", @"开始批量备份");
    WQMBatchBackupSheet *sheet = [[WQMBatchBackupSheet alloc] initWithTitle:title subtitle:subtitle names:names bytes:bytes actionTitle:action
                                                               fixedEncrypt:(resume || retry) ? @(_queue.encrypt) : nil];
    __weak typeof(self) weakSelf = self;
    sheet.startHandler = ^(BOOL encrypt) {
        typeof(self) self = weakSelf;
        if (!self) { [WQMKeyAuthenticator endOperation]; return; }
        if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BATCH_BACKUP", @"批量备份") status:WQML(@"PREPARING", @"准备中…") cancelHandler:^{ [self->_queue stopRemaining]; }]) {
            [WQMKeyAuthenticator endOperation];
            return;
        }
        self->_previousIdleTimerDisabled = UIApplication.sharedApplication.idleTimerDisabled;
        UIApplication.sharedApplication.idleTimerDisabled = YES;
        self->_ownsOperation = YES;
        [self->_queue resolveApps:self->_apps];
        // The grid stays put until its tiles have flown off.
        self->_launching = YES;
        BOOL started = resume ? [self->_queue resumeRemaining] : retry ? [self->_queue retryFailures] : [self->_queue startApps:apps scope:scope encrypt:encrypt];
        if (!started) {
            self->_ownsOperation = NO; UIApplication.sharedApplication.idleTimerDisabled = self->_previousIdleTimerDisabled; [WQMLongOperationBanner.shared hide];
            [WQMKeyAuthenticator endOperation];
        }
        if (self->_queue.persistenceError) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BATCH_SAVE_FAILED", @"任务记录保存失败") message:self->_queue.persistenceError];
        if (started) {
            [self launchRunFlyingTiles:!resume && !retry];
        } else {
            self->_launching = NO;
            [self updateQueue];
        }
    };
    [self presentViewController:sheet animated:YES completion:nil];
}

/// The chosen tiles drop away one after another, the bar sinks, and the run card rises in their place.
- (void)launchRunFlyingTiles:(BOOL)flying
{
    NSMutableArray<WQMBatchTile *> *tiles = [NSMutableArray new];
    if (flying && !WQMTheme.shouldReduceMotion) {
        for (NSIndexPath *path in [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
            WQMBatchGridCell *cell = (WQMBatchGridCell *)[self.tableView cellForRowAtIndexPath:path];
            if (![cell isKindOfClass:WQMBatchGridCell.class]) continue;
            for (WQMBatchTile *tile in cell.tiles) if (tile.checked && tile.appKey) [tiles addObject:tile];
        }
    }
    if (!tiles.count) {
        [self revealRun];
        return;
    }
    [self setDockShown:NO animated:YES];
    [tiles enumerateObjectsUsingBlock:^(WQMBatchTile *tile, NSUInteger index, __unused BOOL *stop) {
        [UIView animateWithDuration:0.55 delay:0.06 * index options:UIViewAnimationOptionCurveEaseIn animations:^{
            tile.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, 260), 0.4, 0.4);
            tile.alpha = 0;
        } completion:nil];
    }];
    NSTimeInterval total = 0.55 + 0.06 * (tiles.count - 1);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(total * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf revealRun];
    });
}

- (void)revealRun
{
    _launching = NO;
    _showingRun = YES;
    _ringJob = -1;
    [self updateQueue];
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:NO];
    [self.tableView layoutIfNeeded];
    if (WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_runCard, 0.56, 0);
    WQMMotionReveal(_steps, 0.6, 0.15);
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        NSUInteger index = [self.tableView indexPathForCell:cell].row;
        WQMMotionRiseIn(cell, 0.45, 0.18 + MIN(index, 6) * 0.04);
    }
}

/// Back to choosing. The queue keeps its saved record of the round.
- (void)finishRun
{
    if (_queue.running) return;
    _showingRun = NO;
    _ringJob = -1;
    [_selected removeAllObjects];
    [self updateQueue];
    [self.tableView layoutIfNeeded];
    if (WQMTheme.shouldReduceMotion) return;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        NSUInteger index = [self.tableView indexPathForCell:cell].row;
        WQMMotionRiseIn(cell, 0.45, MIN(index, 5) * 0.05);
    }
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (_showingRun) return (NSInteger)_queue.jobs.count;
    return (NSInteger)((_gridApps.count + 2) / 3);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (_showingRun) {
        WQMBatchJobCell *cell = [tableView dequeueReusableCellWithIdentifier:@"job" forIndexPath:indexPath];
        [self configureJobCell:cell row:indexPath.row];
        return cell;
    }
    WQMBatchGridCell *cell = [tableView dequeueReusableCellWithIdentifier:@"grid" forIndexPath:indexPath];
    BOOL locked = _queue.running;
    for (NSUInteger slot = 0; slot < 3; slot++) {
        NSUInteger index = (NSUInteger)indexPath.row * 3 + slot;
        WQMAppModel *app = index < _gridApps.count ? _gridApps[index] : nil;
        BOOL available = app && WQMBatchAppAvailable(app) && !locked;
        [cell.tiles[slot] configureWithApp:app checked:app && [_selected containsObject:app.bundleIdentifier] available:available];
    }
    __weak typeof(self) weakSelf = self;
    cell.tileTapped = ^(WQMBatchTile *tile) { [weakSelf toggleTile:tile]; };
    return cell;
}

- (void)configureJobCell:(WQMBatchJobCell *)cell row:(NSInteger)row
{
    if (row < 0 || (NSUInteger)row >= _queue.jobs.count) return;
    WQMBackupJob *job = _queue.jobs[(NSUInteger)row];
    NSNumber *drawn = _drawnStatus[@(row)];
    // Draw the tick only for a job seen running a moment ago, not for every finished row on first load.
    BOOL animated = drawn && drawn.integerValue != WQMBackupJobSucceeded && job.status == WQMBackupJobSucceeded;
    _drawnStatus[@(row)] = @(job.status);
    [cell configureWithJob:job animated:animated];
}

@end
