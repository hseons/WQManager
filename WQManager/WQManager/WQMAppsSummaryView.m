#import "WQMAppsSummaryView.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMSegmentBarView.h"
#import "WQMTheme.h"

static const CGFloat kWQMFilterTouchHeight = 44;

UIColor *WQMFilterTint(void)
{
    return UIColor.systemBlueColor;
}

/// Sort orders come in pairs: choosing the chosen one again flips its direction.
NSString *WQMAppSortDirectionText(WQMAppSortOrder order)
{
    switch (order) {
        case WQMAppSortOrderName: return WQML(@"APP_SORT_NAME_ASC", @"A → Z");
        case WQMAppSortOrderNameDescending: return WQML(@"APP_SORT_NAME_DESC", @"Z → A");
        case WQMAppSortOrderSizeDescending: return WQML(@"APP_SORT_SIZE_DESC", @"大 → 小");
        case WQMAppSortOrderSizeAscending: return WQML(@"APP_SORT_SIZE_ASC", @"小 → 大");
        case WQMAppSortOrderDefault:
        default: return nil;
    }
}

/// "占用大小 · 大 → 小", or just "扫描顺序".
NSString *WQMAppSortSummary(WQMAppSortOrder order)
{
    NSString *kind = (order == WQMAppSortOrderName || order == WQMAppSortOrderNameDescending)
        ? WQML(@"APP_SORT_NAME", @"名称")
        : (order == WQMAppSortOrderSizeDescending || order == WQMAppSortOrderSizeAscending)
        ? WQML(@"APP_SORT_SIZE", @"占用大小")
        : WQML(@"APP_SORT_DEFAULT", @"扫描顺序");
    NSString *direction = WQMAppSortDirectionText(order);
    return direction ? [NSString stringWithFormat:@"%@ · %@", kind, direction] : kind;
}

@implementation WQMAppsFilterToken

+ (instancetype)tokenWithTitle:(NSString *)title showsCross:(BOOL)showsCross
{
    UIButtonConfiguration *config = showsCross ? [UIButtonConfiguration filledButtonConfiguration]
                                               : [UIButtonConfiguration plainButtonConfiguration];
    config.title = title;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseForegroundColor = showsCross ? UIColor.systemBackgroundColor : UIColor.labelColor;
    config.baseBackgroundColor = UIColor.labelColor;
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
            scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]];
        return attributes;
    };
    config.contentInsets = NSDirectionalEdgeInsetsMake(7, 12, 7, showsCross ? 8 : 6);
    if (showsCross) {
        config.image = [UIImage systemImageNamed:@"xmark.circle.fill"];
        config.imagePlacement = NSDirectionalRectEdgeTrailing;
        config.imagePadding = 6;
        // Sized from the text size now rather than by text style: tokens are
        // rebuilt on every change, so a text size change gets fresh ones.
        config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:
            [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledValueForValue:15]];
    }
    // One line at its natural width; the row scrolls when it runs out of room.
    config.titleLineBreakMode = NSLineBreakByClipping;
    WQMAppsFilterToken *token = [self buttonWithConfiguration:config primaryAction:nil];
    token.titleLabel.numberOfLines = 1;
    [token setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return token;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
    CGFloat slop = MAX(0, (kWQMFilterTouchHeight - self.bounds.size.height) / 2);
    return CGRectContainsPoint(CGRectInset(self.bounds, 0, -slop), point);
}

@end

/// Colours of the bar segments: the three largest apps, the other apps, and
/// everything else in use.
static NSArray<UIColor *> *WQMAppsSegmentColors(void)
{
    return @[
        [UIColor colorWithRed:1.00 green:0.35 blue:0.12 alpha:1],
        [UIColor colorWithRed:0.69 green:0.29 blue:1.00 alpha:1],
        [UIColor colorWithRed:0.24 green:0.55 blue:1.00 alpha:1],
        [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            return traits.userInterfaceStyle == UIUserInterfaceStyleDark
                ? [UIColor colorWithWhite:0.78 alpha:1] : [UIColor colorWithWhite:0.17 alpha:1];
        }],
        UIColor.systemGray3Color,
    ];
}

/// "39.44 GB" as a bold number and a grey unit.
static NSAttributedString *WQMAppsSizeText(NSString *formatted, UIFont *numberFont, UIFont *unitFont)
{
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    NSString *number = space.location == NSNotFound ? formatted : [formatted substringToIndex:space.location];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:number attributes:@{
        NSFontAttributeName: numberFont, NSForegroundColorAttributeName: UIColor.labelColor,
        NSKernAttributeName: @(-0.6)}]];
    if (space.location != NSNotFound) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:[formatted substringFromIndex:NSMaxRange(space)]]
            attributes:@{NSFontAttributeName: unitFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    }
    return text;
}

/// "440.29 / 994.66 GB": the unit once when both share it.
static NSString *WQMAppsUsedOfTotal(unsigned long long used, unsigned long long total)
{
    NSString *usedText = WQMFormatBytes(used), *totalText = WQMFormatBytes(total);
    NSRange usedSpace = [usedText rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSRange totalSpace = [totalText rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    if (usedSpace.location != NSNotFound && totalSpace.location != NSNotFound &&
        [[usedText substringFromIndex:usedSpace.location] isEqualToString:[totalText substringFromIndex:totalSpace.location]]) {
        usedText = [usedText substringToIndex:usedSpace.location];
    }
    return [NSString stringWithFormat:@"%@ / %@", usedText, totalText];
}

/// A tappable chip in the Tools row: an icon on a disc, a headline and a line
/// under it. The backup chip carries a light gradient instead of the plain surface.
@implementation WQMAppsTile {
    BOOL _tinted;
    UIImageView *_disc;
    CAGradientLayer *_peach;
    CAGradientLayer *_lavender;
}

- (instancetype)initWithSymbol:(NSString *)symbol tinted:(BOOL)tinted
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _tinted = tinted;
        self.layer.cornerRadius = 20;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 1;
        self.clipsToBounds = YES;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;

        if (tinted) {
            _peach = [CAGradientLayer layer];
            _peach.type = kCAGradientLayerRadial;
            _peach.startPoint = CGPointMake(0.0, 1.0);
            _peach.endPoint = CGPointMake(0.9, 0.0);
            _lavender = [CAGradientLayer layer];
            _lavender.type = kCAGradientLayerRadial;
            _lavender.startPoint = CGPointMake(1.0, 0.0);
            _lavender.endPoint = CGPointMake(0.2, 1.0);
            [self.layer insertSublayer:_peach atIndex:0];
            [self.layer insertSublayer:_lavender atIndex:1];
        }

        _disc = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]]];
        _disc.tintColor = UIColor.labelColor;
        _disc.contentMode = UIViewContentModeCenter;
        _disc.layer.cornerRadius = 18;
        _disc.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[[_disc.widthAnchor constraintEqualToConstant:36],
                                                  [_disc.heightAnchor constraintEqualToConstant:36]]];
        [_disc setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_disc setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _titleLabel = [UILabel new];
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.7;
        _detailLabel = [UILabel new];
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, texts]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        row.userInteractionEnabled = NO;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:56],
        ]];
        [self updateFonts];
        if (@available(iOS 17.0, *)) {
            [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                                      withHandler:^(WQMAppsTile *tile, __unused UITraitCollection *previous) { [tile updateColors]; }];
        }
        [self updateColors];
    }
    return self;
}

- (void)updateFonts
{
    _titleLabel.font = WQMMotionTabularFont(WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
    _detailLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
}

- (void)updateColors
{
    UITraitCollection *traits = self.traitCollection;
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    self.layer.borderColor = [WQMHairlineColor() resolvedColorWithTraitCollection:traits].CGColor;
    if (!_tinted) {
        self.backgroundColor = UIColor.systemBackgroundColor;
        _disc.backgroundColor = WQMSoftFillColor();
        return;
    }
    _disc.backgroundColor = UIColor.systemBackgroundColor;
    self.backgroundColor = dark ? [UIColor colorWithRed:0.11 green:0.106 blue:0.125 alpha:1]
                                : [UIColor colorWithRed:0.969 green:0.961 blue:0.98 alpha:1];
    UIColor *peach = dark ? [UIColor colorWithRed:0.23 green:0.165 blue:0.14 alpha:1]
                          : [UIColor colorWithRed:1.0 green:0.88 blue:0.81 alpha:1];
    UIColor *lavender = dark ? [UIColor colorWithRed:0.17 green:0.145 blue:0.25 alpha:1]
                             : [UIColor colorWithRed:0.914 green:0.867 blue:1.0 alpha:1];
    _peach.colors = @[(id)peach.CGColor, (id)[peach colorWithAlphaComponent:0].CGColor];
    _lavender.colors = @[(id)lavender.CGColor, (id)[lavender colorWithAlphaComponent:0].CGColor];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _peach.frame = self.bounds;
    _lavender.frame = self.bounds;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [WQMTheme animatePress:self pressed:highlighted];
}

@end

@implementation WQMAppsSummaryView {
    UIStackView *_outer;
    UIView *_card;
    UILabel *_captionLabel;
    UILabel *_usedLabel;
    WQMSegmentBarView *_storageBar;
    UILabel *_statusLabel;
    NSString *_deviceText;
    UIStackView *_figureRow;
    UIStackView *_tiles;
    UIStackView *_listRow;
    UILabel *_listTitleLabel;
    UILabel *_legendLabel;
    UIScrollView *_tokenBar;
    UIStackView *_tokens;
    WQMStorageSplit _split;
    BOOL _entered;
    WQMMotionCounter *_usedCounter;
    double _usedShown;
    double _usedTarget;
    unsigned long long _appDataTotal;
    NSUInteger _appCount;
    CFTimeInterval _statusSwappedAt;
    BOOL _scanMotion;
    CAGradientLayer *_glint;
    NSUInteger _glintGeneration;
    BOOL _cardCollapsed;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _continuousScanMotion = YES;
        _usedCounter = [WQMMotionCounter new];
        _usedTarget = -1;
        [self buildStorageCard];
        [self buildTools];
        [self buildListHeader];

        _outer = [[UIStackView alloc] initWithArrangedSubviews:@[_card, _tiles, _listRow, _legendLabel, _tokenBar]];
        _outer.axis = UILayoutConstraintAxisVertical;
        _outer.spacing = 12;
        [_outer setCustomSpacing:12 afterView:_card];
        [_outer setCustomSpacing:22 afterView:_tiles];
        [_outer setCustomSpacing:6 afterView:_listRow];
        [_outer setCustomSpacing:8 afterView:_legendLabel];
        _outer.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_outer];
        NSLayoutConstraint *fill = [_outer.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_outer.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [_outer.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_outer.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [_outer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8],
        ]];
        [self updateForContentSize];
    }
    return self;
}

#pragma mark Storage card

- (void)buildStorageCard
{
    _card = [WQMHeroCardView new];
    _card.layer.cornerRadius = 24;

    _captionLabel = [UILabel new];
    _captionLabel.font = WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
    _captionLabel.textColor = UIColor.secondaryLabelColor;
    _captionLabel.numberOfLines = 0;
    _captionLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    _usedLabel = [UILabel new];
    _usedLabel.numberOfLines = 0;
    _usedLabel.accessibilityIdentifier = @"apps.storage.usage";
    UIStackView *figure = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _usedLabel]];
    figure.axis = UILayoutConstraintAxisVertical;

    _rescanButton = [self iconButtonWithSymbol:@"arrow.clockwise" primary:YES];
    _rescanButton.accessibilityIdentifier = @"apps.rescan";
    _rescanButton.accessibilityLabel = WQML(@"APP_RESCAN", @"重新扫描");
    _batchButton = [self iconButtonWithSymbol:@"square.stack.3d.up" primary:NO];
    _batchButton.accessibilityIdentifier = @"apps.batch-backup";
    _batchButton.accessibilityLabel = WQML(@"BATCH_BACKUP", @"批量备份");
    _figureRow = [[UIStackView alloc] initWithArrangedSubviews:@[figure, _rescanButton, _batchButton]];
    _figureRow.spacing = 8;
    _figureRow.alignment = UIStackViewAlignmentCenter;
    [_figureRow setCustomSpacing:12 afterView:figure];

    _storageBar = [WQMSegmentBarView new];
    // One small line under the bar: how full the device is, then where the index stands.
    _statusLabel = [UILabel new];
    _statusLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
    _statusLabel.textColor = UIColor.tertiaryLabelColor;
    _statusLabel.numberOfLines = 0;
    _statusLabel.accessibilityIdentifier = @"apps.storage.status";

    UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[_figureRow, _storageBar, _statusLabel]];
    body.axis = UILayoutConstraintAxisVertical;
    body.spacing = 8;
    [body setCustomSpacing:7 afterView:_storageBar];
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [_card addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [body.topAnchor constraintEqualToAnchor:_card.topAnchor constant:14],
        [body.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:16],
        [body.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-14],
        [body.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-14],
    ]];
}

/// A 40pt round button with only a symbol: Liquid Glass for the primary one,
/// soft grey on the white card for the other.
- (UIButton *)iconButtonWithSymbol:(NSString *)symbol primary:(BOOL)primary
{
    UIButtonConfiguration *round;
    if (@available(iOS 26.0, *)) {
        round = primary ? [UIButtonConfiguration glassButtonConfiguration]
                        : [UIButtonConfiguration plainButtonConfiguration];
    } else {
        round = primary ? [UIButtonConfiguration filledButtonConfiguration]
                        : [UIButtonConfiguration plainButtonConfiguration];
    }
    round.image = [UIImage systemImageNamed:symbol];
    round.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    round.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    round.contentInsets = NSDirectionalEdgeInsetsZero;
    round.baseForegroundColor = UIColor.labelColor;
    if (!primary) round.background.backgroundColor = WQMSoftFillColor();
    UIButton *button = [UIButton buttonWithConfiguration:round primaryAction:nil];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[button.widthAnchor constraintEqualToConstant:40],
                                              [button.heightAnchor constraintEqualToConstant:40]]];
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

- (void)setStorage:(WQMStorageSplit)split
         fractions:(NSArray<NSNumber *> *)fractions
            status:(NSString *)status
          scanning:(BOOL)scanning
             stale:(BOOL)stale
{
    BOOL animated = _entered && self.window && !WQMTheme.shouldReduceMotion;
    BOOL first = !_split.valid && split.valid;
    _split = split;
    _deviceText = split.valid
        ? [NSString stringWithFormat:WQML(@"APP_DEVICE_USED_SHORT", @"%@ 已用 %@"),
           UIDevice.currentDevice.model, WQMAppsUsedOfTotal(split.used, split.total)]
        : WQML(@"APP_STORAGE_UNKNOWN", @"存储容量未知");
    NSString *deviceSpoken = split.valid
        ? [NSString stringWithFormat:@"%@，%@",
           [NSString stringWithFormat:WQML(@"APP_STORAGE_USED", @"已用 %@，共 %@"),
            WQMFormatBytes(split.used), WQMFormatBytes(split.total)],
           [NSString stringWithFormat:WQML(@"APP_STORAGE_PERCENT_A11Y", @"已使用 %ld%%"), (long)split.percentUsed]]
        : _deviceText;
    [self updateAppDataText];
    [_storageBar setFractions:fractions colors:WQMAppsSegmentColors()];
    if (animated && first) WQMMotionReveal(_storageBar, 0.9, 0);

    NSString *line = status ?: @"";
    if (stale && line.length) {
        line = [NSString stringWithFormat:WQML(@"APP_INDEX_STALE_HINT_FORMAT", @"%@ · 下拉可重试"), line];
    }
    UILabel *statusLabel = _statusLabel;
    UIColor *statusColor = stale ? WQMTheme.dangerColor : UIColor.tertiaryLabelColor;
    // "iPhone 已用 434.76 / 994.66 GB · App 索引 · 2 分钟前更新": the device part a step darker.
    NSMutableAttributedString *merged = [[NSMutableAttributedString alloc] initWithString:_deviceText ?: @""
        attributes:@{NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    if (line.length) {
        [merged appendAttributedString:[[NSAttributedString alloc] initWithString:[@" · " stringByAppendingString:line]
            attributes:@{NSForegroundColorAttributeName: statusColor}]];
    }
    [merged addAttribute:NSFontAttributeName value:statusLabel.font range:NSMakeRange(0, merged.length)];
    NSString *spoken = line.length ? [NSString stringWithFormat:@"%@，%@", deviceSpoken, line] : deviceSpoken;
    void (^apply)(void) = ^{
        statusLabel.attributedText = merged;
        statusLabel.accessibilityLabel = spoken;
    };
    // A scan reports many times a second: the text slides only when the last slide has had its time.
    BOOL slides = animated && !statusLabel.isHidden && line.length && statusLabel.text.length &&
        ![merged.string isEqualToString:statusLabel.text] && CACurrentMediaTime() - _statusSwappedAt > 0.35;
    if (slides) {
        _statusSwappedAt = CACurrentMediaTime();
        WQMMotionSwapText(statusLabel, apply);
    } else {
        apply();
    }
    _statusLabel.hidden = merged.length == 0;

    BOOL motion = scanning && animated && self.continuousScanMotion;
    BOOL spinner = scanning && !motion;
    UIButtonConfiguration *rescan = _rescanButton.configuration;
    if (rescan.showsActivityIndicator != spinner) {
        rescan.showsActivityIndicator = spinner;
        _rescanButton.configuration = rescan;
    }
    _rescanButton.accessibilityLabel = scanning ? WQML(@"APP_SCANNING_SHORT", @"扫描中") : WQML(@"APP_RESCAN", @"重新扫描");
    _rescanButton.enabled = !scanning;
    [self setScanMotion:motion];
}

#pragma mark Scan motion

/// The rescan arrow turns and a glint crosses the storage bar for as long as a scan runs.
- (void)setScanMotion:(BOOL)on
{
    CALayer *arrow = _rescanButton.imageView.layer;
    if (on) {
        _scanMotion = YES;
        if (arrow && ![arrow animationForKey:@"wqm.turn"]) {
            CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
            turn.fromValue = @0;
            turn.toValue = @(2 * M_PI);
            turn.duration = 0.9;
            turn.repeatCount = HUGE_VALF;
            [arrow addAnimation:turn forKey:@"wqm.turn"];
        }
        [self startGlint];
        return;
    }
    if (!_scanMotion) return;
    _scanMotion = NO;
    if (arrow) {
        // Finish the turn it is in, slowing to a stop.
        CGFloat angle = [[arrow.presentationLayer valueForKeyPath:@"transform.rotation.z"] doubleValue];
        if (angle < 0) angle += 2 * M_PI;
        [arrow removeAnimationForKey:@"wqm.turn"];
        CABasicAnimation *settle = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        settle.fromValue = @(angle);
        settle.toValue = @(2 * M_PI);
        settle.duration = 0.62;
        settle.timingFunction = WQMMotionEaseOutFunction();
        [arrow addAnimation:settle forKey:@"wqm.settle"];
    }
    [self stopGlint];
}

- (void)startGlint
{
    if (_glint.superlayer && [_glint animationForKey:@"wqm.sweep"]) return;
    CGRect bounds = _storageBar.bounds;
    if (bounds.size.width <= 0) return;
    _glintGeneration++;
    if (!_glint) {
        _glint = [CAGradientLayer layer];
        _glint.startPoint = CGPointMake(0, 0.5);
        _glint.endPoint = CGPointMake(1, 0.5);
        _glint.zPosition = 10;
    }
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *light = [UIColor colorWithWhite:1 alpha:dark ? 0.35 : 0.8];
    _glint.colors = @[(id)[light colorWithAlphaComponent:0].CGColor, (id)light.CGColor,
                      (id)[light colorWithAlphaComponent:0].CGColor];
    CGFloat width = bounds.size.width * 0.4;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _glint.frame = CGRectMake(-width, 0, width, bounds.size.height);
    _glint.opacity = 1;
    [_glint removeAllAnimations];
    [_storageBar.layer addSublayer:_glint];
    [CATransaction commit];
    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"position.x"];
    sweep.fromValue = @(-width / 2);
    sweep.toValue = @(bounds.size.width + width / 2);
    sweep.duration = 1.1;
    sweep.repeatCount = HUGE_VALF;
    sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_glint addAnimation:sweep forKey:@"wqm.sweep"];
}

- (void)stopGlint
{
    CAGradientLayer *glint = _glint;
    if (!glint.superlayer) return;
    NSUInteger generation = _glintGeneration;
    __weak typeof(self) weakSelf = self;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self && self->_glintGeneration != generation) return;   // A new scan took it back.
        [glint removeAllAnimations];
        [glint removeFromSuperlayer];
    }];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    fade.duration = 0.25;
    glint.opacity = 0;
    [glint addAnimation:fade forKey:@"wqm.fade"];
    [CATransaction commit];
}

#pragma mark Figures

/// All app data: straight to its value, or counting there from what is on screen.
- (void)showUsedAnimated:(BOOL)animated
{
    double target = (double)_appDataTotal;
    if (target == _usedTarget && _usedCounter.running) return;   // Already on its way there.
    _usedTarget = target;
    if (!animated || target <= 0 || target == _usedShown) {
        [_usedCounter stop];
        _usedShown = target;
        [self showUsedBytes:target];
        return;
    }
    double from = _usedShown;
    __weak typeof(self) weakSelf = self;
    [_usedCounter countFrom:from to:target duration:from > 0 ? 0.65 : 0.9 update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_usedShown = value;
        [self showUsedBytes:value];
    }];
}

- (void)updateUsedText
{
    [self showUsedBytes:_usedCounter.running ? _usedShown : (double)_appDataTotal];
}

- (void)showUsedBytes:(double)bytes
{
    if (bytes >= 1) {
        _usedLabel.attributedText = WQMAppsSizeText(WQMFormatBytes((unsigned long long)bytes),
            WQMMotionTabularFont(WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56)),
            WQMScaledFont(24, UIFontWeightSemibold, UIFontTextStyleTitle2, 40));
    } else {
        _usedLabel.attributedText = [[NSAttributedString alloc] initWithString:@"—" attributes:@{
            NSFontAttributeName: WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56),
            NSForegroundColorAttributeName: UIColor.labelColor}];
    }
}

/// "6 个 App · 占已用 7%" over the figure, and what VoiceOver reads for it.
- (void)updateAppDataText
{
    NSString *caption;
    if (_appCount && _split.valid && _split.used) {
        long percent = MAX(1L, (long)llround((double)_split.apps * 100.0 / (double)_split.used));
        caption = [NSString stringWithFormat:WQML(@"APP_DATA_CAPTION", @"%lu 个 App · 占已用 %ld%%"),
                   (unsigned long)_appCount, percent];
    } else if (_appCount) {
        caption = [NSString stringWithFormat:WQML(@"APP_DATA_CAPTION_COUNT", @"%lu 个 App"), (unsigned long)_appCount];
    } else {
        caption = WQML(@"APP_DATA_CAPTION_EMPTY", @"还没有扫描结果");
    }
    // "App 数据 · 5 个 App · 占已用 8%": the card's name leads its own caption.
    UIFont *captionFont = _captionLabel.font;
    NSMutableAttributedString *captionText = [[NSMutableAttributedString alloc]
        initWithString:WQML(@"APP_DATA_TILE", @"App 数据")
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:captionFont.pointSize weight:UIFontWeightSemibold],
                         NSForegroundColorAttributeName: UIColor.labelColor}];
    [captionText appendAttributedString:[[NSAttributedString alloc] initWithString:[@" · " stringByAppendingString:caption]
        attributes:@{NSFontAttributeName: captionFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    _captionLabel.attributedText = captionText;
    _usedLabel.accessibilityLabel = WQML(@"APP_DATA_TILE", @"App 数据");
    _usedLabel.accessibilityValue = [NSString stringWithFormat:@"%@，%@",
                                     _appDataTotal ? WQMFormatBytes(_appDataTotal) : @"—", caption];
}

#pragma mark Tools

- (void)buildTools
{
    _changesTile = [[WQMAppsTile alloc] initWithSymbol:@"chart.line.uptrend.xyaxis" tinted:NO];
    _changesTile.accessibilityIdentifier = @"apps.tile.app-data";
    _backupTile = [[WQMAppsTile alloc] initWithSymbol:@"archivebox" tinted:YES];
    _backupTile.accessibilityIdentifier = @"apps.tile.backup";

    UIButtonConfiguration *all = [UIButtonConfiguration plainButtonConfiguration];
    all.image = [UIImage systemImageNamed:@"square.grid.2x2"];
    all.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    all.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    all.contentInsets = NSDirectionalEdgeInsetsZero;
    all.baseForegroundColor = UIColor.labelColor;
    all.background.backgroundColor = WQMSoftFillColor();
    _allToolsButton = [UIButton buttonWithConfiguration:all primaryAction:nil];
    _allToolsButton.accessibilityIdentifier = @"apps.tools.all";
    _allToolsButton.accessibilityLabel = WQML(@"APP_TOOLS_ALL_A11Y", @"全部工具");
    _allToolsButton.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[_allToolsButton.widthAnchor constraintEqualToConstant:44],
                                              [_allToolsButton.heightAnchor constraintEqualToConstant:44]]];
    [_allToolsButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_allToolsButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _tiles = [[UIStackView alloc] initWithArrangedSubviews:@[_changesTile, _backupTile, _allToolsButton]];
    _tiles.spacing = 8;
    _tiles.alignment = UIStackViewAlignmentCenter;
    [_changesTile.widthAnchor constraintEqualToAnchor:_backupTile.widthAnchor].active = YES;
    [self setAppData:0 appCount:0];
    [self setChange:nil samples:@[] grownApp:nil];
    [self setLatestBackup:nil count:0];
}

- (UILabel *)sectionLabel:(NSString *)text
{
    UILabel *label = [UILabel new];
    label.font = WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34);
    label.textColor = UIColor.labelColor;
    label.numberOfLines = 0;
    label.text = text;
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    return label;
}

- (void)setAppData:(unsigned long long)total appCount:(NSUInteger)count
{
    BOOL animated = _entered && self.window && !WQMTheme.shouldReduceMotion;
    _appDataTotal = total;
    _appCount = count;
    [self showUsedAnimated:animated];
    [self updateAppDataText];
}

- (void)setChange:(NSNumber *)delta samples:(__unused NSArray<NSNumber *> *)samples grownApp:(NSString *)grownApp
{
    long long change = delta.longLongValue;
    NSString *name = WQML(@"SPACE_CHANGES", @"空间变化");
    NSString *headline;
    UIColor *tone = UIColor.labelColor;
    if (!delta) {
        headline = name;
    } else if (change == 0) {
        headline = WQML(@"SPACE_CHANGES_NONE_SHORT", @"没有变化");
    } else {
        NSString *sign = change > 0 ? @"+" : @"−";
        headline = [sign stringByAppendingString:WQMFormatBytes((unsigned long long)(change < 0 ? -change : change))];
        tone = change > 0 ? UIColor.systemRedColor : UIColor.systemGreenColor;
    }
    NSString *detail;
    if (!delta) detail = WQML(@"SPACE_CHANGES_CHIP_WAIT", @"再扫描一次可见");
    else if (grownApp.length) detail = [NSString stringWithFormat:WQML(@"SPACE_CHANGES_CHIP_TOP", @"%@ · %@最多"), name, grownApp];
    else if (change < 0) detail = [NSString stringWithFormat:@"%@ · %@", name, WQML(@"SPACE_CHANGES_SHRANK", @"整体变小了")];
    else detail = [NSString stringWithFormat:@"%@ · %@", name, WQML(@"SPACE_CHANGES_SINCE_LAST", @"较上次扫描")];
    _changesTile.titleLabel.text = headline;
    _changesTile.titleLabel.textColor = tone;
    _changesTile.detailLabel.text = detail;
    _changesTile.accessibilityLabel = name;
    _changesTile.accessibilityValue = !delta ? WQML(@"SPACE_NEEDS_SAMPLES", @"等待两次可比较的扫描")
                                             : [NSString stringWithFormat:@"%@，%@", headline, detail];
}

- (void)setLatestBackup:(WQMBackupRecord *)backup count:(NSUInteger)count
{
    NSString *headline, *detail;
    if (backup) {
        headline = [NSString stringWithFormat:WQML(@"BACKUP_CHIP_COUNT", @"%lu 份备份"), (unsigned long)count];
        detail = [NSString stringWithFormat:WQML(@"BACKUP_CHIP_LATEST", @"最近 %@"),
                  [[WQMLanguageManager sharedManager] formattedDate:backup.createdAt template:@"MMMd" format:nil]];
    } else {
        headline = WQML(@"TAB_BACKUPS", @"备份");
        detail = WQML(@"BACKUP_TILE_EMPTY", @"还没有备份");
    }
    _backupTile.titleLabel.text = headline;
    _backupTile.detailLabel.text = detail;
    _backupTile.accessibilityLabel = WQML(@"TAB_BACKUPS", @"备份");
    _backupTile.accessibilityValue = [NSString stringWithFormat:@"%@，%@", headline, detail];
}

#pragma mark List header

- (void)buildListHeader
{
    _listTitleLabel = [self sectionLabel:WQML(@"APP_LIST", @"应用列表")];
    _listTitleLabel.accessibilityIdentifier = @"apps.list.title";

    UIButtonConfiguration *sort = [UIButtonConfiguration plainButtonConfiguration];
    sort.image = [UIImage systemImageNamed:@"arrow.up.arrow.down"];
    sort.imagePadding = 4;
    sort.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleSmall];
    sort.baseForegroundColor = UIColor.labelColor;
    sort.contentInsets = NSDirectionalEdgeInsetsMake(10, 8, 10, 0);
    sort.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(14, UIFontWeightMedium, UIFontTextStyleSubheadline, 26);
        return attributes;
    };
    _sortButton = [UIButton buttonWithConfiguration:sort primaryAction:nil];
    _sortButton.showsMenuAsPrimaryAction = YES;
    _sortButton.accessibilityIdentifier = @"apps.sort";
    [_sortButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_sortButton.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;

    _listRow = [[UIStackView alloc] initWithArrangedSubviews:@[_listTitleLabel, _sortButton]];
    _listRow.spacing = 12;

    _legendLabel = [UILabel new];
    _legendLabel.numberOfLines = 0;
    _legendLabel.hidden = YES;

    // Active filters. Scrolls sideways when large text makes them wider than the screen.
    _tokens = [UIStackView new];
    _tokens.axis = UILayoutConstraintAxisHorizontal;
    _tokens.alignment = UIStackViewAlignmentCenter;
    _tokens.spacing = 8;
    _tokens.translatesAutoresizingMaskIntoConstraints = NO;
    _tokenBar = [UIScrollView new];
    _tokenBar.showsHorizontalScrollIndicator = NO;
    _tokenBar.alwaysBounceVertical = NO;
    _tokenBar.clipsToBounds = NO;
    _tokenBar.accessibilityIdentifier = @"apps.filter.tokens";
    _tokenBar.hidden = YES;
    [_tokenBar addSubview:_tokens];
    NSLayoutConstraint *barHeight = [_tokens.heightAnchor constraintEqualToConstant:kWQMFilterTouchHeight];
    barHeight.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [_tokens.topAnchor constraintEqualToAnchor:_tokenBar.contentLayoutGuide.topAnchor],
        [_tokens.leadingAnchor constraintEqualToAnchor:_tokenBar.contentLayoutGuide.leadingAnchor],
        [_tokens.trailingAnchor constraintEqualToAnchor:_tokenBar.contentLayoutGuide.trailingAnchor],
        [_tokens.bottomAnchor constraintEqualToAnchor:_tokenBar.contentLayoutGuide.bottomAnchor],
        [_tokens.heightAnchor constraintEqualToAnchor:_tokenBar.frameLayoutGuide.heightAnchor],
        [_tokens.heightAnchor constraintGreaterThanOrEqualToConstant:kWQMFilterTouchHeight],
        barHeight,
    ]];
}

- (void)setListTitle:(NSString *)title sortSummary:(NSString *)sortSummary
{
    BOOL animated = _entered && self.window && !WQMTheme.shouldReduceMotion;
    UILabel *titleLabel = _listTitleLabel;
    if (animated && titleLabel.text.length && ![title isEqualToString:titleLabel.text]) {
        WQMMotionSwapText(titleLabel, ^{ titleLabel.text = title; });
    } else {
        titleLabel.text = title;
    }
    _sortButton.hidden = sortSummary.length == 0;
    UIButton *sortButton = _sortButton;
    UIButtonConfiguration *sort = sortButton.configuration;
    BOOL changed = sortSummary.length && sort.title.length && ![sort.title isEqualToString:sortSummary];
    sort.title = sortSummary;
    if (animated && changed) {
        // The text dissolves to the new order while the arrows turn half way round:
        // the symbol looks the same upside down, so it ends where it began.
        [UIView transitionWithView:sortButton duration:0.25
                           options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:^{ sortButton.configuration = sort; } completion:nil];
        CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        turn.fromValue = @0;
        turn.toValue = @(M_PI);
        turn.duration = 0.42;
        turn.timingFunction = WQMMotionEaseOutFunction();
        [sortButton.imageView.layer addAnimation:turn forKey:@"wqm.turn"];
    } else {
        sortButton.configuration = sort;
    }
    _sortButton.accessibilityLabel = WQML(@"APP_SORT", @"排序");
    _sortButton.accessibilityValue = sortSummary;
}

- (void)setLegendShowsGrowth:(BOOL)growth limited:(BOOL)limited
{
    _legendLabel.hidden = !growth && !limited;
    if (_legendLabel.hidden) return;
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    UIFont *mark = WQMScaledFont(12, UIFontWeightHeavy, UIFontTextStyleCaption1, 22);
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    void (^add)(NSString *, UIColor *, NSString *) = ^(NSString *symbol, UIColor *color, NSString *meaning) {
        if (text.length) [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"     " attributes:@{NSFontAttributeName: font}]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:symbol
            attributes:@{NSFontAttributeName: mark, NSForegroundColorAttributeName: color}]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:meaning]
            attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    };
    if (growth) add(@"↑", UIColor.systemRedColor, WQML(@"APP_LEGEND_GROWTH", @"比上次变大"));
    if (limited) add(@"!", UIColor.systemOrangeColor, WQML(@"APP_LEGEND_LIMITED", @"访问受限"));
    _legendLabel.attributedText = text;
}

- (void)setFilterTokens:(NSArray<UIButton *> *)tokens
{
    BOOL animated = _entered && self.window && !WQMTheme.shouldReduceMotion;
    NSMutableSet<NSString *> *had = [NSMutableSet new];
    for (UIView *token in _tokens.arrangedSubviews) {
        if (token.accessibilityIdentifier) [had addObject:token.accessibilityIdentifier];
    }
    // The last token going: what was there shrinks away over the rows that move up.
    if (animated && !tokens.count && had.count && !_tokenBar.isHidden) {
        UIView *ghost = [_tokenBar snapshotViewAfterScreenUpdates:NO];
        if (ghost) {
            ghost.frame = _tokenBar.frame;
            ghost.userInteractionEnabled = NO;
            ghost.isAccessibilityElement = NO;
            [_tokenBar.superview addSubview:ghost];
            [UIView animateWithDuration:0.18 delay:0
                                options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                ghost.alpha = 0;
                ghost.transform = CGAffineTransformMakeScale(0.7, 0.7);
            } completion:^(__unused BOOL finished) { [ghost removeFromSuperview]; }];
        }
    }
    for (UIView *token in _tokens.arrangedSubviews.copy) [token removeFromSuperview];
    for (UIButton *token in tokens) [_tokens addArrangedSubview:token];
    _tokenBar.hidden = tokens.count == 0;
    [self setNeedsLayout];
    if (!animated) return;
    for (UIButton *token in tokens) {
        if (token.accessibilityIdentifier && ![had containsObject:token.accessibilityIdentifier]) WQMMotionPopIn(token, 0.6, 0.06);
    }
}

- (void)playEntrance
{
    if (_entered) return;
    _entered = YES;
    if (!self.window || WQMTheme.shouldReduceMotion) return;
    NSMutableArray<UIView *> *pieces = [@[_card, _changesTile, _backupTile, _allToolsButton, _listRow] mutableCopy];
    if (!_legendLabel.isHidden) [pieces addObject:_legendLabel];
    if (!_tokenBar.isHidden) [pieces addObject:_tokenBar];
    [pieces enumerateObjectsUsingBlock:^(UIView *piece, NSUInteger index, __unused BOOL *stop) {
        WQMMotionRiseIn(piece, 0.56, MIN(index, 4) * 0.06);
    }];
    if (_appDataTotal) {
        _usedShown = 0;
        _usedTarget = -1;
        [self showUsedAnimated:YES];
    }
    if (_split.valid) WQMMotionReveal(_storageBar, 0.9, 0.12);
}

- (void)updateForContentSize
{
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    _tiles.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _listRow.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _listRow.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    _tiles.alignment = large ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
    // Fonts built from UIFontMetrics are fixed at creation: rebuild them.
    _captionLabel.font = WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
    _statusLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
    _listTitleLabel.font = WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34);
    [_changesTile updateFonts];
    [_backupTile updateFonts];
    [self updateAppDataText];
    [self updateUsedText];
    [self setNeedsLayout];
}

- (BOOL)isCardCollapsed
{
    return _cardCollapsed;
}

- (void)setCardCollapsed:(BOOL)collapsed
{
    if (_cardCollapsed == collapsed) return;
    _cardCollapsed = collapsed;
    // Hidden arranged subviews drop out of the stack's layout but stay in place,
    // so coming back from a search shows the same card without rebuilding it.
    for (UIView *view in @[_card, _tiles]) {
        view.hidden = collapsed;
        view.accessibilityElementsHidden = collapsed;
    }
    [self setNeedsLayout];
}

@end
