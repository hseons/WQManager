#import "WQMStorageChangesViewController.h"
#import "WQMDirectoryChangesViewController.h"
#import "WQMBackupQueueViewController.h"
#import "WQMBackupSelectionViewController.h"
#import "WQMFilesViewController.h"
#import "WQMExportCenterViewController.h"
#import "WQMFileAuditViewController.h"
#import "WQMGlobalFileSearchViewController.h"
#import "WQMContainersViewController.h"
#import "WQMAppsViewController.h"
#import "WQMAppModel.h"
#import "WQMAppScanner.h"
#import "WQMAccessViewController.h"
#import "WQMFilePreviewViewController.h"
#import "WQMAppCache.h"
#import "WQMScanHistory.h"
#import "WQMOperationStore.h"
#import "WQMDataRefresh.h"
#import "WQMNextSteps.h"
#import "WQMAppOverviewView.h"
#import "WQMCleanerViewController.h"
#import "WQMTrashViewController.h"
#import "WQMAppIconService.h"
#import "WQMAppActionsViewController.h"
#import "WQMSpaceLensViewController.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreService.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMRestoreConfirmationPresenter.h"
#import "WQMLoadController.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import "WQAccess.h"

static dispatch_queue_t WQMIndexSaveQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("mumu.wqmanager.index-save", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

typedef NS_ENUM(NSInteger, WQMAppSizeFilter) {
    WQMAppSizeFilterAll = 0,
    WQMAppSizeFilterLarge,
    WQMAppSizeFilterMedium,
    WQMAppSizeFilterSmall,
    WQMAppSizeFilterUnknown,
};

typedef NS_ENUM(NSInteger, WQMAppSourceFilter) {
    WQMAppSourceFilterAll = 0,
    WQMAppSourceFilterSystem,
    WQMAppSourceFilterThirdParty,
};

static const unsigned long long kWQMAppSizeThresholdLarge = 1024ULL * 1024 * 1024;   // 1 GB
static const unsigned long long kWQMAppSizeThresholdMedium = 100ULL * 1024 * 1024;   // 100 MB

static NSString * const kWQMAppSizeFilterKey = @"WQMAppSizeFilter";
static NSString * const kWQMAppSourceFilterKey = @"WQMAppSourceFilter";
static NSString * const kWQMAppSortOrderKey = @"WQMAppSortOrder";

static WQMAppSizeFilter WQMAppStoredSizeFilter(void)
{
    id value = [NSUserDefaults.standardUserDefaults objectForKey:kWQMAppSizeFilterKey];
    if (![value isKindOfClass:NSNumber.class]) return WQMAppSizeFilterAll;
    NSInteger raw = [value integerValue];
    if (raw < WQMAppSizeFilterAll || raw > WQMAppSizeFilterUnknown) return WQMAppSizeFilterAll;
    return (WQMAppSizeFilter)raw;
}

static void WQMAppStoreSizeFilter(WQMAppSizeFilter filter)
{
    [NSUserDefaults.standardUserDefaults setInteger:filter forKey:kWQMAppSizeFilterKey];
}

static WQMAppSourceFilter WQMAppStoredSourceFilter(void)
{
    id value = [NSUserDefaults.standardUserDefaults objectForKey:kWQMAppSourceFilterKey];
    if (![value isKindOfClass:NSNumber.class]) return WQMAppSourceFilterAll;
    NSInteger raw = [value integerValue];
    if (raw < WQMAppSourceFilterAll || raw > WQMAppSourceFilterThirdParty) return WQMAppSourceFilterAll;
    return (WQMAppSourceFilter)raw;
}

static void WQMAppStoreSourceFilter(WQMAppSourceFilter filter)
{
    [NSUserDefaults.standardUserDefaults setInteger:filter forKey:kWQMAppSourceFilterKey];
}

static WQMAppSortOrder WQMAppStoredSortOrder(void)
{
    id value = [NSUserDefaults.standardUserDefaults objectForKey:kWQMAppSortOrderKey];
    if (![value isKindOfClass:NSNumber.class]) return WQMAppSortOrderDefault;
    NSInteger raw = [value integerValue];
    if (raw < WQMAppSortOrderDefault || raw > WQMAppSortOrderSizeDescending) return WQMAppSortOrderDefault;
    return (WQMAppSortOrder)raw;
}

static void WQMAppStoreSortOrder(WQMAppSortOrder order)
{
    [NSUserDefaults.standardUserDefaults setInteger:order forKey:kWQMAppSortOrderKey];
}

static BOOL WQMAppModelIsSystem(WQMAppModel *app)
{
    return [app.bundleIdentifier hasPrefix:@"com.apple."];
}

static WQMAppSizeFilter WQMAppSizeFilterForModel(WQMAppModel *app)
{
    if (!app.sizeKnown) return WQMAppSizeFilterUnknown;
    if (app.dataSize >= kWQMAppSizeThresholdLarge) return WQMAppSizeFilterLarge;
    if (app.dataSize >= kWQMAppSizeThresholdMedium) return WQMAppSizeFilterMedium;
    return WQMAppSizeFilterSmall;
}

@interface WQMAppsSummaryView : UIView

@property (nonatomic, strong) UILabel *totalLabel;
@property (nonatomic, strong) UILabel *countLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UIButton *growthButton;
@property (nonatomic, assign, readonly, getter=isCardCollapsed) BOOL cardCollapsed;

- (void)setCardCollapsed:(BOOL)collapsed;
- (void)setGrowthApp:(nullable WQMAppModel *)app change:(long long)change comparable:(BOOL)comparable;
- (void)setApps:(NSArray<WQMAppModel *> *)apps
         status:(NSString *)status
       scanning:(BOOL)scanning
          stale:(BOOL)stale;

@end

@implementation WQMAppsSummaryView {
    WQMSoftSurfaceView *_card;
    UIStackView *_growthRow;
    BOOL _playedEntrance;
    BOOL _cardCollapsed;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _searchBar = [[UISearchBar alloc] init];
        _searchBar.searchBarStyle = UISearchBarStyleMinimal;
        _searchBar.placeholder = WQML(@"SEARCH_APPS", @"搜索 App");
        _searchBar.translatesAutoresizingMaskIntoConstraints = NO;
        _searchBar.searchTextField.backgroundColor = WQMTheme.surfaceColor;
        _searchBar.searchTextField.layer.cornerRadius = 17;
        _searchBar.searchTextField.layer.cornerCurve = kCACornerCurveContinuous;
        _searchBar.searchTextField.clipsToBounds = YES;

        _card = [[WQMSoftSurfaceView alloc] initWithElevated:YES];
        _card.translatesAutoresizingMaskIntoConstraints = NO;

        UILabel *caption = [UILabel new];
        caption.text = WQML(@"APP_TOTAL_COUNT", @"应用数量");
        caption.font = [WQMTheme sectionTitleFont];
        caption.textColor = WQMTheme.textSecondaryColor;

        _totalLabel = [UILabel new];
        _totalLabel.text = @"—";
        _totalLabel.font = [WQMTheme displayNumberFont];
        _totalLabel.textColor = WQMTheme.textPrimaryColor;
        _totalLabel.adjustsFontForContentSizeCategory = YES;

        _countLabel = [UILabel new];
        _countLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _countLabel.textColor = WQMTheme.textSecondaryColor;
        _countLabel.textAlignment = NSTextAlignmentRight;

        _statusLabel = [UILabel new];
        _statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _statusLabel.textColor = WQMTheme.textSecondaryColor;
        _statusLabel.numberOfLines = 2;

        UIView *rule = [UIView new];
        rule.backgroundColor = WQMTheme.separatorColor;
        rule.translatesAutoresizingMaskIntoConstraints = NO;

        UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[caption, _countLabel]];
        top.axis = UILayoutConstraintAxisHorizontal;
        top.alignment = UIStackViewAlignmentCenter;
        top.spacing = 12;

        UIView *growthRule = [UIView new];
        growthRule.backgroundColor = WQMTheme.separatorColor;

        UIButtonConfiguration *growth = [UIButtonConfiguration plainButtonConfiguration];
        growth.image = [UIImage systemImageNamed:@"chart.line.uptrend.xyaxis"];
        growth.imagePadding = 11;
        growth.titlePadding = 3;
        growth.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
        growth.contentInsets = NSDirectionalEdgeInsetsMake(5, 1, 3, 22);
        growth.preferredSymbolConfigurationForImage =
            [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleSubheadline];
        growth.baseForegroundColor = WQMTheme.highlightColor;
        _growthButton = [UIButton buttonWithConfiguration:growth primaryAction:nil];
        _growthButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        _growthButton.accessibilityIdentifier = @"apps.recent-growth";

        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = WQMTheme.textSecondaryColor;
        chevron.translatesAutoresizingMaskIntoConstraints = NO;
        chevron.isAccessibilityElement = NO;
        [_growthButton addSubview:chevron];

        _growthRow = [[UIStackView alloc] initWithArrangedSubviews:@[growthRule, _growthButton]];
        _growthRow.axis = UILayoutConstraintAxisVertical;
        _growthRow.spacing = 5;
        _growthRow.hidden = YES;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[top, _totalLabel, rule, _statusLabel, _growthRow]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentFill;
        stack.spacing = 9;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [stack setCustomSpacing:3 afterView:top];
        [stack setCustomSpacing:13 afterView:_totalLabel];
        [_card addSubview:stack];
        UIStackView *outer = [[UIStackView alloc] initWithArrangedSubviews:@[_searchBar, _card]];
        outer.axis = UILayoutConstraintAxisVertical;
        outer.spacing = 8;
        outer.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:outer];

        NSLayoutConstraint *headerFill = [outer.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-24];
        headerFill.priority = 999;
        NSLayoutConstraint *growthHeight = [_growthButton.heightAnchor constraintGreaterThanOrEqualToConstant:44];
        growthHeight.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_searchBar.heightAnchor constraintGreaterThanOrEqualToConstant:48],
            [_statusLabel.heightAnchor constraintGreaterThanOrEqualToConstant:34],
            [rule.heightAnchor constraintEqualToConstant:1],
            [growthRule.heightAnchor constraintEqualToConstant:1],
            growthHeight,
            [chevron.trailingAnchor constraintEqualToAnchor:_growthButton.trailingAnchor constant:-2],
            [chevron.centerYAnchor constraintEqualToAnchor:_growthButton.centerYAnchor],
            [stack.topAnchor constraintEqualToAnchor:_card.topAnchor constant:20],
            [stack.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:20],
            [stack.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-20],
            [stack.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-18],
            [outer.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [outer.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [outer.widthAnchor constraintLessThanOrEqualToConstant:760],
            headerFill,
            [outer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8],
        ]];
    }
    return self;
}

- (void)setGrowthApp:(WQMAppModel *)app change:(long long)change comparable:(BOOL)comparable
{
    NSString *title = WQML(@"APP_RECENT_GROWTH", @"最近变大");
    NSString *amount = app ? [@"+" stringByAppendingString:WQMFormatBytes((unsigned long long)change)] : nil;
    NSString *subtitle = app
        ? [NSString stringWithFormat:WQML(@"APP_RECENT_GROWTH_DETAIL", @"%@  %@ · 较上次扫描"),
           app.displayName, amount]
        : comparable ? WQML(@"APP_RECENT_GROWTH_NONE", @"可比较的 App 本次没有变大")
                     : WQML(@"SPACE_NEEDS_SAMPLES", @"等待两次可比较的扫描");
    UIButtonConfiguration *config = _growthButton.configuration;
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSForegroundColorAttributeName: WQMTheme.textPrimaryColor,
    }];
    NSMutableAttributedString *detail = [[NSMutableAttributedString alloc] initWithString:subtitle attributes:@{
        NSForegroundColorAttributeName: WQMTheme.textSecondaryColor,
    }];
    if (amount) {
        NSRange range = [subtitle rangeOfString:amount options:NSBackwardsSearch];
        if (range.location != NSNotFound) {
            [detail addAttribute:NSForegroundColorAttributeName value:WQMTheme.dangerColor range:range];
        }
    }
    config.attributedSubtitle = detail;
    config.titleTextAttributesTransformer = ^NSDictionary *(__unused NSDictionary *incoming) {
        return @{NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline],
                 NSForegroundColorAttributeName: WQMTheme.textPrimaryColor};
    };
    config.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        return attributes;
    };
    config.titleLineBreakMode = NSLineBreakByWordWrapping;
    config.subtitleLineBreakMode = NSLineBreakByWordWrapping;
    _growthButton.configuration = config;
    _growthButton.accessibilityLabel = title;
    _growthButton.accessibilityValue = subtitle;
    _growthButton.accessibilityHint = app ? WQML(@"DIR_TITLE", @"目录变化")
                                         : WQML(@"SPACE_CHANGES", @"空间变化");
    _growthRow.hidden = NO;
    [self setNeedsLayout];
}

- (void)setApps:(NSArray<WQMAppModel *> *)apps
         status:(NSString *)status
       scanning:(BOOL)scanning
          stale:(BOOL)stale
{
    unsigned long long total = 0;
    NSUInteger known = 0;
    for (WQMAppModel *app in apps) {
        if (!app.sizeKnown) continue;
        total += app.dataSize;
        known++;
    }
    NSString *sizeText = @"—";
    if (!scanning && known > 0) {
        NSString *knownSize = WQMFormatBytes(total);
        sizeText = known == apps.count
            ? knownSize
            : [NSString stringWithFormat:WQML(@"APP_TOTAL_PARTIAL_FORMAT", @"≥ %@"), knownSize];
    }
    [WQMTheme animateLabelChange:self.totalLabel update:^{
        self.totalLabel.text = scanning && apps.count == 0
            ? @"—"
            : [NSString stringWithFormat:@"%lu", (unsigned long)apps.count];
    }];
    [WQMTheme animateLabelChange:self.countLabel update:^{
        self.countLabel.text = scanning
            ? WQML(@"SCANNING", @"扫描中")
            : (known > 0 ? sizeText : WQML(@"APP_SIZE_UNKNOWN_SHORT", @"容量未知"));
    }];
    [WQMTheme animateLabelChange:self.statusLabel update:^{
        NSString *line = status ?: @"";
        if (stale && line.length) {
            line = [NSString stringWithFormat:WQML(@"APP_INDEX_STALE_HINT_FORMAT", @"%@ · 下拉可重试"), line];
        }
        self.statusLabel.text = line;
        // 索引过期要让用户一眼看到（warningColor 与次要文字同色，这里改用危险色）。
        self.statusLabel.textColor = stale ? WQMTheme.dangerColor : WQMTheme.textSecondaryColor;
    }];
    if (!_playedEntrance) {
        _playedEntrance = YES;
        [WQMTheme animateEntrance:_card delay:0.02];
    }
}

- (BOOL)isCardCollapsed
{
    return _cardCollapsed;
}

- (void)setCardCollapsed:(BOOL)collapsed
{
    if (_cardCollapsed == collapsed) return;
    _cardCollapsed = collapsed;
    // 收起时卡片留在层级里但不参与布局（UIStackView 会把 hidden 的 arrangedSubview 折叠），
    // 这样只留搜索框，过滤结果不会被「应用数量」卡片和键盘一起挤出视野。
    _card.hidden = collapsed;
    _card.accessibilityElementsHidden = collapsed;
    [self setNeedsLayout];
}

@end

@interface WQMAppCardCell : UITableViewCell

@property (nonatomic, strong) WQMSoftSurfaceView *cardView;
@property (nonatomic, strong) UIListContentView *listContentView;

- (void)configureWithApp:(WQMAppModel *)app;
- (void)configureEmptyScanning:(BOOL)scanning status:(NSString *)status;
- (void)configureEmptyFiltered;
- (void)playEntranceWithDelay:(NSTimeInterval)delay;

@end

@implementation WQMAppCardCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;
        self.contentView.clipsToBounds = NO;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _cardView = [[WQMSoftSurfaceView alloc] initWithElevated:NO];
        _cardView.layer.cornerRadius = 22;
        _cardView.translatesAutoresizingMaskIntoConstraints = NO;

        UIListContentConfiguration *configuration = [UIListContentConfiguration subtitleCellConfiguration];
        configuration.imageProperties.maximumSize = CGSizeMake(32, 32);
        configuration.imageProperties.cornerRadius = 10;
        configuration.imageProperties.reservedLayoutSize = CGSizeMake(32, 32);
        configuration.textProperties.numberOfLines = 2;
        configuration.textToSecondaryTextVerticalPadding = 2;
        _listContentView = [[UIListContentView alloc] initWithConfiguration:configuration];
        _listContentView.translatesAutoresizingMaskIntoConstraints = NO;
        _listContentView.directionalLayoutMargins = NSDirectionalEdgeInsetsZero;
        [_cardView addSubview:_listContentView];
        [self.contentView addSubview:_cardView];
        NSLayoutConstraint *cardFill = [_cardView.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor
                                                                             constant:-24];
        cardFill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_cardView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_cardView.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_cardView.widthAnchor constraintLessThanOrEqualToConstant:760],
            cardFill,
            [_cardView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_listContentView.topAnchor constraintEqualToAnchor:_cardView.topAnchor constant:8],
            [_listContentView.leadingAnchor constraintEqualToAnchor:_cardView.leadingAnchor constant:14],
            [_listContentView.trailingAnchor constraintEqualToAnchor:_cardView.trailingAnchor constant:-14],
            [_listContentView.bottomAnchor constraintEqualToAnchor:_cardView.bottomAnchor constant:-8],
            [_cardView.heightAnchor constraintGreaterThanOrEqualToConstant:64],
        ]];
    }
    return self;
}

- (void)configureWithApp:(WQMAppModel *)app
{
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.attributedText = nil;
    configuration.text = app.displayName ?: app.bundleIdentifier ?: WQML(@"UNKNOWN_APP", @"未知 App");
    configuration.secondaryText = [NSString stringWithFormat:@"%@  ·  %@",
                                   app.bundleIdentifier.length
                                       ? app.bundleIdentifier
                                       : WQML(@"NO_BUNDLE_ID", @"无 Bundle ID"),
                                   app.formattedSize];
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font =
        [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    configuration.secondaryTextProperties.lineBreakMode = NSLineBreakByTruncatingMiddle;
    configuration.image = [WQMAppIconService iconForBundleIdentifier:app.bundleIdentifier
                                                         displayName:app.displayName];
    self.listContentView.configuration = configuration;
    self.accessibilityIdentifier = [@"app." stringByAppendingString:app.bundleIdentifier ?: @"unknown"];
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", app.displayName, app.statusText];
}

- (void)refreshIconWithApp:(WQMAppModel *)app
{
    UIListContentConfiguration *configuration =
        (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.image = [WQMAppIconService iconForBundleIdentifier:app.bundleIdentifier
                                                         displayName:app.displayName];
    self.listContentView.configuration = configuration;
}

- (void)configureEmptyScanning:(BOOL)scanning status:(NSString *)status
{
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.attributedText = nil;
    configuration.text = scanning
        ? WQML(@"SCANNING_APPS", @"正在扫描")
        : WQML(@"NO_APPS_FOUND", @"未找到 App");
    configuration.secondaryText = status.length
        ? status
        : WQML(@"APPS_EMPTY_HINT", @"下拉刷新或检查 App Group");
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    configuration.image = scanning
        ? [UIImage imageNamed:@"Scan"]
        : [UIImage systemImageNamed:@"rectangle.dashed"];
    configuration.imageProperties.tintColor = WQMTheme.textSecondaryColor;
    self.listContentView.configuration = configuration;
    self.accessibilityIdentifier = scanning ? @"apps.loading" : @"apps.empty";
    self.accessibilityLabel = scanning
        ? WQML(@"SCANNING_APPS_A11Y", @"正在扫描应用")
        : WQML(@"NO_APPS_FOUND_A11Y", @"未找到应用");
}

- (void)configureEmptyFiltered
{
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.attributedText = nil;
    configuration.text = WQML(@"APP_NO_MATCH", @"没有符合筛选的 App");
    configuration.secondaryText = WQML(@"APP_ADJUST_FILTER", @"调整搜索或筛选条件");
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    configuration.image = [UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"];
    configuration.imageProperties.tintColor = WQMTheme.textSecondaryColor;
    self.listContentView.configuration = configuration;
    self.accessibilityIdentifier = @"apps.empty.filtered";
    self.accessibilityLabel = WQML(@"APP_NO_MATCH", @"没有符合筛选的 App");
}

- (void)playEntranceWithDelay:(NSTimeInterval)delay
{
    [WQMTheme animateEntrance:self.cardView delay:delay];
}
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    [WQMTheme animatePress:self.cardView pressed:highlighted];
}

@end

/// Tracks whether the index scan currently owns the global operation banner.
/// The scan keeps running when the user leaves the screen, so it gives the
/// banner back on the way out: the capsule must not hover over another tab and
/// the long-operation gate must not block a backup from a different screen.
/// Ownership lives in this object (not in the view controller) so a scan that
/// outlives the controller still releases the banner exactly once.
@interface WQMScanBannerLease : NSObject
@property (nonatomic, readwrite, getter=isActive) BOOL active;
- (void)end;
@end

@implementation WQMScanBannerLease

- (void)end
{
    if (!self.active) return;
    self.active = NO;
    [WQMLongOperationBanner.shared hide];
}

@end

@interface WQMAppsViewController () <UIAdaptivePresentationControllerDelegate>
@property (nonatomic, strong, nullable) UIVisualEffectView *sheetBlurView;
@end

@implementation WQMAppsViewController {
    NSArray<WQMAppModel *> *_apps;
    NSArray<WQMAppModel *> *_visibleApps;
    NSString *_query;
    NSString *_status;
    BOOL _statusStale;
    WQScanCancellation *_scanCancellation;
    WQMBackupQueueViewController *_batchController;
    NSUInteger _scanGeneration;
    BOOL _scanning;
    WQMRestoreConfirmationPresenter *_restorePresenter;
    WQMAppsSummaryView *_summaryView;
    WQMAppModel *_growthApp;
    NSUInteger _growthGeneration;
    NSMutableSet<NSString *> *_pendingRefreshBundles;
    BOOL _pendingRefreshAll;
    BOOL _refreshDeferredUntilScanFinishes;
    NSUInteger _refreshBatchGeneration;
    WQScanCancellation *_refreshCancellation;
    NSMutableSet<NSString *> *_animatedApps;
    NSDate *_cacheLoadedAt;
    BOOL _presentedFixtureActions;
    BOOL _pushedFixtureLens;
    BOOL _pendingDataReload;
    WQMScanBannerLease *_bannerLease;
    WQMAppSizeFilter _sizeFilter;
    WQMAppSourceFilter _sourceFilter;
    WQMAppSortOrder _sortOrder;
}

- (instancetype)init
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _sizeFilter = WQMAppStoredSizeFilter();
        _sourceFilter = WQMAppStoredSourceFilter();
        _sortOrder = WQMAppStoredSortOrder();
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"TAB_APPS", @"应用");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    [self updateFilterButtons];
    self.tableView.accessibilityIdentifier = @"apps.table";
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 68;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.contentInset = [WQMTheme tabContentInset];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    self.definesPresentationContext = YES;
    _animatedApps = [NSMutableSet new];

    _summaryView = [[WQMAppsSummaryView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 146)];
    _summaryView.searchBar.delegate = self;
    [_summaryView.growthButton addTarget:self action:@selector(openRecentGrowth)
                        forControlEvents:UIControlEventPrimaryActionTriggered];
    self.tableView.tableHeaderView = _summaryView;
    [_summaryView setApps:@[] status:WQML(@"PREPARING_SCAN", @"准备扫描") scanning:YES stale:NO];
    UITapGestureRecognizer *dismissTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard:)];
    dismissTap.cancelsTouchesInView = NO;
    dismissTap.delegate = self;
    [self.tableView addGestureRecognizer:dismissTap];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(appIconDidResolve:)
                                               name:WQMAppIconDidResolveNotification
                                             object:nil];
    // 从备份页恢复或回滚后，索引里的体积已经过期：标记一下，回到本页时重扫，
    // 免得用户看到恢复前的旧数字。
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];

    self.refreshControl = [UIRefreshControl new];
    [WQMTheme styleRefreshControl:self.refreshControl];
    [self.refreshControl addTarget:self action:@selector(refreshApps) forControlEvents:UIControlEventValueChanged];
    [self loadInitialIndex];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [WQMAppIconService cancelPendingRequests];
    [_bannerLease end];
    if (_scanning) [_scanCancellation cancel];
}

#if DEBUG
// The fixture scan runs on a timer; keeping the refresh spinner turning makes
// XCUITest wait for the app to go idle, so a UI test could never reach the tab
// bar while that scan is running. Production keeps the spinner.
static BOOL WQMUIHidesFixtureSpinner(void)
{
    return [NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue];
}
#else
static BOOL WQMUIHidesFixtureSpinner(void) { return NO; }
#endif

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (!_scanning && _cacheLoadedAt &&
        -[_cacheLoadedAt timeIntervalSinceNow] > 30 * 60) {
        [self scan];
    }
    // Coming back to a scan that ran while the tab was hidden: pick up the
    // status, the banner and the rows it produced instead of starting a
    // second one.
    if (_scanning) {
        [self restoreScanBanner];
        [self updateSummary];
        if (!self.refreshControl.isRefreshing && !WQMUIHidesFixtureSpinner()) [self.refreshControl beginRefreshing];
    }
    [self flushDeferredListUpdates];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (![self.presentedViewController isKindOfClass:WQMAppActionsViewController.class]) [self removeSheetBlur];
#if DEBUG
    if (!_presentedFixtureActions &&
        [NSProcessInfo.processInfo.environment[@"WQM_UI_ACTION_PANEL"] boolValue] &&
        _visibleApps.count) {
        _presentedFixtureActions = YES;
        [self presentActionsForApp:_visibleApps.firstObject];
    }
    [self presentFixtureLensIfNeeded];
#endif
}

- (void)presentFixtureLensIfNeeded
{
#if DEBUG
    if (_pushedFixtureLens) return;
    if (!_visibleApps.count) {
        // 扫描还没回来时先退让，扫描完成前会再次调用；这里再兜一次，避免时序卡住。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self presentFixtureLensIfNeeded]; });
        return;
    }
    NSString *feature = NSProcessInfo.processInfo.environment[@"WQM_UI_FEATURE"];
    if (![NSProcessInfo.processInfo.environment[@"WQM_UI_LENS"] boolValue] && !feature.length) return;
    _pushedFixtureLens = YES;
    WQMAppModel *app = _visibleApps.firstObject;
    NSString *wanted = NSProcessInfo.processInfo.environment[@"WQM_UI_LENS_APP"];
    if (wanted.length) {
        for (WQMAppModel *candidate in _visibleApps) {
            if ([candidate.bundleIdentifier isEqualToString:wanted]) { app = candidate; break; }
        }
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([@[@"sqlite", @"sqlitedb", @"plist", @"text", @"image"] containsObject:feature]) {
            NSDictionary *names = @{@"sqlite":@"inspection.sqlite", @"sqlitedb":@"inspection-database", @"plist":@"inspection.plist", @"text":@"large.txt", @"image":@"large.png"};
            NSString *path = [[app.containerPath stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:names[feature]];
            [self.navigationController pushViewController:[[WQMFilePreviewViewController alloc] initWithFilePath:path name:nil] animated:NO];
        }
        else if ([feature isEqual:@"diagnostics"]) [self.navigationController pushViewController:[[WQMAccessViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"history"]) [self showStorageChanges];
        else if ([feature isEqual:@"trend"]) [self.navigationController pushViewController:[[WQMStorageChangesViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"directory"]) [self.navigationController pushViewController:[[WQMDirectoryChangesViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"batch"]) [self showBackupQueue];
        else if ([feature isEqual:@"files"]) [self.navigationController pushViewController:[[WQMFilesViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"export"]) [self.navigationController pushViewController:[[WQMExportCenterViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"audit"]) [self showFileAudit];
        else if ([feature isEqual:@"search"]) [self showGlobalSearch];
        else if ([feature isEqual:@"containers"]) [self showContainers];
        else if ([feature isEqual:@"cleaner"]) [self.navigationController pushViewController:[[WQMCleanerViewController alloc] initWithApp:app] animated:NO];
        else if ([feature isEqual:@"trash"]) [self.navigationController pushViewController:[WQMTrashViewController new] animated:NO];
        else if ([feature isEqual:@"selection"]) [self.navigationController pushViewController:[[WQMBackupSelectionViewController alloc] initWithApp:app completion:^(WQMBackupScopeDescriptor *selection) {}] animated:NO];
        else if ([feature isEqual:@"backup"] || [feature isEqual:@"compare"]) {
            NSArray *records = [WQMBackupStore allBackups];
            WQMBackupRecord *first = records.firstObject, *second = nil;
            for (WQMBackupRecord *record in records) if (![record.path isEqual:first.path] && [record.bundleIdentifier isEqual:first.bundleIdentifier] && [record.requestedParts isEqual:first.requestedParts]) { second = record; break; }
            if (first) [self.navigationController pushViewController:second && [feature isEqual:@"compare"] ? [[WQMFilesViewController alloc] initComparingOlder:second newer:first] : [[WQMFilesViewController alloc] initWithBackup:first] animated:NO];
        } else [self showSpaceLensForApp:app];
    });
#endif
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [self dismissSearchKeyboard];
    [WQMAppIconService cancelPendingRequests];
    // Opening a detail page or another tab is not a reason to throw away a
    // read-only index refresh: it keeps running and the list fills in behind.
    // The banner is handed back so it neither hovers over another tab nor
    // blocks a backup from another screen; coming back re-takes it.
    [_bannerLease end];
}

- (void)restoreScanBanner
{
    if (!_scanning || _bannerLease.isActive) return;
    WQScanCancellation *cancellation = _scanCancellation;
    BOOL taken = [WQMLongOperationBanner tryStartOperationWithTitle:WQML(@"SCANNING_APPS", @"正在查找 App…")
                                                            status:[self taggedStatus:_status]
                                                     cancelHandler:^{ [cancellation cancel]; }];
    if (!taken) return;   // Another operation owns the banner; the summary still shows the scan.
    if (!_bannerLease) _bannerLease = [WQMScanBannerLease new];
    _bannerLease.active = YES;
}

- (void)dismissKeyboard:(__unused UITapGestureRecognizer *)gesture
{
    [self dismissSearchKeyboard];
}

- (void)dismissSearchKeyboard
{
    [self.view endEditing:YES];
    [_summaryView.searchBar resignFirstResponder];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch
{
    if (gestureRecognizer.view == self.tableView &&
        [touch.view isDescendantOfView:_summaryView.searchBar]) {
        return NO;
    }
    return YES;
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText
{
    [WQMAppIconService cancelPendingRequests];
    _query = [searchText stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [self rebuildVisibleApps];
    // 输入过滤时保留已播过入场动画的 key，避免每敲一个字整列表重播。
    _pendingDataReload = NO;
    [self.tableView reloadData];
    [self updateSummaryCardForSearchStateScrollToTop:NO];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar
{
    [self dismissSearchKeyboard];
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar
{
    [searchBar setShowsCancelButton:YES animated:YES];
    [self updateSummaryCardForSearchStateScrollToTop:YES];
}

- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar
{
    [searchBar setShowsCancelButton:NO animated:NO];
    [self updateSummaryCardForSearchStateScrollToTop:NO];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar
{
    [WQMAppIconService cancelPendingRequests];
    searchBar.text = @"";
    _query = nil;
    [self rebuildVisibleApps];
    [self dismissSearchKeyboard];
    _pendingDataReload = NO;
    [self.tableView reloadData];
    [self updateSummaryCardForSearchStateScrollToTop:NO];
}

// 搜索态把「应用数量 / 最近变大」卡片收起，只留搜索框。
// 原因：首页的搜索框和卡片共用 tableHeaderView，卡片有 150pt 以上高度，
// 键盘弹出后卡片仍占满可视区，过滤结果会被挤到键盘下方看不见。
- (void)updateSummaryCardForSearchStateScrollToTop:(BOOL)scrollToTop
{
    BOOL searching = _summaryView.searchBar.isFirstResponder || _query.length > 0;
    BOOL changed = _summaryView.isCardCollapsed != searching;
    [_summaryView setCardCollapsed:searching];
    if (!changed) return;
    [self relayoutSummaryHeader];
    if (!scrollToTop) return;
    // 收起后表头变矮，把列表拉回顶部让搜索框和结果一起进入视野；
    // 等这一轮布局落地再滚动，避免和键盘弹出时的自动滚动打架。
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self_ = weakSelf;
        if (!self_) return;
        [self_.tableView layoutIfNeeded];
        CGFloat top = -self_.tableView.adjustedContentInset.top;
        if (self_.tableView.contentOffset.y > top + 1) {
            [self_.tableView setContentOffset:CGPointMake(0, top) animated:YES];
        }
    });
}

- (void)relayoutSummaryHeader
{
    UIView *header = self.tableView.tableHeaderView;
    if (!header) return;
    CGSize fitting = [_summaryView systemLayoutSizeFittingSize:
                      CGSizeMake(self.tableView.bounds.size.width, UILayoutFittingCompressedSize.height)
                                        withHorizontalFittingPriority:UILayoutPriorityRequired
                                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGRect frame = header.frame;
    frame.size.width = self.tableView.bounds.size.width;
    frame.size.height = fitting.height;
    header.frame = frame;
    // 重新赋值才会让 UITableView 采用新的表头高度。
    self.tableView.tableHeaderView = header;
}

- (void)refreshApps
{
    if (_scanning) {
        // A pull while the index scan runs must not invalidate the caches that
        // scan is walking; keep the spinner showing the scan that exists.
        if (!self.refreshControl.isRefreshing && !WQMUIHidesFixtureSpinner()) [self.refreshControl beginRefreshing];
        return;
    }
    [WQMAppIconService clearCache];
    wq_enumerate_invalidate();
    wq_display_names_reset_miss();
    [self scan];
}

- (void)loadInitialIndex
{
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FIXTURES"] boolValue]) {
        [self scan];
        return;
    }
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_FORCE_SCAN"] boolValue]) {
        [self scan];
        return;
    }
#endif
    WQMAppCacheSnapshot *cache = [WQMAppCache load];
    if (cache.apps.count) {
        _apps = cache.apps;
        _cacheLoadedAt = cache.updatedAt;
        _scanning = NO;
        _status = [self cacheStatusForDate:cache.updatedAt];
        if (cache.limitedCount > 0) {
            _status = [NSString stringWithFormat:
                       WQML(@"APP_INDEX_LIMITED_SUFFIX", @"%@ · %lu 个受限"),
                       _status, (unsigned long)cache.limitedCount];
        }
        _statusStale = NO;
        [self rebuildVisibleApps];
        [self updateSummary];
        [self updateRecentGrowthForApps:_apps];
        [self.tableView reloadData];

        NSTimeInterval age = -[cache.updatedAt timeIntervalSinceNow];
        if (age < 30 * 60) return;
        [self scan];
        return;
    }
    [self scan];
}

- (NSString *)cacheStatusForDate:(NSDate *)date
{
    NSTimeInterval age = MAX(0, -[date timeIntervalSinceNow]);
    NSString *relative;
    if (age < 60) relative = WQML(@"TIME_JUST_NOW", @"刚刚");
    else if (age < 3600) relative = [NSString stringWithFormat:
                                     WQML(@"TIME_MINUTES_AGO", @"%ld 分钟前"), (long)(age / 60)];
    else if (age < 86400) relative = [NSString stringWithFormat:
                                      WQML(@"TIME_HOURS_AGO", @"%ld 小时前"), (long)(age / 3600)];
    else relative = [NSString stringWithFormat:
                     WQML(@"TIME_DAYS_AGO", @"%ld 天前"), (long)(age / 86400)];
    return [NSString stringWithFormat:WQML(@"APP_INDEX_UPDATED", @"App 索引 · %@更新"), relative];
}

- (void)scan
{
    if (_scanning) { [self.refreshControl endRefreshing]; return; }
    WQScanCancellation *gateCancellation = [WQScanCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"SCANNING_APPS", @"正在查找 App…") status:nil cancelHandler:^{ [gateCancellation cancel]; }]) { [self.refreshControl endRefreshing]; return; }
    WQMScanBannerLease *lease = [WQMScanBannerLease new];
    lease.active = YES;
    _bannerLease = lease;
    [_scanCancellation cancel];
    WQScanCancellation *cancellation = gateCancellation;
    NSArray *previousApps = _apps;
    _scanCancellation = cancellation;
    NSUInteger generation = ++_scanGeneration;
    _scanning = YES;
    [WQMAppIconService cancelPendingRequests];
    _status = _apps.count
        ? WQML(@"APP_INDEX_REFRESHING", @"正在后台更新 App 索引…")
        : WQML(@"SCANNING_APPS", @"正在查找 App…");
    _statusStale = NO;
    [_animatedApps removeAllObjects];
    [_summaryView setApps:_apps status:[self taggedStatus:_status] scanning:YES stale:NO];
    if (!WQMUIHidesFixtureSpinner()) [self.refreshControl beginRefreshing];
    if (!_apps.count) [self.tableView reloadData];

    WQMAppScanner *scanner = [WQMAppScanner new];
    __weak typeof(self) weakSelf = self;
    [scanner scanWithCancellation:cancellation progress:^(NSString *status) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration || cancellation.isCancelled) return;
        self->_status = status;
        self->_statusStale = NO;
        [self updateSummary];
        if (self->_bannerLease.isActive) [WQMLongOperationBanner.shared updateStatus:status];
    } partial:^(NSArray<WQMAppModel *> *apps) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration || cancellation.cancelled) return;
        self->_apps = apps;
        [self rebuildVisibleApps]; [self updateSummary]; [self reloadAppListForDataChange];
    } completion:^(WQMAppScanResult *result) {
        [lease end];
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_scanGeneration) return;
        if (self->_bannerLease == lease) self->_bannerLease = nil;
        if (result.cancelled) self->_apps = previousApps;
        self->_scanning = NO;
        self->_scanCancellation = nil;
        if (result.apps.count && !result.cancelled) {
            self->_apps = result.apps;
            self->_status = result.status;
            self->_statusStale = NO;
            self->_cacheLoadedAt = NSDate.date;
            [self->_animatedApps removeAllObjects];
            dispatch_async(WQMIndexSaveQueue(), ^{ [WQMAppCache saveResult:result]; });
            [self updateRecentGrowthForApps:result.apps];
        } else if (self->_apps.count) {
            self->_status = result.cancelled
                ? WQML(@"APP_INDEX_UPDATE_CANCELLED", @"更新已取消，继续显示缓存索引")
                : WQML(@"APP_INDEX_REFRESH_FAILED", @"刷新失败，继续显示上次索引");
            self->_statusStale = YES;
        } else {
            self->_apps = @[];
            self->_status = result.status;
            self->_statusStale = NO;
        }
        [self rebuildVisibleApps];
        [self updateSummary];
        [self.refreshControl endRefreshing];
        [self reloadAppListForDataChange];
        if (self->_refreshDeferredUntilScanFinishes) [self flushPendingAppRefresh];
#if DEBUG
        if (!self->_presentedFixtureActions &&
            [NSProcessInfo.processInfo.environment[@"WQM_UI_ACTION_PANEL"] boolValue] &&
            self->_visibleApps.count) {
            self->_presentedFixtureActions = YES;
            WQMAppModel *fixture = self->_visibleApps.firstObject;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self presentActionsForApp:fixture];
            });
        }
        [self presentFixtureLensIfNeeded];
#endif
    }];
}

- (void)operationStoreDidChange:(NSNotification *)notification
{
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record]
        : [WQMDataRefreshPlan planForRecord:nil];
    // 备份、导入、导出不改变容器占用，列表不用动。
    if (!(plan.scope & WQMDataRefreshScopeAppData)) return;
    [self scheduleAppRefreshWithPlan:plan];
}

// 清理、恢复、删除、还原往往连着来（清理一次会为每个 App 各写一条记录），
// 合并成一批，只对受影响的 App 各刷一次，不重扫整台设备。
- (void)scheduleAppRefreshWithPlan:(WQMDataRefreshPlan *)plan
{
    if (!_pendingRefreshBundles) _pendingRefreshBundles = [NSMutableSet new];
    if (plan.requiresFullReload || plan.bundleIdentifiers.count == 0) {
        _pendingRefreshAll = YES;
    } else {
        [_pendingRefreshBundles addObjectsFromArray:plan.bundleIdentifiers];
    }
    NSUInteger generation = ++_refreshBatchGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_refreshBatchGeneration) return;
        [self flushPendingAppRefresh];
    });
}

- (void)flushPendingAppRefresh
{
    if (!_pendingRefreshAll && !_pendingRefreshBundles.count) return;
    if (_scanning) {
        // 全量扫描正在进行，等它结束再补，避免两个遍历同时压磁盘。
        _refreshDeferredUntilScanFinishes = YES;
        return;
    }
    _refreshDeferredUntilScanFinishes = NO;
    BOOL all = _pendingRefreshAll;
    NSSet<NSString *> *identifiers = _pendingRefreshBundles ? [_pendingRefreshBundles copy] : [NSSet set];
    [_pendingRefreshBundles removeAllObjects];
    _pendingRefreshAll = NO;

    if (all) { [self scan]; return; }

    NSMutableArray<WQMAppModel *> *targets = [NSMutableArray new];
    for (WQMAppModel *app in _apps) {
        if (!app.bundleIdentifier.length) continue;
        if ([identifiers containsObject:app.bundleIdentifier]) [targets addObject:app];
    }
    if (!targets.count) return;
    [self refreshAppsInPlace:targets];
}

// 逐个刷新：一次只重算一个容器，滚动和交互不会被一轮全量扫描卡住。
- (void)refreshAppsInPlace:(NSArray<WQMAppModel *> *)apps
{
    [_refreshCancellation cancel];
    WQScanCancellation *cancellation = [WQScanCancellation new];
    _refreshCancellation = cancellation;
    [self refreshAppsInPlace:apps index:0 cancellation:cancellation changed:NO];
}

- (void)refreshAppsInPlace:(NSArray<WQMAppModel *> *)apps
                     index:(NSUInteger)index
              cancellation:(WQScanCancellation *)cancellation
                   changed:(BOOL)changed
{
    if (index >= apps.count || cancellation.isCancelled) {
        if (changed) {
            _cacheLoadedAt = NSDate.date;
            [self updateSummary];
            [self updateRecentGrowthForApps:_apps];
            [self saveIndexWithoutHistory];
        }
        return;
    }
    WQMAppModel *app = apps[index];
    __weak typeof(self) weakSelf = self;
    [[WQMAppScanner new] refreshApp:app cancellation:cancellation completion:^(WQMAppModel *updated) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || cancellation.isCancelled) return;
        BOOL didChange = NO;
        if (updated) {
            NSMutableArray<WQMAppModel *> *list = [self->_apps mutableCopy];
            NSUInteger position = [list indexOfObjectPassingTest:
                ^BOOL(WQMAppModel *item, NSUInteger __unused idx, BOOL *__unused stop) {
                    return [item.containerPath isEqualToString:app.containerPath];
                }];
            if (position != NSNotFound) {
                list[position] = updated;
                self->_apps = list;
                didChange = YES;
            }
        }
        if (didChange) {
            [self rebuildVisibleApps];
            [self updateSummary];
            [self reloadAppListForDataChange];
        }
        [self refreshAppsInPlace:apps
                           index:index + 1
                    cancellation:cancellation
                         changed:(changed || didChange)];
    }];
}

- (void)saveIndexWithoutHistory
{
    WQMAppScanResult *result = [WQMAppScanResult new];
    result.apps = _apps;
    result.status = _status;
    for (WQMAppModel *item in _apps) {
        if (!item.sizeKnown || !item.identityKnown || !item.accessAvailable) result.limitedCount++;
    }
    dispatch_async(WQMIndexSaveQueue(), ^{ [WQMAppCache saveResult:result recordHistory:NO]; });
}

// 「当前情况」的点按：每一行都落到已有的那一屏，并带上这个 App 的上下文。
- (void)handleOverviewRoute:(WQMAppPanelRoute)route forApp:(WQMAppModel *)app
{
    if (!app) return;
    switch (route) {
        case WQMAppPanelRouteSpace:
            [self showSpaceLensForApp:app];
            break;
        case WQMAppPanelRouteGrowth:
            [self.navigationController pushViewController:
                [[WQMDirectoryChangesViewController alloc] initWithApp:app] animated:YES];
            break;
        case WQMAppPanelRouteCache:
            [self.navigationController pushViewController:
                [[WQMSpaceLensViewController alloc] initWithCacheForApp:app] animated:YES];
            break;
        case WQMAppPanelRouteTrash:
            [self.navigationController pushViewController:[WQMTrashViewController new] animated:YES];
            break;
        case WQMAppPanelRouteBackups: {
            UITabBarController *tabs = self.tabBarController;
            if (!tabs || tabs.viewControllers.count < 2) break;
            tabs.selectedIndex = 1;
            UINavigationController *navigation = (UINavigationController *)tabs.viewControllers[1];
            UIViewController *root = navigation.viewControllers.firstObject;
            // 备份页的这个入口用 performSelector 调用：它由备份页自己提供，
            // 应用页不因此多依赖一个控制器头文件。
            SEL focus = NSSelectorFromString(@"showBackupsForBundleIdentifier:");
            if (root && [root respondsToSelector:focus]) {
                IMP imp = [root methodForSelector:focus];
                ((void (*)(id, SEL, NSString *))imp)(root, focus, app.bundleIdentifier);
            }
            break;
        }
    }
}

- (void)appIconDidResolve:(NSNotification *)notification
{
    NSString *bundleIdentifier = notification.userInfo[WQMAppIconBundleIdentifierKey];
    if (!bundleIdentifier.length) return;
    NSUInteger index = [_visibleApps indexOfObjectPassingTest:
        ^BOOL(WQMAppModel *app, NSUInteger __unused idx, BOOL *__unused stop) {
            return [app.bundleIdentifier isEqualToString:bundleIdentifier];
        }];
    if (index == NSNotFound || index >= (NSUInteger)[self.tableView numberOfRowsInSection:0]) return;
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
    WQMAppCardCell *cell = (WQMAppCardCell *)[self.tableView cellForRowAtIndexPath:indexPath];
    if (cell) [cell refreshIconWithApp:_visibleApps[index]];
}

- (void)reloadAppListForDataChange
{
    if (!self.view.window ||
        self.tableView.isTracking || self.tableView.isDragging || self.tableView.isDecelerating) {
        _pendingDataReload = YES;
        return;
    }
    [self.tableView reloadData];
}

- (void)flushDeferredListUpdates
{
    if (_pendingDataReload) {
        _pendingDataReload = NO;
        [self.tableView reloadData];
    }
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate
{
    if (!decelerate) [self flushDeferredListUpdates];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView
{
    [self flushDeferredListUpdates];
}

- (void)updateSummary
{
    [_summaryView setApps:_apps status:[self taggedStatus:_status]
                  scanning:_scanning stale:_statusStale];
}

- (void)updateRecentGrowthForApps:(NSArray<WQMAppModel *> *)apps
{
    NSUInteger generation = ++_growthGeneration;
    __weak typeof(self) weakSelf = self;
    // The serial queue orders this read after the completed scan has saved its history.
    dispatch_async(WQMIndexSaveQueue(), ^{
        WQMAppModel *largest = nil;
        long long highest = 0;
        BOOL comparable = NO;
        for (WQMAppModel *app in apps) {
            NSNumber *change = [WQMScanHistory changeForApp:app];
            comparable = comparable || change != nil;
            if (change.longLongValue > highest) {
                highest = change.longLongValue;
                largest = app;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_growthGeneration) return;
            self->_growthApp = largest;
            [self->_summaryView setGrowthApp:largest change:highest comparable:comparable];
            [self.view setNeedsLayout];
        });
    });
}

- (void)openRecentGrowth
{
    if (_growthApp) {
        WQMDirectoryChangesViewController *detail = [[WQMDirectoryChangesViewController alloc] initWithApp:_growthApp];
        [self.navigationController pushViewController:detail animated:YES];
    } else {
        [self showStorageChanges];
    }
}

/// UI tests need to see whether a scan was restarted or simply kept running.
/// Off unless the test asks for it, and it never leaves DEBUG builds.
- (NSString *)taggedStatus:(NSString *)status
{
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_SCAN_TAG"] boolValue]) {
        return [NSString stringWithFormat:@"%@ · 第%lu次扫描",
                status, (unsigned long)_scanGeneration];
    }
#endif
    return status;
}

- (void)updateFilterButtons
{
    NSString *sizeTitle = _sizeFilter == WQMAppSizeFilterAll ? WQML(@"APP_FILTER_SIZE", @"大小")
        : _sizeFilter == WQMAppSizeFilterLarge ? WQML(@"APP_SIZE_LARGE", @"大型")
        : _sizeFilter == WQMAppSizeFilterMedium ? WQML(@"APP_SIZE_MEDIUM", @"中型")
        : _sizeFilter == WQMAppSizeFilterSmall ? WQML(@"APP_SIZE_SMALL", @"小型")
        : WQML(@"APP_SIZE_UNKNOWN", @"未知");
    UIMenu *sizeMenu = [UIMenu menuWithChildren:@[
        [self appSizeAction:WQMAppSizeFilterAll title:WQML(@"APP_FILTER_ALL", @"全部") symbol:@"circle.grid.2x2"],
        [self appSizeAction:WQMAppSizeFilterLarge title:WQML(@"APP_SIZE_LARGE", @"大型") symbol:@"arrow.up.circle"],
        [self appSizeAction:WQMAppSizeFilterMedium title:WQML(@"APP_SIZE_MEDIUM", @"中型") symbol:@"circle"],
        [self appSizeAction:WQMAppSizeFilterSmall title:WQML(@"APP_SIZE_SMALL", @"小型") symbol:@"arrow.down.circle"],
        [self appSizeAction:WQMAppSizeFilterUnknown title:WQML(@"APP_SIZE_UNKNOWN", @"未知") symbol:@"questionmark.circle"],
    ]];

    NSString *sourceTitle = _sourceFilter == WQMAppSourceFilterAll ? WQML(@"APP_FILTER_SOURCE", @"来源")
        : _sourceFilter == WQMAppSourceFilterSystem ? WQML(@"APP_SOURCE_SYSTEM", @"系统")
        : WQML(@"APP_SOURCE_THIRD_PARTY", @"第三方");
    UIMenu *sourceMenu = [UIMenu menuWithChildren:@[
        [self appSourceAction:WQMAppSourceFilterAll title:WQML(@"APP_FILTER_ALL", @"全部") symbol:@"tray.full"],
        [self appSourceAction:WQMAppSourceFilterSystem title:WQML(@"APP_SOURCE_SYSTEM", @"系统") symbol:@"apple.logo"],
        [self appSourceAction:WQMAppSourceFilterThirdParty title:WQML(@"APP_SOURCE_THIRD_PARTY", @"第三方") symbol:@"square.grid.2x2"],
    ]];

    NSString *sortTitle = _sortOrder == WQMAppSortOrderName ? WQML(@"APP_SORT_NAME", @"名称")
        : _sortOrder == WQMAppSortOrderSizeDescending ? WQML(@"APP_SORT_SIZE", @"大小")
        : WQML(@"APP_SORT", @"排序");
    UIMenu *sortMenu = [UIMenu menuWithChildren:@[
        [self appSortAction:WQMAppSortOrderDefault title:WQML(@"APP_SORT_DEFAULT", @"扫描顺序") symbol:@"arrow.clockwise"],
        [self appSortAction:WQMAppSortOrderName title:WQML(@"APP_SORT_NAME", @"名称") symbol:@"textformat.abc"],
        [self appSortAction:WQMAppSortOrderSizeDescending title:WQML(@"APP_SORT_SIZE", @"大小") symbol:@"internaldrive"],
    ]];

    UIButton *sizeButton = [self menuBarButtonWithTitle:sizeTitle
                                                   menu:sizeMenu
                                             identifier:@"apps.filter.size"
                                                  label:WQML(@"APP_FILTER_SIZE", @"大小")];
    UIButton *sourceButton = [self menuBarButtonWithTitle:sourceTitle
                                                     menu:sourceMenu
                                               identifier:@"apps.filter.source"
                                                    label:WQML(@"APP_FILTER_SOURCE", @"来源")];
    UIButton *sortButton = [self menuBarButtonWithTitle:sortTitle
                                                   menu:sortMenu
                                             identifier:@"apps.sort"
                                                  label:WQML(@"APP_SORT", @"排序")];

    UIStackView *group = [[UIStackView alloc] initWithArrangedSubviews:@[sizeButton, sourceButton, sortButton]];
    group.axis = UILayoutConstraintAxisHorizontal;
    group.alignment = UIStackViewAlignmentCenter;
    group.spacing = 14;
    self.navigationItem.rightBarButtonItems = @[[[UIBarButtonItem alloc] initWithCustomView:group]];
    __weak typeof(self) weakSelf = self;
    UIMenu *tools = [UIMenu menuWithChildren:@[
        [UIAction actionWithTitle:WQML(@"SPACE_CHANGES", @"空间变化") image:[UIImage systemImageNamed:@"chart.line.uptrend.xyaxis"] identifier:nil handler:^(UIAction *action) { [weakSelf showStorageChanges]; }],
        [UIAction actionWithTitle:WQML(@"BATCH_BACKUP", @"批量备份") image:[UIImage systemImageNamed:@"square.stack.3d.up"] identifier:nil handler:^(UIAction *action) { [weakSelf showBackupQueue]; }],
        [UIAction actionWithTitle:WQML(@"AUDIT_TOOL_TITLE", @"大文件与重复文件") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction *action) { [weakSelf showFileAudit]; }],
        [UIAction actionWithTitle:WQML(@"GLOBAL_SEARCH_TITLE", @"全局文件搜索") image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil handler:^(UIAction *action) { [weakSelf showGlobalSearch]; }],
        [UIAction actionWithTitle:WQML(@"CONTAINERS_TITLE", @"共享容器") image:[UIImage systemImageNamed:@"box.truck.badge.clock"] identifier:nil handler:^(UIAction *action) { [weakSelf showContainers]; }],
    ]];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:tools];
    self.navigationItem.leftBarButtonItem.accessibilityLabel = WQML(@"APP_TOOLS", @"应用工具");
}

/// Compact bar button for the filter and sort menus: text only at 12 pt, because
/// three of them share the navigation bar. The title carries the current value.
- (UIButton *)menuBarButtonWithTitle:(NSString *)title
                                menu:(UIMenu *)menu
                          identifier:(NSString *)identifier
                               label:(NSString *)label
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    UIFont *base = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    button.titleLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:base];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.menu = menu;
    button.showsMenuAsPrimaryAction = YES;
    button.accessibilityIdentifier = identifier;
    button.accessibilityLabel = label;
    button.accessibilityValue = title;
    return button;
}

- (UIAction *)appSizeAction:(WQMAppSizeFilter)filter title:(NSString *)title symbol:(NSString *)symbol
{
    __weak typeof(self) weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:symbol]
                                      identifier:nil handler:^(__unused UIAction *action) {
        __strong typeof(self) self = weakSelf;
        if (!self) return;
        self->_sizeFilter = filter;
        WQMAppStoreSizeFilter(filter);
        [self updateFilterButtons];
        [self rebuildVisibleApps];
        [self.tableView reloadData];
    }];
    action.state = filter == _sizeFilter ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

- (UIAction *)appSourceAction:(WQMAppSourceFilter)filter title:(NSString *)title symbol:(NSString *)symbol
{
    __weak typeof(self) weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:symbol]
                                      identifier:nil handler:^(__unused UIAction *action) {
        __strong typeof(self) self = weakSelf;
        if (!self) return;
        self->_sourceFilter = filter;
        WQMAppStoreSourceFilter(filter);
        [self updateFilterButtons];
        [self rebuildVisibleApps];
        [self.tableView reloadData];
    }];
    action.state = filter == _sourceFilter ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

- (UIAction *)appSortAction:(WQMAppSortOrder)order title:(NSString *)title symbol:(NSString *)symbol
{
    __weak typeof(self) weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:symbol]
                                      identifier:nil handler:^(__unused UIAction *action) {
        __strong typeof(self) self = weakSelf;
        if (!self) return;
        self->_sortOrder = order;
        WQMAppStoreSortOrder(order);
        [self updateFilterButtons];
        [self rebuildVisibleApps];
        [self.tableView reloadData];
    }];
    action.state = order == _sortOrder ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGSize fitting = [_summaryView systemLayoutSizeFittingSize:
                      CGSizeMake(self.tableView.bounds.size.width, UILayoutFittingCompressedSize.height)
                                        withHorizontalFittingPriority:UILayoutPriorityRequired
                                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(self.tableView.tableHeaderView.frame.size.height - fitting.height) > 0.5) {
        [self relayoutSummaryHeader];
    }
}

- (void)rebuildVisibleApps
{
    BOOL hasQuery = _query.length > 0;
    BOOL hasSizeFilter = _sizeFilter != WQMAppSizeFilterAll;
    BOOL hasSourceFilter = _sourceFilter != WQMAppSourceFilterAll;
    NSArray<WQMAppModel *> *visible = _apps;
    if (hasQuery || hasSizeFilter || hasSourceFilter) {
        visible = [_apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
            ^BOOL(WQMAppModel *app, NSDictionary *__unused bindings) {
                if (hasQuery) {
                    NSString *query = self->_query;
                    BOOL matches = [app.displayName localizedCaseInsensitiveContainsString:query] ||
                                   [app.bundleIdentifier localizedCaseInsensitiveContainsString:query] ||
                                   [app.searchInitials containsString:query.lowercaseString];
                    if (!matches) return NO;
                }
                if (hasSizeFilter && WQMAppSizeFilterForModel(app) != self->_sizeFilter) return NO;
                if (hasSourceFilter) {
                    BOOL isSystem = WQMAppModelIsSystem(app);
                    if (self->_sourceFilter == WQMAppSourceFilterSystem) {
                        if (!isSystem) return NO;
                    } else if (app.bundleIdentifier.length == 0 || isSystem) {
                        return NO;
                    }
                }
                return YES;
            }]];
    }
    _visibleApps = [WQMAppModel apps:visible sortedByOrder:_sortOrder];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (!_visibleApps.count) return 1;
    return _visibleApps.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    BOOL filtering = _query.length || _sizeFilter != WQMAppSizeFilterAll || _sourceFilter != WQMAppSourceFilterAll;
    if (filtering && _apps.count) {
        return [NSString stringWithFormat:WQML(@"APP_SEARCH_COUNT", @"%lu / %lu 个 App"),
                (unsigned long)_visibleApps.count, (unsigned long)_apps.count];
    }
    return WQML(@"APP_LIST", @"应用列表");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMAppCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"];
    if (!cell) {
        cell = [[WQMAppCardCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"app"];
    }

    if (!_visibleApps.count) {
        if (_apps.count) [cell configureEmptyFiltered];
        else [cell configureEmptyScanning:_scanning status:_status];
        return cell;
    }

    if (indexPath.row < 0 || indexPath.row >= (NSInteger)_visibleApps.count) return cell;
    WQMAppModel *app = _visibleApps[(NSUInteger)indexPath.row];
    [cell configureWithApp:app];
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (![cell isKindOfClass:WQMAppCardCell.class] || indexPath.row >= (NSInteger)_visibleApps.count ||
        !_animatedApps) return;
    WQMAppModel *app = _visibleApps[(NSUInteger)indexPath.row];
    [WQMAppIconService requestIconForBundleIdentifier:app.bundleIdentifier
                                          displayName:app.displayName];
    NSString *key = app.bundleIdentifier.length ? app.bundleIdentifier : app.containerPath;
    if ([_animatedApps containsObject:key]) return;
    [_animatedApps addObject:key];
    if (self.tableView.isTracking || self.tableView.isDragging || self.tableView.isDecelerating ||
        indexPath.row >= 8) {
        return;
    }
    NSTimeInterval delay = MIN(indexPath.row, 6) * 0.025;
    [(WQMAppCardCell *)cell playEntranceWithDelay:delay];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_visibleApps.count) return;
    [self dismissSearchKeyboard];
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    WQMAppModel *app = _visibleApps[(NSUInteger)indexPath.row];
    [self presentActionsForApp:app];
}

- (void)presentActionsForApp:(WQMAppModel *)app
{
    [self dismissSearchKeyboard];
    [self installSheetBlur];
    WQMAppActionsViewController *actions = [[WQMAppActionsViewController alloc] initWithApp:app];
    __weak typeof(self) weakSelf = self;
    actions.dismissalHandler = ^{ [weakSelf removeSheetBlur]; };
    actions.overviewHandler = ^(NSInteger route) {
        [self handleOverviewRoute:(WQMAppPanelRoute)route forApp:app];
    };
    actions.actionHandler = ^(WQMAppAction action) {
        if (action == WQMAppActionDiagnose) {
            [self.navigationController pushViewController:[[WQMAccessViewController alloc] initWithApp:app] animated:YES]; return;
        }
        if (action == WQMAppActionRefresh) { [self refreshApp:app]; return; }
        if (action == WQMAppActionCopyBundleID) {
            if (!app.bundleIdentifier.length) return;
            UIPasteboard.generalPasteboard.string = app.bundleIdentifier;
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            return;
        }
        if (action == WQMAppActionRestore) {
            [self openRestoreWorkbenchForApp:app];
            return;
        }
        if (action == WQMAppActionInspectSpace) {
            [self showSpaceLensForApp:app];
            return;
        }
        if (action == WQMAppActionFindFiles) {
            [self.navigationController pushViewController:[[WQMFilesViewController alloc] initWithApp:app] animated:YES];
            return;
        }
        if (action == WQMAppActionExportCenter) {
            [self.navigationController pushViewController:[[WQMExportCenterViewController alloc] initWithApp:app] animated:YES];
            return;
        }
        if (action == WQMAppActionCustomBackup) {
            __weak typeof(self) weakSelf = self;
            WQMBackupSelectionViewController *picker = [[WQMBackupSelectionViewController alloc] initWithApp:app completion:^(WQMBackupScopeDescriptor *selection) {
                [weakSelf confirmBackupForApp:app scope:selection];
            }];
            [self.navigationController pushViewController:picker animated:YES];
            return;
        }
        WQMBackupScope scope = action == WQMAppActionFullBackup
            ? WQMBackupScopeFull : WQMBackupScopeQuick;
        WQMBackupScopeDescriptor *descriptor = [WQMBackupScopeDescriptor descriptorForScope:scope];
        if (descriptor) [self confirmBackupForApp:app scope:descriptor];
    };
    [self presentViewController:actions animated:YES completion:^{
        actions.presentationController.delegate = self;
    }];
}

- (void)refreshApp:(WQMAppModel *)app
{
    WQScanCancellation *cancellation = [WQScanCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"APP_REFRESH_ONE", @"刷新这个 App") status:app.displayName cancelHandler:^{ [cancellation cancel]; }]) return;
    [[WQMAppScanner new] refreshApp:app cancellation:cancellation completion:^(WQMAppModel *updated) {
        [WQMLongOperationBanner.shared hide];
        if (!updated) return;
        NSMutableArray *apps = [self->_apps mutableCopy];
        NSUInteger index = [apps indexOfObjectPassingTest:^BOOL(WQMAppModel *item, NSUInteger idx, BOOL *stop) { return [item.containerPath isEqual:app.containerPath]; }];
        if (index == NSNotFound) return;
        apps[index] = updated; self->_apps = apps;
        [self rebuildVisibleApps]; [self updateSummary]; [self reloadAppListForDataChange];
        WQMAppScanResult *result = [WQMAppScanResult new]; result.apps = apps;
        for (WQMAppModel *item in apps) if (!item.sizeKnown || !item.identityKnown || !item.accessAvailable) result.limitedCount++;
        dispatch_async(WQMIndexSaveQueue(), ^{ [WQMAppCache saveResult:result recordHistory:NO]; });
    }];
}

- (void)showStorageChanges
{
    [self.navigationController pushViewController:[[WQMStorageChangesViewController alloc] initWithApps:_apps] animated:YES];
}

- (void)showBackupQueue
{
    if (!_batchController) _batchController = [[WQMBackupQueueViewController alloc] initWithApps:_apps];
    else [_batchController updateApps:_apps];
    [self.navigationController pushViewController:_batchController animated:YES];
}

- (void)showFileAudit
{
    [self.navigationController pushViewController:[[WQMFileAuditViewController alloc] initWithApps:_apps] animated:YES];
}

- (void)showGlobalSearch
{
    [self.navigationController pushViewController:[[WQMGlobalFileSearchViewController alloc] initWithApps:_apps] animated:YES];
}

- (void)showContainers
{
    [self.navigationController pushViewController:[[WQMContainersViewController alloc] init] animated:YES];
}

- (void)showSpaceLensForApp:(WQMAppModel *)app
{
    if (!app.containerPath.length) return;
    WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc] initWithApp:app];
    if (self.navigationController) {
        [self.navigationController pushViewController:lens animated:YES];
        return;
    }
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:lens];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)installSheetBlur
{
    if (self.sheetBlurView) return;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    blur.userInteractionEnabled = NO;
    blur.accessibilityIdentifier = @"apps.sheet-blur";
    blur.alpha = 0;
    UIView *host = self.navigationController.view ?: self.view;
    [host addSubview:blur];
    [NSLayoutConstraint activateConstraints:@[
        [blur.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [blur.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [blur.topAnchor constraintEqualToAnchor:host.topAnchor],
        [blur.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
    ]];
    self.sheetBlurView = blur;
    [UIView animateWithDuration:0.28 animations:^{ blur.alpha = 0.55; }];
}

- (void)removeSheetBlur
{
    UIVisualEffectView *blur = self.sheetBlurView;
    if (!blur) return;
    self.sheetBlurView = nil;
    [UIView animateWithDuration:0.22 animations:^{ blur.alpha = 0; } completion:^(__unused BOOL finished) {
        [blur removeFromSuperview];
    }];
}

- (void)presentationControllerDidDismiss:(__unused UIPresentationController *)presentationController
{
    [self removeSheetBlur];
}

- (UIViewController *)restorePreviewForImportedBackup:(WQMBackupRecord *)backup
{
    [self loadViewIfNeeded];
    WQMAppModel *target = nil;
    for (WQMAppModel *app in _apps) {
        if (![app.bundleIdentifier isEqualToString:backup.bundleIdentifier] || !app.identityKnown || !app.accessAvailable) continue;
        if (target && ![target.containerPath isEqualToString:app.containerPath]) {
            target = nil;
            break;
        }
        target = app;
    }
    if (!target) return [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:nil restore:nil];
    WQMAppModel *snapshot = [target snapshotCopy];
    __weak typeof(self) weakSelf = self;
    return [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:snapshot
        restore:^(WQMBackupRecord *selected) {
            [weakSelf beginRestoreConfirmationForBackup:selected app:snapshot];
        }];
}

- (void)openRestoreWorkbenchForApp:(WQMAppModel *)app
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"RESTORE_LOADING_TITLE", @"正在读取备份")
                                                     status:nil cancelHandler:nil]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMBackupRecord *> *matching = [[WQMBackupStore allBackups]
            filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
            ^BOOL(WQMBackupRecord *backup, NSDictionary *__unused bindings) {
                return [backup.bundleIdentifier isEqualToString:app.bundleIdentifier];
            }]];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                if (self.navigationController.topViewController != self || !self.viewIfLoaded.window) return;
                __weak typeof(self) weakSelf = self;
                WQMRestoreWorkbenchViewController *workbench = [[WQMRestoreWorkbenchViewController alloc]
                    initWithBackups:matching targetApp:app restore:^(WQMBackupRecord *backup) {
                    [weakSelf beginRestoreConfirmationForBackup:backup app:app];
                }];
                [self.navigationController pushViewController:workbench animated:YES];
            }];
        });
    });
}

- (void)beginRestoreConfirmationForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app
{
    // 确认流程与备份页共用同一个 presenter，避免两个入口的文案和顺序漂移。
    _restorePresenter = [[WQMRestoreConfirmationPresenter alloc]
        initWithNavigationController:self.navigationController];
    __weak typeof(self) weakSelf = self;
    [_restorePresenter beginForBackup:backup app:app completion:^(BOOL restored) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !restored) return;
        // 只有这个 App 的容器变了，不重扫整台设备。
        [self refreshAppsInPlace:@[app]];
    }];
}

- (void)confirmBackupForApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope
{
    NSString *message = [NSString stringWithFormat:
                         WQML(@"BACKUP_CONFIRM_MESSAGE",
                              @"%@\n\n%@\n目录：%@\n\n备份期间请保持目标 App 关闭。"
                               "这不是文件系统快照，运行中的数据可能导致备份失败。"),
                         scope.title, scope.detail,
                         [scope.relativePaths componentsJoinedByString:@", "]];
    message = [message stringByAppendingString:WQMLoadProfileConfirmationLine()];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_CONFIRM_TITLE", @"开始备份？")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_START", @"开始备份")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [self startBackupForApp:app scope:scope];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)startBackupForApp:(WQMAppModel *)app scope:(WQMBackupScopeDescriptor *)scope
{
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_PROGRESS_TITLE", @"正在备份")
                                                  status:WQML(@"PREPARING", @"准备中…")
                                           cancelHandler:nil]) return;
    [UIApplication sharedApplication].idleTimerDisabled = YES;

    WQMBackupService *service = [WQMBackupService new];
    __weak typeof(self) weakSelf = self;
    [service backupApp:app selection:scope reason:@"" progress:^(NSString *status) {
        [banner updateStatus:status];
    } completion:^(WQMBackupRecord *backup, NSError *error) {
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [banner hideWithCompletion:^{
            if (error != nil) {
                UIAlertController *failure = [UIAlertController
                    alertControllerWithTitle:WQML(@"BACKUP_FAILED_TITLE", @"备份失败")
                                     message:error.localizedDescription
                              preferredStyle:UIAlertControllerStyleAlert];
                [failure addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                            style:UIAlertActionStyleDefault handler:nil]];
                [failure addAction:[UIAlertAction actionWithTitle:WQML(@"ACCESS_TITLE", @"访问能力")
                                                          style:UIAlertActionStyleDefault
                                                        handler:^(__unused UIAlertAction *action) {
                    [self.navigationController pushViewController:
                        [[WQMAccessViewController alloc] initWithApp:app] animated:YES];
                }]];
                [WQMAlertPresenter presentViewController:failure animated:YES completion:nil];
                return;
            }
            // 备份成功后最自然的下一步就是看这份备份；导出放在次要位置，
            // 不让用户在一堆按钮里重新找入口。
            __weak typeof(weakSelf) self = weakSelf;
            UIAlertController *result = [WQMNextSteps
                alertWithTitle:WQML(@"BACKUP_COMPLETE_TITLE", @"备份完成")
                      message:[NSString stringWithFormat:WQML(@"BACKUP_COMPLETE_MESSAGE",
                                                             @"%@ · %@\n%@"),
                               backup.displayName, backup.scopeName, WQMFormatBytes(backup.totalBytes)]
                 primaryTitle:WQML(@"VIEW_THIS_BACKUP", @"查看这份备份")
               primaryHandler:^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self) return;
                [self.navigationController pushViewController:
                    [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup
                                                                     targetApp:app
                                                                       restore:^(WQMBackupRecord *selected) {
                        [self beginRestoreConfirmationForBackup:selected app:app];
                    }] animated:YES];
            }
               secondaryTitle:WQML(@"EXPORT_CENTER_TITLE", @"导出")
             secondaryHandler:^{
                [WQMNextSteps exportBackup:backup from:self sourceView:nil];
            }];
            [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
        }];
    }];
}

@end

