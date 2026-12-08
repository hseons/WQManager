#import "WQMAppRowCell.h"
#import "WQMAppModel.h"
#import "WQMAppIconService.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

/// What a row is known by, across reloads.
NSString *WQMAppsRowKey(WQMAppModel *app)
{
    return app.bundleIdentifier.length ? app.bundleIdentifier : (app.containerPath ?: @"");
}

@implementation WQMAppRowCell {
    UIView *_card;
    UIView *_disc;
    UIImageView *_icon;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UILabel *_markLabel;
    UIView *_capsule;
    UILabel *_sizeLabel;
    UILabel *_growthLabel;
    UIStackView *_row;
    UIStackView *_trail;
    UIStackView *_texts;
    UIButton *_clearFiltersButton;
    WQMMotionCounter *_sizeCounter;
    /// Covers the icon while it loads, with a soft shimmer; the icon pops in when it comes.
    UIView *_iconSkeleton;
    CAGradientLayer *_iconShimmer;
}

/// The skeleton's two tones, a step apart in light and in dark.
static UIColor *WQMAppRowSkeletonColor(BOOL highlight)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
        CGFloat white = dark ? (highlight ? 0.22 : 0.16) : (highlight ? 0.965 : 0.91);
        return [UIColor colorWithWhite:white alpha:1];
    }];
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _card = [UIView new];
        _card.backgroundColor = WQMSoftFillColor();
        _card.layer.cornerRadius = 30;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_card];

        _disc = [UIView new];
        _disc.backgroundColor = UIColor.systemBackgroundColor;
        _disc.layer.cornerRadius = 24;
        _disc.translatesAutoresizingMaskIntoConstraints = NO;
        _icon = [UIImageView new];
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _icon.layer.cornerRadius = 8;
        _icon.layer.cornerCurve = kCACornerCurveContinuous;
        _icon.clipsToBounds = YES;
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        [_disc addSubview:_icon];

        _iconSkeleton = [UIView new];
        _iconSkeleton.layer.cornerRadius = 8;
        _iconSkeleton.layer.cornerCurve = kCACornerCurveContinuous;
        _iconSkeleton.clipsToBounds = YES;
        _iconSkeleton.hidden = YES;
        _iconSkeleton.userInteractionEnabled = NO;
        _iconSkeleton.translatesAutoresizingMaskIntoConstraints = NO;
        _iconShimmer = [CAGradientLayer layer];
        _iconShimmer.startPoint = CGPointMake(0, 0.5);
        _iconShimmer.endPoint = CGPointMake(1, 0.5);
        _iconShimmer.locations = @[@0.3, @0.5, @0.7];
        [_iconSkeleton.layer addSublayer:_iconShimmer];
        [_disc addSubview:_iconSkeleton];
        // CGColors in the shimmer do not follow light / dark on their own.
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                           withAction:@selector(iconAppearanceDidChange)];

        _nameLabel = [UILabel new];
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.numberOfLines = 2;
        _detailLabel = [UILabel new];
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        _texts.axis = UILayoutConstraintAxisVertical;
        _texts.spacing = 4;

        UIButtonConfiguration *clear = [UIButtonConfiguration filledButtonConfiguration];
        clear.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        clear.baseForegroundColor = UIColor.systemBackgroundColor;
        clear.baseBackgroundColor = UIColor.labelColor;
        clear.contentInsets = NSDirectionalEdgeInsetsMake(8, 16, 8, 16);
        clear.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
            NSMutableDictionary *attributes = [incoming mutableCopy];
            attributes[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            return attributes;
        };
        __weak typeof(self) weakSelf = self;
        _clearFiltersButton = [UIButton buttonWithConfiguration:clear primaryAction:
            [UIAction actionWithHandler:^(__unused UIAction *action) {
                dispatch_block_t handler = weakSelf.clearFiltersHandler;
                if (handler) handler();
            }]];
        _clearFiltersButton.accessibilityIdentifier = @"apps.empty.clear-filters";
        _clearFiltersButton.hidden = YES;
        [_clearFiltersButton.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        UIStackView *textColumn = [[UIStackView alloc] initWithArrangedSubviews:@[_texts, _clearFiltersButton]];
        textColumn.axis = UILayoutConstraintAxisVertical;
        textColumn.alignment = UIStackViewAlignmentLeading;
        textColumn.spacing = 10;

        _markLabel = [UILabel new];
        _markLabel.textAlignment = NSTextAlignmentCenter;
        _markLabel.isAccessibilityElement = NO;
        [_markLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _capsule = [UIView new];
        _capsule.backgroundColor = UIColor.systemBackgroundColor;
        _capsule.layer.cornerRadius = 24;
        _capsule.layer.cornerCurve = kCACornerCurveContinuous;
        _sizeLabel = [UILabel new];
        _sizeLabel.textAlignment = NSTextAlignmentCenter;
        _growthLabel = [UILabel new];
        _growthLabel.textAlignment = NSTextAlignmentCenter;
        _growthLabel.textColor = UIColor.systemRedColor;
        UIStackView *values = [[UIStackView alloc] initWithArrangedSubviews:@[_sizeLabel, _growthLabel]];
        values.axis = UILayoutConstraintAxisVertical;
        values.alignment = UIStackViewAlignmentCenter;
        values.spacing = 1;
        values.translatesAutoresizingMaskIntoConstraints = NO;
        [_capsule addSubview:values];
        [_capsule setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_capsule setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [values setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        // As narrow as its text allows: the name, not the capsule, takes the spare width.
        NSLayoutConstraint *snug = [_capsule.widthAnchor constraintEqualToConstant:0];
        snug.priority = UILayoutPriorityDefaultLow + 10;
        snug.active = YES;

        _trail = [[UIStackView alloc] initWithArrangedSubviews:@[_markLabel, _capsule]];
        _trail.spacing = 10;
        _trail.alignment = UIStackViewAlignmentCenter;
        [_trail setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *lead = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, textColumn]];
        lead.spacing = 12;
        lead.alignment = UIStackViewAlignmentCenter;
        // The name takes the spare width; the size capsule stays as narrow as its text.
        [lead setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        [textColumn setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        [textColumn setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        _row = [[UIStackView alloc] initWithArrangedSubviews:@[lead, _trail]];
        _row.spacing = 12;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:_row];

        NSLayoutConstraint *cardFill = [_card.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        cardFill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_card.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_card.widthAnchor constraintLessThanOrEqualToConstant:760],
            cardFill,
            [_row.topAnchor constraintEqualToAnchor:_card.topAnchor constant:9],
            [_row.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:9],
            [_row.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-9],
            [_row.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-9],
            [_disc.widthAnchor constraintEqualToConstant:48],
            [_disc.heightAnchor constraintEqualToConstant:48],
            [_icon.widthAnchor constraintEqualToConstant:30],
            [_icon.heightAnchor constraintEqualToConstant:30],
            [_icon.centerXAnchor constraintEqualToAnchor:_disc.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:_disc.centerYAnchor],
            [_iconSkeleton.leadingAnchor constraintEqualToAnchor:_icon.leadingAnchor],
            [_iconSkeleton.trailingAnchor constraintEqualToAnchor:_icon.trailingAnchor],
            [_iconSkeleton.topAnchor constraintEqualToAnchor:_icon.topAnchor],
            [_iconSkeleton.bottomAnchor constraintEqualToAnchor:_icon.bottomAnchor],
            [_capsule.heightAnchor constraintGreaterThanOrEqualToConstant:48],
            [_capsule.widthAnchor constraintGreaterThanOrEqualToConstant:48],
            [values.topAnchor constraintGreaterThanOrEqualToAnchor:_capsule.topAnchor constant:6],
            [values.centerYAnchor constraintEqualToAnchor:_capsule.centerYAnchor],
            [values.leadingAnchor constraintEqualToAnchor:_capsule.leadingAnchor constant:12],
            [values.trailingAnchor constraintEqualToAnchor:_capsule.trailingAnchor constant:-12],
        ]];
    }
    return self;
}

- (void)applyLayoutForTextSize
{
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    // No room beside the name at accessibility sizes: the mark and size go underneath.
    _row.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _row.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    _nameLabel.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleBody, 40);
}

- (void)configureWithApp:(WQMAppModel *)app growth:(long long)growth
{
    [self applyLayoutForTextSize];
    [_sizeCounter stop];
    _appKey = [WQMAppsRowKey(app) copy];
    _shownBytes = app.dataSize;
    _showsSize = app.sizeKnown;
    _showsGrowth = growth > 0;
    _clearFiltersButton.hidden = YES;
    self.accessibilityCustomActions = nil;
    _disc.hidden = NO;
    _trail.hidden = NO;
    _icon.contentMode = UIViewContentModeScaleAspectFit;
    [self applyIconForApp:app animated:NO];
    _nameLabel.text = app.displayName ?: app.bundleIdentifier ?: WQML(@"UNKNOWN_APP", @"未知 App");
    _detailLabel.text = app.bundleIdentifier.length ? app.bundleIdentifier : WQML(@"NO_BUNDLE_ID", @"无 Bundle ID");
    _detailLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular] maximumPointSize:22];
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    _detailLabel.numberOfLines = large ? 0 : 1;
    _detailLabel.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;

    BOOL limited = !app.accessAvailable;
    NSString *growthText = growth > 0 ? [@"+" stringByAppendingString:WQMFormatBytes((unsigned long long)growth)] : nil;
    _markLabel.font = WQMScaledFont(14, UIFontWeightHeavy, UIFontTextStyleSubheadline, 26);
    _markLabel.text = limited ? @"!" : growthText ? @"↑" : @"";
    _markLabel.textColor = limited ? UIColor.systemOrangeColor : UIColor.systemRedColor;
    _markLabel.hidden = _markLabel.text.length == 0;

    _sizeLabel.font = WQMMotionTabularFont(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26));
    _sizeLabel.text = app.formattedSize;
    _sizeLabel.textColor = app.sizeKnown ? UIColor.labelColor : UIColor.secondaryLabelColor;
    _growthLabel.font = WQMScaledFont(10.5, UIFontWeightSemibold, UIFontTextStyleCaption2, 20);
    _growthLabel.text = growthText;
    _growthLabel.hidden = growthText == nil;

    self.accessibilityIdentifier = [@"app." stringByAppendingString:app.bundleIdentifier ?: @"unknown"];
    NSString *label = growthText
        ? [NSString stringWithFormat:WQML(@"APP_ROW_GROWTH_A11Y", @"%@，%@，较上次扫描 %@"),
           app.displayName, app.statusText, growthText]
        : [NSString stringWithFormat:@"%@，%@", app.displayName, app.statusText];
    self.accessibilityLabel = limited
        ? [NSString stringWithFormat:WQML(@"APP_ROW_LIMITED_A11Y", @"%@，访问受限"), label]
        : label;
}

- (void)refreshIconWithApp:(WQMAppModel *)app
{
    [self applyIconForApp:app animated:YES];
}

#pragma mark Icon arrival

/// Loading: the skeleton, never a letter tile that a real icon replaces a moment
/// later. Ready or unavailable: the icon (or the final letter tile). It pops in
/// only when it replaces the skeleton on screen; an icon already in the cache,
/// as when scrolling back, just shows.
- (void)applyIconForApp:(WQMAppModel *)app animated:(BOOL)animated
{
    WQMAppIconState state = [WQMAppIconService iconStateForBundleIdentifier:app.bundleIdentifier];
    if (state == WQMAppIconStateLoading) {
        _icon.image = nil;
        [self showIconSkeleton];
        return;
    }
    BOOL replacingSkeleton = !_iconSkeleton.hidden;
    _icon.image = [WQMAppIconService iconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    [self hideIconSkeletonAnimated:animated && replacingSkeleton && self.window != nil];
    if (animated && replacingSkeleton && self.window) [self playIconArrival];
}

- (void)showIconSkeleton
{
    _iconSkeleton.hidden = NO;
    _iconSkeleton.alpha = 1;
    [self updateIconShimmerColors];
    [_iconShimmer removeAnimationForKey:@"wqm.shimmer"];
    if (WQMTheme.shouldReduceMotion) return;   // A still skeleton: no sweep.
    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"locations"];
    sweep.fromValue = @[@-0.6, @-0.4, @-0.2];
    sweep.toValue = @[@1.2, @1.4, @1.6];
    sweep.duration = 1.3;
    sweep.repeatCount = HUGE_VALF;
    [_iconShimmer addAnimation:sweep forKey:@"wqm.shimmer"];
}

- (void)hideIconSkeletonAnimated:(BOOL)animated
{
    if (_iconSkeleton.hidden) return;
    if (!animated) {
        [_iconShimmer removeAnimationForKey:@"wqm.shimmer"];
        _iconSkeleton.hidden = YES;
        return;
    }
    [UIView animateWithDuration:0.2 animations:^{
        self->_iconSkeleton.alpha = 0;
    } completion:^(BOOL finished) {
        if (!finished || self->_iconSkeleton.alpha > 0) return;
        [self->_iconShimmer removeAnimationForKey:@"wqm.shimmer"];
        self->_iconSkeleton.hidden = YES;
        self->_iconSkeleton.alpha = 1;
    }];
}

/// 92% → 102% → 100% with a fade, about a third of a second. Reduce Motion: the fade alone.
- (void)playIconArrival
{
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithControlPoints:0.22 :1 :0.36 :1];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0;
    fade.toValue = @1;
    if (WQMTheme.shouldReduceMotion) {
        fade.duration = 0.2;
        [_icon.layer addAnimation:fade forKey:@"wqm.arrive"];
        return;
    }
    CAKeyframeAnimation *scale = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    scale.values = @[@0.92, @1.02, @1.0];
    scale.keyTimes = @[@0, @0.7, @1];
    CAAnimationGroup *arrive = [CAAnimationGroup animation];
    arrive.animations = @[fade, scale];
    arrive.duration = 0.35;
    arrive.timingFunction = ease;
    [_icon.layer addAnimation:arrive forKey:@"wqm.arrive"];
}

- (void)updateIconShimmerColors
{
    UITraitCollection *traits = self.traitCollection;
    UIColor *base = [WQMAppRowSkeletonColor(NO) resolvedColorWithTraitCollection:traits];
    UIColor *light = [WQMAppRowSkeletonColor(YES) resolvedColorWithTraitCollection:traits];
    _iconShimmer.colors = @[(id)base.CGColor, (id)light.CGColor, (id)base.CGColor];
    _iconSkeleton.backgroundColor = base;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _iconShimmer.frame = _iconSkeleton.bounds;
}

- (void)iconAppearanceDidChange
{
    if (!_iconSkeleton.hidden) [self updateIconShimmerColors];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    [_icon.layer removeAnimationForKey:@"wqm.arrive"];
    [_iconSkeleton.layer removeAllAnimations];
    [_iconShimmer removeAnimationForKey:@"wqm.shimmer"];
    _iconSkeleton.hidden = YES;
    _iconSkeleton.alpha = 1;
}

/// The empty states: a symbol on the disc, a title and a hint, nothing on the trailing side.
- (void)configureMessage:(NSString *)title detail:(NSString *)detail symbol:(UIImage *)symbol
{
    [_sizeCounter stop];
    _appKey = nil;
    _showsSize = NO;
    _showsGrowth = NO;
    [self applyLayoutForTextSize];
    _trail.hidden = YES;
    _disc.hidden = NO;
    [self hideIconSkeletonAnimated:NO];
    _icon.image = [symbol imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    _icon.contentMode = UIViewContentModeCenter;
    _nameLabel.text = title;
    _detailLabel.text = detail;
    _detailLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _detailLabel.numberOfLines = 0;
    _detailLabel.lineBreakMode = NSLineBreakByWordWrapping;
}

- (void)configureEmptyScanning:(BOOL)scanning status:(NSString *)status
{
    _clearFiltersButton.hidden = YES;
    self.accessibilityCustomActions = nil;
    [self configureMessage:scanning ? WQML(@"SCANNING_APPS", @"正在扫描") : WQML(@"NO_APPS_FOUND", @"未找到 App")
                    detail:status.length ? status : WQML(@"APPS_EMPTY_HINT", @"下拉刷新或检查 App Group")
                    symbol:scanning ? [UIImage imageNamed:@"Scan"] : [UIImage systemImageNamed:@"rectangle.dashed"]];
    self.accessibilityIdentifier = scanning ? @"apps.loading" : @"apps.empty";
    self.accessibilityLabel = scanning
        ? WQML(@"SCANNING_APPS_A11Y", @"正在扫描应用")
        : WQML(@"NO_APPS_FOUND_A11Y", @"未找到应用");
}

- (void)configureEmptyFilteredCanClearFilters:(BOOL)canClearFilters
{
    NSString *clearTitle = WQML(@"APP_FILTER_CLEAR", @"清除筛选");
    UIButtonConfiguration *clear = _clearFiltersButton.configuration;
    clear.title = clearTitle;
    _clearFiltersButton.configuration = clear;
    _clearFiltersButton.hidden = !canClearFilters;
    // VoiceOver reads the cell as one element; the button is offered as its action.
    __weak typeof(self) weakSelf = self;
    self.accessibilityCustomActions = canClearFilters ? @[
        [[UIAccessibilityCustomAction alloc] initWithName:clearTitle actionHandler:
            ^BOOL(__unused UIAccessibilityCustomAction *action) {
                dispatch_block_t handler = weakSelf.clearFiltersHandler;
                if (handler) handler();
                return handler != nil;
            }],
    ] : nil;
    [self configureMessage:WQML(@"APP_NO_MATCH", @"没有符合筛选的 App")
                    detail:WQML(@"APP_ADJUST_FILTER", @"调整搜索或筛选条件")
                    symbol:[UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"]];
    self.accessibilityIdentifier = @"apps.empty.filtered";
    self.accessibilityLabel = WQML(@"APP_NO_MATCH", @"没有符合筛选的 App");
}

- (void)playEntranceWithDelay:(NSTimeInterval)delay
{
    WQMMotionRiseIn(_card, 0.52, delay);
}

- (void)slideFromOffset:(CGFloat)offset delay:(NSTimeInterval)delay
{
    if (WQMTheme.shouldReduceMotion) return;
    // Added on top of whatever the card is doing, so a press or another slide is not cut short.
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    slide.fromValue = @(offset);
    slide.toValue = @0;
    slide.additive = YES;
    slide.duration = 0.48;
    slide.beginTime = CACurrentMediaTime() + delay;
    slide.fillMode = kCAFillModeBackwards;
    slide.timingFunction = WQMMotionEaseOutFunction();
    [_card.layer addAnimation:slide forKey:nil];
}

- (void)playAppearWithDelay:(NSTimeInterval)delay
{
    if (WQMTheme.shouldReduceMotion) return;
    UIView *card = _card;
    [UIView performWithoutAnimation:^{
        card.alpha = 0;
        card.transform = CGAffineTransformMakeScale(0.94, 0.94);
    }];
    WQMMotionAnimate(0.32, delay, ^{
        card.alpha = 1;
        card.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)countSizeFromBytes:(unsigned long long)bytes growthWasShown:(BOOL)growthWasShown
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    if (_showsGrowth && !growthWasShown) {
        UILabel *growth = _growthLabel;
        [UIView performWithoutAnimation:^{
            growth.alpha = 0;
            growth.transform = CGAffineTransformMakeTranslation(0, -4);
        }];
        WQMMotionAnimate(0.32, 0.2, ^{
            growth.alpha = 1;
            growth.transform = CGAffineTransformIdentity;
        }, nil);
    }
    if (!_showsSize || bytes == _shownBytes) return;
    NSString *final = _sizeLabel.text;
    __weak UILabel *label = _sizeLabel;
    if (!_sizeCounter) _sizeCounter = [WQMMotionCounter new];
    [_sizeCounter countFrom:(double)bytes to:(double)_shownBytes duration:0.6 update:^(double value, BOOL finished) {
        label.text = finished ? final : WQMFormatBytes((unsigned long long)value);
    }];
    // A ring leaves the capsule and fades: this is the size that changed.
    CALayer *ring = [CALayer layer];
    ring.frame = _capsule.bounds;
    ring.cornerRadius = _capsule.layer.cornerRadius;
    ring.cornerCurve = kCACornerCurveContinuous;
    ring.borderWidth = 2;
    ring.borderColor = [UIColor colorWithRed:0.64 green:0.44 blue:0.94 alpha:0.6].CGColor;
    ring.opacity = 0;
    [_capsule.layer addSublayer:ring];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [ring removeFromSuperlayer]; }];
    CABasicAnimation *spread = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    spread.fromValue = @1;
    spread.toValue = @1.22;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    CAAnimationGroup *flash = [CAAnimationGroup animation];
    flash.animations = @[spread, fade];
    flash.duration = 0.7;
    flash.timingFunction = WQMMotionEaseOutFunction();
    [ring addAnimation:flash forKey:@"flash"];
    [CATransaction commit];
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    if (WQMTheme.shouldReduceMotion) {
        [WQMTheme animatePress:_card pressed:highlighted];
        return;
    }
    WQMMotionPress(_card, highlighted);
}

@end
