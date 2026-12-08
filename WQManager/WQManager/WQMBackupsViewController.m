#import "WQMBackupsViewController.h"
#import "WQMAppBackupsViewController.h"
#import "WQMAppIconService.h"
#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMAppClosedPrompt.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupFileRecoveryViewController.h"
#import "WQMBackupListCells.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMMigrationReceiveViewController.h"
#import "WQMRestoreService.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMSafetyPolicy.h"
#import "WQMSegmentBarView.h"
#import "WQMTheme.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

/// How many backups an app's card shows before "查看全部".
static const NSUInteger kWQMBackupsCardVersions = 3;

typedef NS_ENUM(NSInteger, WQMBackupsMode) {
    WQMBackupsModeByApp = 0,
    WQMBackupsModeByTime,
};

/// Colours of the bar: the three apps with the most backup data, then the rest.
static NSArray<UIColor *> *WQMBackupsSegmentColors(void)
{
    return @[
        [UIColor colorWithRed:1.00 green:0.35 blue:0.12 alpha:1],
        [UIColor colorWithRed:0.69 green:0.29 blue:1.00 alpha:1],
        [UIColor colorWithRed:0.24 green:0.55 blue:1.00 alpha:1],
        UIColor.systemGray3Color,
    ];
}

#pragma mark - Overview card

@interface WQMBackupsOverviewView : UIView
@property (nonatomic, strong, readonly) UIButton *createButton;
@property (nonatomic, strong, readonly) UIButton *findButton;
@property (nonatomic, strong, readonly) UIButton *importButton;
@property (nonatomic, strong, readonly) UIButton *recoveryButton;
/// "按 App / 按时间" under the card; it docks beside the title once scrolled away.
@property (nonatomic, strong, readonly) UISegmentedControl *modeControl;
- (void)setGroups:(NSArray<WQMBackupGroup *> *)groups backupCount:(NSUInteger)count;
/// The orange notice of an interrupted restore; nil hides it.
- (void)setRecoverySummary:(nullable NSString *)summary;
/// On, the usage and the count of backups count to a new value. Off until the first load is in.
@property (nonatomic) BOOL animatesChanges;
/// The card and the switch rise in, the figures count up and the bar grows.
- (void)playEntrance;
@end

@implementation WQMBackupsOverviewView {
    UIView *_banner;
    UILabel *_bannerDetail;
    UIView *_card;
    UILabel *_captionLabel;
    UILabel *_appsLabel;
    UILabel *_valueLabel;
    WQMSegmentBarView *_bar;
    UILabel *_legendLabel;
    UILabel *_statusLabel;
    UIStackView *_pills;
    WQMMotionCounter *_counter;
    double _shownBytes;
    double _shownCount;
    double _targetBytes;
    double _targetCount;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _counter = [WQMMotionCounter new];
        _targetBytes = -1;
        [self buildBanner];
        [self buildCard];
        _modeControl = [[UISegmentedControl alloc] initWithItems:@[
            WQML(@"BACKUPS_MODE_APP", @"按 App"), WQML(@"BACKUPS_MODE_TIME", @"按时间")]];
        _modeControl.accessibilityIdentifier = @"backups.mode";
        [_modeControl.heightAnchor constraintGreaterThanOrEqualToConstant:36].active = YES;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_banner, _card, _modeControl]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 12;
        [stack setCustomSpacing:16 afterView:_card];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
        ]];
        _banner.hidden = YES;
    }
    return self;
}

- (BOOL)largeText
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

- (void)buildBanner
{
    _banner = [UIView new];
    _banner.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return [UIColor.systemOrangeColor colorWithAlphaComponent:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.22 : 0.14];
    }];
    _banner.layer.cornerRadius = 22;
    _banner.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark.triangle.fill"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]]];
    icon.tintColor = UIColor.systemOrangeColor;
    [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *title = [UILabel new];
    title.text = WQML(@"BACKUPS_RECOVERY_BANNER", @"有一次恢复没有完成");
    title.font = WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    _bannerDetail = [UILabel new];
    _bannerDetail.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    _bannerDetail.adjustsFontForContentSizeCategory = YES;
    _bannerDetail.textColor = UIColor.secondaryLabelColor;
    _bannerDetail.numberOfLines = 0;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[title, _bannerDetail]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;

    UIButtonConfiguration *fix = [UIButtonConfiguration plainButtonConfiguration];
    fix.title = WQML(@"RECOVERY_ACTION", @"修复中断");
    fix.baseForegroundColor = UIColor.whiteColor;
    fix.background.backgroundColor = UIColor.systemOrangeColor;
    fix.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    fix.contentInsets = NSDirectionalEdgeInsetsMake(7, 12, 7, 12);
    fix.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 24);
        return attributes;
    };
    _recoveryButton = [UIButton buttonWithConfiguration:fix primaryAction:nil];
    _recoveryButton.accessibilityIdentifier = @"backups.recovery";
    [_recoveryButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_recoveryButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts, _recoveryButton]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    if ([self largeText]) {
        row.axis = UILayoutConstraintAxisVertical;
        row.alignment = UIStackViewAlignmentLeading;
    }
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [_banner addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:_banner.topAnchor constant:12],
        [row.leadingAnchor constraintEqualToAnchor:_banner.leadingAnchor constant:14],
        [row.trailingAnchor constraintEqualToAnchor:_banner.trailingAnchor constant:-12],
        [row.bottomAnchor constraintEqualToAnchor:_banner.bottomAnchor constant:-12],
    ]];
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

- (UIButton *)pillWithTitle:(NSString *)title symbol:(NSString *)symbol primary:(BOOL)primary
{
    // The primary pill is Liquid Glass; the other is plain with explicit colours.
    UIButtonConfiguration *pill = primary ? [UIButtonConfiguration glassButtonConfiguration]
                                          : [UIButtonConfiguration plainButtonConfiguration];
    pill.title = title;
    pill.image = [UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]];
    pill.imagePadding = 6;
    pill.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    pill.contentInsets = NSDirectionalEdgeInsetsMake(10, 15, 10, 15);
    pill.baseForegroundColor = UIColor.labelColor;
    if (!primary) {
        // Soft grey on the white card.
        pill.background.backgroundColor = WQMSoftFillColor();
    }
    pill.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 28);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:pill primaryAction:nil];
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    return button;
}

- (void)buildCard
{
    _card = [WQMHeroCardView new];
    _card.layer.cornerRadius = 28;

    _captionLabel = [self labelWithFont:WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24)
                                  color:UIColor.secondaryLabelColor];
    _captionLabel.text = WQML(@"BACKUPS_USAGE_TITLE", @"备份占用");
    _appsLabel = [self labelWithFont:_captionLabel.font color:UIColor.secondaryLabelColor];
    _appsLabel.textAlignment = NSTextAlignmentRight;
    [_appsLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *caption = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _appsLabel]];
    caption.spacing = 8;

    _valueLabel = [self labelWithFont:WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56)
                                color:UIColor.labelColor];
    _valueLabel.accessibilityIdentifier = @"backups.usage";
    _bar = [WQMSegmentBarView new];
    _legendLabel = [self labelWithFont:WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 22)
                                 color:UIColor.secondaryLabelColor];
    _statusLabel = [self labelWithFont:WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24)
                                 color:UIColor.secondaryLabelColor];

    _createButton = [self pillWithTitle:WQML(@"BACKUP_NEW", @"新建备份") symbol:@"plus" primary:YES];
    _createButton.accessibilityIdentifier = @"backups.new";
    _findButton = [self pillWithTitle:WQML(@"BACKUP_RECOVERY_TITLE", @"找回文件") symbol:@"doc.text.magnifyingglass" primary:NO];
    _findButton.accessibilityIdentifier = @"backups.find-files";
    _importButton = [self pillWithTitle:WQML(@"BACKUPS_IMPORT_SHORT", @"导入") symbol:@"square.and.arrow.down" primary:NO];
    _importButton.accessibilityIdentifier = @"backups.import-menu";
    _importButton.accessibilityLabel = WQML(@"OPERATION_IMPORT", @"导入备份");
    _importButton.showsMenuAsPrimaryAction = YES;
    _pills = [[UIStackView alloc] initWithArrangedSubviews:@[_createButton, _findButton, _importButton, [UIView new]]];
    _pills.spacing = 8;
    if ([self largeText]) {
        _pills.axis = UILayoutConstraintAxisVertical;
        _pills.alignment = UIStackViewAlignmentLeading;
    }

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[caption, _valueLabel, _bar, _legendLabel, _statusLabel, _pills]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    [stack setCustomSpacing:2 afterView:caption];
    [stack setCustomSpacing:12 afterView:_valueLabel];
    [stack setCustomSpacing:8 afterView:_bar];
    [stack setCustomSpacing:14 afterView:_statusLabel];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [_card addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:_card.topAnchor constant:18],
        [stack.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-18],
        [stack.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-16],
    ]];
}

- (void)setRecoverySummary:(NSString *)summary
{
    _banner.hidden = summary.length == 0;
    _bannerDetail.text = summary.length
        ? [NSString stringWithFormat:WQML(@"BACKUPS_RECOVERY_BANNER_DETAIL", @"%@ · 可用安全备份回滚"), summary]
        : nil;
}

- (NSAttributedString *)valueText:(NSString *)value unit:(NSString *)unit
{
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    NSRange space = [value rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    UIFont *number = WQMMotionTabularFont(WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56));
    UIFont *small = WQMScaledFont(15, UIFontWeightRegular, UIFontTextStyleSubheadline, 28);
    NSString *head = space.location == NSNotFound ? value : [value substringToIndex:space.location];
    NSString *tail = space.location == NSNotFound ? @"" : [value substringFromIndex:space.location];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:head attributes:@{
        NSFontAttributeName: number, NSForegroundColorAttributeName: UIColor.labelColor, NSKernAttributeName: @(-0.8)}]];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:tail attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:number.pointSize * 0.66 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: UIColor.labelColor}]];
    if (unit.length) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"  " stringByAppendingString:unit] attributes:@{
            NSFontAttributeName: small, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    }
    return text;
}

- (void)setGroups:(NSArray<WQMBackupGroup *> *)groups backupCount:(NSUInteger)count
{
    unsigned long long total = 0;
    for (WQMBackupGroup *group in groups) total += group.totalBytes;
    NSString *countText = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_COUNT", @"%lu 份"), (unsigned long)count];
    _appsLabel.text = groups.count ? [NSString stringWithFormat:WQML(@"BACKUPS_APP_COUNT", @"%lu 个 App"),
                                      (unsigned long)groups.count] : nil;
    BOOL showsSplit = total > 0;
    _bar.hidden = !showsSplit;
    _legendLabel.hidden = !showsSplit;
    if (!count || !total) {
        // Words or a bare count: nothing to count up.
        [_counter stop];
        _shownBytes = _shownCount = 0;
        _targetBytes = -1;
    }
    if (!count) {
        _valueLabel.attributedText = nil;
        _valueLabel.text = WQML(@"BACKUPS_EMPTY_TITLE", @"还没有备份");
        _valueLabel.font = WQMScaledFont(24, UIFontWeightBold, UIFontTextStyleTitle1, 44);
        _statusLabel.attributedText = nil;
        _statusLabel.text = WQML(@"BACKUPS_EMPTY_DETAIL", @"还没有备份。可在“应用”页面选择 App 创建。");
        _valueLabel.accessibilityLabel = _valueLabel.text;
        return;
    }
    if (total) {
        [self countToBytes:(double)total count:(double)count duration:0.7
                  animated:self.animatesChanges && self.window && !WQMTheme.shouldReduceMotion];
        _valueLabel.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", WQMFormatBytes(total), countText];
    } else {
        _valueLabel.attributedText = [self valueText:countText unit:nil];
        _valueLabel.accessibilityLabel = countText;
    }

    // The three apps with the most backup data, then everything else.
    NSArray<WQMBackupGroup *> *bySize = [groups sortedArrayUsingComparator:^NSComparisonResult(WQMBackupGroup *a, WQMBackupGroup *b) {
        if (a.totalBytes == b.totalBytes) return NSOrderedSame;
        return a.totalBytes > b.totalBytes ? NSOrderedAscending : NSOrderedDescending;
    }];
    NSArray<UIColor *> *colors = WQMBackupsSegmentColors();
    NSMutableArray<NSNumber *> *fractions = [NSMutableArray new];
    NSMutableArray<UIColor *> *usedColors = [NSMutableArray new];
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    unsigned long long shown = 0;
    for (NSUInteger index = 0; index < MIN(bySize.count, 3); index++) {
        WQMBackupGroup *group = bySize[index];
        if (!group.totalBytes) break;
        shown += group.totalBytes;
        [fractions addObject:@((double)group.totalBytes / total)];
        [usedColors addObject:colors[index]];
        [names addObject:group.displayName.length ? group.displayName : group.bundleIdentifier];
    }
    if (total > shown) {
        [fractions addObject:@((double)(total - shown) / total)];
        [usedColors addObject:colors.lastObject];
        [names addObject:WQML(@"BACKUPS_OTHER_APPS", @"其他")];
    }
    if (showsSplit) [_bar setFractions:fractions colors:usedColors];

    NSMutableAttributedString *legend = [NSMutableAttributedString new];
    // Fresh fonts each time: once attributed text is set, a label's font is its first run's.
    UIFont *legendFont = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 22);
    for (NSUInteger index = 0; index < fractions.count; index++) {
        // One item per line at accessibility sizes, so no name is split across lines.
        if (legend.length) [legend appendAttributedString:[[NSAttributedString alloc] initWithString:[self largeText] ? @"\n" : @"    "]];
        [legend appendAttributedString:[[NSAttributedString alloc] initWithString:@"● " attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:legendFont.pointSize * 0.8], NSForegroundColorAttributeName: usedColors[index]}]];
        long percent = lround(fractions[index].doubleValue * 100);
        NSString *legendName = names[index].length > 10 ? [[names[index] substringToIndex:9] stringByAppendingString:@"…"] : names[index];
        NSString *item = [NSString stringWithFormat:WQML(@"BACKUPS_LEGEND_ITEM", @"%@ %ld%%"), legendName, percent];
        // Keep a name and its share together when the line wraps.
        item = [item stringByReplacingOccurrencesOfString:@" " withString:@" "];
        [legend appendAttributedString:[[NSAttributedString alloc] initWithString:item attributes:@{
            NSFontAttributeName: legendFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    }
    _legendLabel.attributedText = legend;
    _legendLabel.accessibilityLabel = legend.string;

    NSString *status = total
        ? [NSString stringWithFormat:WQML(@"BACKUPS_STATUS_VERIFIED", @"%lu 份清单完整，已校验"), (unsigned long)count]
        : WQML(@"BACKUPS_LEGACY_SIZE", @"清单完整 · 旧备份体积待统计");
    UIFont *statusFont = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    NSMutableAttributedString *statusText = [[NSMutableAttributedString alloc] initWithString:@"● " attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:statusFont.pointSize * 0.8],
        NSForegroundColorAttributeName: UIColor.systemGreenColor}];
    [statusText appendAttributedString:[[NSAttributedString alloc] initWithString:status attributes:@{
        NSFontAttributeName: statusFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    _statusLabel.attributedText = statusText;
    _statusLabel.accessibilityLabel = status;
}

/// The usage and the count of backups: straight to their values, or counting there together.
- (void)countToBytes:(double)bytes count:(double)count duration:(NSTimeInterval)duration animated:(BOOL)animated
{
    if (bytes == _targetBytes && count == _targetCount && _counter.running) return;
    _targetBytes = bytes;
    _targetCount = count;
    if (!animated || (bytes == _shownBytes && count == _shownCount)) {
        [_counter stop];
        _shownBytes = bytes;
        _shownCount = count;
        [self showBytes:bytes count:count];
        return;
    }
    double fromBytes = _shownBytes, fromCount = _shownCount;
    __weak typeof(self) weakSelf = self;
    [_counter countFrom:0 to:1 duration:duration update:^(double progress, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_shownBytes = fromBytes + (bytes - fromBytes) * progress;
        self->_shownCount = fromCount + (count - fromCount) * progress;
        [self showBytes:self->_shownBytes count:self->_shownCount];
    }];
}

- (void)showBytes:(double)bytes count:(double)count
{
    NSString *countText = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_COUNT", @"%lu 份"), (unsigned long)llround(count)];
    _valueLabel.attributedText = [self valueText:WQMFormatBytes((unsigned long long)bytes) unit:countText];
}

- (void)playEntrance
{
    if (!self.window || WQMTheme.shouldReduceMotion) return;
    NSUInteger order = 0;
    for (UIView *piece in @[_banner, _card, _modeControl]) {
        if (piece.isHidden) continue;
        WQMMotionRiseIn(piece, 0.56, order++ * 0.07);
    }
    if (_targetBytes > 0) {
        double bytes = _targetBytes, count = _targetCount;
        _shownBytes = _shownCount = 0;
        _targetBytes = -1;
        [self countToBytes:bytes count:count duration:0.95 animated:YES];
    }
    if (!_bar.isHidden) WQMMotionReveal(_bar, 0.9, 0.14);
    // The legend and the status line follow the bar.
    NSUInteger line = 0;
    for (UILabel *label in @[_legendLabel, _statusLabel]) {
        if (label.isHidden) continue;
        [UIView performWithoutAnimation:^{
            label.alpha = 0;
            label.transform = CGAffineTransformMakeTranslation(0, 6);
        }];
        WQMMotionAnimate(0.36, 0.42 + line++ * 0.08, ^{
            label.alpha = 1;
            label.transform = CGAffineTransformIdentity;
        }, nil);
    }
}

@end

#pragma mark - Rows

typedef NS_ENUM(NSInteger, WQMBackupsItemKind) {
    WQMBackupsItemGroup,
    WQMBackupsItemVersion,
    WQMBackupsItemMore,
    WQMBackupsItemHeading,
    WQMBackupsItemTimeline,
    /// A backup folder whose manifest cannot be read; always after the normal rows.
    WQMBackupsItemAnomaly,
};

@interface WQMBackupsItem : NSObject
@property (nonatomic) WQMBackupsItemKind kind;
@property (nonatomic, strong, nullable) WQMBackupGroup *group;
@property (nonatomic, strong, nullable) WQMBackupRecord *backup;
@property (nonatomic, copy, nullable) NSString *heading;
@property (nonatomic) WQMBackupCardEdges edges;
@property (nonatomic) BOOL timeOnly;
/// path / name / reason of an unreadable backup folder.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *anomaly;
@end

@implementation WQMBackupsItem
@end

/// What a row is known by, across reloads.
static NSString *WQMBackupsItemKey(WQMBackupsItem *item)
{
    switch (item.kind) {
        case WQMBackupsItemGroup: return [@"g:" stringByAppendingString:item.group.bundleIdentifier ?: @""];
        case WQMBackupsItemVersion: return [@"v:" stringByAppendingString:item.backup.path ?: @""];
        case WQMBackupsItemMore: return [@"m:" stringByAppendingString:item.group.bundleIdentifier ?: @""];
        case WQMBackupsItemHeading: return [@"h:" stringByAppendingString:item.heading ?: @""];
        case WQMBackupsItemTimeline: return [@"t:" stringByAppendingString:item.backup.path ?: @""];
        case WQMBackupsItemAnomaly: return [@"a:" stringByAppendingString:item.anomaly[@"path"] ?: @""];
    }
    return @"";
}

#pragma mark - Controller

@interface WQMBackupsViewController () <UISearchResultsUpdating>
@end

@implementation WQMBackupsViewController {
    NSArray<WQMBackupRecord *> *_backups;
    NSArray<WQMBackupGroup *> *_groups;
    NSArray<WQMBackupsItem *> *_items;
    NSString *_query;
    WQMBackupsMode _mode;
    WQMConfirmationGate *_recoveryGate;
    BOOL _recoveryPrompted;
    WQMBackupsOverviewView *_overview;
    UISegmentedControl *_dockedModeControl;
    /// 0: the switch sits under the overview; 1: it is docked beside the title.
    CGFloat _dockProgress;
    UISearchController *_searchController;
    NSUInteger _reloadGeneration;
    WQMBackupArchiveService *_archiveService;
    WQMBackupActionsPresenter *_actions;
    BOOL _importing;
    /// The first load makes an entrance.
    BOOL _entrancePending;
    BOOL _hasLoaded;
    /// The backups of the last load, to tell which ones are new.
    NSSet<NSString *> *_knownPaths;
    /// Unreadable backup folders, listed after everything else.
    NSArray<NSDictionary<NSString *, id> *> *_anomalies;
    /// The content check by backup path: @[verifiedAt or NSNull, failedAt or NSNull].
    NSDictionary<NSString *, NSArray *> *_verification;
    /// An app the Apps tab asked to show before the backups were loaded.
    NSString *_pendingBundleIdentifier;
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
    self.title = WQML(@"TAB_BACKUPS", @"备份");
    [self installNavigationBar];
    UITableView *table = self.tableView;
    table.accessibilityIdentifier = @"backups.table";
    table.backgroundColor = UIColor.systemBackgroundColor;
    table.separatorStyle = UITableViewCellSeparatorStyleNone;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 72;
    table.sectionHeaderTopPadding = 0;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    table.contentInset = UIEdgeInsetsMake(0, 0, 16, 0);

    _backups = @[];
    _groups = @[];
    _items = @[];
    _entrancePending = YES;
    _archiveService = [WQMBackupArchiveService new];
    _actions = [[WQMBackupActionsPresenter alloc] initWithHost:self];
    __weak typeof(self) weakSelf = self;
    _actions.changeHandler = ^{ [weakSelf reloadBackups]; };

    _overview = [[WQMBackupsOverviewView alloc] initWithFrame:CGRectMake(0, 0, table.bounds.size.width, 300)];
    [self configureOverviewActions];
    table.tableHeaderView = _overview;

    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(reloadBackups) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadBackups)
                                               name:WQMBackupStoreDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(iconDidResolve:)
                                               name:WQMAppIconDidResolveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(contentSizeDidChange)
                                               name:UIContentSizeCategoryDidChangeNotification object:nil];
#if DEBUG
    NSString *fixtureQuery = [NSProcessInfo.processInfo.environment[@"WQM_UI_BACKUP_QUERY"] copy];
    if (fixtureQuery.length) {
        _searchController.searchBar.text = fixtureQuery;
        _query = fixtureQuery;
    }
#endif
    [self reloadBackups];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reloadBackups];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    // A load that came in while the page was out of sight makes its entrance now.
    if (_entrancePending && _hasLoaded) [self playEntrance];
}

/// The overview, then the rows one after another.
- (void)playEntrance
{
    _entrancePending = NO;
    if (WQMTheme.shouldReduceMotion || !self.view.window) return;
    UITableView *table = self.tableView;
    [self.view layoutIfNeeded];
    [table layoutIfNeeded];
    [_overview playEntrance];
    NSArray<UITableViewCell *> *cells = [table.visibleCells sortedArrayUsingComparator:
        ^NSComparisonResult(UITableViewCell *a, UITableViewCell *b) {
            return [@(CGRectGetMinY(a.frame)) compare:@(CGRectGetMinY(b.frame))];
        }];
    [cells enumerateObjectsUsingBlock:^(UITableViewCell *cell, NSUInteger index, __unused BOOL *stop) {
        WQMMotionRiseIn(cell.contentView, 0.56, 0.2 + MIN(index, 9) * 0.05);
    }];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (!_recoveryPrompted && [WQMRestoreService activeRecoverySummary]) {
        _recoveryPrompted = YES;
        [self showRecoveryConfirmation];
    }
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
    [self updateModeDocking];
}

- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    item.titleView = [UIView new];
    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMScaledFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;

    // The same switch, smaller, beside the title. It fades in as the one under
    // the overview scrolls up beneath the bar, and out again on the way back.
    _dockedModeControl = [[UISegmentedControl alloc] initWithItems:@[
        WQML(@"BACKUPS_MODE_APP", @"按 App"), WQML(@"BACKUPS_MODE_TIME", @"按时间")]];
    _dockedModeControl.accessibilityIdentifier = @"backups.mode.docked";
    [_dockedModeControl setTitleTextAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]}
                                      forState:UIControlStateNormal];
    _dockedModeControl.selectedSegmentIndex = _mode;
    [_dockedModeControl addTarget:self action:@selector(modeChanged:) forControlEvents:UIControlEventValueChanged];
    [_dockedModeControl.widthAnchor constraintEqualToConstant:156].active = YES;
    UIBarButtonItem *modeItem = [[UIBarButtonItem alloc] initWithCustomView:_dockedModeControl];
    modeItem.hidesSharedBackground = YES;
    item.leftBarButtonItems = @[titleItem, modeItem];
    _dockProgress = -1;

    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

    _searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    _searchController.searchResultsUpdater = self;
    _searchController.obscuresBackgroundDuringPresentation = NO;
    _searchController.searchBar.placeholder = WQML(@"SEARCH_APPS", @"搜索 App");
    _searchController.searchBar.searchTextField.accessibilityIdentifier = @"backups.search.field";
    item.searchController = _searchController;
    item.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementIntegratedButton;
    item.searchBarPlacementAllowsToolbarIntegration = NO;
    UIBarButtonItem *search = item.searchBarPlacementBarButtonItem;
    search.accessibilityIdentifier = @"backups.search";
    if (@available(iOS 27.0, *)) {
        item.rightBarButtonItems = @[search];
    }
    // iOS 26 throws NSInvalidArgumentException ("searchBarPlacementBarButtonItem
    // is only supported in UIToolbar") when this item goes into a navigation
    // item. There the integrated-button placement puts the search button in the
    // bar on its own.
    self.definesPresentationContext = YES;
}

- (void)configureOverviewActions
{
    [_overview.createButton addTarget:self action:@selector(createBackup) forControlEvents:UIControlEventTouchUpInside];
    [_overview.findButton addTarget:self action:@selector(findBackupFiles) forControlEvents:UIControlEventTouchUpInside];
    _overview.modeControl.selectedSegmentIndex = _mode;
    [_overview.modeControl addTarget:self action:@selector(modeChanged:) forControlEvents:UIControlEventValueChanged];
    [_overview.recoveryButton addTarget:self action:@selector(showRecoveryConfirmation) forControlEvents:UIControlEventTouchUpInside];
    __weak typeof(self) weakSelf = self;
    UIAction *files = [UIAction actionWithTitle:WQML(@"OPERATION_IMPORT", @"导入备份") image:[UIImage systemImageNamed:@"folder"]
        identifier:nil handler:^(__unused UIAction *action) { [weakSelf importBackup]; }];
    UIAction *receive = [UIAction actionWithTitle:WQML(@"MIGRATION_RECEIVE", @"接收备份") image:[UIImage systemImageNamed:@"qrcode.viewfinder"]
        identifier:nil handler:^(__unused UIAction *action) { [weakSelf receiveMigration]; }];
    _overview.importButton.menu = [UIMenu menuWithChildren:@[files, receive]];
}

- (void)contentSizeDidChange
{
    // The overview lays out differently at accessibility sizes; rebuild it.
    _overview = [[WQMBackupsOverviewView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 300)];
    _overview.animatesChanges = _hasLoaded;
    [self configureOverviewActions];
    self.tableView.tableHeaderView = _overview;
    _dockProgress = -1;
    [self applyOverview];
    [self.tableView reloadData];
}

#pragma mark Data

- (void)reloadBackups
{
    NSUInteger generation = ++_reloadGeneration;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMBackupRecord *> *backups = [WQMBackupStore allBackups];
        NSArray<WQMBackupGroup *> *groups = [WQMBackupStore groupsForRecords:backups];
        // Both read the file system, so they are read here rather than on the main thread.
        NSArray<NSDictionary<NSString *, id> *> *anomalies = [WQMBackupStore anomalousBackups];
        NSDictionary<NSString *, NSArray *> *verification = WQMBackupVerificationStates(backups);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_reloadGeneration) return;
            self->_anomalies = anomalies;
            self->_verification = verification;
            // Backups that were not there at the last load arrive with a small show.
            NSMutableSet<NSString *> *paths = [NSMutableSet new];
            for (WQMBackupRecord *backup in backups) if (backup.path.length) [paths addObject:backup.path];
            NSMutableSet<NSString *> *arrivals = nil;
            if (self->_hasLoaded && self->_knownPaths) {
                arrivals = [paths mutableCopy];
                [arrivals minusSet:self->_knownPaths];
            }
            self->_knownPaths = paths;
            self->_backups = backups;
            self->_groups = groups;
            [self applyOverview];
            [self.refreshControl endRefreshing];
            if (arrivals.count && self.view.window && !WQMTheme.shouldReduceMotion) [self rebuildItemsShowingArrivals:arrivals];
            else [self rebuildItems];
            self->_hasLoaded = YES;
            [self openPendingBundleIfNeeded];
            if (self->_entrancePending && self.view.window) [self playEntrance];
            // From here on the usage counts to a new value.
            self->_overview.animatesChanges = YES;
        });
    });
}

- (void)applyOverview
{
    [_overview setGroups:_groups backupCount:_backups.count];
    [_overview setRecoverySummary:[WQMRestoreService activeRecoverySummary]];
    [self.view setNeedsLayout];
}

- (NSArray<WQMBackupGroup *> *)visibleGroups
{
    NSString *query = _query ?: @"";
    if (!query.length) return _groups;
    NSMutableArray<WQMBackupGroup *> *visible = [NSMutableArray new];
    for (WQMBackupGroup *group in _groups) {
        if ([group.displayName rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [group.bundleIdentifier rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [[WQMAppModel searchInitialsForName:group.displayName] rangeOfString:query.lowercaseString].location != NSNotFound) {
            [visible addObject:group];
        }
    }
    return visible;
}

- (void)rebuildItems
{
    NSArray<WQMBackupGroup *> *groups = [self visibleGroups];
    NSMutableArray<WQMBackupsItem *> *items = [NSMutableArray new];
    if (_mode == WQMBackupsModeByApp) {
        for (WQMBackupGroup *group in groups) {
            WQMBackupsItem *head = [WQMBackupsItem new];
            head.kind = WQMBackupsItemGroup;
            head.group = group;
            head.edges = WQMBackupCardEdgeTop;
            [items addObject:head];
            NSArray<WQMBackupRecord *> *shown = [group.backups subarrayWithRange:
                NSMakeRange(0, MIN(group.backups.count, kWQMBackupsCardVersions))];
            BOOL more = group.backups.count > shown.count;
            for (WQMBackupRecord *backup in shown) {
                WQMBackupsItem *version = [WQMBackupsItem new];
                version.kind = WQMBackupsItemVersion;
                version.group = group;
                version.backup = backup;
                version.edges = !more && backup == shown.lastObject ? WQMBackupCardEdgeBottom : WQMBackupCardEdgeNone;
                [items addObject:version];
            }
            if (more) {
                WQMBackupsItem *all = [WQMBackupsItem new];
                all.kind = WQMBackupsItemMore;
                all.group = group;
                all.edges = WQMBackupCardEdgeBottom;
                [items addObject:all];
            }
        }
    } else {
        NSMutableSet<NSString *> *visible = [NSMutableSet new];
        for (WQMBackupGroup *group in groups) [visible addObject:group.bundleIdentifier ?: @""];
        NSInteger rank = NSNotFound;
        for (WQMBackupRecord *backup in _backups) {
            if (![visible containsObject:backup.bundleIdentifier ?: @""]) continue;
            NSInteger day = WQMBackupDayRank(backup.createdAt);
            if (day != rank) {
                rank = day;
                WQMBackupsItem *heading = [WQMBackupsItem new];
                heading.kind = WQMBackupsItemHeading;
                heading.heading = WQMBackupDayHeading(backup.createdAt);
                [items addObject:heading];
            }
            WQMBackupsItem *row = [WQMBackupsItem new];
            row.kind = WQMBackupsItemTimeline;
            row.backup = backup;
            row.timeOnly = day <= 1;
            row.edges = WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom;
            [items addObject:row];
        }
    }
    NSArray<NSDictionary<NSString *, id> *> *anomalies = [self visibleAnomalies];
    if (anomalies.count) {
        WQMBackupsItem *heading = [WQMBackupsItem new];
        heading.kind = WQMBackupsItemHeading;
        heading.heading = [NSString stringWithFormat:WQML(@"BACKUP_ANOMALY_SECTION", @"异常备份 · %lu"),
                           (unsigned long)anomalies.count];
        [items addObject:heading];
        for (NSDictionary<NSString *, id> *anomaly in anomalies) {
            WQMBackupsItem *row = [WQMBackupsItem new];
            row.kind = WQMBackupsItemAnomaly;
            row.anomaly = anomaly;
            row.edges = WQMBackupCardEdgeTop | WQMBackupCardEdgeBottom;
            [items addObject:row];
        }
    }
    _items = items;
    [self.tableView reloadData];
}

/// Anomalies have no display name: while searching, match their folder name and reason,
/// so they do not hang at the bottom of results they have nothing to do with.
- (NSArray<NSDictionary<NSString *, id> *> *)visibleAnomalies
{
    NSString *query = _query ?: @"";
    if (!query.length) return _anomalies ?: @[];
    NSMutableArray *visible = [NSMutableArray new];
    for (NSDictionary<NSString *, id> *anomaly in _anomalies) {
        NSString *name = [anomaly[@"name"] isKindOfClass:NSString.class] ? anomaly[@"name"] : @"";
        NSString *reason = [anomaly[@"reason"] isKindOfClass:NSString.class] ? anomaly[@"reason"] : @"";
        if ([name rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [reason rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound) {
            [visible addObject:anomaly];
        }
    }
    return visible;
}

/// The list is reloaded around new backups: rows that stay slide to make
/// room, a row that left fades, each new backup drops in with a purple flash,
/// and the total of its app swells for a moment.
- (void)rebuildItemsShowingArrivals:(NSSet<NSString *> *)arrivals
{
    UITableView *table = self.tableView;
    NSMutableDictionary<NSString *, NSNumber *> *before = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, UIView *> *pictures = [NSMutableDictionary new];
    for (NSIndexPath *indexPath in table.indexPathsForVisibleRows) {
        if (indexPath.row >= (NSInteger)_items.count) continue;
        UITableViewCell *cell = [table cellForRowAtIndexPath:indexPath];
        if (!cell) continue;
        NSString *key = WQMBackupsItemKey(_items[(NSUInteger)indexPath.row]);
        before[key] = @(CGRectGetMinY(cell.frame));
        UIView *picture = [cell snapshotViewAfterScreenUpdates:NO];
        if (picture) {
            picture.frame = cell.frame;
            pictures[key] = picture;
        }
    }
    [self rebuildItems];
    if (!before.count) return;
    [self.view layoutIfNeeded];
    [table layoutIfNeeded];

    NSMutableSet<NSString *> *staying = [NSMutableSet new];
    NSMutableSet<NSString *> *grown = [NSMutableSet new];
    for (WQMBackupsItem *item in _items) {
        [staying addObject:WQMBackupsItemKey(item)];
        if (item.backup.path && [arrivals containsObject:item.backup.path]) [grown addObject:item.backup.bundleIdentifier ?: @""];
    }
    CGFloat reach = table.bounds.size.height;
    NSArray<NSIndexPath *> *visible = [table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger order = 0;
    for (NSIndexPath *indexPath in visible) {
        if (indexPath.row >= (NSInteger)_items.count) continue;
        WQMBackupsItem *item = _items[(NSUInteger)indexPath.row];
        UITableViewCell *cell = [table cellForRowAtIndexPath:indexPath];
        if (!cell) continue;
        NSNumber *was = before[WQMBackupsItemKey(item)];
        BOOL arrived = item.backup.path && [arrivals containsObject:item.backup.path];
        if (arrived && [cell isKindOfClass:WQMBackupCardRowCell.class]) {
            [(WQMBackupCardRowCell *)cell playArrival];
        } else if (was) {
            CGFloat offset = MAX(-reach, MIN(reach, was.doubleValue - CGRectGetMinY(cell.frame)));
            if (fabs(offset) >= 1) {
                // On top of whatever else the row is doing; the row itself is already in its new place.
                CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
                slide.fromValue = @(offset);
                slide.toValue = @0;
                slide.additive = YES;
                slide.duration = 0.52;
                slide.beginTime = CACurrentMediaTime() + order * 0.018;
                slide.fillMode = kCAFillModeBackwards;
                slide.timingFunction = WQMMotionEaseOutFunction();
                [cell.layer addAnimation:slide forKey:nil];
            }
        }
        if (item.kind == WQMBackupsItemGroup && [grown containsObject:item.group.bundleIdentifier ?: @""] &&
            [cell isKindOfClass:WQMBackupGroupHeaderCell.class]) {
            [(WQMBackupGroupHeaderCell *)cell pulseSize];
        }
        order++;
    }
    [pictures enumerateKeysAndObjectsUsingBlock:^(NSString *key, UIView *picture, __unused BOOL *stop) {
        if ([staying containsObject:key]) return;
        picture.userInteractionEnabled = NO;
        picture.isAccessibilityElement = NO;
        [table insertSubview:picture atIndex:0];
        [UIView animateWithDuration:0.28 delay:0
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            picture.alpha = 0;
            picture.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, 18), 0.96, 0.96);
        } completion:^(__unused BOOL finished) { [picture removeFromSuperview]; }];
    }];
}

- (void)modeChanged:(UISegmentedControl *)control
{
    WQMBackupsMode mode = control.selectedSegmentIndex == WQMBackupsModeByTime ? WQMBackupsModeByTime : WQMBackupsModeByApp;
    UITableView *list = self.tableView;
    BOOL moves = mode != _mode && _items.count && self.view.window && !WQMTheme.shouldReduceMotion;
    // The old list leaves to one side and the new one comes in from the other, the way the switch moved.
    CGFloat direction = mode == WQMBackupsModeByTime ? 1 : -1;
    UIView *leaving = nil;
    if (moves && _dockProgress < 1) {
        CGFloat top = MAX(CGRectGetMaxY(list.tableHeaderView.frame), list.contentOffset.y);
        CGFloat bottom = list.contentOffset.y + list.bounds.size.height;
        if (bottom > top + 1) {
            CGRect rect = CGRectMake(0, top, list.bounds.size.width, bottom - top);
            leaving = [list resizableSnapshotViewFromRect:rect afterScreenUpdates:NO withCapInsets:UIEdgeInsetsZero];
            leaving.frame = rect;
            leaving.userInteractionEnabled = NO;
            leaving.isAccessibilityElement = NO;
        }
    }
    _mode = mode;
    _overview.modeControl.selectedSegmentIndex = _mode;
    _dockedModeControl.selectedSegmentIndex = _mode;
    BOOL docked = _dockProgress >= 1;
    [self rebuildItems];
    // Switched from the bar: show the new list from its top, the switch still docked.
    if (docked && _items.count) {
        UITableView *table = self.tableView;
        CGFloat top = table.tableHeaderView.frame.size.height - table.adjustedContentInset.top;
        CGFloat maximum = MAX(-table.adjustedContentInset.top,
                              table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.size.height);
        [table setContentOffset:CGPointMake(0, MIN(top, maximum)) animated:NO];
    }
    [self updateModeDocking];
    if (!moves) return;
    [list layoutIfNeeded];
    if (leaving) {
        [list addSubview:leaving];
        [UIView animateWithDuration:0.22 delay:0
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            leaving.alpha = 0;
            leaving.transform = CGAffineTransformMakeTranslation(-direction * 36, 0);
        } completion:^(__unused BOOL finished) { [leaving removeFromSuperview]; }];
    }
    NSArray<UITableViewCell *> *cells = [list.visibleCells sortedArrayUsingComparator:
        ^NSComparisonResult(UITableViewCell *a, UITableViewCell *b) {
            return [@(CGRectGetMinY(a.frame)) compare:@(CGRectGetMinY(b.frame))];
        }];
    [cells enumerateObjectsUsingBlock:^(UITableViewCell *cell, NSUInteger index, __unused BOOL *stop) {
        UIView *content = cell.contentView;
        [UIView performWithoutAnimation:^{
            content.alpha = 0;
            content.transform = CGAffineTransformMakeTranslation(direction * 44, 0);
        }];
        WQMMotionAnimate(0.46, 0.09 + MIN(index, 9) * 0.032, ^{
            content.alpha = 1;
            content.transform = CGAffineTransformIdentity;
        }, nil);
    }];
}

/// Moves the switch between its place under the overview and the bar,
/// following the scroll: the inline one fades out as it slides under the bar
/// while the docked one fades in, rising and growing slightly into place.
- (void)updateModeDocking
{
    UISegmentedControl *inlineControl = _overview.modeControl;
    if (!inlineControl.window || !_dockedModeControl) return;
    UITableView *table = self.tableView;
    CGRect frame = [table convertRect:inlineControl.bounds fromView:inlineControl];
    CGFloat barBottom = table.contentOffset.y + table.adjustedContentInset.top;
    CGFloat span = MAX(frame.size.height * 0.9, 1);
    CGFloat progress = MIN(1, MAX(0, (barBottom - frame.origin.y + 6) / span));
    if (fabs(progress - _dockProgress) < 0.001) return;
    _dockProgress = progress;
    BOOL reduceMotion = WQMTheme.shouldReduceMotion;
    inlineControl.alpha = 1 - progress;
    _dockedModeControl.alpha = progress;
    CGFloat scale = reduceMotion ? 1 : 0.92 + 0.08 * progress;
    CGFloat lift = reduceMotion ? 0 : 10 * (1 - progress);
    _dockedModeControl.transform = CGAffineTransformScale(CGAffineTransformMakeTranslation(0, lift), scale, scale);
    // Only the visible one takes touches and VoiceOver.
    BOOL docked = progress > 0.5;
    _dockedModeControl.userInteractionEnabled = docked;
    _dockedModeControl.accessibilityElementsHidden = !docked;
    inlineControl.userInteractionEnabled = !docked;
    inlineControl.accessibilityElementsHidden = docked;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
    NSString *query = [searchController.searchBar.text stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if ([query isEqualToString:_query ?: @""]) return;
    _query = query;
    [self rebuildItems];
}

- (void)iconDidResolve:(NSNotification *)notification
{
    NSString *bundleIdentifier = notification.userInfo[WQMAppIconBundleIdentifierKey];
    if (!bundleIdentifier.length) return;
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        if (indexPath.row >= (NSInteger)_items.count) continue;
        WQMBackupsItem *item = _items[(NSUInteger)indexPath.row];
        NSString *owner = item.group.bundleIdentifier ?: item.backup.bundleIdentifier;
        if (![owner isEqualToString:bundleIdentifier]) continue;
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
        if ([cell respondsToSelector:@selector(refreshIcon)]) [(id)cell refreshIcon];
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    [self updateModeDocking];
}

#pragma mark Navigation

- (void)findBackupFiles
{
    [_searchController.searchBar resignFirstResponder];
    [self.navigationController pushViewController:[WQMBackupFileRecoveryViewController new] animated:YES];
}

- (void)createBackup
{
    [_searchController.searchBar resignFirstResponder];
    [_actions presentNewBackupPicker];
}

- (void)showBackupsForBundleIdentifier:(NSString *)bundleIdentifier
{
    [self loadViewIfNeeded];
    [self.navigationController popToRootViewControllerAnimated:NO];
    _pendingBundleIdentifier = bundleIdentifier.length ? [bundleIdentifier copy] : nil;
    if (_searchController.isActive) _searchController.active = NO;
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:NO];
    if (_hasLoaded) [self openPendingBundleIfNeeded];
}

/// Opens the app the Apps tab asked for once the backups are in. No backups for it
/// (the last one may just have been deleted): stay on the overview rather than an empty page.
- (void)openPendingBundleIfNeeded
{
    NSString *bundleIdentifier = _pendingBundleIdentifier;
    if (!bundleIdentifier.length) return;
    _pendingBundleIdentifier = nil;
    for (WQMBackupGroup *group in _groups) {
        if ([group.bundleIdentifier isEqualToString:bundleIdentifier]) {
            if (self.navigationController.topViewController == self) [self openGroup:group];
            return;
        }
    }
}

- (void)openGroup:(WQMBackupGroup *)group
{
    [_searchController.searchBar resignFirstResponder];
    WQMAppBackupsViewController *page = [[WQMAppBackupsViewController alloc] initWithBundleIdentifier:group.bundleIdentifier
                                                                                         displayName:group.displayName];
    [self.navigationController pushViewController:page animated:YES];
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX((NSInteger)_items.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_items.count) {
        WQMBackupEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty"] ?:
            [[WQMBackupEmptyCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        if (_backups.count) {
            [cell configureWithTitle:WQML(@"BACKUPS_NO_MATCH", @"没有符合搜索的备份")
                              detail:WQML(@"BACKUPS_ADJUST_SEARCH", @"换个 App 名称或 Bundle ID 试试。")
                              symbol:@"magnifyingglass"];
        } else {
            [cell configureWithTitle:WQML(@"BACKUPS_EMPTY_TITLE", @"还没有备份")
                              detail:WQML(@"BACKUPS_EMPTY_HINT", @"在“应用”页面选择一个 App 开始备份。")
                              symbol:@"externaldrive.badge.xmark"];
        }
        return cell;
    }
    WQMBackupsItem *item = _items[(NSUInteger)indexPath.row];
    switch (item.kind) {
        case WQMBackupsItemGroup: {
            WQMBackupGroupHeaderCell *cell = [tableView dequeueReusableCellWithIdentifier:@"group"] ?:
                [[WQMBackupGroupHeaderCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"group"];
            cell.edges = item.edges;
            [cell configureWithGroup:item.group];
            return cell;
        }
        case WQMBackupsItemVersion: {
            WQMBackupVersionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"version"] ?:
                [[WQMBackupVersionCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"version"];
            cell.edges = item.edges;
            cell.showsSeparator = NO;
            [cell configureWithBackup:item.backup];
            NSArray *check = _verification[item.backup.path ?: @""];
            [cell setVerifiedAt:[check.firstObject isKindOfClass:NSDate.class] ? check.firstObject : nil
                       failedAt:[check.lastObject isKindOfClass:NSDate.class] ? check.lastObject : nil];
            return cell;
        }
        case WQMBackupsItemMore: {
            WQMBackupMoreCell *cell = [tableView dequeueReusableCellWithIdentifier:@"more"] ?:
                [[WQMBackupMoreCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"more"];
            cell.edges = item.edges;
            [cell configureWithCount:item.group.backups.count];
            return cell;
        }
        case WQMBackupsItemHeading: {
            WQMBackupHeadingCell *cell = [tableView dequeueReusableCellWithIdentifier:@"heading"] ?:
                [[WQMBackupHeadingCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"heading"];
            [cell configureWithText:item.heading];
            return cell;
        }
        case WQMBackupsItemTimeline: {
            WQMBackupTimelineCell *cell = [tableView dequeueReusableCellWithIdentifier:@"timeline"] ?:
                [[WQMBackupTimelineCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"timeline"];
            cell.edges = item.edges;
            [cell configureWithBackup:item.backup timeOnly:item.timeOnly];
            return cell;
        }
        case WQMBackupsItemAnomaly: {
            WQMBackupAnomalyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"anomaly"] ?:
                [[WQMBackupAnomalyCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"anomaly"];
            cell.edges = item.edges;
            NSString *name = [item.anomaly[@"name"] isKindOfClass:NSString.class] ? item.anomaly[@"name"] : @"";
            NSString *reason = [item.anomaly[@"reason"] isKindOfClass:NSString.class] ? item.anomaly[@"reason"] : @"";
            [cell configureWithName:name reason:reason];
            return cell;
        }
    }
    return [UITableViewCell new];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row >= (NSInteger)_items.count) return;
    WQMBackupsItem *item = _items[(NSUInteger)indexPath.row];
    if (item.kind == WQMBackupsItemGroup) {
        [WQMAppIconService requestIconForBundleIdentifier:item.group.bundleIdentifier displayName:item.group.displayName];
    } else if (item.kind == WQMBackupsItemTimeline) {
        [WQMAppIconService requestIconForBundleIdentifier:item.backup.bundleIdentifier displayName:item.backup.displayName];
    }
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    return indexPath.row < (NSInteger)_items.count && _items[(NSUInteger)indexPath.row].kind != WQMBackupsItemHeading;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_items.count) return;
    WQMBackupsItem *item = _items[(NSUInteger)indexPath.row];
    switch (item.kind) {
        case WQMBackupsItemGroup:
        case WQMBackupsItemMore:
            [self openGroup:item.group];
            break;
        case WQMBackupsItemVersion:
        case WQMBackupsItemTimeline: {
            WQMBackupRecord *backup = item.backup;
            NSArray<WQMBackupRecord *> *versions = [_backups filteredArrayUsingPredicate:
                [NSPredicate predicateWithFormat:@"bundleIdentifier == %@", backup.bundleIdentifier]];
            [_actions presentActionsForBackup:backup versions:versions
                                   sourceView:tableView sourceRect:[tableView rectForRowAtIndexPath:indexPath]];
            break;
        }
        case WQMBackupsItemAnomaly:
            [self showAnomaly:item.anomaly];
            break;
        case WQMBackupsItemHeading:
            break;
    }
}

- (void)showAnomaly:(NSDictionary<NSString *, id> *)anomaly
{
    NSString *path = [anomaly[@"path"] isKindOfClass:NSString.class] ? anomaly[@"path"] : @"";
    NSString *name = [anomaly[@"name"] isKindOfClass:NSString.class] ? anomaly[@"name"] : @"";
    NSString *message = [NSString stringWithFormat:
                         WQML(@"BACKUP_ANOMALY_MESSAGE",
                              @"路径：%@\n\n原因：%@\n\n这份备份不会出现在恢复、导出和对比里。"),
                         path, anomaly[@"reason"] ?: @""];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:name.length ? name : WQML(@"BACKUP_ANOMALY_UNNAMED", @"未命名的备份目录")
                         message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"COPY_PATH", @"复制路径") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = path;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLOSE", @"关闭") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark Import and migration

- (void)receiveMigration
{
    [self presentMigrationReceiverWithCode:nil];
}

- (void)receiveMigrationWithCode:(NSString *)code
{
    [self presentMigrationReceiverWithCode:code];
}

- (void)presentMigrationReceiverWithCode:(NSString *)code
{
    [_searchController.searchBar resignFirstResponder];
    __weak typeof(self) weakSelf = self;
    void (^imported)(WQMMigrationReceiveViewController *, WQMBackupRecord *) =
        ^(WQMMigrationReceiveViewController *receiver, WQMBackupRecord *backup) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            UIViewController *preview = self.migrationPreviewProvider ? self.migrationPreviewProvider(backup) :
                [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:nil restore:nil];
            [receiver.navigationController pushViewController:preview animated:YES];
        };
    WQMMigrationReceiveViewController *receiver = code.length ?
        [[WQMMigrationReceiveViewController alloc] initWithImportedBackup:imported initialCode:code] :
        [[WQMMigrationReceiveViewController alloc] initWithImportedBackup:imported];
    [WQMBackupActionsPresenter presentMigrationScreen:receiver from:self];
}

- (void)importBackup
{
    UTType *type = [UTType typeWithIdentifier:[WQMBackupArchiveService backupContentTypeIdentifier]];
    if (!type) type = UTTypeFolder;
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[type] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)presentImportPicker
{
    [self loadViewIfNeeded];
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:NO completion:^{ [self importBackup]; }];
    } else {
        [self importBackup];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
 didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (!url) return;
    [self importBackupAtURL:url];
}

static void WQMRemoveSharedImportSource(NSURL *url)
{
    if (!url.isFileURL) return;
    NSString *temporaryRoot = NSTemporaryDirectory().stringByStandardizingPath;
    NSString *path = url.path.stringByStandardizingPath;
    if (![path hasPrefix:[temporaryRoot stringByAppendingString:@"/"]]) return;
    if (![url.lastPathComponent hasPrefix:@"WQMSharedImport-"]) return;
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
}

- (void)importBackupAtURL:(NSURL *)url
{
    if (!url.isFileURL || _importing) return;
    [self loadViewIfNeeded];
    _importing = YES;
    void (^startImport)(void) = ^{
        if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"IMPORT_PROGRESS_TITLE", @"正在导入")
                                                      status:WQML(@"IMPORT_VERIFYING", @"校验备份包…")
                                               cancelHandler:nil]) {
            self->_importing = NO;
            return;
        }
        WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
        [self->_archiveService importBackupAtURL:url completion:^(WQMBackupRecord *backup, NSError *error) {
            WQMRemoveSharedImportSource(url);
            self->_importing = NO;
            [banner hideWithCompletion:^{
                [self reloadBackups];
                if (!error && backup) {
                    [self->_actions presentImportNextStepsForBackup:backup];
                    return;
                }
                UIAlertController *result = [UIAlertController
                    alertControllerWithTitle:error
                        ? WQML(@"IMPORT_FAILED_TITLE", @"导入失败")
                        : WQML(@"IMPORT_COMPLETE_TITLE", @"导入完成")
                                     message:error ? error.localizedDescription
                                                   : [NSString stringWithFormat:@"%@ · %@",
                                                      backup.displayName, backup.scopeName]
                              preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                           style:UIAlertActionStyleDefault handler:nil]];
                [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
            }];
        }];
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:NO completion:startImport];
    } else {
        startImport();
    }
}

#pragma mark Interrupted restore

- (void)showRecoveryConfirmation
{
    NSString *summary = [WQMRestoreService activeRecoverySummary];
    if (!summary) return;
    _recoveryGate = [WQMConfirmationGate new];
    NSString *operation = [@"recover:" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (![_recoveryGate beginForOperation:operation]) return;

    UIAlertController *scope = [UIAlertController
        alertControllerWithTitle:WQML(@"RECOVERY_FOUND_TITLE", @"发现中断的恢复")
                         message:[NSString stringWithFormat:
                                  WQML(@"RECOVERY_FOUND_MESSAGE",
                                       @"%@ 上次恢复没有正常完成。\n\n"
                                        "可尝试用自动安全备份回滚目标数据。请先关闭目标 App。"),
                                  summary]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_LATER", @"稍后处理") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_recoveryGate cancel];
    }]];
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_CONTINUE", @"继续修复") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_recoveryGate acknowledgeScopeForOperation:operation]) return;
        [self showFinalRecoveryConfirmation:operation];
    }]];
    [self presentViewController:scope animated:YES completion:nil];
}

- (void)showFinalRecoveryConfirmation:(NSString *)operation
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"RECOVERY_FINAL_TITLE", @"最终确认：回滚中断恢复")
                         message:WQML(@"RECOVERY_FINAL_MESSAGE",
                                      @"第二次确认。执行后会再次清空目标目录，并从恢复前自动安全备份复制数据。")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_recoveryGate cancel];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_EXECUTE", @"执行回滚")
                                             style:UIAlertActionStyleDestructive
                                           handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_recoveryGate authorizeExecutionForOperation:operation]) return;
        [self runRecovery];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)runRecovery
{
    // When the system will not say whether the target runs, ask before starting.
    NSString *target = [WQMRestoreService activeRecoveryBundleIdentifier];
    __weak typeof(self) weakSelf = self;
    [WQMAppClosedPrompt confirmClosedForApps:target.length ? @{target: @""} : @{}
                                     proceed:^(NSSet<NSString *> *confirmedClosed) {
        [weakSelf runRecoveryWithTargetConfirmedClosed:confirmedClosed.count > 0];
    } cancel:nil];
}

- (void)runRecoveryWithTargetConfirmedClosed:(BOOL)targetConfirmedClosed
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"RECOVERY_PROGRESS_TITLE", @"正在修复")
                                                  status:WQML(@"PREPARING", @"准备中…")
                                           cancelHandler:nil]) return;
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    [WQMRestoreService recoverActiveRecoveryWithTargetConfirmedClosed:targetConfirmedClosed progress:^(NSString *status) {
        [banner updateStatus:status];
    } completion:^(BOOL success, NSString *message, NSError *error) {
        [banner hideWithCompletion:^{
            self->_recoveryPrompted = YES;
            [self reloadBackups];
            UIAlertController *result = [UIAlertController
                alertControllerWithTitle:success
                    ? WQML(@"RECOVERY_COMPLETE_TITLE", @"修复完成")
                    : WQML(@"RECOVERY_INCOMPLETE_TITLE", @"修复未完成")
                                 message:message ?: error.localizedDescription
                          preferredStyle:UIAlertControllerStyleAlert];
            [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                       style:UIAlertActionStyleDefault handler:nil]];
            [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
        }];
    }];
}

@end
