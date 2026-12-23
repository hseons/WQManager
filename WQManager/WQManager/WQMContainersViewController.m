//
//  WQMContainersViewController.m
//  WQManager
//

#import "WQMContainersViewController.h"
#import "WQMContainerBrowserViewController.h"
#import "WQMSafeTrashMover.h"
#import "WQAccessSafety.h"
#import "WQMContainerOverview.h"
#import "WQMContainerOverviewService.h"
#import "WQMBackupListCells.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMNavigationTitle.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQLaunchServices.h"

#import <math.h>

typedef NS_ENUM(NSInteger, WQMContainerSection) {
    WQMContainerSectionVerified = 0,
    WQMContainerSectionSuspected,
    WQMContainerSectionUnknown,
    WQMContainerSectionExtensions,
    WQMContainerSectionCount,
};

#pragma mark - Look

/// One colour per ownership group: the distribution bar, the legend and the
/// edge of every row in that group share it.
static UIColor *WQMContainersSectionColor(NSInteger section)
{
    switch ((WQMContainerSection)section) {
        case WQMContainerSectionVerified: return WQMTheme.accentColor;
        case WQMContainerSectionSuspected: return UIColor.systemOrangeColor;
        case WQMContainerSectionUnknown: return UIColor.systemGrayColor;
        case WQMContainerSectionExtensions: return [UIColor colorWithRed:0.24 green:0.55 blue:1 alpha:1];
        default: return UIColor.systemGrayColor;
    }
}

static NSString *WQMContainersSectionTitle(NSInteger section)
{
    switch ((WQMContainerSection)section) {
        case WQMContainerSectionVerified: return WQML(@"CONTAINERS_SECTION_VERIFIED", @"已验证归属");
        case WQMContainerSectionSuspected: return WQML(@"CONTAINERS_SECTION_SUSPECTED", @"名称推断（未确认）");
        case WQMContainerSectionUnknown: return WQML(@"CONTAINERS_SECTION_UNKNOWN", @"归属未知");
        case WQMContainerSectionExtensions: return WQML(@"CONTAINERS_SECTION_EXTENSIONS", @"扩展容器");
        default: return @"";
    }
}

/// The legend has half the width of a line: the suspected group drops its bracket there.
static NSString *WQMContainersLegendTitle(NSInteger section)
{
    if (section == WQMContainerSectionSuspected) return WQML(@"CONTAINERS_LEGEND_SUSPECTED", @"名称推断");
    return WQMContainersSectionTitle(section);
}

/// "2.43 GB" as a large number and a grey unit.
static NSAttributedString *WQMContainersSizeText(NSString *formatted, CGFloat scale)
{
    UIFont *numberFont = WQMMotionTabularFont(WQMScaledFont(34 * scale, UIFontWeightBold, UIFontTextStyleLargeTitle, 56));
    UIFont *unitFont = WQMScaledFont(22 * scale, UIFontWeightSemibold, UIFontTextStyleTitle2, 38);
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSString *number = space.location == NSNotFound ? formatted : [formatted substringToIndex:space.location];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:number attributes:@{
        NSFontAttributeName: numberFont, NSForegroundColorAttributeName: UIColor.labelColor, NSKernAttributeName: @(-0.6)}];
    if (space.location != NSNotFound) {
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@" " stringByAppendingString:[formatted substringFromIndex:NSMaxRange(space)]]
                attributes:@{NSFontAttributeName: unitFont, NSForegroundColorAttributeName: UIColor.tertiaryLabelColor}]];
    }
    return text;
}

#pragma mark - Distribution bar

/// The four ownership groups side by side, each as wide as its share. A group
/// with anything in it stays at least a few points wide, so it never vanishes.
@interface WQMOwnershipBarView : UIView
- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors;
/// -1 lights every segment; otherwise the others go pale.
- (void)setFocusIndex:(NSInteger)index animated:(BOOL)animated;
/// The segments grow from nothing one after another.
- (void)playReveal;
@end

@implementation WQMOwnershipBarView {
    NSArray<NSNumber *> *_fractions;
    NSMutableArray<UIView *> *_segments;
    NSInteger _focus;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _segments = [NSMutableArray new];
        _focus = -1;
        self.isAccessibilityElement = NO;
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 10);
}

- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors
{
    _fractions = [fractions copy];
    while (_segments.count < fractions.count) {
        UIView *segment = [UIView new];
        segment.layer.cornerRadius = 5;
        segment.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:segment];
        [_segments addObject:segment];
    }
    for (NSUInteger index = 0; index < _segments.count; index++) {
        _segments[index].hidden = index >= fractions.count;
        if (index < colors.count) _segments[index].backgroundColor = colors[index];
    }
    [self setNeedsLayout];
}

- (NSArray<NSValue *> *)targetFrames
{
    CGRect bounds = self.bounds;
    NSMutableArray<NSNumber *> *shown = [NSMutableArray new];
    for (NSNumber *fraction in _fractions) if (fraction.doubleValue > 0) [shown addObject:fraction];
    CGFloat gap = 3, minimum = 4;
    CGFloat usable = MAX(0, bounds.size.width - gap * (CGFloat)MAX((NSInteger)shown.count - 1, 0));
    double sum = 0;
    for (NSNumber *fraction in shown) sum += fraction.doubleValue;
    // Small groups take their minimum first; the rest share what is left in proportion.
    CGFloat reserved = 0;
    double largeSum = 0;
    for (NSNumber *fraction in shown) {
        CGFloat width = sum > 0 ? usable * (CGFloat)(fraction.doubleValue / sum) : 0;
        if (width < minimum) reserved += minimum; else largeSum += fraction.doubleValue;
    }
    NSMutableArray<NSValue *> *frames = [NSMutableArray new];
    CGFloat x = 0;
    for (NSNumber *fraction in _fractions) {
        double value = fraction.doubleValue;
        if (value <= 0 || sum <= 0) {
            [frames addObject:[NSValue valueWithCGRect:CGRectMake(x, 0, 0, bounds.size.height)]];
            continue;
        }
        CGFloat width = usable * (CGFloat)(value / sum);
        if (width < minimum) width = minimum;
        else width = largeSum > 0 ? (usable - reserved) * (CGFloat)(value / largeSum) : width;
        [frames addObject:[NSValue valueWithCGRect:CGRectMake(x, 0, width, bounds.size.height)]];
        x += width + gap;
    }
    return frames;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    NSArray<NSValue *> *frames = [self targetFrames];
    for (NSUInteger index = 0; index < frames.count && index < _segments.count; index++) {
        _segments[index].frame = frames[index].CGRectValue;
    }
}

- (void)setFocusIndex:(NSInteger)index animated:(BOOL)animated
{
    _focus = index;
    void (^apply)(void) = ^{
        for (NSUInteger i = 0; i < self->_segments.count; i++) {
            self->_segments[i].alpha = index < 0 || (NSInteger)i == index ? 1 : 0.2;
        }
    };
    if (animated && !WQMTheme.shouldReduceMotion) WQMMotionAnimate(0.3, 0, apply, nil);
    else apply();
}

- (void)playReveal
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    [self layoutIfNeeded];
    NSArray<NSValue *> *frames = [self targetFrames];
    NSUInteger order = 0;
    for (NSUInteger index = 0; index < frames.count && index < _segments.count; index++) {
        UIView *segment = _segments[index];
        CGRect target = frames[index].CGRectValue;
        if (target.size.width <= 0) continue;
        [UIView performWithoutAnimation:^{ segment.frame = CGRectMake(target.origin.x, 0, 0, target.size.height); }];
        [UIView animateWithDuration:0.8 delay:0.12 * order + 0.1 usingSpringWithDamping:0.78 initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{ segment.frame = target; } completion:nil];
        order++;
    }
}

@end

#pragma mark - Legend

/// One entry of the legend: swatch, group name and count. Tapping it shows that group alone.
@interface WQMOwnershipLegendItem : UIControl
@property (nonatomic) NSInteger section;
@property (nonatomic, getter=isChosen) BOOL chosen;
- (void)configureWithTitle:(NSString *)title count:(NSUInteger)count color:(UIColor *)color;
@end

@implementation WQMOwnershipLegendItem {
    UIView *_swatch;
    UILabel *_titleLabel;
    UILabel *_countLabel;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _swatch = [UIView new];
        _swatch.layer.cornerRadius = 3;
        _swatch.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[[_swatch.widthAnchor constraintEqualToConstant:9],
                                                  [_swatch.heightAnchor constraintEqualToConstant:9]]];
        _titleLabel = [UILabel new];
        _titleLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _titleLabel.textColor = UIColor.secondaryLabelColor;
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.8;
        _countLabel = [UILabel new];
        _countLabel.font = WQMMotionTabularFont(WQMScaledFont(12.5, UIFontWeightSemibold, UIFontTextStyleFootnote, 22));
        _countLabel.textColor = UIColor.labelColor;
        [_countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_countLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_swatch, _titleLabel, _countLabel]];
        stack.spacing = 7;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.userInteractionEnabled = NO;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:5],
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-5],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:30],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityHint = WQML(@"CONTAINERS_LEGEND_HINT", @"只看这一组，再点一次恢复全部");
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title count:(NSUInteger)count color:(UIColor *)color
{
    _swatch.backgroundColor = color;
    _titleLabel.text = title;
    _countLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    self.accessibilityLabel = title;
    self.accessibilityValue = [NSString stringWithFormat:WQML(@"CONTAINERS_LEGEND_COUNT", @"%lu 个"), (unsigned long)count];
}

- (void)setChosen:(BOOL)chosen
{
    _chosen = chosen;
    self.accessibilityTraits = chosen ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    WQMMotionPress(self, highlighted);
}

@end

#pragma mark - Section header

/// A group's name and count, with an ⓘ that opens the group's long explanation underneath.
@interface WQMContainerSectionHeader : UIView
@property (nonatomic) NSInteger section;
@property (nonatomic, copy, nullable) void (^infoHandler)(NSInteger section);
@property (nonatomic, readonly) BOOL expanded;
- (void)configureWithTitle:(NSString *)title count:(NSUInteger)count note:(nullable NSString *)note;
- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated;
@end

@implementation WQMContainerSectionHeader {
    UILabel *_titleLabel;
    UILabel *_countLabel;
    UIButton *_infoButton;
    UILabel *_noteLabel;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _titleLabel = [UILabel new];
        _titleLabel.font = WQMScaledFont(18, UIFontWeightSemibold, UIFontTextStyleTitle3, 30);
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _titleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
        _countLabel = [UILabel new];
        _countLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _countLabel.textColor = UIColor.secondaryLabelColor;
        [_countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIView *spacer = [UIView new];
        [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];

        _infoButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_infoButton setImage:[UIImage systemImageNamed:@"info"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold]]
                     forState:UIControlStateNormal];
        _infoButton.tintColor = UIColor.secondaryLabelColor;
        _infoButton.backgroundColor = WQMSoftFillColor();
        _infoButton.layer.cornerRadius = 13;
        _infoButton.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[[_infoButton.widthAnchor constraintEqualToConstant:26],
                                                  [_infoButton.heightAnchor constraintEqualToConstant:26]]];
        [_infoButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_infoButton addTarget:self action:@selector(infoTapped) forControlEvents:UIControlEventTouchUpInside];
        _infoButton.accessibilityLabel = WQML(@"CONTAINERS_INFO", @"说明");

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _countLabel, spacer, _infoButton]];
        row.spacing = 8;
        row.alignment = UIStackViewAlignmentCenter;

        _noteLabel = [UILabel new];
        _noteLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _noteLabel.textColor = UIColor.secondaryLabelColor;
        _noteLabel.numberOfLines = 0;
        _noteLabel.hidden = YES;
        _noteLabel.alpha = 0;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[row, _noteLabel]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        NSLayoutConstraint *bottom = [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10];
        bottom.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:20],
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
            bottom,
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title count:(NSUInteger)count note:(NSString *)note
{
    _titleLabel.text = title;
    _countLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    _countLabel.accessibilityLabel = [NSString stringWithFormat:WQML(@"CONTAINERS_LEGEND_COUNT", @"%lu 个"), (unsigned long)count];
    _noteLabel.text = note;
    _infoButton.hidden = note.length == 0;
}

- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated
{
    _expanded = expanded;
    _infoButton.accessibilityValue = expanded ? WQML(@"HISTORY_EXPANDED", @"已展开") : WQML(@"HISTORY_COLLAPSED", @"已收起");
    UILabel *note = _noteLabel;
    UIButton *info = _infoButton;
    CGAffineTransform turn = expanded ? CGAffineTransformMakeRotation((CGFloat)M_PI * 0.999) : CGAffineTransformIdentity;
    if (!animated || WQMTheme.shouldReduceMotion) {
        note.hidden = !expanded;
        note.alpha = expanded ? 1 : 0;
        info.transform = turn;
        return;
    }
    note.hidden = !expanded;
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.7 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{ info.transform = turn; } completion:nil];
    WQMMotionAnimate(expanded ? 0.35 : 0.2, expanded ? 0.1 : 0, ^{ note.alpha = expanded ? 1 : 0; }, nil);
}

- (void)infoTapped
{
    if (self.infoHandler) self.infoHandler(self.section);
}

@end

#pragma mark - Row

/// One container on a soft grey capsule. A coloured edge on the leading side
/// names its group (dashed for a name-only guess); the owners are written as
/// app icons with names, joined by a link when several share it.
@interface WQMContainerRowCell : UITableViewCell
@property (nonatomic, strong, readonly) UIView *capsule;
/// The full second line for VoiceOver: size, owners in words and every badge.
@property (nonatomic, copy, nullable) NSString *spokenDetail;
- (void)configureWithTitle:(NSString *)title
                 monospace:(BOOL)monospace
                    owners:(NSArray<NSString *> *)owners
              displayNames:(NSDictionary<NSString *, NSString *> *)displayNames
                    detail:(NSAttributedString *)detail
                      size:(NSString *)size
                  readable:(BOOL)readable
                     color:(UIColor *)color
                    dashed:(BOOL)dashed;
@end

@implementation WQMContainerRowCell {
    CAShapeLayer *_edge;
    UILabel *_titleLabel;
    UIStackView *_ownersRow;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIImageView *_chevron;
    UIColor *_edgeColor;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _capsule = [UIView new];
        _capsule.backgroundColor = WQMSoftFillColor();
        _capsule.layer.cornerRadius = 22;
        _capsule.layer.cornerCurve = kCACornerCurveContinuous;
        _capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_capsule];

        _edge = [CAShapeLayer layer];
        _edge.lineWidth = 4;
        _edge.lineCap = kCALineCapRound;
        _edge.fillColor = UIColor.clearColor.CGColor;
        [_capsule.layer addSublayer:_edge];

        _titleLabel = [UILabel new];
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _titleLabel.numberOfLines = 1;
        _ownersRow = [UIStackView new];
        _ownersRow.spacing = 5;
        _ownersRow.alignment = UIStackViewAlignmentCenter;
        _detailLabel = [UILabel new];
        _detailLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _detailLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _ownersRow, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 4;
        texts.alignment = UIStackViewAlignmentLeading;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        _sizeLabel = [UILabel new];
        _sizeLabel.font = WQMMotionTabularFont(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
        _sizeLabel.textColor = UIColor.labelColor;
        _sizeLabel.textAlignment = NSTextAlignmentRight;
        _sizeLabel.numberOfLines = 2;
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel.widthAnchor constraintLessThanOrEqualToConstant:96].active = YES;
        _chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote scale:UIImageSymbolScaleMedium]]];
        _chevron.tintColor = UIColor.tertiaryLabelColor;
        [_chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[texts, _sizeLabel, _chevron]];
        stack.spacing = 10;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_capsule addSubview:stack];

        NSLayoutConstraint *bottom = [_capsule.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8];
        bottom.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_capsule.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_capsule.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_capsule.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            bottom,
            [stack.topAnchor constraintEqualToAnchor:_capsule.topAnchor constant:11],
            [stack.leadingAnchor constraintEqualToAnchor:_capsule.leadingAnchor constant:18],
            [stack.trailingAnchor constraintEqualToAnchor:_capsule.trailingAnchor constant:-12],
            [stack.bottomAnchor constraintEqualToAnchor:_capsule.bottomAnchor constant:-11],
            [_capsule.heightAnchor constraintGreaterThanOrEqualToConstant:58],
        ]];
        if (@available(iOS 17.0, *)) {
            [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                                      withHandler:^(WQMContainerRowCell *cell, __unused UITraitCollection *previous) { [cell setNeedsLayout]; }];
        }
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    // The capsule is laid out by constraints inside the content view: settle it before measuring.
    [self.contentView layoutIfNeeded];
    CGRect bounds = _capsule.bounds;
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(6, 14)];
    [path addLineToPoint:CGPointMake(6, MAX(14, bounds.size.height - 14))];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _edge.frame = bounds;
    _edge.path = path.CGPath;
    _edge.strokeColor = [_edgeColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    [CATransaction commit];
}

- (void)configureWithTitle:(NSString *)title
                 monospace:(BOOL)monospace
                    owners:(NSArray<NSString *> *)owners
              displayNames:(NSDictionary<NSString *, NSString *> *)displayNames
                    detail:(NSAttributedString *)detail
                      size:(NSString *)size
                  readable:(BOOL)readable
                     color:(UIColor *)color
                    dashed:(BOOL)dashed
{
    _titleLabel.text = title;
    _titleLabel.font = monospace
        ? [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
              scaledFontForFont:[UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightSemibold] maximumPointSize:22]
        : WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
    _detailLabel.attributedText = detail;
    _detailLabel.hidden = detail.length == 0;
    _sizeLabel.text = size;
    _chevron.hidden = !readable;
    _edgeColor = color;
    _edge.lineDashPattern = dashed ? @[@5, @5] : nil;

    for (UIView *view in _ownersRow.arrangedSubviews) [view removeFromSuperview];
    NSUInteger shown = MIN(owners.count, (NSUInteger)3);
    for (NSUInteger index = 0; index < shown; index++) {
        if (index > 0) {
            UIImageView *link = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"link"
                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold]]];
            link.tintColor = UIColor.tertiaryLabelColor;
            [_ownersRow addArrangedSubview:link];
        }
        NSString *owner = owners[index];
        NSString *name = displayNames[owner] ?: owner;
        WQMBackupIconDisc *disc = [[WQMBackupIconDisc alloc] initWithDiameter:16 iconSide:16];
        [disc setBundleIdentifier:owner displayName:name];
        [disc setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UILabel *label = [UILabel new];
        label.font = WQMScaledFont(11.5, UIFontWeightMedium, UIFontTextStyleCaption1, 20);
        label.textColor = UIColor.labelColor;
        label.text = name;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        UIStackView *chip = [[UIStackView alloc] initWithArrangedSubviews:@[disc, label]];
        chip.spacing = 4;
        chip.alignment = UIStackViewAlignmentCenter;
        [_ownersRow addArrangedSubview:chip];
    }
    if (owners.count > shown) {
        UILabel *more = [UILabel new];
        more.font = WQMScaledFont(11.5, UIFontWeightMedium, UIFontTextStyleCaption1, 20);
        more.textColor = UIColor.secondaryLabelColor;
        more.text = [NSString stringWithFormat:@"+%lu", (unsigned long)(owners.count - shown)];
        [_ownersRow addArrangedSubview:more];
    }
    _ownersRow.hidden = owners.count == 0;
    [self setNeedsLayout];
}

- (void)setSpokenDetail:(NSString *)spokenDetail
{
    _spokenDetail = [spokenDetail copy];
    _detailLabel.accessibilityLabel = spokenDetail;
    _detailLabel.hidden = _detailLabel.attributedText.length == 0 && spokenDetail.length == 0;
    _ownersRow.accessibilityElementsHidden = spokenDetail.length > 0;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    WQMMotionPress(_capsule, highlighted);
}

@end

#pragma mark - Controller

@interface WQMContainersViewController ()
@property (nonatomic, strong, nullable) WQMContainerOverview *overview;
@property (nonatomic, strong, nullable) WQMContainerOverviewResult *result;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *displayNames;
@property (nonatomic, copy) NSArray<NSArray<WQMContainerEntry *> *> *sections;
@property (nonatomic, strong, nullable) WQScanCancellation *cancellation;
@property (nonatomic) BOOL loading;
@property (nonatomic) CGFloat lastHeaderWidth;
@property (nonatomic, strong, nullable) UIView *summaryHeader;
/// The group shown alone, or -1 for all of them.
@property (nonatomic) NSInteger filterSection;
@end

@implementation WQMContainersViewController {
    UIButton *_refreshButton;
    WQMOwnershipBarView *_bar;
    NSArray<WQMOwnershipLegendItem *> *_legendItems;
    UILabel *_totalLabel;
    WQMMotionCounter *_totalCounter;
    NSArray<WQMContainerSectionHeader *> *_sectionHeaders;
    UIView *_emptyFooter;
    NSMutableIndexSet *_expandedSections;
    BOOL _hasShownResult;
    BOOL _rowsEntering;
    NSUInteger _rowsEntered;
}

- (instancetype)init
{
    // Grouped keeps the section headers in the flow instead of pinning them over the rows.
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
        _filterSection = -1;
        _expandedSections = [NSMutableIndexSet new];
        _totalCounter = [WQMMotionCounter new];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"APP_TOOL_SHARED_DATA", @"共享数据");
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.accessibilityIdentifier = @"containers.table";
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 24, 0);
    [self.tableView registerClass:WQMContainerRowCell.class forCellReuseIdentifier:@"container"];

    UIRefreshControl *refresh = [UIRefreshControl new];
    refresh.tintColor = WQMTheme.accentColor;
    [refresh addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;

    _refreshButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_refreshButton setImage:[UIImage systemImageNamed:@"arrow.clockwise"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold]]
                    forState:UIControlStateNormal];
    _refreshButton.tintColor = UIColor.labelColor;
    _refreshButton.frame = CGRectMake(0, 0, 44, 44);
    _refreshButton.accessibilityLabel = WQML(@"CONTAINERS_REFRESH", @"重新读取");
    [_refreshButton addTarget:self action:@selector(reload) forControlEvents:UIControlEventTouchUpInside];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:_refreshButton];

    [self reload];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) [self.cancellation cancel];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (width > 0 && fabs(width - self.lastHeaderWidth) > 0.5) {
        BOOL resized = self.lastHeaderWidth > 0;
        self.lastHeaderWidth = width;
        [self sizeHeader];
        if (resized && self.overview) [self.tableView reloadData];
    }
}

#pragma mark - Loading

- (void)setLoading:(BOOL)loading
{
    _loading = loading;
    [self spinRefreshButton:loading];
}

/// The arrow turns for as long as a read runs, then finishes its turn.
- (void)spinRefreshButton:(BOOL)spinning
{
    CALayer *arrow = _refreshButton.imageView.layer;
    if (!arrow) return;
    _refreshButton.enabled = !spinning;
    if (spinning) {
        if (WQMTheme.shouldReduceMotion || [arrow animationForKey:@"wqm.turn"]) return;
        CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        turn.fromValue = @0;
        turn.toValue = @(2 * M_PI);
        turn.duration = 0.9;
        turn.repeatCount = HUGE_VALF;
        [arrow addAnimation:turn forKey:@"wqm.turn"];
        return;
    }
    if (![arrow animationForKey:@"wqm.turn"]) return;
    CGFloat angle = [[arrow.presentationLayer valueForKeyPath:@"transform.rotation.z"] doubleValue];
    if (angle < 0) angle += 2 * M_PI;
    [arrow removeAnimationForKey:@"wqm.turn"];
    CABasicAnimation *settle = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    settle.fromValue = @(angle);
    settle.toValue = @(2 * M_PI);
    settle.duration = 0.5;
    settle.timingFunction = WQMMotionEaseOutFunction();
    [arrow addAnimation:settle forKey:@"wqm.settle"];
}

- (void)reload
{
    if (self.loading) return;
    self.loading = YES;
    WQScanCancellation *cancellation = [WQScanCancellation new];
    self.cancellation = cancellation;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"CONTAINERS_LOADING", @"正在读取容器…")
                                                  status:nil
                                           cancelHandler:^{ [cancellation cancel]; }]) {
        self.loading = NO;
        [self.refreshControl endRefreshing];
        return;
    }
    WQMContainerOverviewService *service = [WQMContainerOverviewService new];
    [service buildWithCancellation:cancellation progress:^(NSString *stage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared updateStatus:[self statusTextForStage:stage]];
        });
    } completion:^(WQMContainerOverviewResult *result) {
        // The service completes on its worker. Resolve each name once there;
        // neither cell reuse nor VoiceOver should wait on the name-store lock.
        NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary new];
        NSMutableSet<NSString *> *identifiers = [NSMutableSet new];
        for (WQMContainerEntry *entry in result.overview.entries) {
            if (entry.kind == WQMContainerKindExtension && entry.identifier.length) [identifiers addObject:entry.identifier];
            [identifiers addObjectsFromArray:entry.owners];
        }
        for (NSString *identifier in identifiers) {
            if (cancellation.cancelled || result.cancelled) break;
            names[identifier] = wq_display_name(identifier);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            if (self.cancellation != cancellation) return;
            self.loading = NO;
            [self.refreshControl endRefreshing];
            if (result.cancelled || cancellation.cancelled) return;
            self.displayNames = names;
            self.result = result;
            self.overview = result.overview;
            [self rebuildSections];
            BOOL first = !self->_hasShownResult;
            self->_hasShownResult = YES;
            self->_rowsEntering = first && !WQMTheme.shouldReduceMotion;
            self->_rowsEntered = 0;
            [self.tableView reloadData];
            [self updateHeader];
            [self playSummaryEntranceCountingFrom:first ? 0 : -1];
        });
    }];
}

- (NSString *)statusTextForStage:(NSString *)stage
{
    if ([stage isEqualToString:@"launchservices"]) return WQML(@"CONTAINERS_STAGE_APPS", @"正在读取 App 与扩展列表…");
    if ([stage isEqualToString:@"query"]) return WQML(@"CONTAINERS_STAGE_QUERY", @"正在查询共享容器…");
    if ([stage isEqualToString:@"identify"]) return WQML(@"CONTAINERS_STAGE_IDENTIFY", @"正在确认容器标识…");
    if ([stage isEqualToString:@"measure"]) return WQML(@"CONTAINERS_STAGE_MEASURE", @"正在统计共享容器大小…");
    return nil;
}

- (void)rebuildSections
{
    WQMContainerOverview *overview = self.overview;
    if (!overview) { self.sections = @[]; return; }
    NSMutableArray<WQMContainerEntry *> *verified = [NSMutableArray array];
    [verified addObjectsFromArray:[overview entriesOfKind:WQMContainerKindSharedGroup
                                                ownership:WQMContainerOwnershipVerified]];
    [verified addObjectsFromArray:[overview entriesOfKind:WQMContainerKindSharedGroup
                                                ownership:WQMContainerOwnershipShared]];
    self.sections = @[
        verified,
        [overview entriesOfKind:WQMContainerKindSharedGroup ownership:WQMContainerOwnershipSuspected],
        [overview entriesOfKind:WQMContainerKindSharedGroup ownership:WQMContainerOwnershipUnknown],
        [overview entriesOfKind:WQMContainerKindExtension],
    ];
    if (self.filterSection >= 0 && !self.sections[(NSUInteger)self.filterSection].count) self.filterSection = -1;
    [self rebuildSectionHeaders];
}

#pragma mark - Header

/// Bytes of a group: what is known of each container, counted once.
- (unsigned long long)knownBytesInSection:(NSInteger)section
{
    unsigned long long bytes = 0;
    for (WQMContainerEntry *entry in self.sections[(NSUInteger)section]) {
        if (entry.sizeKnown || entry.sizeBytes > 0) bytes += entry.sizeBytes;
    }
    return bytes;
}

/// The overview card (total, distribution bar, legend that filters) and, when
/// something needs saying, an orange note under it.
- (void)updateHeader
{
    WQMContainerOverview *overview = self.overview;
    if (!overview) return;
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) return;

    NSUInteger groupCount = [overview entriesOfKind:WQMContainerKindSharedGroup].count;
    NSUInteger extensionCount = [overview entriesOfKind:WQMContainerKindExtension].count;

    WQMHeroCardView *card = [WQMHeroCardView new];
    card.layer.cornerRadius = 24;
    UILabel *caption = [UILabel new];
    caption.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    caption.textColor = UIColor.secondaryLabelColor;
    caption.numberOfLines = 0;
    caption.text = [NSString stringWithFormat:WQML(@"CONTAINERS_SUMMARY", @"共享容器 %lu 个 · 扩展 %lu 个"),
                    (unsigned long)groupCount, (unsigned long)extensionCount];

    _totalLabel = [UILabel new];
    _totalLabel.accessibilityIdentifier = @"containers.total";
    unsigned long long total = [overview knownBytesOfKind:WQMContainerKindSharedGroup];
    _totalLabel.attributedText = WQMContainersSizeText(WQMFormatBytes(total), 1);
    _totalLabel.accessibilityLabel = WQMFormatBytes(total);

    // Bar: each group by its known bytes; when nothing has a size yet, by how many containers it holds.
    NSMutableArray<NSNumber *> *bytes = [NSMutableArray new];
    NSMutableArray<NSNumber *> *counts = [NSMutableArray new];
    double byteSum = 0;
    for (NSInteger section = 0; section < WQMContainerSectionCount; section++) {
        unsigned long long value = [self knownBytesInSection:section];
        [bytes addObject:@((double)value)];
        [counts addObject:@((double)self.sections[(NSUInteger)section].count)];
        byteSum += (double)value;
    }
    NSMutableArray<UIColor *> *colors = [NSMutableArray new];
    for (NSInteger section = 0; section < WQMContainerSectionCount; section++) [colors addObject:WQMContainersSectionColor(section)];
    _bar = [WQMOwnershipBarView new];
    [_bar setFractions:byteSum > 0 ? bytes : counts colors:colors];
    [_bar setFocusIndex:self.filterSection animated:NO];

    NSMutableArray<WQMOwnershipLegendItem *> *items = [NSMutableArray new];
    for (NSInteger section = 0; section < WQMContainerSectionCount; section++) {
        WQMOwnershipLegendItem *item = [WQMOwnershipLegendItem new];
        item.section = section;
        item.accessibilityIdentifier = [NSString stringWithFormat:@"containers.legend.%ld", (long)section];
        [item configureWithTitle:WQMContainersLegendTitle(section)
                           count:self.sections[(NSUInteger)section].count
                           color:WQMContainersSectionColor(section)];
        [item addTarget:self action:@selector(legendTapped:) forControlEvents:UIControlEventTouchUpInside];
        [items addObject:item];
    }
    _legendItems = items;
    [self applyLegendFocusAnimated:NO];
    UIStackView *legendTop = [[UIStackView alloc] initWithArrangedSubviews:@[items[0], items[1]]];
    UIStackView *legendBottom = [[UIStackView alloc] initWithArrangedSubviews:@[items[2], items[3]]];
    for (UIStackView *line in @[legendTop, legendBottom]) {
        line.distribution = UIStackViewDistributionFillEqually;
        line.spacing = 16;
    }
    UIStackView *legend = [[UIStackView alloc] initWithArrangedSubviews:@[legendTop, legendBottom]];
    legend.axis = UILayoutConstraintAxisVertical;
    if (UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) {
        legendTop.axis = UILayoutConstraintAxisVertical;
        legendBottom.axis = UILayoutConstraintAxisVertical;
    }

    NSMutableArray<UIView *> *cardViews = [@[caption, _totalLabel, _bar, legend] mutableCopy];
    NSMutableArray<NSString *> *sources = [NSMutableArray array];
    if (self.result.sources & WQMContainerSourceOwnEntitlement) {
        [sources addObject:WQML(@"CONTAINERS_SOURCE_OWN", @"本机授权")];
    }
    if (self.result.sources & WQMContainerSourceContainerQuery) {
        [sources addObject:WQML(@"CONTAINERS_SOURCE_QUERY", @"容器查询")];
    }
    if (self.result.sources & WQMContainerSourceLaunchServices) {
        [sources addObject:WQML(@"CONTAINERS_SOURCE_LS", @"LaunchServices")];
    }
    if (sources.count) {
        UILabel *source = [UILabel new];
        source.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
        source.textColor = UIColor.tertiaryLabelColor;
        source.numberOfLines = 0;
        source.text = [NSString stringWithFormat:WQML(@"CONTAINERS_SOURCES", @"来源：%@"),
                       [sources componentsJoinedByString:@" + "]];
        [cardViews addObject:source];
    }
    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:cardViews];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 2;
    [content setCustomSpacing:12 afterView:_totalLabel];
    [content setCustomSpacing:10 afterView:_bar];
    [content setCustomSpacing:6 afterView:legend];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [_bar.heightAnchor constraintEqualToConstant:10],
    ]];

    // What the orange note says. "零个共享容器" is a signing fact here, not an
    // empty device: without the App Group entitlement container_query returns
    // nothing, while extension containers still come from LaunchServices. Say it
    // instead of implying the device has no shared containers.
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (!self.loading && !self.result.appGroupEntitled) {
        // Name the groups iOS actually handed over: an empty list means the
        // signer dropped the key, a list with another identifier means the
        // profile carried a different App Group. Both look like "0 containers".
        NSString *groups = self.result.entitlementGroups.count
            ? [self.result.entitlementGroups componentsJoinedByString:@", "]
            : WQML(@"CONTAINERS_NO_APP_GROUP_NONE", @"无");
#ifdef HD_MANAGER
        // HD Manager reaches other apps through hotd0g; without the group only the share inbox is lost.
        NSString *format = WQML(@"CONTAINERS_NO_APP_GROUP_HD",
                                @"本构建没有可用的 App Group，分享导入收件箱不可用。系统给这个 App 的 App Group：%@。签名时保留 group.mumu.wqmanager.hotd0g 后重装。");
#else
        NSString *format = WQML(@"CONTAINERS_NO_APP_GROUP",
                                @"本构建没有可用的 App Group，所以列不出共享容器，其他 App 的数据也读不到。系统给这个 App 的 App Group：%@。签名时保留 group.mumu.wqmanager 后重装即可。");
#endif
        [lines addObject:[NSString stringWithFormat:format, groups]];
    }
    if (self.result.truncatedGroups) {
        [lines addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_TRUNCATED", @"容器太多，只列出前 %lu 个"),
                          (unsigned long)400]];
    }
    if (overview.unknownSizeCount) {
        [lines addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_UNKNOWN_SIZE_COUNT", @"%lu 个容器大小未知"),
                          (unsigned long)overview.unknownSizeCount]];
    }
    if (overview.unreadableCount) {
        [lines addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_UNREADABLE_COUNT", @"%lu 个容器无法读取"),
                          (unsigned long)overview.unreadableCount]];
    }

    NSMutableArray<UIView *> *parts = [NSMutableArray arrayWithObject:card];
    if (lines.count) [parts addObject:[self noteViewWithLines:lines]];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:parts];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 1)];
    container.accessibilityIdentifier = @"containers.summary";
    [container addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:container.topAnchor constant:6],
        [stack.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-4],
    ]];
    self.summaryHeader = container;
    [self sizeHeader];
}

/// The orange note: a round "!" and the lines that need attention, one per line.
- (UIView *)noteViewWithLines:(NSArray<NSString *> *)lines
{
    UIView *note = [UIView new];
    note.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        UIColor *base = [WQMTheme.heroCardColor resolvedColorWithTraitCollection:traits];
        CGFloat r, g, b, a;
        [base getRed:&r green:&g blue:&b alpha:&a];
        UIColor *orange = [UIColor.systemOrangeColor resolvedColorWithTraitCollection:traits];
        CGFloat orr, og, ob, oa;
        [orange getRed:&orr green:&og blue:&ob alpha:&oa];
        CGFloat mix = 0.14;
        return [UIColor colorWithRed:r + (orr - r) * mix green:g + (og - g) * mix blue:b + (ob - b) * mix alpha:1];
    }];
    note.layer.cornerRadius = 20;
    note.layer.cornerCurve = kCACornerCurveContinuous;
    note.accessibilityIdentifier = @"containers.note";

    UILabel *mark = [UILabel new];
    mark.text = @"!";
    mark.font = [UIFont systemFontOfSize:13 weight:UIFontWeightHeavy];
    mark.textColor = UIColor.whiteColor;
    mark.textAlignment = NSTextAlignmentCenter;
    mark.backgroundColor = UIColor.systemOrangeColor;
    mark.layer.cornerRadius = 11;
    mark.clipsToBounds = YES;
    mark.isAccessibilityElement = NO;
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[[mark.widthAnchor constraintEqualToConstant:22],
                                              [mark.heightAnchor constraintEqualToConstant:22]]];
    UIView *markColumn = [UIView new];
    [markColumn addSubview:mark];
    [NSLayoutConstraint activateConstraints:@[
        [mark.topAnchor constraintEqualToAnchor:markColumn.topAnchor],
        [mark.leadingAnchor constraintEqualToAnchor:markColumn.leadingAnchor],
        [mark.trailingAnchor constraintEqualToAnchor:markColumn.trailingAnchor],
        [mark.bottomAnchor constraintLessThanOrEqualToAnchor:markColumn.bottomAnchor],
    ]];

    UILabel *text = [UILabel new];
    text.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    text.textColor = UIColor.labelColor;
    text.numberOfLines = 0;
    text.text = [lines componentsJoinedByString:@"\n"];
    text.accessibilityIdentifier = @"containers.note.text";

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[markColumn, text]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentTop;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [note addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:note.topAnchor constant:12],
        [row.leadingAnchor constraintEqualToAnchor:note.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:note.trailingAnchor constant:-14],
        [row.bottomAnchor constraintEqualToAnchor:note.bottomAnchor constant:-12],
    ]];
    return note;
}

/// Fits the header to the table's width and hands it over again.
- (void)sizeHeader
{
    UIView *container = self.summaryHeader;
    CGFloat width = self.tableView.bounds.size.width;
    if (!container || width <= 0) return;
    container.frame = CGRectMake(0, 0, width, container.frame.size.height);
    CGSize size = [container systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    container.frame = CGRectMake(0, 0, width, ceil(size.height));
    self.tableView.tableHeaderView = container;
}

/// The bar's segments grow one after another and the total counts up. `from`
/// below zero leaves the total as it is.
- (void)playSummaryEntranceCountingFrom:(double)from
{
    if (WQMTheme.shouldReduceMotion || from < 0) return;
    [self.tableView layoutIfNeeded];
    [_bar playReveal];
    NSString *formatted = WQMFormatBytes([self.overview knownBytesOfKind:WQMContainerKindSharedGroup]);
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    if (space.location == NSNotFound) return;
    NSString *unit = [formatted substringFromIndex:space.location];
    NSString *numberText = [formatted substringToIndex:space.location];
    double target = [[numberText stringByReplacingOccurrencesOfString:@"," withString:@""] doubleValue];
    if (target <= 0) return;
    BOOL whole = [numberText rangeOfString:@"."].location == NSNotFound;
    UILabel *label = _totalLabel;
    [_totalCounter countFrom:0 to:target duration:0.9 update:^(double value, BOOL finished) {
        NSString *text = finished ? formatted
            : [[NSString stringWithFormat:whole ? @"%.0f" : @"%.2f", value] stringByAppendingString:unit];
        label.attributedText = WQMContainersSizeText(text, 1);
    }];
}

#pragma mark - Filter

- (void)legendTapped:(WQMOwnershipLegendItem *)item
{
    NSInteger next = self.filterSection == item.section ? -1 : item.section;
    [self setFilter:next];
}

- (void)applyLegendFocusAnimated:(BOOL)animated
{
    NSInteger focus = self.filterSection;
    NSArray<WQMOwnershipLegendItem *> *items = _legendItems;
    void (^apply)(void) = ^{
        for (WQMOwnershipLegendItem *legend in items) {
            legend.chosen = focus == legend.section;
            legend.alpha = focus < 0 || focus == legend.section ? 1 : 0.35;
        }
    };
    if (animated && !WQMTheme.shouldReduceMotion) WQMMotionAnimate(0.3, 0, apply, nil);
    else apply();
}

- (NSUInteger)visibleRowCountInSection:(NSInteger)section filter:(NSInteger)filter
{
    if (section < 0 || (NSUInteger)section >= self.sections.count) return 0;
    if (filter >= 0 && section != filter) return 0;
    return self.sections[(NSUInteger)section].count;
}

/// Shows one group alone, or all of them again: the other groups' rows fade out
/// or in, and the rows left rise into place once more.
- (void)setFilter:(NSInteger)filter
{
    NSInteger old = self.filterSection;
    if (old == filter) return;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    NSMutableArray<NSIndexPath *> *deleted = [NSMutableArray new], *inserted = [NSMutableArray new];
    for (NSInteger section = 0; section < (NSInteger)self.sections.count; section++) {
        NSUInteger before = [self visibleRowCountInSection:section filter:old];
        NSUInteger after = [self visibleRowCountInSection:section filter:filter];
        if (before == after) continue;
        for (NSUInteger row = 0; row < before; row++) [deleted addObject:[NSIndexPath indexPathForRow:(NSInteger)row inSection:section]];
        for (NSUInteger row = 0; row < after; row++) [inserted addObject:[NSIndexPath indexPathForRow:(NSInteger)row inSection:section]];
    }
    [_bar setFocusIndex:filter animated:YES];
    BOOL reduce = WQMTheme.shouldReduceMotion;
    [self.tableView performBatchUpdates:^{
        self.filterSection = filter;
        [self applyLegendFocusAnimated:YES];
        [self.tableView deleteRowsAtIndexPaths:deleted withRowAnimation:reduce ? UITableViewRowAnimationNone : UITableViewRowAnimationFade];
        [self.tableView insertRowsAtIndexPaths:inserted withRowAnimation:reduce ? UITableViewRowAnimationNone : UITableViewRowAnimationFade];
    } completion:nil];
    if (reduce) return;
    NSUInteger order = 0;
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        if (filter >= 0 && path.section != filter) continue;
        WQMContainerRowCell *cell = (WQMContainerRowCell *)[self.tableView cellForRowAtIndexPath:path];
        if (![cell isKindOfClass:WQMContainerRowCell.class]) continue;
        WQMMotionRiseIn(cell.capsule, 0.45, 0.08 + 0.05 * order++);
        if (order >= 8) break;
    }
}

#pragma mark - Section headers

- (NSString *)noteForSection:(NSInteger)section
{
    switch ((WQMContainerSection)section) {
        case WQMContainerSectionVerified:
            return WQML(@"CONTAINERS_FOOTER_VERIFIED",
                        @"本机自己的 App Group 由签名授权确认；带扩展的关联按 bundle id 层级确认。这里只统计共享容器本身，同一容器不会重复计入。");
        case WQMContainerSectionSuspected:
            return WQML(@"CONTAINERS_FOOTER_SUSPECTED",
                        @"group.<bundle id> 只是命名习惯，系统没有声明成员关系。这里仅显示线索，不计入任何 App 的归属。");
        case WQMContainerSectionUnknown:
            return WQML(@"CONTAINERS_FOOTER_UNKNOWN",
                        @"非越狱设备上读不到其他 App 的 entitlements，共享容器也只会报告自己的 group id，因此成员关系没有可读来源。这些容器按身份去重统计，归属保持未知。写入与恢复另行评估。");
        case WQMContainerSectionExtensions:
            return WQML(@"CONTAINERS_FOOTER_EXTENSIONS",
                        @"扩展与主 App 的关联按 bundle id 层级验证，取最长匹配；宿主 App 不在列表中时保持未知。");
        default:
            return nil;
    }
}

/// One header per group, kept for the life of a result so its open/closed
/// state survives scrolling.
- (void)rebuildSectionHeaders
{
    NSMutableArray<WQMContainerSectionHeader *> *headers = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    for (NSInteger section = 0; section < WQMContainerSectionCount; section++) {
        WQMContainerSectionHeader *header = [WQMContainerSectionHeader new];
        header.section = section;
        header.accessibilityIdentifier = [NSString stringWithFormat:@"containers.section.%ld", (long)section];
        NSUInteger count = (NSUInteger)section < self.sections.count ? self.sections[(NSUInteger)section].count : 0;
        [header configureWithTitle:WQMContainersSectionTitle(section) count:count note:[self noteForSection:section]];
        [header setExpanded:[_expandedSections containsIndex:(NSUInteger)section] animated:NO];
        header.infoHandler = ^(NSInteger tapped) { [weakSelf toggleNoteInSection:tapped]; };
        [headers addObject:header];
    }
    _sectionHeaders = headers;
    _emptyFooter = nil;
}

- (void)toggleNoteInSection:(NSInteger)section
{
    if ((NSUInteger)section >= _sectionHeaders.count) return;
    BOOL open = ![_expandedSections containsIndex:(NSUInteger)section];
    if (open) [_expandedSections addIndex:(NSUInteger)section];
    else [_expandedSections removeIndex:(NSUInteger)section];
    WQMContainerSectionHeader *header = _sectionHeaders[(NSUInteger)section];
    BOOL animated = !WQMTheme.shouldReduceMotion;
    [header setExpanded:open animated:animated];
    if (animated) {
        [self.tableView performBatchUpdates:nil completion:nil];
    } else {
        [UIView performWithoutAnimation:^{ [self.tableView performBatchUpdates:nil completion:nil]; }];
    }
}

- (CGFloat)fittingHeightOfView:(UIView *)view
{
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) return 44;
    view.frame = CGRectMake(0, 0, width, MAX(view.frame.size.height, 1));
    CGSize size = [view systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                      withHorizontalFittingPriority:UILayoutPriorityRequired
                            verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    return ceil(size.height);
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    if (!self.overview) return 0;
    return WQMContainerSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)[self visibleRowCountInSection:section filter:self.filterSection];
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    if (![self visibleRowCountInSection:section filter:self.filterSection]) return nil;
    if (_sectionHeaders.count != WQMContainerSectionCount) [self rebuildSectionHeaders];
    return _sectionHeaders[(NSUInteger)section];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section
{
    if (![self visibleRowCountInSection:section filter:self.filterSection]) return CGFLOAT_MIN;
    if (_sectionHeaders.count != WQMContainerSectionCount) [self rebuildSectionHeaders];
    return [self fittingHeightOfView:_sectionHeaders[(NSUInteger)section]];
}

- (BOOL)showsEmptyExplanationInSection:(NSInteger)section
{
    return section == WQMContainerSectionVerified && !self.overview.entries.count && !self.loading;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    // The long explanations live behind each group's ⓘ; only an empty list says why here.
    return [self showsEmptyExplanationInSection:section] ? [self emptyExplanation] : nil;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section
{
    if (![self showsEmptyExplanationInSection:section]) return nil;
    if (!_emptyFooter) {
        UILabel *label = [UILabel new];
        label.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        label.textColor = UIColor.secondaryLabelColor;
        label.numberOfLines = 0;
        label.text = [self emptyExplanation];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *footer = [UIView new];
        footer.accessibilityIdentifier = @"containers.empty";
        [footer addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.topAnchor constraintEqualToAnchor:footer.topAnchor constant:18],
            [label.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:20],
            [label.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-20],
            [label.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor constant:-12],
        ]];
        _emptyFooter = footer;
    }
    return _emptyFooter;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section
{
    if (![self showsEmptyExplanationInSection:section]) return CGFLOAT_MIN;
    [self tableView:tableView viewForFooterInSection:section];
    return [self fittingHeightOfView:_emptyFooter];
}

/// Why the list is empty. A collector that produced no source at all is not the
/// same as one that looked and found nothing, so both are spelled out.
- (NSString *)emptyExplanation
{
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (!self.result.sources) {
        [lines addObject:WQML(@"CONTAINERS_NO_SOURCE",
                              @"没有任何容器来源可用：LaunchServices 数据库与容器查询都没有返回结果。调试构建未带签名授权时，本机 App Group 也不可见。")];
    } else {
        [lines addObject:WQML(@"CONTAINERS_EMPTY_DETAIL",
                              @"这次没有找到容器。扩展与 App 列表来自 LaunchServices 数据库，共享容器来自容器管理器查询。")];
    }
    return [lines componentsJoinedByString:@"\n"];
}

/// The row's second line in full, as it always read: size, owner or host, badges.
/// VoiceOver reads this; the row shows the owners as icons and the rest beside them.
- (NSArray<NSString *> *)detailPartsForEntry:(WQMContainerEntry *)entry
{
    BOOL extension = entry.kind == WQMContainerKindExtension;
    NSString *displayName = entry.identifier.length ? self.displayNames[entry.identifier] : nil;
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    [details addObject:[self sizeTextForEntry:entry]];
    if (extension) {
        if (entry.owners.count) {
            NSMutableArray *names = [NSMutableArray array];
            for (NSString *owner in entry.owners) [names addObject:self.displayNames[owner] ?: owner];
            [details addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_ROW_HOST", @"宿主 App：%@"),
                                [names componentsJoinedByString:@", "]]];
        } else {
            [details addObject:WQML(@"CONTAINERS_ROW_HOST_UNKNOWN", @"宿主 App 未找到")];
        }
        if (displayName && entry.identifier.length) [details addObject:entry.identifier];
    } else if (entry.ownership == WQMContainerOwnershipShared) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSString *owner in entry.owners) [names addObject:self.displayNames[owner] ?: owner];
        [details addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_ROW_SHARED", @"多 App 共用：%@"),
                            [names componentsJoinedByString:@", "]]];
    } else if (entry.ownership == WQMContainerOwnershipVerified) {
        [details addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_ROW_OWNER", @"归属：%@"),
                            self.displayNames[entry.owners.firstObject ?: @""] ?: entry.owners.firstObject]];
    } else if (entry.ownership == WQMContainerOwnershipSuspected) {
        [details addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_ROW_HINT", @"名称指向：%@（未确认）"),
                            self.displayNames[entry.owners.firstObject ?: @""] ?: entry.owners.firstObject]];
    } else {
        [details addObject:WQML(@"CONTAINERS_ROW_OWNER_UNKNOWN", @"归属未知")];
        NSString *reason = [self reasonTextForEntry:entry];
        if (reason.length) [details addObject:reason];
    }
    [details addObjectsFromArray:[self badgesForEntry:entry]];
    return details;
}

/// Badges after the owner: own app, cleanable, conflicts, unreadable.
- (NSArray<NSString *> *)badgesForEntry:(WQMContainerEntry *)entry
{
    NSMutableArray<NSString *> *badges = [NSMutableArray array];
    if (entry.ownBuild) [badges addObject:WQML(@"CONTAINERS_OWN_BADGE", @"本机 App")];
    if ([self canCleanupEntry:entry]) {
        [badges addObject:entry.ownBuild
            ? WQML(@"CONTAINERS_CLEANABLE_BADGE", @"可清理")
            : WQML(@"CONTAINERS_CLEANABLE_SHARED_BADGE", @"可清理（别人的）")];
    }
    if (entry.identityConflict) [badges addObject:WQML(@"CONTAINERS_CONFLICT_BADGE", @"标识冲突")];
    if (entry.duplicateIdentifier) {
        [badges addObject:[NSString stringWithFormat:WQML(@"CONTAINERS_DUPLICATE_BADGE", @"同一标识出现在 %lu 个容器"),
                           (unsigned long)entry.duplicateContainerCount]];
    }
    if (entry.probed && !entry.readable) {
        [badges addObject:WQML(@"CONTAINERS_ROW_UNREADABLE", @"无法读取")];
    }
    return badges;
}

/// What the row writes beside the owner icons: the relation in words, then the
/// badges, each in its own colour.
- (NSAttributedString *)visibleDetailForEntry:(WQMContainerEntry *)entry
{
    BOOL extension = entry.kind == WQMContainerKindExtension;
    NSMutableArray<NSString *> *plain = [NSMutableArray array];
    if (extension) {
        if (entry.owners.count) [plain addObject:WQML(@"CONTAINERS_ROW_HOST_SHORT", @"宿主 App")];
        else [plain addObject:WQML(@"CONTAINERS_ROW_HOST_UNKNOWN", @"宿主 App 未找到")];
        NSString *displayName = entry.identifier.length ? self.displayNames[entry.identifier] : nil;
        if (displayName && entry.identifier.length) [plain addObject:entry.identifier];
    } else if (entry.ownership == WQMContainerOwnershipShared) {
        [plain addObject:WQML(@"CONTAINERS_ROW_SHARED_SHORT", @"多 App 共用")];
    } else if (entry.ownership == WQMContainerOwnershipSuspected) {
        [plain addObject:WQML(@"CONTAINERS_ROW_HINT_SHORT", @"名称指向，未确认")];
    } else if (entry.ownership != WQMContainerOwnershipVerified) {
        [plain addObject:WQML(@"CONTAINERS_ROW_OWNER_UNKNOWN", @"归属未知")];
        NSString *reason = [self reasonTextForEntry:entry];
        if (reason.length) [plain addObject:reason];
    }
    UIFont *font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
    UIFont *bold = WQMScaledFont(11.5, UIFontWeightSemibold, UIFontTextStyleCaption1, 20);
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    NSDictionary *separator = @{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.tertiaryLabelColor};
    for (NSString *part in plain) {
        if (text.length) [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" · " attributes:separator]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:part attributes:@{
            NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    }
    NSString *own = WQML(@"CONTAINERS_OWN_BADGE", @"本机 App");
    NSString *unreadable = WQML(@"CONTAINERS_ROW_UNREADABLE", @"无法读取");
    for (NSString *badge in [self badgesForEntry:entry]) {
        UIColor *color = [badge isEqualToString:own] ? WQMTheme.accentColor
            : [badge isEqualToString:unreadable] ? WQMTheme.dangerColor
            : (entry.identityConflict || entry.duplicateIdentifier) && ![badge hasPrefix:WQML(@"CONTAINERS_CLEANABLE_BADGE", @"可清理")]
                ? UIColor.systemOrangeColor : WQMTheme.accentColor;
        if (text.length) [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" · " attributes:separator]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:badge attributes:@{
            NSFontAttributeName: bold, NSForegroundColorAttributeName: color}]];
    }
    return text;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMContainerEntry *entry = [self entryAtIndexPath:indexPath];
    if (!entry) return [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    WQMContainerRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"container" forIndexPath:indexPath];
    BOOL extension = entry.kind == WQMContainerKindExtension;
    NSString *displayName = entry.identifier.length ? self.displayNames[entry.identifier] : nil;
    NSString *title = extension ? (displayName ?: entry.identifier ?: entry.path)
                                : (entry.identifier ?: entry.path);
    NSArray<NSString *> *owners = entry.ownership == WQMContainerOwnershipUnknown && !extension ? @[] : entry.owners;
    [cell configureWithTitle:title
                   monospace:!extension
                      owners:owners
                displayNames:self.displayNames
                      detail:[self visibleDetailForEntry:entry]
                        size:[self sizeTextForEntry:entry]
                    readable:entry.readable
                       color:WQMContainersSectionColor(indexPath.section)
                      dashed:indexPath.section == WQMContainerSectionSuspected];
    // The labels stay separate elements, as the system cell's were: the title
    // and the badges are found and tapped by their text.
    cell.spokenDetail = [[self detailPartsForEntry:entry] componentsJoinedByString:@" · "];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"containers.row.%ld.%ld",
                                    (long)indexPath.section, (long)indexPath.row];
    cell.accessibilityHint = entry.readable ? WQML(@"CONTAINERS_BROWSE", @"只读浏览") : nil;
    return cell;
}

/// The first rows of a fresh result rise in one after another, once.
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_rowsEntering || ![cell isKindOfClass:WQMContainerRowCell.class]) return;
    if (_rowsEntered >= 10) { _rowsEntering = NO; return; }
    WQMMotionRiseIn(((WQMContainerRowCell *)cell).capsule, 0.5, 0.25 + 0.05 * _rowsEntered);
    _rowsEntered++;
    if (_rowsEntered == 1) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self) self->_rowsEntering = NO;
        });
    }
}

/// Actions are exposed through a context menu instead of a swipe so the row
/// keeps a single tap target for browsing.
- (UIMenu *)menuForEntry:(WQMContainerEntry *)entry
{
    NSString *path = entry.path;
    NSString *title = entry.identifier ?: path.lastPathComponent;
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    if (entry.readable) {
        NSString *open = [self canCleanupEntry:entry]
            ? WQML(@"CONTAINERS_BROWSE_CLEANABLE", @"浏览（可清理）")
            : WQML(@"CONTAINERS_BROWSE", @"只读浏览");
        [actions addObject:[UIAction actionWithTitle:open
                                               image:[UIImage systemImageNamed:@"folder"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [weakSelf openBrowserForEntry:entry title:title];
        }]];
    }
    [actions addObject:[UIAction actionWithTitle:WQML(@"CONTAINERS_COPY_PATH", @"复制路径")
                                           image:[UIImage systemImageNamed:@"doc.on.doc"]
                                      identifier:nil
                                         handler:^(__unused UIAction *action) {
        UIPasteboard.generalPasteboard.string = path;
    }]];
    return [UIMenu menuWithChildren:actions];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    if (indexPath.section >= (NSInteger)self.sections.count) return nil;
    NSArray<WQMContainerEntry *> *rows = self.sections[(NSUInteger)indexPath.section];
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= rows.count) return nil;
    WQMContainerEntry *entry = rows[(NSUInteger)indexPath.row];
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [self menuForEntry:entry];
    }];
}


- (NSString *)sizeTextForEntry:(WQMContainerEntry *)entry
{
    if (entry.sizeKnown) return WQMFormatBytes(entry.sizeBytes);
    if (!entry.probed || !entry.readable) return WQML(@"CONTAINERS_SIZE_UNREADABLE", @"大小未统计");
    if (entry.sizeBytes > 0) {
        return [NSString stringWithFormat:WQML(@"CONTAINERS_SIZE_AT_LEAST", @"至少 %@"),
                WQMFormatBytes(entry.sizeBytes)];
    }
    return WQML(@"CONTAINERS_SIZE_UNKNOWN", @"大小未知");
}

- (NSString *)reasonTextForEntry:(WQMContainerEntry *)entry
{
    switch (entry.unknownReason) {
        case WQMContainerUnknownReasonNoMembershipSource:
            return WQML(@"CONTAINERS_REASON_NO_SOURCE", @"系统没有可读的成员关系来源");
        case WQMContainerUnknownReasonHostAppMissing:
            return WQML(@"CONTAINERS_REASON_HOST_MISSING", @"宿主 App 的容器不在列表中");
        case WQMContainerUnknownReasonIdentifierUnavailable:
            return WQML(@"CONTAINERS_REASON_NO_ID", @"容器没有报告标识");
        case WQMContainerUnknownReasonIdentityConflict:
            return WQML(@"CONTAINERS_REASON_CONFLICT", @"同一路径出现两个标识");
        default:
            return nil;
    }
}

- (WQMContainerEntry *)entryAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section < 0 || (NSUInteger)indexPath.section >= self.sections.count) return nil;
    NSArray<WQMContainerEntry *> *rows = self.sections[(NSUInteger)indexPath.section];
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= rows.count) return nil;
    return rows[(NSUInteger)indexPath.row];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    WQMContainerEntry *entry = [self entryAtIndexPath:indexPath];
    if (!entry) return;
    [self openBrowserForEntry:entry title:entry.identifier ?: entry.path.lastPathComponent];
}

/// Cleanup is offered only for the shared group this build is entitled to: the
/// Cleanup needs a container this process can actually read; write access was
/// measured on device (a foreign group accepted a create-plus-unlink probe), so
/// gating on ownership alone would hide a capability that exists. The warning in
/// the browser carries the risk instead: the owner of a foreign group is
/// unprovable and the other app loses the files immediately.
///
/// A group with no container-manager identifier is browse-only: a move out of
/// it could not prove, right before it happens, that the folder is still that
/// group. Only the Debug UI fixtures go without one.
static BOOL WQMContainerEntryIsUIFixture(WQMContainerEntry *entry);

- (BOOL)canCleanupEntry:(WQMContainerEntry *)entry
{
    if (entry == nil || entry.kind != WQMContainerKindSharedGroup || !entry.readable) return NO;
    return entry.identifier.length > 0 || WQMContainerEntryIsUIFixture(entry);
}

/// The Debug UI fixtures live in our own tmp and carry no container-manager
/// identifier. Always NO in Release builds.
static BOOL WQMContainerEntryIsUIFixture(WQMContainerEntry *entry)
{
#if DEBUG
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"WQMContainersFixture"];
    return [NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue] &&
        WQRelativePathInside(root, entry.path) != nil;
#else
    (void)entry;
    return NO;
#endif
}

/// The container's identity now, plus the apps known to use it (this build
/// excluded: it is the one doing the cleanup).
- (nullable WQMSafeTrashContainer *)trashContainerForEntry:(WQMContainerEntry *)entry
{
    NSString *own = NSBundle.mainBundle.bundleIdentifier ?: @"";
    NSMutableArray<NSString *> *owners = [NSMutableArray new];
    for (NSString *owner in entry.owners) {
        if (!owner.length) continue;
        if (own.length && ([owner isEqualToString:own] || [owner hasPrefix:[own stringByAppendingString:@"."]])) continue;
        if (![owners containsObject:owner]) [owners addObject:owner];
    }
    NSString *identifier = WQMContainerEntryIsUIFixture(entry) ? nil : entry.identifier;
    return [WQMSafeTrashContainer captureAtPath:entry.path identifier:identifier runningBundleIdentifiers:owners];
}

- (void)openBrowserForEntry:(WQMContainerEntry *)entry title:(NSString *)title
{
    if (![self canCleanupEntry:entry] && !entry.readable) {
        [self presentUnreadable:title];
        return;
    }
    WQMContainerBrowserViewController *browser =
        [[WQMContainerBrowserViewController alloc] initWithRootPath:entry.path title:title];
    // Read the capability from the entry we already hold: looking the container up
    // again by path missed the fixture container and silently disabled cleanup.
    if ([self canCleanupEntry:entry]) {
        // No recorded identity, no cleanup: a later move must be able to prove
        // it is still acting on this very container.
        browser.trashContainer = [self trashContainerForEntry:entry];
    }
    browser.cleanupAllowed = [self canCleanupEntry:entry] && browser.trashContainer != nil;
    browser.foreignContainer = !entry.ownBuild;
    [self.navigationController pushViewController:browser animated:YES];
}

- (void)presentUnreadable:(NSString *)title
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title
                         message:WQML(@"CONTAINERS_UNREADABLE_ALERT",
                                      @"这个容器当前无法读取。App 未运行或系统收回了访问权限时会出现这种情况；这里不会尝试写入。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
