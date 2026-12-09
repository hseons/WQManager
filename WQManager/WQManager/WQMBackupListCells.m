#import "WQMKeyStore.h"
#import <stdatomic.h>
#import "WQMBackupListCells.h"
#import "WQMAppIconService.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Helpers

// Rows are configured over and over; formatters are cached per language.
static NSDateFormatter *WQMBackupFormatter(NSString *key, void (^setup)(NSDateFormatter *formatter))
{
    static NSMutableDictionary<NSString *, NSDateFormatter *> *cache;
    static NSString *cachedLocaleIdentifier;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    NSLocale *locale = [WQMLanguageManager sharedManager].locale;
    NSString *localeIdentifier = locale.localeIdentifier ?: @"";
    if (![cachedLocaleIdentifier isEqualToString:localeIdentifier]) {
        [cache removeAllObjects];
        cachedLocaleIdentifier = localeIdentifier;
    }
    NSDateFormatter *formatter = cache[key];
    if (!formatter) {
        formatter = [NSDateFormatter new];
        formatter.locale = locale;
        setup(formatter);
        cache[key] = formatter;
    }
    return formatter;
}

NSString *WQMBackupClockText(NSDate *date)
{
    if (!date) return @"";
    return [WQMBackupFormatter(@"time", ^(NSDateFormatter *formatter) {
        formatter.dateStyle = NSDateFormatterNoStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
    }) stringFromDate:date];
}

NSString *WQMBackupTimestampText(NSDate *date)
{
    if (!date) return @"";
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSString *time = WQMBackupClockText(date);
    if ([calendar isDateInToday:date]) {
        return [NSString stringWithFormat:WQML(@"TIMESTAMP_TODAY_FORMAT", @"今天 %@"), time];
    }
    if ([calendar isDateInYesterday:date]) {
        return [NSString stringWithFormat:WQML(@"TIMESTAMP_YESTERDAY_FORMAT", @"昨天 %@"), time];
    }
    BOOL sameYear = [calendar component:NSCalendarUnitYear fromDate:date] ==
                    [calendar component:NSCalendarUnitYear fromDate:NSDate.date];
    NSString *template = sameYear ? @"MMMd" : @"yMMMd";
    NSString *day = [WQMBackupFormatter(template, ^(NSDateFormatter *formatter) {
        [formatter setLocalizedDateFormatFromTemplate:template];
    }) stringFromDate:date];
    return [NSString stringWithFormat:@"%@ %@", day, time];
}

BOOL WQMBackupIsSafety(WQMBackupRecord *backup)
{
    return [backup.reason isEqualToString:@"恢复前自动安全备份"] ||
           [backup.reason isEqualToString:@"Automatic safety backup before restore"] ||
           [backup.scopeCode isEqualToString:@"safety"];
}

NSString *WQMBackupKindText(WQMBackupRecord *backup)
{
    if (WQMBackupIsSafety(backup)) return WQML(@"RESTORE_SAFETY_REASON", @"恢复前自动安全备份");
    if (backup.scopeName.length) return backup.scopeName;
    return WQML(@"BACKUP_REASON_USER", @"用户备份");
}

static NSString *WQMBackupKindSymbol(WQMBackupRecord *backup)
{
    if (WQMBackupIsSafety(backup)) return @"shield.fill";
    if ([backup.scopeCode isEqualToString:@"quick"]) return @"bolt.fill";
    if ([backup.scopeCode isEqualToString:@"full"]) return @"externaldrive.fill";
    return @"slider.horizontal.3";
}

NSString *WQMBackupSizeText(WQMBackupRecord *backup)
{
    return backup.totalBytes ? WQMFormatBytes(backup.totalBytes) : WQML(@"BACKUP_SIZE_PENDING", @"大小待统计");
}

NSInteger WQMBackupDayRank(NSDate *date)
{
    if (!date) return 3;
    NSCalendar *calendar = NSCalendar.currentCalendar;
    if ([calendar isDateInToday:date]) return 0;
    if ([calendar isDateInYesterday:date]) return 1;
    if ([calendar isDate:date equalToDate:NSDate.date toUnitGranularity:NSCalendarUnitWeekOfYear]) return 2;
    return 3;
}

NSString *WQMBackupDayHeading(NSDate *date)
{
    switch (WQMBackupDayRank(date)) {
        case 0: return WQML(@"BACKUP_DAY_TODAY", @"今天");
        case 1: return WQML(@"BACKUP_DAY_YESTERDAY", @"昨天");
        case 2: return WQML(@"BACKUP_DAY_THIS_WEEK", @"本周");
        default: return WQML(@"BACKUP_DAY_EARLIER", @"更早");
    }
}

NSString *WQMBackupVerificationTimestampText(NSDate *date)
{
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"MM-dd HH:mm";
    });
    return [formatter stringFromDate:date];
}

static UILabel *WQMBackupLabel(UIFont *font, UIColor *color)
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

static BOOL WQMBackupLargeText(UITraitCollection *traits)
{
    return UIContentSizeCategoryIsAccessibilityCategory(traits.preferredContentSizeCategory);
}

/// The kind of a backup as a symbol on a disc; the safety backup is orange.
static void WQMBackupSetKind(UIImageView *image, WQMBackupRecord *backup, CGFloat pointSize)
{
    image.image = [UIImage systemImageNamed:WQMBackupKindSymbol(backup)
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold]];
    image.tintColor = WQMBackupIsSafety(backup) ? UIColor.systemOrangeColor : UIColor.labelColor;
}

/// The note as a small tag after the title.
static NSAttributedString *WQMBackupTitleWithNote(NSString *title, NSString *note, UIFont *font)
{
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.labelColor}];
    if (note.length) {
        NSString *shortNote = note.length > 24 ? [[note substringToIndex:23] stringByAppendingString:@"…"] : note;
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  "]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:shortNote attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:font.pointSize * 0.72 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: UIColor.secondaryLabelColor,
            NSBaselineOffsetAttributeName: @(font.pointSize * 0.08)}]];
    }
    return text;
}

static UIImageView *WQMBackupLockView(void)
{
    UIImageView *lock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]]];
    lock.tintColor = UIColor.secondaryLabelColor;
    [lock setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [lock setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return lock;
}

static NSString *WQMBackupAccessibilityText(WQMBackupRecord *backup, NSString *_Nullable appName)
{
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    if (appName.length) [parts addObject:appName];
    [parts addObject:WQMBackupTimestampText(backup.createdAt)];
    [parts addObject:WQMBackupKindText(backup)];
    [parts addObject:WQMBackupSizeText(backup)];
    if (backup.note.length) [parts addObject:backup.note];
    if (backup.protectedBackup) [parts addObject:WQML(@"BACKUP_PROTECTED", @"重要备份已保护")];
    return [parts componentsJoinedByString:@"，"];
}

#pragma mark - Icon disc

/// The skeleton's two tones, a step apart in light and in dark.
static UIColor *WQMBackupSkeletonColor(BOOL highlight)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
        CGFloat white = dark ? (highlight ? 0.22 : 0.16) : (highlight ? 0.965 : 0.91);
        return [UIColor colorWithWhite:white alpha:1];
    }];
}

@implementation WQMBackupIconDisc {
    UIView *_skeleton;
    CAGradientLayer *_shimmer;
}

- (instancetype)initWithDiameter:(CGFloat)diameter iconSide:(CGFloat)side
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.backgroundColor = UIColor.systemBackgroundColor;
        self.layer.cornerRadius = diameter / 2;
        self.userInteractionEnabled = NO;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.layer.cornerRadius = round(side * 0.24);
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        _iconView.clipsToBounds = YES;
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_iconView];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:diameter],
            [self.heightAnchor constraintEqualToConstant:diameter],
            [_iconView.widthAnchor constraintEqualToConstant:side],
            [_iconView.heightAnchor constraintEqualToConstant:side],
            [_iconView.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}

- (void)setBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    _iconView.image = [WQMAppIconService iconForBundleIdentifier:bundleIdentifier displayName:displayName];
}

- (void)showIconForBundleIdentifier:(NSString *)bundleIdentifier
                        displayName:(NSString *)displayName
                           animated:(BOOL)animated
{
    if ([WQMAppIconService iconStateForBundleIdentifier:bundleIdentifier] == WQMAppIconStateLoading) {
        [_iconView.layer removeAnimationForKey:@"wqm.arrive"];
        _iconView.image = nil;
        [self showSkeleton];
        return;
    }
    BOOL replacing = _skeleton && !_skeleton.hidden;
    _iconView.image = [WQMAppIconService iconForBundleIdentifier:bundleIdentifier displayName:displayName];
    BOOL play = animated && replacing && self.window != nil;
    [self hideSkeletonAnimated:play];
    if (play) [self playArrival];
}

- (void)showSkeleton
{
    if (!_skeleton) {
        _skeleton = [UIView new];
        _skeleton.layer.cornerRadius = _iconView.layer.cornerRadius;
        _skeleton.layer.cornerCurve = kCACornerCurveContinuous;
        _skeleton.clipsToBounds = YES;
        _skeleton.userInteractionEnabled = NO;
        _skeleton.translatesAutoresizingMaskIntoConstraints = NO;
        _shimmer = [CAGradientLayer layer];
        _shimmer.startPoint = CGPointMake(0, 0.5);
        _shimmer.endPoint = CGPointMake(1, 0.5);
        _shimmer.locations = @[@0.3, @0.5, @0.7];
        [_skeleton.layer addSublayer:_shimmer];
        [self addSubview:_skeleton];
        [NSLayoutConstraint activateConstraints:@[
            [_skeleton.leadingAnchor constraintEqualToAnchor:_iconView.leadingAnchor],
            [_skeleton.trailingAnchor constraintEqualToAnchor:_iconView.trailingAnchor],
            [_skeleton.topAnchor constraintEqualToAnchor:_iconView.topAnchor],
            [_skeleton.bottomAnchor constraintEqualToAnchor:_iconView.bottomAnchor],
        ]];
        // CGColors in the shimmer do not follow light / dark on their own.
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                           withAction:@selector(updateSkeletonColors)];
    }
    [_skeleton.layer removeAllAnimations];
    _skeleton.hidden = NO;
    _skeleton.alpha = 1;
    [self updateSkeletonColors];
    [_shimmer removeAnimationForKey:@"wqm.shimmer"];
    if (WQMTheme.shouldReduceMotion) return;   // A still skeleton: no sweep.
    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"locations"];
    sweep.fromValue = @[@-0.6, @-0.4, @-0.2];
    sweep.toValue = @[@1.2, @1.4, @1.6];
    sweep.duration = 1.3;
    sweep.repeatCount = HUGE_VALF;
    [_shimmer addAnimation:sweep forKey:@"wqm.shimmer"];
}

- (void)hideSkeletonAnimated:(BOOL)animated
{
    if (!_skeleton || _skeleton.hidden) return;
    if (!animated) {
        [_shimmer removeAnimationForKey:@"wqm.shimmer"];
        _skeleton.hidden = YES;
        return;
    }
    [UIView animateWithDuration:0.2 animations:^{
        self->_skeleton.alpha = 0;
    } completion:^(BOOL finished) {
        if (!finished || self->_skeleton.alpha > 0) return;
        [self->_shimmer removeAnimationForKey:@"wqm.shimmer"];
        self->_skeleton.hidden = YES;
        self->_skeleton.alpha = 1;
    }];
}

/// 92% → 102% → 100% with a fade, about a third of a second. Reduce Motion: the fade alone.
- (void)playArrival
{
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0;
    fade.toValue = @1;
    if (WQMTheme.shouldReduceMotion) {
        fade.duration = 0.2;
        [_iconView.layer addAnimation:fade forKey:@"wqm.arrive"];
        return;
    }
    CAKeyframeAnimation *scale = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    scale.values = @[@0.92, @1.02, @1.0];
    scale.keyTimes = @[@0, @0.7, @1];
    CAAnimationGroup *arrive = [CAAnimationGroup animation];
    arrive.animations = @[fade, scale];
    arrive.duration = 0.35;
    arrive.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1 :0.36 :1];
    [_iconView.layer addAnimation:arrive forKey:@"wqm.arrive"];
}

- (void)updateSkeletonColors
{
    if (!_skeleton) return;
    UITraitCollection *traits = self.traitCollection;
    UIColor *base = [WQMBackupSkeletonColor(NO) resolvedColorWithTraitCollection:traits];
    UIColor *light = [WQMBackupSkeletonColor(YES) resolvedColorWithTraitCollection:traits];
    _shimmer.colors = @[(id)base.CGColor, (id)light.CGColor, (id)base.CGColor];
    _skeleton.backgroundColor = base;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    if (_skeleton) _shimmer.frame = _skeleton.bounds;
}

@end

#pragma mark - Card rows

@implementation WQMBackupCardRowCell {
    NSLayoutConstraint *_cardBottom;
    NSLayoutConstraint *_bodyTop, *_bodyLeading, *_bodyTrailing, *_bodyBottom;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.clipsToBounds = NO;
        self.contentView.clipsToBounds = NO;

        _cardView = [UIView new];
        _cardView.backgroundColor = WQMSoftFillColor();
        _cardView.layer.cornerRadius = [self cornerRadius];
        _cardView.layer.cornerCurve = kCACornerCurveContinuous;
        _cardView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_cardView];
        _body = [UIView new];
        _body.translatesAutoresizingMaskIntoConstraints = NO;
        [_cardView addSubview:_body];
        _pressView = _cardView;

        NSLayoutConstraint *fill = [_cardView.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor constant:-32];
        fill.priority = 999;
        _cardBottom = [_cardView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor];
        _bodyTop = [_body.topAnchor constraintEqualToAnchor:_cardView.topAnchor];
        _bodyLeading = [_body.leadingAnchor constraintEqualToAnchor:_cardView.leadingAnchor];
        _bodyTrailing = [_cardView.trailingAnchor constraintEqualToAnchor:_body.trailingAnchor];
        _bodyBottom = [_cardView.bottomAnchor constraintEqualToAnchor:_body.bottomAnchor];
        [NSLayoutConstraint activateConstraints:@[
            [_cardView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_cardView.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_cardView.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill, _cardBottom, _bodyTop, _bodyLeading, _bodyTrailing, _bodyBottom,
        ]];
        self.edges = WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom;
    }
    return self;
}

- (CGFloat)cornerRadius { return 30; }
- (CGFloat)bottomGap { return 12; }

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    return NSDirectionalEdgeInsetsMake(edges & WQMBackupCardEdgeTop ? 10 : 0, 10,
                                       edges & WQMBackupCardEdgeBottom ? 10 : 0, 10);
}

- (void)setEdges:(WQMBackupCardEdges)edges
{
    _edges = edges;
    CACornerMask mask = 0;
    if (edges & WQMBackupCardEdgeTop) mask |= kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    if (edges & WQMBackupCardEdgeBottom) mask |= kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    _cardView.layer.maskedCorners = mask;
    _cardView.layer.cornerRadius = mask ? [self cornerRadius] : 0;
    _cardBottom.constant = edges & WQMBackupCardEdgeBottom ? -[self bottomGap] : 0;
    NSDirectionalEdgeInsets insets = [self bodyInsetsForEdges:edges];
    _bodyTop.constant = insets.top;
    _bodyLeading.constant = insets.leading;
    _bodyTrailing.constant = insets.trailing;
    _bodyBottom.constant = insets.bottom;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    if (self.pressView) WQMMotionPress(self.pressView, highlighted);
}

- (void)playArrival
{
    UIView *view = self.pressView ?: self.cardView;
    if (!view || WQMTheme.shouldReduceMotion || !self.window) return;
    [self layoutIfNeeded];
    [UIView performWithoutAnimation:^{
        view.alpha = 0;
        view.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, -22), 0.94, 0.94);
    }];
    [UIView animateWithDuration:0.52 delay:0.06 usingSpringWithDamping:0.62 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    } completion:nil];
    // A purple outline and tint that fade: this is the one that is new.
    UIColor *purple = [UIColor colorWithRed:163.0 / 255 green:112.0 / 255 blue:240.0 / 255 alpha:1];
    CALayer *flash = [CALayer layer];
    flash.frame = view.bounds;
    flash.cornerRadius = view.layer.cornerRadius;
    flash.cornerCurve = view.layer.cornerCurve;
    flash.maskedCorners = view.layer.maskedCorners;
    flash.borderWidth = 2;
    flash.borderColor = [purple colorWithAlphaComponent:0.75].CGColor;
    flash.backgroundColor = [purple colorWithAlphaComponent:0.16].CGColor;
    flash.opacity = 0;
    [view.layer addSublayer:flash];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [flash removeFromSuperlayer]; }];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    fade.duration = 1.4;
    fade.beginTime = CACurrentMediaTime() + 0.2;
    fade.fillMode = kCAFillModeBackwards;
    fade.timingFunction = WQMMotionEaseOutFunction();
    [flash addAnimation:fade forKey:@"wqm.flash"];
    [CATransaction commit];
}

@end

#pragma mark - App card head

@implementation WQMBackupGroupHeaderCell {
    WQMBackupIconDisc *_disc;
    UILabel *_nameLabel;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIStackView *_row;
    NSString *_bundleIdentifier;
    NSString *_displayName;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:48 iconSide:30];
        _nameLabel = WQMBackupLabel(WQMScaledFont(17, UIFontWeightSemibold, UIFontTextStyleHeadline, 30), UIColor.labelColor);
        _nameLabel.numberOfLines = 0;
        _detailLabel = WQMBackupLabel(WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.secondaryLabelColor);
        _detailLabel.numberOfLines = 0;
        _sizeLabel = WQMBackupLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor);
        _sizeLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightSemibold] maximumPointSize:26];
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        _row = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, texts, _sizeLabel]];
        _row.spacing = 12;
        _row.alignment = UIStackViewAlignmentCenter;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:_row];
        [NSLayoutConstraint activateConstraints:@[
            [_row.topAnchor constraintEqualToAnchor:self.body.topAnchor],
            [_row.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor],
            [_row.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [_row.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    return NSDirectionalEdgeInsetsMake(10, 10, edges & WQMBackupCardEdgeBottom ? 10 : 6, 16);
}

- (void)configureWithGroup:(WQMBackupGroup *)group
{
    _bundleIdentifier = group.bundleIdentifier;
    _displayName = group.displayName;
    [self refreshIcon];
    _nameLabel.text = group.displayName.length ? group.displayName : group.bundleIdentifier;
    NSString *count = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_COUNT", @"%lu 份"), (unsigned long)group.backups.count];
    _detailLabel.text = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_LATEST", @"%@ · 最近 %@"),
                         count, WQMBackupTimestampText(group.latestAt)];
    _sizeLabel.text = group.totalBytes ? WQMFormatBytes(group.totalBytes) : WQML(@"BACKUP_SIZE_PENDING", @"大小待统计");
    BOOL large = WQMBackupLargeText(self.traitCollection);
    _row.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _row.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", _nameLabel.text, _detailLabel.text, _sizeLabel.text];
    self.accessibilityHint = WQML(@"BACKUP_GROUP_OPEN_HINT", @"查看这个 App 的全部备份");
    self.accessibilityIdentifier = @"backups.group";
}

- (void)refreshIcon
{
    [_disc setBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

- (void)pulseSize
{
    if (WQMTheme.shouldReduceMotion || !self.window) return;
    UILabel *label = _sizeLabel;
    [UIView performWithoutAnimation:^{
        label.transform = CGAffineTransformMakeScale(1.14, 1.14);
        label.textColor = [UIColor colorWithRed:163.0 / 255 green:112.0 / 255 blue:240.0 / 255 alpha:1];
    }];
    WQMMotionAnimate(0.62, 0, ^{ label.transform = CGAffineTransformIdentity; }, nil);
    [UIView transitionWithView:label duration:0.62 options:UIViewAnimationOptionTransitionCrossDissolve
                    animations:^{ label.textColor = UIColor.labelColor; } completion:nil];
}

@end

#pragma mark - One backup

/// Encryption and origin marks after the kind (docs/BACKUP_ENCRYPTION_PLAN.md §7.4).
/// 0.7.0 backups (legacy) carry none beyond "unencrypted": nothing is wrong with them.
/// Whether the key is lost, for every row of a list: looked up once, again only after the key
/// or the library changed, or the app came back to the foreground (main thread).
static atomic_bool gWQMBackupKeyLostKnown;
static BOOL WQMBackupKeyLost(void)
{
    static BOOL lost;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Run on the posting thread (no queue): only a flag is cleared, so whoever posts —
        // possibly a background queue holding a lock — never waits for the main thread.
        void (^forget)(NSNotification *) = ^(__unused NSNotification *note) { atomic_store(&gWQMBackupKeyLostKnown, false); };
        for (NSNotificationName name in @[WQMKeyStoreDidChangeNotification, WQMBackupStoreDidChangeNotification,
                                          UIApplicationWillEnterForegroundNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:forget];
        }
    });
    if (!atomic_exchange(&gWQMBackupKeyLostKnown, true)) lost = WQMKeyStore.state == WQMKeyStoreStateLost;
    return lost;
}

static NSAttributedString *WQMBackupBadges(WQMBackupRecord *backup, UIFont *font)
{
    NSMutableAttributedString *badges = [NSMutableAttributedString new];
    UIFont *bold = [UIFont systemFontOfSize:font.pointSize weight:UIFontWeightSemibold];
    void (^add)(NSString *, UIColor *) = ^(NSString *text, UIColor *color) {
        [badges appendAttributedString:[[NSAttributedString alloc] initWithString:@" · "
            attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
        [badges appendAttributedString:[[NSAttributedString alloc] initWithString:text
            attributes:@{NSFontAttributeName: bold, NSForegroundColorAttributeName: color}]];
    };
    if (backup.encrypted && WQMBackupKeyLost()) {
        add(WQML(@"BACKUP_BADGE_UNOPENABLE", @"无法打开"), UIColor.systemRedColor);
    } else if (backup.encrypted) {
        add(WQML(@"BACKUP_BADGE_ENCRYPTED", @"🔒 已加密"), UIColor.systemGreenColor);
    } else {
        add(WQML(@"BACKUP_BADGE_UNENCRYPTED", @"未加密"), UIColor.systemOrangeColor);
    }
    if (backup.origin == WQMBackupOriginImported) {
        add(WQML(@"BACKUP_BADGE_IMPORTED", @"来自其他设备"), UIColor.secondaryLabelColor);
    } else if (backup.origin == WQMBackupOriginUnverified) {
        add(WQML(@"BACKUP_BADGE_UNVERIFIED", @"来源未验证"), UIColor.systemOrangeColor);
    }
    return badges;
}

@implementation WQMBackupVersionCell {
    UIView *_row;
    UIView *_kindDisc;
    UIImageView *_kindImage;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIImageView *_lock;
    UIView *_separator;
    UIStackView *_stack;
    NSString *_kindText;
    NSAttributedString *_badges;
    NSString *_baseAccessibility;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _row = [UIView new];
        _row.layer.cornerRadius = 20;
        _row.layer.cornerCurve = kCACornerCurveContinuous;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:_row];

        UIImageView *kindImage = nil;
        _kindDisc = WQMMakeSymbolDisc(34, nil, nil, 0, UIImageSymbolWeightUnspecified, &kindImage);
        _kindImage = kindImage;
        _titleLabel = [UILabel new];
        _titleLabel.numberOfLines = 0;
        _detailLabel = WQMBackupLabel(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.secondaryLabelColor);
        _detailLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        _lock = WQMBackupLockView();
        _sizeLabel = WQMBackupLabel(WQMScaledFont(13.5, UIFontWeightRegular, UIFontTextStyleSubheadline, 24), UIColor.secondaryLabelColor);
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        _stack = [[UIStackView alloc] initWithArrangedSubviews:@[_kindDisc, texts, _lock, _sizeLabel]];
        _stack.spacing = 11;
        _stack.alignment = UIStackViewAlignmentCenter;
        [_stack setCustomSpacing:8 afterView:_lock];
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_row addSubview:_stack];

        _separator = [UIView new];
        _separator.backgroundColor = WQMHairlineColor();
        _separator.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:_separator];

        [NSLayoutConstraint activateConstraints:@[
            [_row.topAnchor constraintEqualToAnchor:self.body.topAnchor],
            [_row.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor],
            [_row.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [_row.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor],
            [_stack.topAnchor constraintEqualToAnchor:_row.topAnchor constant:10],
            [_stack.leadingAnchor constraintEqualToAnchor:_row.leadingAnchor constant:12],
            [_stack.trailingAnchor constraintEqualToAnchor:_row.trailingAnchor constant:-14],
            [_stack.bottomAnchor constraintEqualToAnchor:_row.bottomAnchor constant:-10],
            [_row.heightAnchor constraintGreaterThanOrEqualToConstant:56],
            [_separator.heightAnchor constraintEqualToConstant:1],
            [_separator.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_separator.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [_separator.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor],
        ]];
        self.filled = YES;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    if (self.filled) {
        return NSDirectionalEdgeInsetsMake(edges & WQMBackupCardEdgeTop ? 10 : 4, 10,
                                           edges & WQMBackupCardEdgeBottom ? 10 : 0, 10);
    }
    return NSDirectionalEdgeInsetsMake(edges & WQMBackupCardEdgeTop ? 4 : 0, 4,
                                       edges & WQMBackupCardEdgeBottom ? 4 : 0, 4);
}

- (void)setFilled:(BOOL)filled
{
    _filled = filled;
    _row.backgroundColor = filled ? UIColor.systemBackgroundColor : UIColor.clearColor;
    _kindDisc.backgroundColor = filled ? WQMSoftFillColor() : UIColor.systemBackgroundColor;
    self.pressView = filled ? _row : self.cardView;
    self.edges = self.edges;
}

- (void)setShowsSeparator:(BOOL)showsSeparator
{
    _showsSeparator = showsSeparator;
    _separator.hidden = !showsSeparator;
}

- (void)configureWithBackup:(WQMBackupRecord *)backup
{
    WQMBackupSetKind(_kindImage, backup, 14);
    _titleLabel.attributedText = WQMBackupTitleWithNote(WQMBackupTimestampText(backup.createdAt), backup.note,
        WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 28));
    _kindText = WQMBackupKindText(backup);
    _badges = WQMBackupBadges(backup, _detailLabel.font);
    NSMutableAttributedString *detail = [[NSMutableAttributedString alloc] initWithString:_kindText ?: @""
        attributes:@{NSFontAttributeName: _detailLabel.font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    [detail appendAttributedString:_badges];
    _detailLabel.attributedText = detail;
    _sizeLabel.text = WQMBackupSizeText(backup);
    _lock.hidden = !backup.protectedBackup;
    BOOL large = WQMBackupLargeText(self.traitCollection);
    _stack.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _stack.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    _baseAccessibility = [NSString stringWithFormat:@"%@%@", WQMBackupAccessibilityText(backup, nil),
                          [_badges.string stringByReplacingOccurrencesOfString:@" · " withString:@"，"]];
    self.accessibilityLabel = _baseAccessibility;
    self.accessibilityIdentifier = @"backups.backup";
}

- (void)setVerifiedAt:(NSDate *)verifiedAt failedAt:(NSDate *)failedAt
{
    if (!failedAt && !verifiedAt) {
        NSMutableAttributedString *detail = [[NSMutableAttributedString alloc] initWithString:_kindText ?: @""
            attributes:@{NSFontAttributeName: _detailLabel.font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
        if (_badges) [detail appendAttributedString:_badges];
        _detailLabel.attributedText = detail;
        self.accessibilityLabel = _baseAccessibility;
        return;
    }
    NSString *check = failedAt
        ? [NSString stringWithFormat:WQML(@"BACKUP_CONTENT_FAILED_SUFFIX", @"内容校验未通过 %@"),
           WQMBackupVerificationTimestampText(failedAt)]
        : [@"✓ " stringByAppendingString:[NSString stringWithFormat:
           WQML(@"BACKUP_CONTENT_VERIFIED_SUFFIX", @"内容校验通过 %@"), WQMBackupVerificationTimestampText(verifiedAt)]];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:_kindText ?: @""
        attributes:@{NSFontAttributeName: _detailLabel.font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    if (_badges) [text appendAttributedString:_badges];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" · "
        attributes:@{NSFontAttributeName: _detailLabel.font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:check attributes:@{
        NSFontAttributeName: WQMScaledFont(12, UIFontWeightSemibold, UIFontTextStyleFootnote, 22),
        NSForegroundColorAttributeName: failedAt ? UIColor.systemRedColor : UIColor.systemGreenColor}]];
    _detailLabel.attributedText = text;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", _baseAccessibility ?: @"", check];
}

@end

#pragma mark - Anomaly

@implementation WQMBackupAnomalyCell {
    UILabel *_nameLabel;
    UILabel *_reasonLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        UIView *disc = [UIView new];
        disc.backgroundColor = [UIColor.systemOrangeColor colorWithAlphaComponent:0.16];
        disc.layer.cornerRadius = 17;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightBold]]];
        mark.tintColor = UIColor.systemOrangeColor;
        mark.translatesAutoresizingMaskIntoConstraints = NO;
        [disc addSubview:mark];

        _nameLabel = WQMBackupLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 28), UIColor.labelColor);
        _nameLabel.numberOfLines = 0;
        _nameLabel.lineBreakMode = NSLineBreakByCharWrapping;
        _reasonLabel = WQMBackupLabel(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.systemOrangeColor);
        _reasonLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _reasonLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];

        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts, chevron]];
        stack.spacing = 11;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [disc.widthAnchor constraintEqualToConstant:34],
            [disc.heightAnchor constraintEqualToConstant:34],
            [mark.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [mark.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.body.topAnchor constant:12],
            [stack.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor constant:14],
            [stack.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor constant:-14],
            [stack.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor constant:-12],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"backups.anomaly";
    }
    return self;
}

- (void)configureWithName:(NSString *)name reason:(NSString *)reason
{
    _nameLabel.text = name.length ? name : WQML(@"BACKUP_ANOMALY_UNNAMED", @"未命名的备份目录");
    _reasonLabel.text = reason;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", _nameLabel.text, reason ?: @""];
}

@end

#pragma mark - See all

@implementation WQMBackupMoreCell {
    UILabel *_label;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _label = WQMBackupLabel(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor);
        _label.numberOfLines = 0;
        _label.textAlignment = NSTextAlignmentCenter;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.topAnchor constraintEqualToAnchor:self.body.topAnchor constant:12],
            [_label.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor],
            [_label.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [_label.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor constant:-12],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"backups.group.more";
    }
    return self;
}

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    return NSDirectionalEdgeInsetsMake(2, 10, 4, 10);
}

- (void)configureWithCount:(NSUInteger)count
{
    NSString *text = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_SEE_ALL", @"查看全部 %lu 份"), (unsigned long)count];
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:[text stringByAppendingString:@" "]];
    NSTextAttachment *chevron = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:@"chevron.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold]]
        imageWithTintColor:UIColor.labelColor renderingMode:UIImageRenderingModeAlwaysOriginal]];
    [title appendAttributedString:[NSAttributedString attributedStringWithAttachment:chevron]];
    _label.attributedText = title;
    self.accessibilityLabel = text;
}

@end

#pragma mark - Timeline

@implementation WQMBackupTimelineCell {
    WQMBackupIconDisc *_disc;
    UIView *_badge;
    UIImageView *_badgeImage;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    UILabel *_sizeLabel;
    UIImageView *_lock;
    UIStackView *_stack;
    NSString *_bundleIdentifier;
    NSString *_displayName;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _disc = [[WQMBackupIconDisc alloc] initWithDiameter:42 iconSide:28];
        UIImageView *badgeImage = nil;
        _badge = WQMMakeSymbolDisc(22, nil, nil, 0, UIImageSymbolWeightUnspecified, &badgeImage);
        _badgeImage = badgeImage;
        _badge.backgroundColor = UIColor.systemBackgroundColor;
        _badge.layer.borderWidth = 2;
        _badge.layer.borderColor = WQMSoftFillColor().CGColor;
        UIView *icon = [UIView new];
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        [icon addSubview:_disc];
        [icon addSubview:_badge];

        _titleLabel = [UILabel new];
        _titleLabel.numberOfLines = 0;
        _detailLabel = WQMBackupLabel(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.secondaryLabelColor);
        _detailLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        _lock = WQMBackupLockView();
        _sizeLabel = WQMBackupLabel(WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24), UIColor.labelColor);
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        _stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts, _lock, _sizeLabel]];
        _stack.spacing = 12;
        _stack.alignment = UIStackViewAlignmentCenter;
        [_stack setCustomSpacing:8 afterView:_lock];
        _stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:_stack];
        [NSLayoutConstraint activateConstraints:@[
            [icon.widthAnchor constraintEqualToConstant:46],
            [icon.heightAnchor constraintEqualToConstant:46],
            [_disc.leadingAnchor constraintEqualToAnchor:icon.leadingAnchor],
            [_disc.topAnchor constraintEqualToAnchor:icon.topAnchor],
            [_badge.trailingAnchor constraintEqualToAnchor:icon.trailingAnchor],
            [_badge.bottomAnchor constraintEqualToAnchor:icon.bottomAnchor],
            [_stack.topAnchor constraintEqualToAnchor:self.body.topAnchor],
            [_stack.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor],
            [_stack.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [_stack.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        // The badge's ring is a CGColor; follow light and dark by hand.
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMBackupTimelineCell *cell, __unused UITraitCollection *previous) {
            cell->_badge.layer.borderColor = [WQMSoftFillColor() resolvedColorWithTraitCollection:cell.traitCollection].CGColor;
        }];
    }
    return self;
}

- (CGFloat)cornerRadius { return 28; }
- (CGFloat)bottomGap { return 8; }

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    return NSDirectionalEdgeInsetsMake(9, 9, 9, 16);
}

- (void)configureWithBackup:(WQMBackupRecord *)backup timeOnly:(BOOL)timeOnly
{
    _bundleIdentifier = backup.bundleIdentifier;
    _displayName = backup.displayName;
    [self refreshIcon];
    WQMBackupSetKind(_badgeImage, backup, 10);
    _badge.layer.borderColor = [WQMSoftFillColor() resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    NSString *name = backup.displayName.length ? backup.displayName : backup.bundleIdentifier;
    _titleLabel.attributedText = WQMBackupTitleWithNote(name ?: @"", backup.note,
        WQMScaledFont(15.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 28));
    NSString *when = timeOnly ? WQMBackupClockText(backup.createdAt) : WQMBackupTimestampText(backup.createdAt);
    _detailLabel.text = [NSString stringWithFormat:@"%@ · %@", when, WQMBackupKindText(backup)];
    _sizeLabel.text = WQMBackupSizeText(backup);
    _lock.hidden = !backup.protectedBackup;
    BOOL large = WQMBackupLargeText(self.traitCollection);
    _stack.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _stack.alignment = large ? UIStackViewAlignmentLeading : UIStackViewAlignmentCenter;
    self.accessibilityLabel = WQMBackupAccessibilityText(backup, name);
    self.accessibilityIdentifier = @"backups.backup";
}

- (void)refreshIcon
{
    [_disc setBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

@end

#pragma mark - Heading and empty state

@implementation WQMBackupHeadingCell {
    UILabel *_label;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _label = WQMBackupLabel(WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 26), UIColor.secondaryLabelColor);
        _label.numberOfLines = 0;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
            [_label.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [_label.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [_label.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
        ]];
        self.accessibilityTraits = UIAccessibilityTraitHeader;
    }
    return self;
}

- (void)configureWithText:(NSString *)text
{
    _label.text = text;
    self.accessibilityLabel = text;
}

@end

@implementation WQMBackupEmptyCell {
    UIImageView *_image;
    UILabel *_title;
    UILabel *_detail;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _image = [UIImageView new];
        _image.tintColor = UIColor.tertiaryLabelColor;
        _image.contentMode = UIViewContentModeCenter;
        _title = WQMBackupLabel(WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30), UIColor.labelColor);
        _detail = WQMBackupLabel(WQMScaledFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26), UIColor.secondaryLabelColor);
        for (UILabel *label in @[_title, _detail]) {
            label.numberOfLines = 0;
            label.textAlignment = NSTextAlignmentCenter;
        }
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_image, _title, _detail]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 6;
        [stack setCustomSpacing:12 afterView:_image];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:36],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:28],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-28],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-36],
        ]];
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol
{
    _image.image = [UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:30 weight:UIImageSymbolWeightRegular]];
    _title.text = title;
    _detail.text = detail;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, detail];
}

@end
