#import "WQMHistoryViewController.h"
#import "WQMHistoryDetailViewController.h"
#import "WQMLanguageManager.h"
#import "WQMOperationStore.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import "WQMBackupListCells.h"
#import "WQMSegmentBarView.h"

static NSString *WQMHistoryLocalizedScope(NSString *scope)
{
    if ([scope isEqualToString:@"快速备份"] || [scope isEqualToString:@"Quick Backup"]) {
        return WQML(@"QUICK_BACKUP", @"快速备份");
    }
    if ([scope isEqualToString:@"完整备份"] || [scope isEqualToString:@"Full Backup"]) {
        return WQML(@"FULL_BACKUP", @"完整备份");
    }
    if ([scope isEqualToString:@"自定义"] || [scope isEqualToString:@"Custom Backup"]) {
        return WQML(@"CUSTOM_BACKUP", @"自定义备份");
    }
    if ([scope isEqualToString:@"Library/Caches、tmp"] ||
        [scope isEqualToString:@"Library/Caches, tmp"]) {
        return WQML(@"CLEAN_SCOPE_SHORT", @"Library/Caches、tmp");
    }
    return scope;
}

static UIColor *WQMHistoryStatusTint(WQMOperationStatus status)
{
    switch (status) {
        case WQMOperationStatusSuccess: return WQMTheme.highlightColor;
        case WQMOperationStatusFailure: return WQMTheme.dangerColor;
        case WQMOperationStatusRolledBack:
        case WQMOperationStatusInterrupted: return UIColor.systemOrangeColor;
        case WQMOperationStatusCancelled:
        case WQMOperationStatusRunning:
        default: return WQMTheme.textSecondaryColor;
    }
}

static UIColor *WQMHistoryCopyActionColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return [UIColor colorWithWhite:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.23 : 0.32
                               alpha:1];
    }];
}

// 记录页每次重排会配置几十个 cell，NSDateFormatter 创建代价很高，这里按语言缓存复用。
static NSDateFormatter *WQMHistorySharedFormatter(NSDateFormatterStyle dateStyle, NSDateFormatterStyle timeStyle)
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
    NSString *key = [NSString stringWithFormat:@"%ld-%ld", (long)dateStyle, (long)timeStyle];
    NSDateFormatter *formatter = cache[key];
    if (!formatter) {
        formatter = [NSDateFormatter new];
        formatter.locale = locale;
        formatter.dateStyle = dateStyle;
        formatter.timeStyle = timeStyle;
        cache[key] = formatter;
    }
    return formatter;
}

@interface WQMStatusBadgeView : UIView
- (void)configureWithText:(NSString *)text tint:(UIColor *)tint;
@end

@implementation WQMStatusBadgeView {
    UILabel *_label;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.cornerRadius = 7;
        self.clipsToBounds = YES;
        _label = [UILabel new];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption2]
                       scaledFontForFont:[UIFont systemFontOfSize:11 weight:UIFontWeightSemibold]];
        _label.adjustsFontForContentSizeCategory = YES;
        _label.textAlignment = NSTextAlignmentCenter;
        _label.numberOfLines = 1;
        _label.lineBreakMode = NSLineBreakByClipping;
        // 徽标永远保持文字完整宽度：宁可让左侧文字换行/截断，也不能把状态压成一个字。
        [_label setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];
        [_label setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisVertical];
        [_label setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];
        [self addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.topAnchor constraintEqualToAnchor:self.topAnchor constant:3],
            [_label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-3],
            [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
        ]];
    }
    return self;
}

- (void)configureWithText:(NSString *)text tint:(UIColor *)tint
{
    _label.text = text;
    _label.textColor = tint;
    self.backgroundColor = [tint colorWithAlphaComponent:0.14];
}

@end

typedef NS_ENUM(NSInteger, WQMHistoryFilter) {
    WQMHistoryFilterAll = 0,
    WQMHistoryFilterSuccess,
    WQMHistoryFilterFailure,
    WQMHistoryFilterRollback,
};

static NSString *WQMHistorySymbol(WQMOperationKind kind)
{
    switch (kind) {
        case WQMOperationKindBackup: return @"arrow.up.doc.fill";
        case WQMOperationKindSafetyBackup: return @"shield.fill";
        case WQMOperationKindRestore: return @"arrow.triangle.2.circlepath";
        case WQMOperationKindRollback: return @"arrow.uturn.backward.circle.fill";
        case WQMOperationKindRecovery: return @"wrench.and.screwdriver.fill";
        case WQMOperationKindExport: return @"square.and.arrow.up";
        case WQMOperationKindImport: return @"square.and.arrow.down";
        case WQMOperationKindDeleteBackup: return @"trash.fill";
        case WQMOperationKindDeleteFiles: return @"trash.fill";
        case WQMOperationKindCleanCache: return @"trash";
        case WQMOperationKindRestoreFiles: return @"arrow.uturn.backward";
    }
    return @"clock";
}

/// "范围 · 16:14 · 32 B" under a record's title.
static NSString *WQMHistoryRecordDetail(WQMOperationRecord *operation)
{
    NSDateFormatter *formatter = WQMHistorySharedFormatter(NSDateFormatterNoStyle, NSDateFormatterShortStyle);
    NSMutableArray<NSString *> *details = [NSMutableArray new];
    if (operation.scope.length) [details addObject:WQMHistoryLocalizedScope(operation.scope)];
    [details addObject:[formatter stringFromDate:operation.startedAt]];
    if (operation.bytes > 0) [details addObject:WQMFormatBytes(operation.bytes)];
    return [details componentsJoinedByString:@" · "];
}

/// A round disc with a symbol in it.
static UIView *WQMHistoryDisc(CGFloat diameter, CGFloat pointSize, UIColor *fill, UIImageView *__strong *imageOut)
{
    UIView *disc = [UIView new];
    disc.backgroundColor = fill;
    disc.layer.cornerRadius = diameter / 2;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *image = [UIImageView new];
    image.tintColor = UIColor.labelColor;
    image.contentMode = UIViewContentModeCenter;
    image.preferredSymbolConfiguration =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightMedium];
    image.translatesAutoresizingMaskIntoConstraints = NO;
    [disc addSubview:image];
    [NSLayoutConstraint activateConstraints:@[
        [disc.widthAnchor constraintEqualToConstant:diameter],
        [disc.heightAnchor constraintEqualToConstant:diameter],
        [image.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
        [image.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
    ]];
    [disc setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [disc setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (imageOut) *imageOut = image;
    return disc;
}

static UILabel *WQMHistoryLabel(UIFont *font, UIColor *color, NSInteger lines)
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = lines;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

#pragma mark - Rows

typedef NS_ENUM(NSInteger, WQMHistoryRowType) {
    WQMHistoryRowHeading = 0,
    WQMHistoryRowGroup,
    WQMHistoryRowChild,
    WQMHistoryRowRecord,
    WQMHistoryRowEmpty,
};

/// One row of the flat list: a day, a group of the same operation, one of its records, a lone record.
@interface WQMHistoryRow : NSObject
@property (nonatomic) WQMHistoryRowType type;
/// Stable across reloads, so a row that stays can slide to its new place.
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic) WQMOperationKind kind;
@property (nonatomic, copy, nullable) NSArray<WQMOperationRecord *> *records;
@property (nonatomic, strong, nullable) WQMOperationRecord *record;
@property (nonatomic) BOOL expanded;
/// A child that closes its group's card.
@property (nonatomic) BOOL last;
@end

@implementation WQMHistoryRow
@end

#pragma mark - Cells

/// A grey capsule: one record on its own, or the head of a group of records.
@interface WQMHistoryCardCell : WQMBackupCardRowCell
- (void)configureWithRecord:(WQMOperationRecord *)operation;
- (void)configureWithGroupKind:(WQMOperationKind)kind
                         count:(NSUInteger)count
                         bytes:(unsigned long long)bytes
                        latest:(NSDate *)latest
                      expanded:(BOOL)expanded;
/// The arrow turns half a circle with a small bounce, from where it pointed before.
- (void)playChevronFromExpanded:(BOOL)wasExpanded;
@end

@implementation WQMHistoryCardCell {
    UIImageView *_symbol;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    WQMStatusBadgeView *_badge;
    UIView *_countPill;
    UILabel *_countLabel;
    UIImageView *_chevron;
    BOOL _expanded;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        UIImageView *symbol = nil;
        UIView *disc = WQMHistoryDisc(48, 17, UIColor.systemBackgroundColor, &symbol);
        _symbol = symbol;
        _titleLabel = WQMHistoryLabel(WQMBackupFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30), UIColor.labelColor, 2);
        _detailLabel = WQMHistoryLabel(WQMBackupFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24), UIColor.secondaryLabelColor, 2);
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        // The texts take whatever width is left; the badge, the count and the arrow keep their own.
        for (UILabel *label in @[_titleLabel, _detailLabel]) {
            [label setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
            [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        }

        _badge = [WQMStatusBadgeView new];
        [_badge setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_badge setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _countPill = [UIView new];
        _countPill.backgroundColor = UIColor.systemBackgroundColor;
        _countPill.layer.cornerRadius = 16;
        _countPill.layer.cornerCurve = kCACornerCurveContinuous;
        _countLabel = WQMHistoryLabel(WQMMotionTabularFont(WQMBackupFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24)),
                                      UIColor.labelColor, 1);
        _countLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_countPill addSubview:_countLabel];
        [_countPill setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_countPill setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_countLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.down"]];
        _chevron.contentMode = UIViewContentModeCenter;
        _chevron.tintColor = UIColor.secondaryLabelColor;
        _chevron.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold];
        [_chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts, _badge, _countPill, _chevron]];
        stack.spacing = 12;
        stack.alignment = UIStackViewAlignmentCenter;
        [stack setCustomSpacing:8 afterView:_countPill];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.body.topAnchor],
            [stack.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor],
            [_countPill.heightAnchor constraintGreaterThanOrEqualToConstant:32],
            [_countLabel.topAnchor constraintEqualToAnchor:_countPill.topAnchor constant:6],
            [_countLabel.bottomAnchor constraintEqualToAnchor:_countPill.bottomAnchor constant:-6],
            [_countLabel.leadingAnchor constraintEqualToAnchor:_countPill.leadingAnchor constant:11],
            [_countLabel.trailingAnchor constraintEqualToAnchor:_countPill.trailingAnchor constant:-11],
            [_chevron.widthAnchor constraintEqualToConstant:16],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.edges = WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom;
    }
    return self;
}

- (CGFloat)bottomGap { return 8; }

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    // Open, the head runs straight into its first record.
    return NSDirectionalEdgeInsetsMake(9, 9, edges & WQMBackupCardEdgeBottom ? 9 : 6, 12);
}

- (void)configureWithRecord:(WQMOperationRecord *)operation
{
    _badge.hidden = NO;
    _countPill.hidden = YES;
    _chevron.hidden = YES;
    _expanded = NO;
    NSString *kind = [WQMOperationRecord displayNameForKind:operation.kind];
    NSString *status = [WQMOperationRecord displayNameForStatus:operation.status];
    _titleLabel.text = [NSString stringWithFormat:@"%@ · %@", kind, operation.appName];
    _detailLabel.text = WQMHistoryRecordDetail(operation);
    _symbol.image = [UIImage systemImageNamed:WQMHistorySymbol(operation.kind)];
    [_badge configureWithText:status tint:WQMHistoryStatusTint(operation.status)];
    self.pressView = self.cardView;
    self.edges = WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", _titleLabel.text, _detailLabel.text, status];
    self.accessibilityValue = nil;
}

- (void)configureWithGroupKind:(WQMOperationKind)kind
                         count:(NSUInteger)count
                         bytes:(unsigned long long)bytes
                        latest:(NSDate *)latest
                      expanded:(BOOL)expanded
{
    _badge.hidden = YES;
    _countPill.hidden = NO;
    _chevron.hidden = NO;
    _expanded = expanded;
    _titleLabel.text = [WQMOperationRecord displayNameForKind:kind];
    NSDateFormatter *formatter = WQMHistorySharedFormatter(NSDateFormatterNoStyle, NSDateFormatterShortStyle);
    NSString *latestText = [formatter stringFromDate:latest];
    _detailLabel.text = (bytes > 0)
        ? [NSString stringWithFormat:WQML(@"HISTORY_GROUP_SUMMARY", @"共 %@ · 最近 %@"), WQMFormatBytes(bytes), latestText]
        : [NSString stringWithFormat:WQML(@"HISTORY_GROUP_SUMMARY_PLAIN", @"最近 %@"), latestText];
    _countLabel.text = [NSString stringWithFormat:WQML(@"HISTORY_GROUP_COUNT", @"%lu 次"), (unsigned long)count];
    _symbol.image = [UIImage systemImageNamed:@"square.stack.3d.up.fill"];
    [_chevron.layer removeAllAnimations];
    _chevron.transform = expanded ? CGAffineTransformMakeRotation((CGFloat)M_PI) : CGAffineTransformIdentity;
    // Open, the capsule is only the top of a taller card: it does not dip on its own.
    self.pressView = expanded ? nil : self.cardView;
    self.edges = expanded ? WQMBackupCardEdgeTop : (WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom);
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", _titleLabel.text, _countLabel.text, _detailLabel.text];
    self.accessibilityValue = expanded ? WQML(@"HISTORY_EXPANDED", @"已展开") : WQML(@"HISTORY_COLLAPSED", @"已收起");
}

- (void)playChevronFromExpanded:(BOOL)wasExpanded
{
    if (_chevron.hidden || wasExpanded == _expanded || WQMTheme.shouldReduceMotion || !self.window) return;
    UIImageView *chevron = _chevron;
    // A hair short of the half turn, so the arrow goes round the same way each time.
    CGAffineTransform open = CGAffineTransformMakeRotation((CGFloat)M_PI * 0.999);
    [UIView performWithoutAnimation:^{
        chevron.transform = wasExpanded ? open : CGAffineTransformIdentity;
    }];
    BOOL expanded = _expanded;
    [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.62 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        chevron.transform = expanded ? open : CGAffineTransformIdentity;
    } completion:nil];
}

@end

/// One record of an open group: a white row inside the group's grey card.
@interface WQMHistoryChildCell : WQMBackupCardRowCell
- (void)configureWithRecord:(WQMOperationRecord *)operation last:(BOOL)last;
@end

@implementation WQMHistoryChildCell {
    UIView *_row;
    UIImageView *_symbol;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    WQMStatusBadgeView *_badge;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _row = [UIView new];
        _row.backgroundColor = UIColor.systemBackgroundColor;
        _row.layer.cornerRadius = 21;
        _row.layer.cornerCurve = kCACornerCurveContinuous;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.body addSubview:_row];

        UIImageView *symbol = nil;
        UIView *disc = WQMHistoryDisc(34, 13, WQMBackupSoftColor(), &symbol);
        _symbol = symbol;
        _titleLabel = WQMHistoryLabel(WQMBackupFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 28), UIColor.labelColor, 2);
        _detailLabel = WQMHistoryLabel(WQMBackupFont(12, UIFontWeightRegular, UIFontTextStyleFootnote, 22), UIColor.secondaryLabelColor, 2);
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        for (UILabel *label in @[_titleLabel, _detailLabel]) {
            [label setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
            [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        }
        _badge = [WQMStatusBadgeView new];
        [_badge setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_badge setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts, _badge]];
        stack.spacing = 11;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_row addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [_row.topAnchor constraintEqualToAnchor:self.body.topAnchor],
            [_row.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor],
            [_row.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor],
            [_row.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor],
            [_row.heightAnchor constraintGreaterThanOrEqualToConstant:56],
            [stack.topAnchor constraintEqualToAnchor:_row.topAnchor constant:9],
            [stack.leadingAnchor constraintEqualToAnchor:_row.leadingAnchor constant:10],
            [stack.trailingAnchor constraintEqualToAnchor:_row.trailingAnchor constant:-10],
            [stack.bottomAnchor constraintEqualToAnchor:_row.bottomAnchor constant:-9],
        ]];
        self.pressView = _row;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.edges = WQMBackupCardEdgeNone;
    }
    return self;
}

- (CGFloat)bottomGap { return 8; }

- (NSDirectionalEdgeInsets)bodyInsetsForEdges:(WQMBackupCardEdges)edges
{
    return NSDirectionalEdgeInsetsMake(4, 9, edges & WQMBackupCardEdgeBottom ? 9 : 0, 9);
}

- (void)configureWithRecord:(WQMOperationRecord *)operation last:(BOOL)last
{
    NSString *kind = [WQMOperationRecord displayNameForKind:operation.kind];
    NSString *status = [WQMOperationRecord displayNameForStatus:operation.status];
    _titleLabel.text = operation.appName.length ? operation.appName : kind;
    _detailLabel.text = WQMHistoryRecordDetail(operation);
    _symbol.image = [UIImage systemImageNamed:WQMHistorySymbol(operation.kind)];
    [_badge configureWithText:status tint:WQMHistoryStatusTint(operation.status)];
    self.edges = last ? WQMBackupCardEdgeBottom : WQMBackupCardEdgeNone;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@ · %@，%@，%@",
                               kind, operation.appName ?: @"", _detailLabel.text, status];
}

@end

#pragma mark - Overview

/// The white card over the list: how many operations, how much data, how they
/// ended. The search field sits under it.
@interface WQMHistoryOverviewView : UIView
@property (nonatomic, strong, readonly) UISearchTextField *searchField;
/// Off until the page has been seen, so the first figures do not count up off screen.
@property (nonatomic) BOOL animatesChanges;
- (void)setSuccess:(NSUInteger)success
           failure:(NSUInteger)failure
        rolledBack:(NSUInteger)rolledBack
             total:(NSUInteger)total
             bytes:(unsigned long long)bytes
            latest:(nullable NSDate *)latest
            filter:(WQMHistoryFilter)filter;
- (void)playEntrance;
@end

@implementation WQMHistoryOverviewView {
    WQMHeroCardView *_card;
    UILabel *_captionLabel;
    UILabel *_latestLabel;
    UILabel *_countLabel;
    UILabel *_noteLabel;
    WQMSegmentBarView *_bar;
    UILabel *_legendLabel;
    WQMMotionCounter *_counter;
    double _shownCount;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _counter = [WQMMotionCounter new];
        _card = [WQMHeroCardView new];
        _card.layer.cornerRadius = 28;

        UIFont *small = WQMBackupFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _captionLabel = WQMHistoryLabel(small, UIColor.secondaryLabelColor, 1);
        _captionLabel.text = WQML(@"OPERATION_HISTORY", @"操作记录");
        _latestLabel = WQMHistoryLabel(small, UIColor.secondaryLabelColor, 1);
        _latestLabel.textAlignment = NSTextAlignmentRight;
        [_captionLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_captionLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *caption = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _latestLabel]];
        caption.spacing = 8;

        _countLabel = [UILabel new];
        _countLabel.accessibilityIdentifier = @"history.total";
        [_countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_countLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        _noteLabel = WQMHistoryLabel(WQMBackupFont(15, UIFontWeightRegular, UIFontTextStyleSubheadline, 28),
                                     UIColor.secondaryLabelColor, 1);
        UIStackView *value = [[UIStackView alloc] initWithArrangedSubviews:@[_countLabel, _noteLabel]];
        value.spacing = 10;
        value.alignment = UIStackViewAlignmentLastBaseline;

        _bar = [WQMSegmentBarView new];
        _legendLabel = WQMHistoryLabel(WQMBackupFont(12.5, UIFontWeightRegular, UIFontTextStyleCaption1, 22),
                                       UIColor.secondaryLabelColor, 0);

        UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[caption, value, _bar, _legendLabel]];
        content.axis = UILayoutConstraintAxisVertical;
        content.spacing = 4;
        [content setCustomSpacing:14 afterView:value];
        [content setCustomSpacing:10 afterView:_bar];
        content.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:content];

        _searchField = [UISearchTextField new];
        _searchField.backgroundColor = WQMBackupSoftColor();
        _searchField.layer.cornerRadius = 22;
        _searchField.layer.cornerCurve = kCACornerCurveContinuous;
        _searchField.clipsToBounds = YES;
        _searchField.returnKeyType = UIReturnKeySearch;
        _searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
        _searchField.autocorrectionType = UITextAutocorrectionTypeNo;
        _searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _searchField.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _searchField.adjustsFontForContentSizeCategory = YES;
        _searchField.accessibilityIdentifier = @"history.search";
        [_searchField.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_card, _searchField]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 14;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        NSLayoutConstraint *bottom = [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-6];
        bottom.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [content.topAnchor constraintEqualToAnchor:_card.topAnchor constant:18],
            [content.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:18],
            [content.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-18],
            [content.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-16],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill, bottom,
        ]];
        [self renderCount:0];
    }
    return self;
}

- (void)renderCount:(double)value
{
    UIFont *number = WQMMotionTabularFont(WQMBackupFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56));
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"%ld", lround(value)]
            attributes:@{NSFontAttributeName: number, NSForegroundColorAttributeName: UIColor.labelColor,
                         NSKernAttributeName: @(-0.8)}];
    [text appendAttributedString:[[NSAttributedString alloc]
        initWithString:[@" " stringByAppendingString:WQML(@"HISTORY_OVERVIEW_UNIT", @"次")]
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:number.pointSize * 0.64 weight:UIFontWeightBold],
                         NSForegroundColorAttributeName: UIColor.labelColor}]];
    _countLabel.attributedText = text;
}

- (void)setSuccess:(NSUInteger)success
           failure:(NSUInteger)failure
        rolledBack:(NSUInteger)rolledBack
             total:(NSUInteger)total
             bytes:(unsigned long long)bytes
            latest:(NSDate *)latest
            filter:(WQMHistoryFilter)filter
{
    BOOL animated = self.animatesChanges && self.window && !WQMTheme.shouldReduceMotion;

    NSString *latestText = latest
        ? [NSString stringWithFormat:WQML(@"HISTORY_GROUP_SUMMARY_PLAIN", @"最近 %@"), WQMBackupTimestampText(latest)]
        : WQML(@"HISTORY_OVERVIEW_NONE", @"暂无记录");
    if (![_latestLabel.text isEqualToString:latestText]) {
        if (animated) WQMMotionSwapText(_latestLabel, ^{ self->_latestLabel.text = latestText; });
        else _latestLabel.text = latestText;
    }

    NSArray<NSString *> *names = @[WQML(@"HISTORY_SUCCESS", @"成功"), WQML(@"HISTORY_FAILURE", @"失败"),
                                   WQML(@"HISTORY_ROLLED_BACK", @"已回滚")];
    NSArray<UIColor *> *tints = @[WQMHistoryStatusTint(WQMOperationStatusSuccess),
                                  WQMHistoryStatusTint(WQMOperationStatusFailure),
                                  WQMHistoryStatusTint(WQMOperationStatusRolledBack)];
    NSArray<NSNumber *> *counts = @[@(success), @(failure), @(rolledBack)];
    NSInteger chosen = filter == WQMHistoryFilterAll ? -1 : (NSInteger)filter - 1;

    double shown = chosen < 0 ? (double)total : counts[(NSUInteger)chosen].doubleValue;
    NSString *note = chosen < 0
        ? (bytes > 0 ? [NSString stringWithFormat:WQML(@"HISTORY_OVERVIEW_BYTES", @"共处理 %@"), WQMFormatBytes(bytes)] : @"")
        : [NSString stringWithFormat:WQML(@"HISTORY_OVERVIEW_FILTER", @"筛选：%@"), names[(NSUInteger)chosen]];
    if (![(_noteLabel.text ?: @"") isEqualToString:note]) {
        if (animated) WQMMotionSwapText(_noteLabel, ^{ self->_noteLabel.text = note; });
        else _noteLabel.text = note;
    }
    if (animated && shown != _shownCount) {
        __weak typeof(self) weakSelf = self;
        [_counter countFrom:_shownCount to:shown duration:0.6 update:^(double value, __unused BOOL finished) {
            [weakSelf renderCount:value];
        }];
    } else if (!_counter.running || !animated) {
        [_counter stop];
        [self renderCount:shown];
    }
    _shownCount = shown;
    _countLabel.accessibilityLabel = [NSString stringWithFormat:@"%ld %@", lround(shown), WQML(@"HISTORY_OVERVIEW_UNIT", @"次")];

    // The bar and the legend: the statuses that are filtered out go pale.
    NSMutableArray<NSNumber *> *fractions = [NSMutableArray new];
    NSMutableArray<UIColor *> *colors = [NSMutableArray new];
    NSMutableAttributedString *legend = [NSMutableAttributedString new];
    UIFont *legendFont = _legendLabel.font;
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    for (NSUInteger index = 0; index < counts.count; index++) {
        BOOL pale = chosen >= 0 && (NSUInteger)chosen != index;
        [fractions addObject:@(total ? counts[index].doubleValue / (double)total : 0)];
        [colors addObject:[tints[index] colorWithAlphaComponent:pale ? 0.2 : 1]];
        if (legend.length) [legend appendAttributedString:[[NSAttributedString alloc] initWithString:large ? @"\n" : @"    "]];
        [legend appendAttributedString:[[NSAttributedString alloc] initWithString:@"● " attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:legendFont.pointSize * 0.8],
            NSForegroundColorAttributeName: [tints[index] colorWithAlphaComponent:pale ? 0.3 : 1]}]];
        NSString *item = [NSString stringWithFormat:@"%@ %lu", names[index], (unsigned long)counts[index].unsignedIntegerValue];
        [legend appendAttributedString:[[NSAttributedString alloc] initWithString:item attributes:@{
            NSFontAttributeName: legendFont,
            NSForegroundColorAttributeName: pale ? UIColor.tertiaryLabelColor : UIColor.secondaryLabelColor}]];
    }
    [_bar setFractions:fractions colors:colors];
    if (animated) {
        [UIView transitionWithView:_legendLabel duration:0.3 options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ self->_legendLabel.attributedText = legend; } completion:nil];
    } else {
        _legendLabel.attributedText = legend;
    }
}

- (void)playEntrance
{
    if (WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_card, 0.56, 0);
    WQMMotionReveal(_bar, 0.8, 0.16);
    WQMMotionRiseIn(_legendLabel, 0.4, 0.3);
    WQMMotionRiseIn(_searchField, 0.52, 0.12);
    if (_shownCount > 0) {
        double target = _shownCount;
        __weak typeof(self) weakSelf = self;
        [_counter countFrom:0 to:target duration:0.9 update:^(double value, __unused BOOL finished) {
            [weakSelf renderCount:value];
        }];
    }
}

@end

#pragma mark - Controller

@implementation WQMHistoryViewController {
    NSArray<WQMHistoryRow *> *_rows;
    NSArray<WQMOperationRecord *> *_operations;
    WQMHistoryOverviewView *_overview;
    NSString *_query;
    WQMHistoryFilter _filter;
    NSUInteger _loadGeneration;
    WQMConfirmationGate *_clearGate;
    NSMutableSet<NSString *> *_expandedKeys;
    UIBarButtonItem *_moreItem;
    UIButton *_filterButton;
    /// Identifiers seen on the last load: what is not among them next time has just arrived.
    NSSet<NSString *> *_knownIdentifiers;
    BOOL _hasLoaded;
    BOOL _didEnter;
    CFTimeInterval _entranceStart;
    /// Rows that have made their entrance, or never will.
    NSMutableSet<NSString *> *_enteredKeys;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"TAB_HISTORY", @"记录");
    _rows = @[];
    _expandedKeys = [NSMutableSet new];
    _enteredKeys = [NSMutableSet new];
    [self installNavigationBar];

    UITableView *table = self.tableView;
    table.backgroundColor = UIColor.systemBackgroundColor;
    table.separatorStyle = UITableViewCellSeparatorStyleNone;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 72;
    table.sectionHeaderTopPadding = 0;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [table registerClass:WQMHistoryCardCell.class forCellReuseIdentifier:@"card"];
    [table registerClass:WQMHistoryChildCell.class forCellReuseIdentifier:@"child"];
    [table registerClass:WQMBackupHeadingCell.class forCellReuseIdentifier:@"heading"];
    [table registerClass:WQMBackupEmptyCell.class forCellReuseIdentifier:@"empty"];

    _overview = [[WQMHistoryOverviewView alloc] initWithFrame:CGRectMake(0, 0, table.bounds.size.width, 220)];
    _overview.searchField.placeholder = WQML(@"HISTORY_SEARCH", @"搜索 App 或操作");
    _overview.searchField.delegate = self;
    [_overview.searchField addTarget:self action:@selector(searchTextChanged:)
                    forControlEvents:UIControlEventEditingChanged];
    table.tableHeaderView = _overview;

    UITapGestureRecognizer *dismissTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard:)];
    dismissTap.cancelsTouchesInView = NO;
    dismissTap.delegate = self;
    [table addGestureRecognizer:dismissTap];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(reloadOperations)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];
    [self reloadOperations];
}

- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    item.titleView = [UIView new];
    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMBackupFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;
    item.leftBarButtonItem = titleItem;

    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

    UIButtonConfiguration *filter = [UIButtonConfiguration plainButtonConfiguration];
    filter.image = [UIImage systemImageNamed:@"line.3.horizontal.decrease"];
    filter.imagePadding = 5;
    filter.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 6);
    filter.baseForegroundColor = UIColor.labelColor;
    filter.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        return attributes;
    };
    _filterButton = [UIButton buttonWithConfiguration:filter primaryAction:nil];
    _filterButton.clipsToBounds = YES;
    _filterButton.showsMenuAsPrimaryAction = YES;
    _filterButton.accessibilityIdentifier = @"history.filter";
    _filterButton.accessibilityLabel = WQML(@"HISTORY_FILTER", @"筛选");
    [_filterButton addTarget:self action:@selector(searchControlTouched) forControlEvents:UIControlEventTouchDown];
    UIBarButtonItem *filterItem = [[UIBarButtonItem alloc] initWithCustomView:_filterButton];

    UIButtonConfiguration *more = [UIButtonConfiguration plainButtonConfiguration];
    more.image = [UIImage systemImageNamed:@"ellipsis"];
    more.contentInsets = NSDirectionalEdgeInsetsMake(6, 6, 6, 6);
    more.baseForegroundColor = UIColor.labelColor;
    UIButton *moreButton = [UIButton buttonWithConfiguration:more primaryAction:nil];
    moreButton.accessibilityIdentifier = @"history.more";
    moreButton.accessibilityLabel = WQML(@"HISTORY_MORE", @"更多");
    [moreButton addTarget:self action:@selector(searchControlTouched) forControlEvents:UIControlEventTouchDown];
    __weak typeof(self) weakSelf = self;
    moreButton.menu = [UIMenu menuWithChildren:@[
        [UIAction actionWithTitle:WQML(@"HISTORY_EXPAND_ALL", @"展开全部分组")
                            image:[UIImage systemImageNamed:@"chevron.down.circle"]
                       identifier:nil handler:^(__unused UIAction *action) {
            [weakSelf expandAllGroups];
        }],
        [UIAction actionWithTitle:WQML(@"HISTORY_COLLAPSE_ALL", @"收起全部分组")
                            image:[UIImage systemImageNamed:@"chevron.up.circle"]
                       identifier:nil handler:^(__unused UIAction *action) {
            [weakSelf collapseAllGroups];
        }],
        [UIAction actionWithTitle:WQML(@"HISTORY_EXPORT", @"导出记录")
                            image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                       identifier:nil handler:^(__unused UIAction *action) {
            [weakSelf exportHistory];
        }],
        [UIAction actionWithTitle:WQML(@"CLEAR_HISTORY", @"清空记录") image:[UIImage systemImageNamed:@"trash"]
                       identifier:nil handler:^(__unused UIAction *action) {
            [weakSelf confirmClearHistory];
        }]
    ]];
    moreButton.showsMenuAsPrimaryAction = YES;
    _moreItem = [[UIBarButtonItem alloc] initWithCustomView:moreButton];
    item.rightBarButtonItems = @[_moreItem, filterItem];
    [self updateFilterButtonAnimated:NO];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_didEnter) return;
    _didEnter = YES;
    _entranceStart = CACurrentMediaTime();
    [_overview playEntrance];
    _overview.animatesChanges = YES;
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [self dismissSearchKeyboard];
}

- (void)dismissKeyboard:(__unused UITapGestureRecognizer *)gesture
{
    [self dismissSearchKeyboard];
}

- (void)dismissSearchKeyboard
{
    [self.view endEditing:YES];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch
{
    if (gestureRecognizer.view == self.tableView &&
        [touch.view isDescendantOfView:_overview.searchField]) {
        return NO;
    }
    return YES;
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
}

#pragma mark Filter

- (NSString *)filterName:(WQMHistoryFilter)filter
{
    switch (filter) {
        case WQMHistoryFilterSuccess: return WQML(@"HISTORY_SUCCESS", @"成功");
        case WQMHistoryFilterFailure: return WQML(@"HISTORY_FAILURE", @"失败");
        case WQMHistoryFilterRollback: return WQML(@"HISTORY_ROLLED_BACK", @"已回滚");
        case WQMHistoryFilterAll:
        default: return WQML(@"HISTORY_ALL", @"全部");
    }
}

- (void)updateFilterButtonAnimated:(BOOL)animated
{
    NSArray<NSNumber *> *filters = @[@(WQMHistoryFilterAll), @(WQMHistoryFilterSuccess),
                                     @(WQMHistoryFilterFailure), @(WQMHistoryFilterRollback)];
    NSArray<NSString *> *symbols = @[@"tray.full", @"checkmark.circle", @"xmark.circle", @"arrow.uturn.backward.circle"];
    NSMutableArray<UIAction *> *actions = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    for (NSUInteger index = 0; index < filters.count; index++) {
        WQMHistoryFilter filter = filters[index].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self filterName:filter]
                                               image:[UIImage systemImageNamed:symbols[index]]
                                          identifier:nil handler:^(__unused UIAction *chosen) {
            [weakSelf chooseFilter:filter];
        }];
        action.state = filter == _filter ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    _filterButton.menu = [UIMenu menuWithChildren:actions];

    BOOL active = _filter != WQMHistoryFilterAll;
    UIButtonConfiguration *configuration = _filterButton.configuration;
    configuration.title = active ? [self filterName:_filter] : nil;
    configuration.baseForegroundColor = active ? WQMTheme.highlightColor : UIColor.labelColor;
    if (animated && _filterButton.window && !WQMTheme.shouldReduceMotion) {
        // The name of the filter comes up from below as the old one leaves.
        CATransition *slide = [CATransition animation];
        slide.type = kCATransitionPush;
        slide.subtype = kCATransitionFromTop;
        slide.duration = 0.28;
        slide.timingFunction = WQMMotionEaseOutFunction();
        [_filterButton.layer addAnimation:slide forKey:@"wqm.filter"];
    }
    _filterButton.configuration = configuration;
    _filterButton.accessibilityValue = active ? [self filterName:_filter] : WQML(@"HISTORY_ALL", @"全部");
}

- (void)chooseFilter:(WQMHistoryFilter)filter
{
    if (filter == _filter) return;
    _filter = filter;
    [self updateFilterButtonAnimated:YES];
    [self rebuildAnimated:YES arrivals:nil unfolding:NO];
}

#pragma mark Actions

- (void)exportHistory
{
    if (!_operations.count) return;
    NSDate *now = NSDate.date;
    NSString *csv = [WQMOperationStore CSVExportForRecords:_operations];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [WQMOperationStore CSVExportFileNameForDate:now]];
    NSError *error = nil;
    if (![csv writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"HISTORY_EXPORT", @"导出记录")
                                                                      message:WQML(@"HISTORY_EXPORT_FAILED", @"无法生成导出文件")
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好")
                                                  style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[url]
                                                                          applicationActivities:nil];
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    if (popover) {
        popover.barButtonItem = _moreItem;
    }
    [self presentViewController:activity animated:YES completion:nil];
}

- (void)searchControlTouched
{
    [self dismissSearchKeyboard];
}

- (void)expandAllGroups
{
    for (WQMHistoryRow *row in _rows) {
        if (row.type == WQMHistoryRowGroup) [_expandedKeys addObject:row.key];
    }
    [self rebuildAnimated:YES arrivals:nil unfolding:YES];
}

- (void)collapseAllGroups
{
    [_expandedKeys removeAllObjects];
    [self rebuildAnimated:YES arrivals:nil unfolding:NO];
}

- (void)confirmClearHistory
{
    if (!_operations.count) return;
    _clearGate = [WQMConfirmationGate new];
    NSString *operation = [@"clear-history:" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (![_clearGate beginForOperation:operation]) return;
    UIAlertController *scope = [UIAlertController
        alertControllerWithTitle:WQML(@"CLEAR_HISTORY_TITLE", @"清空操作记录")
                         message:WQML(@"CLEAR_HISTORY_MESSAGE",
                                      @"将删除全部操作历史，不会删除备份、安全备份或恢复日志。")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        [self->_clearGate cancel];
    }]];
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"CONTINUE", @"继续") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_clearGate acknowledgeScopeForOperation:operation]) return;
        UIAlertController *final = [UIAlertController
            alertControllerWithTitle:WQML(@"FINAL_CONFIRM_TITLE", @"最终确认")
                             message:WQML(@"CLEAR_HISTORY_FINAL_MESSAGE", @"操作记录清除后无法恢复。")
                      preferredStyle:UIAlertControllerStyleAlert];
        [final addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                                handler:^(__unused UIAlertAction *a) {
            [self->_clearGate cancel];
        }]];
        [final addAction:[UIAlertAction actionWithTitle:WQML(@"CLEAR_HISTORY", @"清空记录") style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *a) {
            if (![self->_clearGate authorizeExecutionForOperation:operation]) return;
            [WQMOperationStore clear];
        }]];
        [self presentViewController:final animated:YES completion:nil];
    }]];
    [self presentViewController:scope animated:YES completion:nil];
}

- (void)confirmDeleteRecord:(WQMOperationRecord *)record
{
    if (self.presentedViewController || record.status == WQMOperationStatusRunning) return;
    NSString *message = [NSString stringWithFormat:WQML(@"HISTORY_DELETE_MESSAGE",
        @"%@ · %@\n\n只删除这条操作记录，备份、回收站文件和恢复日志会保留。删除后无法恢复。"),
        [WQMOperationRecord displayNameForKind:record.kind], record.appName];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"HISTORY_DELETE_TITLE", @"删除这条记录？")
                         message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"HISTORY_DELETE_RECORD", @"删除记录")
        style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            BOOL removed = [WQMOperationStore removeRecordWithIdentifier:record.identifier error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self) return;
                if (removed) {
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                } else if (self.navigationController.topViewController == self && !self.presentedViewController) {
                    UIAlertController *failure = [UIAlertController
                        alertControllerWithTitle:WQML(@"HISTORY_DELETE_FAILED", @"记录删除失败")
                                         message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
                    [failure addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                        style:UIAlertActionStyleDefault handler:nil]];
                    [self presentViewController:failure animated:YES completion:nil];
                }
            });
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
#pragma mark Data

- (void)reloadOperations
{
    NSUInteger generation = ++_loadGeneration;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMOperationRecord *> *operations = [WQMOperationStore allOperations];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_loadGeneration) return;
            NSMutableSet<NSString *> *identifiers = [NSMutableSet new];
            for (WQMOperationRecord *record in operations) {
                if (record.identifier.length) [identifiers addObject:record.identifier];
            }
            // What was not there a moment ago has just been recorded: it drops in.
            NSMutableSet<NSString *> *arrivals = nil;
            if (self->_knownIdentifiers && self.viewIfLoaded.window) {
                NSMutableSet<NSString *> *fresh = [identifiers mutableCopy];
                [fresh minusSet:self->_knownIdentifiers];
                if (fresh.count && fresh.count <= 3) {
                    arrivals = [NSMutableSet new];
                    for (NSString *identifier in fresh) {
                        [arrivals addObject:[@"r:" stringByAppendingString:identifier]];
                        [arrivals addObject:[@"c:" stringByAppendingString:identifier]];
                    }
                }
            }
            self->_knownIdentifiers = identifiers;
            self->_operations = operations;
            [self rebuildAnimated:self->_hasLoaded arrivals:arrivals unfolding:NO];
            self->_hasLoaded = YES;
        });
    });
}

- (BOOL)record:(WQMOperationRecord *)record matchesFilter:(WQMHistoryFilter)filter
{
    return filter == WQMHistoryFilterAll ||
        (filter == WQMHistoryFilterSuccess && record.status == WQMOperationStatusSuccess) ||
        (filter == WQMHistoryFilterFailure &&
         (record.status == WQMOperationStatusFailure || record.status == WQMOperationStatusInterrupted)) ||
        (filter == WQMHistoryFilterRollback && record.status == WQMOperationStatusRolledBack);
}

- (NSArray<WQMHistoryRow *> *)buildRows
{
    NSArray<WQMOperationRecord *> *filtered = [_operations filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMOperationRecord *record, NSDictionary *__unused bindings) {
            BOOL matchesText = !self->_query.length ||
                [record.appName localizedCaseInsensitiveContainsString:self->_query] ||
                [record.bundleIdentifier localizedCaseInsensitiveContainsString:self->_query] ||
                [[WQMOperationRecord displayNameForKind:record.kind] localizedCaseInsensitiveContainsString:self->_query];
            return matchesText && [self record:record matchesFilter:self->_filter];
        }]];
#if DEBUG
    BOOL expandAll = NSProcessInfo.processInfo.environment[@"WQM_UI_HISTORY_EXPAND"].boolValue;
#else
    BOOL expandAll = NO;
#endif

    NSMutableArray<WQMHistoryRow *> *rows = [NSMutableArray new];
    if (!filtered.count) {
        WQMHistoryRow *empty = [WQMHistoryRow new];
        empty.type = WQMHistoryRowEmpty;
        empty.key = @"empty";
        [rows addObject:empty];
        return rows;
    }

    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSMutableDictionary<NSDate *, NSMutableArray *> *groups = [NSMutableDictionary new];
    NSMutableArray<NSDate *> *days = [NSMutableArray new];
    for (WQMOperationRecord *record in filtered) {
        NSDate *day = [calendar startOfDayForDate:record.startedAt];
        if (!groups[day]) {
            groups[day] = [NSMutableArray new];
            [days addObject:day];
        }
        [groups[day] addObject:record];
    }
    [days sortUsingComparator:^NSComparisonResult(NSDate *a, NSDate *b) { return [b compare:a]; }];
    for (NSDate *day in days) {
        NSString *title;
        if ([calendar isDateInToday:day]) title = WQML(@"TODAY", @"今天");
        else if ([calendar isDateInYesterday:day]) title = WQML(@"YESTERDAY", @"昨天");
        else {
            NSDateFormatter *formatter =
                WQMHistorySharedFormatter(NSDateFormatterMediumStyle, NSDateFormatterNoStyle);
            title = [formatter stringFromDate:day];
        }
        WQMHistoryRow *heading = [WQMHistoryRow new];
        heading.type = WQMHistoryRowHeading;
        heading.key = [NSString stringWithFormat:@"h:%.0f", day.timeIntervalSince1970];
        heading.title = title;
        [rows addObject:heading];

        NSMutableArray<NSNumber *> *kinds = [NSMutableArray new];
        NSMutableDictionary<NSNumber *, NSMutableArray<WQMOperationRecord *> *> *byKind =
            [NSMutableDictionary new];
        for (WQMOperationRecord *record in groups[day]) {
            NSNumber *kind = @(record.kind);
            if (!byKind[kind]) {
                byKind[kind] = [NSMutableArray new];
                [kinds addObject:kind];
            }
            [byKind[kind] addObject:record];
        }
        [kinds sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
            NSDate *da = byKind[a].firstObject.startedAt;
            NSDate *db = byKind[b].firstObject.startedAt;
            return [db compare:da];
        }];

        for (NSNumber *kind in kinds) {
            NSArray<WQMOperationRecord *> *records = byKind[kind];
            if (records.count == 1) {
                WQMOperationRecord *record = records.firstObject;
                WQMHistoryRow *row = [WQMHistoryRow new];
                row.type = WQMHistoryRowRecord;
                row.key = [@"r:" stringByAppendingString:record.identifier.length ? record.identifier
                           : [NSString stringWithFormat:@"%p", record]];
                row.record = record;
                [rows addObject:row];
                continue;
            }
            NSString *key = [NSString stringWithFormat:@"%.0f-%ld",
                             day.timeIntervalSince1970, (long)kind.integerValue];
            BOOL expanded = expandAll || self->_query.length > 0 || [_expandedKeys containsObject:key];
            WQMHistoryRow *group = [WQMHistoryRow new];
            group.type = WQMHistoryRowGroup;
            group.key = key;
            group.kind = (WQMOperationKind)kind.integerValue;
            group.records = records;
            group.expanded = expanded;
            [rows addObject:group];
            if (!expanded) continue;
            for (WQMOperationRecord *record in records) {
                WQMHistoryRow *row = [WQMHistoryRow new];
                row.type = WQMHistoryRowChild;
                row.key = [@"c:" stringByAppendingString:record.identifier.length ? record.identifier
                           : [NSString stringWithFormat:@"%p", record]];
                row.record = record;
                row.last = record == records.lastObject;
                [rows addObject:row];
            }
        }
    }
    return rows;
}

- (void)updateOverview
{
    NSUInteger success = 0, failure = 0, rolledBack = 0;
    unsigned long long bytes = 0;
    NSDate *latest = nil;
    for (WQMOperationRecord *record in _operations) {
        if (record.status == WQMOperationStatusSuccess) success++;
        else if (record.status == WQMOperationStatusFailure || record.status == WQMOperationStatusInterrupted) failure++;
        else if (record.status == WQMOperationStatusRolledBack) rolledBack++;
        bytes += record.bytes;
        if (record.startedAt && (!latest || [record.startedAt compare:latest] == NSOrderedDescending)) latest = record.startedAt;
    }
    [_overview setSuccess:success failure:failure rolledBack:rolledBack total:_operations.count
                    bytes:bytes latest:latest filter:_filter];
}

/// Shows the rows for the current records, search and filter. Animated, the
/// rows that stay slide to their new places, new ones come in, and the ones
/// that go fade where they were.
- (void)rebuildAnimated:(BOOL)animated arrivals:(NSSet<NSString *> *)arrivals unfolding:(BOOL)unfolding
{
    NSArray<WQMHistoryRow *> *rows = [self buildRows];
    [self updateOverview];
    UITableView *table = self.tableView;

    NSMutableDictionary<NSString *, NSNumber *> *before = [NSMutableDictionary new];
    NSMutableArray<UIView *> *ghosts = [NSMutableArray new];
    if (animated && self.viewIfLoaded.window && !WQMTheme.shouldReduceMotion) {
        NSMutableSet<NSString *> *staying = [NSMutableSet new];
        for (WQMHistoryRow *row in rows) [staying addObject:row.key];
        NSArray<NSIndexPath *> *visible = [table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)];
        for (NSIndexPath *indexPath in visible) {
            if ((NSUInteger)indexPath.row >= _rows.count) continue;
            UITableViewCell *cell = [table cellForRowAtIndexPath:indexPath];
            if (!cell) continue;
            NSString *key = _rows[(NSUInteger)indexPath.row].key;
            before[key] = @(CGRectGetMinY(cell.frame));
            if ([staying containsObject:key]) continue;
            UIView *ghost = [cell snapshotViewAfterScreenUpdates:NO];
            if (!ghost) continue;
            ghost.frame = cell.frame;
            ghost.userInteractionEnabled = NO;
            ghost.isAccessibilityElement = NO;
            [ghosts addObject:ghost];
        }
    }

    _rows = rows;
    if (!before.count) {
        [table reloadData];
        return;
    }
    // These rows move or come in here; they do not make the page's entrance.
    for (WQMHistoryRow *row in rows) [_enteredKeys addObject:row.key];
    [table reloadData];
    [self.view layoutIfNeeded];
    [table layoutIfNeeded];

    BOOL emptied = rows.count == 1 && rows.firstObject.type == WQMHistoryRowEmpty;
    NSTimeInterval ghostStagger = emptied ? 0.05 : 0;
    CGFloat reach = table.bounds.size.height;
    NSUInteger order = 0;
    for (NSIndexPath *indexPath in [table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
        if ((NSUInteger)indexPath.row >= _rows.count) continue;
        UITableViewCell *cell = [table cellForRowAtIndexPath:indexPath];
        if (!cell) continue;
        WQMHistoryRow *row = _rows[(NSUInteger)indexPath.row];
        NSNumber *was = before[row.key];
        UIView *content = cell.contentView;
        if (was) {
            CGFloat offset = MAX(-reach, MIN(reach, was.doubleValue - CGRectGetMinY(cell.frame)));
            if (fabs(offset) >= 1) {
                CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
                slide.fromValue = @(offset);
                slide.toValue = @0;
                slide.additive = YES;
                slide.duration = 0.48;
                slide.timingFunction = WQMMotionEaseOutFunction();
                [content.layer addAnimation:slide forKey:nil];
            }
            continue;
        }
        if ([arrivals containsObject:row.key] && [cell isKindOfClass:WQMBackupCardRowCell.class]) {
            [(WQMBackupCardRowCell *)cell playArrival];
        } else if (row.type == WQMHistoryRowEmpty) {
            WQMMotionPopIn(content, 0.9, 0.12 + ghostStagger * ghosts.count);
        } else {
            [UIView performWithoutAnimation:^{
                content.alpha = 0;
                content.transform = unfolding ? CGAffineTransformMakeTranslation(0, -10)
                    : CGAffineTransformScale(CGAffineTransformMakeTranslation(0, 12), 0.97, 0.97);
            }];
            WQMMotionAnimate(unfolding ? 0.36 : 0.42, (unfolding ? 0.05 : 0.09) + order * (unfolding ? 0.045 : 0.035), ^{
                content.alpha = 1;
                content.transform = CGAffineTransformIdentity;
            }, nil);
            order++;
        }
    }
    NSUInteger index = 0;
    for (UIView *ghost in ghosts) {
        [table insertSubview:ghost atIndex:0];
        [UIView animateWithDuration:0.22 delay:ghostStagger * index++
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            ghost.alpha = 0;
            ghost.transform = CGAffineTransformMakeScale(0.94, 0.94);
        } completion:^(__unused BOOL finished) { [ghost removeFromSuperview]; }];
    }
}

#pragma mark Search

- (void)searchTextChanged:(UITextField *)field
{
    NSString *query = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ((query ?: @"").length == 0 && _query.length == 0) return;
    if ([query isEqualToString:_query ?: @""]) return;
    _query = query;
    [self rebuildAnimated:YES arrivals:nil unfolding:NO];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [self dismissSearchKeyboard];
    return YES;
}

- (BOOL)textFieldShouldClear:(UITextField *)textField
{
    // The clear button empties the field after this returns.
    dispatch_async(dispatch_get_main_queue(), ^{ [self searchTextChanged:textField]; });
    return YES;
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)_rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMHistoryRow *row = _rows[(NSUInteger)indexPath.row];
    switch (row.type) {
        case WQMHistoryRowHeading: {
            WQMBackupHeadingCell *cell = [tableView dequeueReusableCellWithIdentifier:@"heading" forIndexPath:indexPath];
            [cell configureWithText:row.title];
            return cell;
        }
        case WQMHistoryRowEmpty: {
            WQMBackupEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
            [cell configureWithTitle:(_operations.count
                ? WQML(@"HISTORY_NO_MATCH", @"没有符合筛选的记录")
                : WQML(@"HISTORY_EMPTY", @"还没有操作记录"))
                              detail:(_operations.count
                ? WQML(@"HISTORY_ADJUST_FILTER", @"调整搜索或筛选条件")
                : WQML(@"HISTORY_EMPTY_DETAIL", @"备份和恢复操作会显示在这里"))
                              symbol:@"clock.badge.questionmark"];
            return cell;
        }
        case WQMHistoryRowGroup: {
            WQMHistoryCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"card" forIndexPath:indexPath];
            unsigned long long bytes = 0;
            for (WQMOperationRecord *record in row.records) bytes += record.bytes;
            [cell configureWithGroupKind:row.kind
                                   count:row.records.count
                                   bytes:bytes
                                  latest:row.records.firstObject.startedAt
                                expanded:row.expanded];
            return cell;
        }
        case WQMHistoryRowChild: {
            WQMHistoryChildCell *cell = [tableView dequeueReusableCellWithIdentifier:@"child" forIndexPath:indexPath];
            [cell configureWithRecord:row.record last:row.last];
            return cell;
        }
        case WQMHistoryRowRecord:
        default: {
            WQMHistoryCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"card" forIndexPath:indexPath];
            [cell configureWithRecord:row.record];
            return cell;
        }
    }
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ((NSUInteger)indexPath.row >= _rows.count) return;
    NSString *key = _rows[(NSUInteger)indexPath.row].key;
    if ([_enteredKeys containsObject:key]) return;
    [_enteredKeys addObject:key];
    // On the first appearance the rows follow the card above them.
    CFTimeInterval now = CACurrentMediaTime();
    if (!_didEnter || now - _entranceStart > 1.2 || indexPath.row >= 10 ||
        tableView.isTracking || tableView.isDragging || tableView.isDecelerating) {
        return;
    }
    NSTimeInterval lead = MAX(0, _entranceStart + 0.2 - now);
    WQMMotionRiseIn(cell.contentView, 0.52, lead + MIN(indexPath.row, 9) * 0.045);
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMHistoryRowType type = _rows[(NSUInteger)indexPath.row].type;
    return type != WQMHistoryRowHeading && type != WQMHistoryRowEmpty;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self dismissSearchKeyboard];
    WQMHistoryRow *row = _rows[(NSUInteger)indexPath.row];
    if (row.type == WQMHistoryRowHeading || row.type == WQMHistoryRowEmpty) return;
    if (row.type == WQMHistoryRowGroup) {
        // While searching every group is open; there is nothing to fold.
        if (_query.length) return;
        NSString *key = row.key;
        BOOL wasExpanded = row.expanded;
        if ([_expandedKeys containsObject:key]) [_expandedKeys removeObject:key];
        else [_expandedKeys addObject:key];
        [self rebuildAnimated:YES arrivals:nil unfolding:!wasExpanded];
        NSUInteger index = [_rows indexOfObjectPassingTest:^BOOL(WQMHistoryRow *candidate, __unused NSUInteger i, __unused BOOL *stop) {
            return [candidate.key isEqualToString:key];
        }];
        if (index != NSNotFound) {
            UITableViewCell *cell = [tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)index inSection:0]];
            if ([cell isKindOfClass:WQMHistoryCardCell.class]) {
                [(WQMHistoryCardCell *)cell playChevronFromExpanded:wasExpanded];
            }
        }
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
        return;
    }
    WQMOperationRecord *record = row.record;
    if (![record isKindOfClass:WQMOperationRecord.class]) return;
    // 记录行进详情页：那里能继续查看备份、导出、打开 App，比一段只读文字有用。
    WQMHistoryDetailViewController *detail =
        [[WQMHistoryDetailViewController alloc] initWithOperation:record];
    [self.navigationController pushViewController:detail animated:YES];
}

- (WQMOperationRecord *)recordAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= _rows.count) return nil;
    WQMHistoryRow *row = _rows[(NSUInteger)indexPath.row];
    // Only single records and the records inside an open group can be acted on;
    // a group card, a heading or the empty row has no record of its own.
    if (row.type != WQMHistoryRowRecord && row.type != WQMHistoryRowChild) return nil;
    return [row.record isKindOfClass:WQMOperationRecord.class] ? row.record : nil;
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMOperationRecord *record = [self recordAtIndexPath:indexPath];
    if (!record) return nil;

    NSMutableArray<UIContextualAction *> *actions = [NSMutableArray new];
    if (record.status != WQMOperationStatusRunning) {
        __weak typeof(self) weakSelf = self;
        UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
            title:WQML(@"HISTORY_DELETE_RECORD", @"删除记录")
            handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completion)(BOOL)) {
                completion(YES);
                [weakSelf confirmDeleteRecord:record];
            }];
        remove.image = [UIImage systemImageNamed:@"trash"];
        [actions addObject:remove];
    }

    NSString *path = record.backupPath.length ? record.backupPath : record.safetyBackupPath;
    if (path.length) {
        UIContextualAction *copyPath = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                             title:WQML(@"COPY_PATH", @"复制路径")
                                                                           handler:^(__unused UIContextualAction *action,
                                                                                     __unused UIView *sourceView,
                                                                                     void (^completion)(BOOL)) {
            UIPasteboard.generalPasteboard.string = path;
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            completion(YES);
        }];
        copyPath.image = [UIImage systemImageNamed:@"doc.on.doc"];
        copyPath.backgroundColor = WQMHistoryCopyActionColor();
        [actions addObject:copyPath];
    }

    if (record.errorMessage.length) {
        NSString *error = record.errorMessage;
        UIContextualAction *copyError = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                              title:WQML(@"HISTORY_COPY_ERROR", @"复制错误")
                                                                            handler:^(__unused UIContextualAction *action,
                                                                                      __unused UIView *sourceView,
                                                                                      void (^completion)(BOOL)) {
            UIPasteboard.generalPasteboard.string = error;
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            completion(YES);
        }];
        copyError.image = [UIImage systemImageNamed:@"exclamationmark.bubble"];
        copyError.backgroundColor = WQMHistoryCopyActionColor();
        [actions addObject:copyError];
    }

    if (!actions.count) return nil;
    UISwipeActionsConfiguration *configuration = [UISwipeActionsConfiguration configurationWithActions:actions];
    configuration.performsFirstActionWithFullSwipe = NO;
    return configuration;
}

@end
