#import "WQMStorageChangesViewController.h"
#import "WQMDirectoryChangesViewController.h"
#import "WQMBackupQueueViewController.h"
#import "WQMBackupSelectionViewController.h"
#import "WQMFilesViewController.h"
#import "WQMExportCenterViewController.h"
#import "WQMFileAuditViewController.h"
#import "WQMGlobalFileSearchViewController.h"
#import "WQMContainersViewController.h"
#import "WQMToolsViewController.h"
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
#import "WQMDeviceStorage.h"
#import "WQMSegmentBarView.h"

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
    if (raw < WQMAppSortOrderDefault || raw > WQMAppSortOrderSizeAscending) return WQMAppSortOrderDefault;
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

static const CGFloat kWQMFilterTouchHeight = 44;

static UIColor *WQMFilterTint(void)
{
    return UIColor.systemBlueColor;
}

/// Sort orders come in pairs: choosing the chosen one again flips its direction.
static NSString *WQMAppSortDirectionText(WQMAppSortOrder order)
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
static NSString *WQMAppSortSummary(WQMAppSortOrder order)
{
    NSString *kind = (order == WQMAppSortOrderName || order == WQMAppSortOrderNameDescending)
        ? WQML(@"APP_SORT_NAME", @"名称")
        : (order == WQMAppSortOrderSizeDescending || order == WQMAppSortOrderSizeAscending)
        ? WQML(@"APP_SORT_SIZE", @"占用大小")
        : WQML(@"APP_SORT_DEFAULT", @"扫描顺序");
    NSString *direction = WQMAppSortDirectionText(order);
    return direction ? [NSString stringWithFormat:@"%@ · %@", kind, direction] : kind;
}

/// A black capsule above the list for one active filter; tapping it clears
/// that filter. Drawn about 34 pt tall, it answers touches over 44 pt.
@interface WQMAppsFilterToken : UIButton
+ (instancetype)tokenWithTitle:(NSString *)title showsCross:(BOOL)showsCross;
@end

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

/// Hairline around cards.
static UIColor *WQMAppsHairlineColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:1 alpha:0.12]
            : [UIColor colorWithWhite:0 alpha:0.08];
    }];
}

/// The soft grey of the list rows and of the small parts inside the storage card.
static UIColor *WQMAppsSoftColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.086 green:0.086 blue:0.094 alpha:1]
            : [UIColor colorWithRed:0.957 green:0.957 blue:0.965 alpha:1];
    }];
}

static UIFont *WQMAppsFont(CGFloat size, UIFontWeight weight, UIFontTextStyle style, CGFloat maximum)
{
    return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:[UIFont systemFontOfSize:size weight:weight]
                                                       maximumPointSize:maximum];
}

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

/// What a row is known by, across reloads.
static NSString *WQMAppsRowKey(WQMAppModel *app)
{
    return app.bundleIdentifier.length ? app.bundleIdentifier : (app.containerPath ?: @"");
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

/// A tappable card in the Tools row.
@interface WQMAppsTile : UIControl
/// The figure or headline, e.g. "+104.86 MB" or "185 份备份".
@property (nonatomic, strong, readonly) UILabel *titleLabel;
/// What it is, e.g. "空间变化 · 微信最多".
@property (nonatomic, strong, readonly) UILabel *detailLabel;
- (instancetype)initWithSymbol:(NSString *)symbol tinted:(BOOL)tinted;
- (void)updateFonts;
@end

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
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                          withHandler:^(WQMAppsTile *tile, __unused UITraitCollection *previous) { [tile updateColors]; }];
        [self updateColors];
    }
    return self;
}

- (void)updateFonts
{
    _titleLabel.font = WQMMotionTabularFont(WQMAppsFont(14, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24));
    _detailLabel.font = WQMAppsFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
}

- (void)updateColors
{
    UITraitCollection *traits = self.traitCollection;
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    self.layer.borderColor = [WQMAppsHairlineColor() resolvedColorWithTraitCollection:traits].CGColor;
    if (!_tinted) {
        self.backgroundColor = UIColor.systemBackgroundColor;
        _disc.backgroundColor = WQMAppsSoftColor();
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

/// Everything above the list: the App data card, the Tools row and the list's
/// own header (title, sort, legend, active filters).
@interface WQMAppsSummaryView : UIView

@property (nonatomic, strong, readonly) UIButton *rescanButton;
@property (nonatomic, strong, readonly) UIButton *batchButton;
/// The small round button after the two chips: opens the page of every tool.
@property (nonatomic, strong, readonly) UIButton *allToolsButton;
/// The Storage changes chip.
@property (nonatomic, strong, readonly) WQMAppsTile *changesTile;
@property (nonatomic, strong, readonly) WQMAppsTile *backupTile;
/// "⇅ 占用大小": opens the sort menu.
@property (nonatomic, strong, readonly) UIButton *sortButton;

- (void)setStorage:(WQMStorageSplit)split
         fractions:(NSArray<NSNumber *> *)fractions
            status:(nullable NSString *)status
          scanning:(BOOL)scanning
             stale:(BOOL)stale;
/// All measured app data and how many apps it covers, for the top card.
- (void)setAppData:(unsigned long long)total appCount:(NSUInteger)count;
/// The Storage changes card. `delta` is the change of all measured app data
/// since the last comparable scan, nil when there is nothing to compare with;
/// `samples` are the recent totals, oldest first; `grownApp` is the app that
/// grew most, if any did.
- (void)setChange:(nullable NSNumber *)delta
          samples:(NSArray<NSNumber *> *)samples
         grownApp:(nullable NSString *)grownApp;
/// The latest backup, or nil when there is none.
- (void)setLatestBackup:(nullable WQMBackupRecord *)backup count:(NSUInteger)count;
- (void)setListTitle:(NSString *)title sortSummary:(nullable NSString *)sortSummary;
- (void)setLegendShowsGrowth:(BOOL)growth limited:(BOOL)limited;
- (void)setFilterTokens:(NSArray<UIButton *> *)tokens;
/// Stacks the Tools chips and the list header at accessibility text sizes.
- (void)updateForContentSize;
/// While a scan runs the rescan arrow turns and a glint crosses the storage
/// bar. Off, the button shows the system spinner instead.
@property (nonatomic, assign) BOOL continuousScanMotion;
/// The first appearance: the cards rise in one after another, the figures
/// count up and the bars grow. Does nothing the second time.
- (void)playEntrance;
/// While searching only the list header stays: the storage card and the tool
/// chips step aside so the results are not pushed under the keyboard.
@property (nonatomic, assign, readonly, getter=isCardCollapsed) BOOL cardCollapsed;
- (void)setCardCollapsed:(BOOL)collapsed;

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
    _captionLabel.font = WQMAppsFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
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
    _statusLabel.font = WQMAppsFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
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
    UIButtonConfiguration *round = primary ? [UIButtonConfiguration glassButtonConfiguration]
                                           : [UIButtonConfiguration plainButtonConfiguration];
    round.image = [UIImage systemImageNamed:symbol];
    round.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
    round.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    round.contentInsets = NSDirectionalEdgeInsetsZero;
    round.baseForegroundColor = UIColor.labelColor;
    if (!primary) round.background.backgroundColor = WQMAppsSoftColor();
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
            WQMMotionTabularFont(WQMAppsFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56)),
            WQMAppsFont(24, UIFontWeightSemibold, UIFontTextStyleTitle2, 40));
    } else {
        _usedLabel.attributedText = [[NSAttributedString alloc] initWithString:@"—" attributes:@{
            NSFontAttributeName: WQMAppsFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56),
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
    all.background.backgroundColor = WQMAppsSoftColor();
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
    label.font = WQMAppsFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34);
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
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.locale = NSLocale.currentLocale;
        [formatter setLocalizedDateFormatFromTemplate:@"MMMd"];
        detail = [NSString stringWithFormat:WQML(@"BACKUP_CHIP_LATEST", @"最近 %@"),
                  [formatter stringFromDate:backup.createdAt]];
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
        attributes[NSFontAttributeName] = WQMAppsFont(14, UIFontWeightMedium, UIFontTextStyleSubheadline, 26);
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
    UIFont *mark = WQMAppsFont(12, UIFontWeightHeavy, UIFontTextStyleCaption1, 22);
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
    _captionLabel.font = WQMAppsFont(14, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
    _statusLabel.font = WQMAppsFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
    _listTitleLabel.font = WQMAppsFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34);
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

/// One app per row, each on its own soft grey card: the icon on a white disc,
/// name and bundle identifier, a status mark (↑ grew, ! limited) and the size
/// in a white capsule, with the growth under it. Also draws the empty states.
@interface WQMAppRowCell : UITableViewCell

/// Runs when the user taps Clear Filters in the no-match state.
@property (nonatomic, copy, nullable) dispatch_block_t clearFiltersHandler;

/// `growth` is the size gained since the last comparable scan; 0 hides it.
- (void)configureWithApp:(WQMAppModel *)app growth:(long long)growth;
- (void)refreshIconWithApp:(WQMAppModel *)app;
- (void)configureEmptyScanning:(BOOL)scanning status:(NSString *)status;
/// The no-match state. canClearFilters shows a Clear Filters button: only when
/// the size or source filter is on, since clearing does not touch the search.
- (void)configureEmptyFilteredCanClearFilters:(BOOL)canClearFilters;
- (void)playEntranceWithDelay:(NSTimeInterval)delay;

/// What the row shows, for the list to compare before and after a reload.
/// `appKey` is nil in the empty states.
@property (nonatomic, copy, readonly, nullable) NSString *appKey;
@property (nonatomic, readonly) unsigned long long shownBytes;
@property (nonatomic, readonly) BOOL showsSize;
@property (nonatomic, readonly) BOOL showsGrowth;
/// The row is already in its new place: it starts `offset` points away and slides home.
- (void)slideFromOffset:(CGFloat)offset delay:(NSTimeInterval)delay;
/// A row that was not there before the reload fades in.
- (void)playAppearWithDelay:(NSTimeInterval)delay;
/// The size counts from `bytes` to what the row now shows and its capsule
/// flashes; a growth mark that is new fades in.
- (void)countSizeFromBytes:(unsigned long long)bytes growthWasShown:(BOOL)growthWasShown;

@end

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
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _card = [UIView new];
        _card.backgroundColor = WQMAppsSoftColor();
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
    _nameLabel.font = WQMAppsFont(16, UIFontWeightSemibold, UIFontTextStyleBody, 40);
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
    _icon.image = [WQMAppIconService iconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    _nameLabel.text = app.displayName ?: app.bundleIdentifier ?: WQML(@"UNKNOWN_APP", @"未知 App");
    _detailLabel.text = app.bundleIdentifier.length ? app.bundleIdentifier : WQML(@"NO_BUNDLE_ID", @"无 Bundle ID");
    _detailLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular] maximumPointSize:22];
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    _detailLabel.numberOfLines = large ? 0 : 1;
    _detailLabel.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;

    BOOL limited = !app.accessAvailable;
    NSString *growthText = growth > 0 ? [@"+" stringByAppendingString:WQMFormatBytes((unsigned long long)growth)] : nil;
    _markLabel.font = WQMAppsFont(14, UIFontWeightHeavy, UIFontTextStyleSubheadline, 26);
    _markLabel.text = limited ? @"!" : growthText ? @"↑" : @"";
    _markLabel.textColor = limited ? UIColor.systemOrangeColor : UIColor.systemRedColor;
    _markLabel.hidden = _markLabel.text.length == 0;

    _sizeLabel.font = WQMMotionTabularFont(WQMAppsFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26));
    _sizeLabel.text = app.formattedSize;
    _sizeLabel.textColor = app.sizeKnown ? UIColor.labelColor : UIColor.secondaryLabelColor;
    _growthLabel.font = WQMAppsFont(10.5, UIFontWeightSemibold, UIFontTextStyleCaption2, 20);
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
    _icon.image = [WQMAppIconService iconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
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

@interface WQMAppsViewController () <UIAdaptivePresentationControllerDelegate, UISearchResultsUpdating>
@property (nonatomic, strong, nullable) UIVisualEffectView *sheetBlurView;
@end

static BOOL WQMUIHidesFixtureSpinner(void);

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
    /// Search lives behind the magnifier in the navigation bar.
    UISearchController *_searchController;
    /// Change of all measured app data since the last comparable scan; nil when there is none.
    NSNumber *_appDataDelta;
    /// Totals of all measured app data over the recent scans, oldest first.
    NSArray<NSNumber *> *_totalSamples;
    /// How many backups there are, for Batch backup on the tools page.
    NSUInteger _backupCount;
    BOOL _storageKnown;
    unsigned long long _storageTotal;
    unsigned long long _storageAvailable;
    UIBarButtonItem *_toolsItem;
    WQMAppModel *_growthApp;
    long long _growthAmount;
    /// Bundle identifier → bytes gained since the last comparable scan (> 0 only).
    NSDictionary<NSString *, NSNumber *> *_growthByApp;
    NSUInteger _growthGeneration;
    NSMutableSet<NSString *> *_pendingRefreshBundles;
    BOOL _pendingRefreshAll;
    BOOL _refreshDeferredUntilScanFinishes;
    NSUInteger _refreshBatchGeneration;
    WQScanCancellation *_refreshCancellation;
    NSMutableSet<NSString *> *_animatedApps;
    /// When the screen first came on: rows wait for the cards above them to start.
    CFTimeInterval _entranceStart;
    BOOL _didEnter;
    NSDate *_cacheLoadedAt;
    BOOL _presentedFixtureActions;
    BOOL _pushedFixtureLens;
    BOOL _pendingDataReload;
    WQMScanBannerLease *_bannerLease;
    WQMAppSizeFilter _sizeFilter;
    WQMAppSourceFilter _sourceFilter;
    WQMAppSortOrder _sortOrder;
    UIBarButtonItem *_filterItem;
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
    [self installNavigationBar];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.accessibilityIdentifier = @"apps.table";
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(4, 0, 24, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    self.definesPresentationContext = YES;
    _animatedApps = [NSMutableSet new];

    _summaryView = [[WQMAppsSummaryView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 146)];
    [_summaryView.rescanButton addTarget:self action:@selector(refreshApps) forControlEvents:UIControlEventPrimaryActionTriggered];
    [_summaryView.batchButton addTarget:self action:@selector(showBackupQueue) forControlEvents:UIControlEventPrimaryActionTriggered];
    [_summaryView.changesTile addTarget:self action:@selector(showStorageChanges) forControlEvents:UIControlEventTouchUpInside];
    [_summaryView.allToolsButton addTarget:self action:@selector(showAllTools) forControlEvents:UIControlEventPrimaryActionTriggered];
    [_summaryView.backupTile addTarget:self action:@selector(showBackupsTab) forControlEvents:UIControlEventTouchUpInside];
    // Endless animations keep XCUITest waiting for the app to settle; fixtures get the plain spinner.
    _summaryView.continuousScanMotion = !WQMUIHidesFixtureSpinner();
    self.tableView.tableHeaderView = _summaryView;
    [self updateFilterControls];
    [self updateListTitle];
    // The header is sized by hand in viewDidLayoutSubviews; its filter tokens
    // need rebuilding at a new text size.
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class]
                       withTarget:self
                           action:@selector(contentSizeDidChange)];
    [_summaryView setStorage:(WQMStorageSplit){0} fractions:@[] status:WQML(@"PREPARING_SCAN", @"准备扫描")
                    scanning:YES stale:NO];
    [self refreshDeviceStorage];
    [self refreshBackupSummary];
    UITapGestureRecognizer *dismissTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard:)];
    dismissTap.cancelsTouchesInView = NO;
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
    [self refreshDeviceStorage];
    [self refreshBackupSummary];
    [self flushDeferredListUpdates];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_didEnter) return;
    _didEnter = YES;
    _entranceStart = CACurrentMediaTime();
    [_summaryView playEntrance];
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
        else if ([feature isEqual:@"tools"]) [self showAllTools];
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
    [_searchController.searchBar resignFirstResponder];
}

#pragma mark - Search

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
    NSString *query = [searchController.searchBar.text stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ((query.length ? query : nil) == _query || [query isEqualToString:_query]) {
        // Called with the same text when the search opens or closes: only the card changes.
        [self updateSummaryCardForSearchStateScrollToTop:searchController.isActive];
        return;
    }
    [WQMAppIconService cancelPendingRequests];
    _query = query.length ? query : nil;
    [self rebuildVisibleApps];
    // 输入过滤时保留已播过入场动画的 key，避免每敲一个字整列表重播。
    _pendingDataReload = NO;
    [self.tableView reloadData];
    [self updateSummaryCardForSearchStateScrollToTop:NO];
}

// 搜索态把首页顶部的存储卡片和工具入口收起，只留列表标题和筛选。
// 原因：卡片很高，键盘弹出后过滤结果会被挤到键盘下方看不见。
- (void)updateSummaryCardForSearchStateScrollToTop:(BOOL)scrollToTop
{
    BOOL searching = _searchController.isActive || _query.length > 0;
    BOOL changed = _summaryView.isCardCollapsed != searching;
    [_summaryView setCardCollapsed:searching];
    if (!changed) return;
    [self relayoutSummaryHeader];
    if (!scrollToTop) return;
    // 收起后表头变矮，把列表拉回顶部让结果进入视野；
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
    [self updateSummary];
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
    WQMAppRowCell *cell = (WQMAppRowCell *)[self.tableView cellForRowAtIndexPath:indexPath];
    if (cell) [cell refreshIconWithApp:_visibleApps[index]];
}

- (void)reloadAppListForDataChange
{
    if (!self.view.window ||
        self.tableView.isTracking || self.tableView.isDragging || self.tableView.isDecelerating) {
        _pendingDataReload = YES;
        return;
    }
    [self reloadListAnimated];
}

- (void)flushDeferredListUpdates
{
    if (_pendingDataReload) {
        _pendingDataReload = NO;
        [self reloadListAnimated];
    }
}

/// Redraws the list after its order or its rows changed. Rows that stay slide
/// to their new places, rows that are new fade in, rows that left fade out,
/// and a size that changed counts to its new value. The header may have
/// changed height too (filter tokens): the rows slide for that as well.
- (void)reloadListAnimated
{
    UITableView *table = self.tableView;
    NSMutableDictionary<NSString *, WQMAppRowCell *> *rows = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *before = [NSMutableDictionary new];
    if (self.view.window && !WQMTheme.shouldReduceMotion) {
        for (UITableViewCell *cell in table.visibleCells) {
            if (![cell isKindOfClass:WQMAppRowCell.class]) continue;
            WQMAppRowCell *row = (WQMAppRowCell *)cell;
            if (!row.appKey) continue;
            rows[row.appKey] = row;
            before[row.appKey] = @[@(CGRectGetMinY(row.frame)), @(row.shownBytes), @(row.showsGrowth)];
        }
    }
    if (!before.count || !_visibleApps.count) {
        // From or to an empty state there is nothing to slide: the rows make their entrance.
        if (self.view.window && !before.count) [_animatedApps removeAllObjects];
        [table reloadData];
        return;
    }
    NSMutableSet<NSString *> *staying = [NSMutableSet new];
    for (WQMAppModel *app in _visibleApps) [staying addObject:WQMAppsRowKey(app)];
    NSMutableArray<UIView *> *ghosts = [NSMutableArray new];
    [rows enumerateKeysAndObjectsUsingBlock:^(NSString *key, WQMAppRowCell *row, __unused BOOL *stop) {
        if ([staying containsObject:key]) return;
        UIView *ghost = [row snapshotViewAfterScreenUpdates:NO];
        if (!ghost) return;
        ghost.frame = row.frame;
        ghost.userInteractionEnabled = NO;
        ghost.isAccessibilityElement = NO;
        [ghosts addObject:ghost];
    }];
    [rows removeAllObjects];
    [_animatedApps unionSet:staying];   // These rows move; they do not make an entrance.
    [table reloadData];
    // Twice: the first pass gives the header its new height, the second lays the rows out under it.
    [self.view layoutIfNeeded];
    [table layoutIfNeeded];

    CGFloat reach = table.bounds.size.height;
    NSArray<UITableViewCell *> *cells = [table.visibleCells sortedArrayUsingComparator:
        ^NSComparisonResult(UITableViewCell *a, UITableViewCell *b) {
            return [@(CGRectGetMinY(a.frame)) compare:@(CGRectGetMinY(b.frame))];
        }];
    NSUInteger order = 0;
    for (UITableViewCell *cell in cells) {
        if (![cell isKindOfClass:WQMAppRowCell.class]) continue;
        WQMAppRowCell *row = (WQMAppRowCell *)cell;
        if (!row.appKey) continue;
        NSArray<NSNumber *> *was = before[row.appKey];
        if (!was) {
            [row playAppearWithDelay:0.09 + order * 0.025];
        } else {
            CGFloat offset = MAX(-reach, MIN(reach, was[0].doubleValue - CGRectGetMinY(row.frame)));
            if (fabs(offset) >= 1) [row slideFromOffset:offset delay:order * 0.022];
            [row countSizeFromBytes:was[1].unsignedLongLongValue growthWasShown:was[2].boolValue];
        }
        order++;
    }
    for (UIView *ghost in ghosts) {
        [table insertSubview:ghost atIndex:0];
        [UIView animateWithDuration:0.22 delay:0
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            ghost.alpha = 0;
            ghost.transform = CGAffineTransformMakeScale(0.94, 0.94);
        } completion:^(__unused BOOL finished) { [ghost removeFromSuperview]; }];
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

/// The apps with a measured size, largest first.
- (NSArray<WQMAppModel *> *)measuredAppsBySize
{
    NSArray<WQMAppModel *> *measured = [_apps filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMAppModel *app, NSDictionary *__unused bindings) { return app.sizeKnown; }]];
    return [measured sortedArrayUsingComparator:^NSComparisonResult(WQMAppModel *a, WQMAppModel *b) {
        return a.dataSize == b.dataSize ? NSOrderedSame : a.dataSize > b.dataSize ? NSOrderedAscending : NSOrderedDescending;
    }];
}

- (void)updateSummary
{
    NSArray<WQMAppModel *> *bySize = [self measuredAppsBySize];
    unsigned long long measured = 0, top = 0;
    NSMutableArray<NSNumber *> *largest = [NSMutableArray new];
    for (WQMAppModel *app in bySize) {
        measured += app.dataSize;
        if (largest.count < 3) {
            [largest addObject:@(app.dataSize)];
            top += app.dataSize;
        }
    }
    WQMStorageSplit split = _storageKnown
        ? WQMStorageSplitMake(_storageTotal, _storageAvailable, measured)
        : (WQMStorageSplit){0};
    // Storage bar: the three largest apps, the other apps, then the rest in use.
    NSMutableArray<NSNumber *> *storage = [NSMutableArray new];
    if (split.valid) {
        double total = (double)split.total, scale = measured ? (double)split.apps / (double)measured : 0;
        for (NSUInteger index = 0; index < 3; index++) {
            [storage addObject:@(index < largest.count ? largest[index].doubleValue * scale / total : 0)];
        }
        [storage addObject:@((double)(measured - top) * scale / total)];
        [storage addObject:@((double)split.other / total)];
    }
    [_summaryView setStorage:split fractions:storage status:[self taggedStatus:_status]
                    scanning:_scanning stale:_statusStale];
    [_summaryView setAppData:measured appCount:bySize.count];
    NSString *grown = _growthApp && _growthAmount > 0 ? (_growthApp.displayName ?: _growthApp.bundleIdentifier) : nil;
    [_summaryView setChange:_appDataDelta samples:_totalSamples ?: @[] grownApp:grown];
    BOOL limited = [_apps indexOfObjectPassingTest:^BOOL(WQMAppModel *app, NSUInteger __unused idx, BOOL *__unused stop) {
        return !app.accessAvailable;
    }] != NSNotFound;
    [_summaryView setLegendShowsGrowth:_growthByApp.count > 0 limited:limited];
    [self.view setNeedsLayout];
}

/// Reads the device volume off the main thread, then redraws the storage card.
- (void)refreshDeviceStorage
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        unsigned long long total = 0, available = 0;
        BOOL known = WQMDeviceStorageRead(NSHomeDirectory(), &total, &available);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_storageKnown = known;
            self->_storageTotal = total;
            self->_storageAvailable = available;
            [self updateSummary];
        });
    });
}

/// The newest backup for the Backups card, read off the main thread.
- (void)refreshBackupSummary
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray<WQMBackupRecord *> *backups = [WQMBackupStore allBackups];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_backupCount = backups.count;
            [self->_summaryView setLatestBackup:backups.firstObject count:backups.count];
            [self.view setNeedsLayout];
        });
    });
}

- (void)showBackupsTab
{
    // The Backups tab sits right after Apps.
    UITabBarController *tabs = self.tabBarController;
    if (tabs.viewControllers.count > 1) tabs.selectedIndex = 1;
}

- (void)updateRecentGrowthForApps:(NSArray<WQMAppModel *> *)apps
{
    NSUInteger generation = ++_growthGeneration;
    __weak typeof(self) weakSelf = self;
    // The serial queue orders this read after the completed scan has saved its history.
    dispatch_async(WQMIndexSaveQueue(), ^{
        WQMAppModel *largest = nil;
        long long highest = 0;
        NSMutableDictionary<NSString *, NSNumber *> *growth = [NSMutableDictionary new];
        for (WQMAppModel *app in apps) {
            NSNumber *change = [WQMScanHistory changeForApp:app];
            if (change.longLongValue > 0 && app.bundleIdentifier.length) growth[app.bundleIdentifier] = change;
            if (change.longLongValue > highest) {
                highest = change.longLongValue;
                largest = app;
            }
        }
        // All app data against the previous scan, when the two are comparable.
        NSArray<NSDictionary *> *totals = [WQMScanHistory totalSamples];
        NSNumber *delta = nil;
        if (totals.count >= 2 && [totals.lastObject[@"ComparableToPrevious"] boolValue]) {
            long long now = [totals.lastObject[@"Bytes"] longLongValue];
            long long before = [totals[totals.count - 2][@"Bytes"] longLongValue];
            delta = @(now - before);
        }
        // The recent run of comparable totals for the trend line.
        NSMutableArray<NSNumber *> *trend = [NSMutableArray new];
        for (NSDictionary *sample in totals.reverseObjectEnumerator) {
            [trend insertObject:@([sample[@"Bytes"] longLongValue]) atIndex:0];
            if (trend.count >= 8 || ![sample[@"ComparableToPrevious"] boolValue]) break;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_growthGeneration) return;
            self->_growthApp = largest;
            self->_growthAmount = highest;
            self->_growthByApp = growth;
            self->_appDataDelta = delta;
            self->_totalSamples = trend;
            [self updateToolsMenu];
            [self updateSummary];
            [self reloadAppListForDataChange];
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

/// A small "应用" on the leading side, and search, filter and tools on the
/// trailing side. No large title: the storage card is the screen's headline.
- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // The centred title gives way to the leading one.
    item.titleView = [UIView new];

    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMAppsFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    titleItem.hidesSharedBackground = YES;
    item.leftBarButtonItem = titleItem;

    // A clear bar over the plain page; the system's scroll edge effect keeps it
    // readable once the list runs underneath.
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    appearance.titleTextAttributes = self.navigationController.navigationBar.standardAppearance.titleTextAttributes ?: @{};
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

    _searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    _searchController.searchResultsUpdater = self;
    _searchController.obscuresBackgroundDuringPresentation = NO;
    _searchController.searchBar.placeholder = WQML(@"SEARCH_APPS", @"搜索 App");
    _searchController.searchBar.searchTextField.accessibilityIdentifier = @"apps.search.field";
    item.searchController = _searchController;
    // Only a magnifier until it is tapped; it then opens in the bar itself.
    item.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementIntegratedButton;
    item.searchBarPlacementAllowsToolbarIntegration = NO;
    UIBarButtonItem *search = item.searchBarPlacementBarButtonItem;
    search.accessibilityIdentifier = @"apps.search";

    _filterItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal.decrease"] menu:nil];
    _filterItem.accessibilityIdentifier = @"apps.filter";
    [self updateToolsMenu];
    if (@available(iOS 27.0, *)) {
        // Rightmost first: the bar reads [search | filter | tools].
        item.rightBarButtonItems = @[_toolsItem, _filterItem, search];
    } else {
        // iOS 26 throws NSInvalidArgumentException ("searchBarPlacementBarButtonItem
        // is only supported in UIToolbar") when this item goes into a navigation
        // item. Leave it out; the integrated-button placement puts the search
        // button in the bar on its own.
        item.rightBarButtonItems = @[_toolsItem, _filterItem];
    }
}

/// The tools button: a menu of the tools, led by the app that grew most since
/// the last scan. A red dot on the button says something grew.
- (void)updateToolsMenu
{
    __weak typeof(self) weakSelf = self;
    UIMenu *tools = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
        [UIAction actionWithTitle:WQML(@"SPACE_CHANGES", @"空间变化") image:[UIImage systemImageNamed:@"chart.line.uptrend.xyaxis"] identifier:nil handler:^(UIAction *action) { [weakSelf showStorageChanges]; }],
        [UIAction actionWithTitle:WQML(@"APP_TOOL_LARGE_FILES", @"大文件") image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction *action) { [weakSelf showFileAudit]; }],
        [UIAction actionWithTitle:WQML(@"APP_TOOL_SEARCH_FILES", @"搜文件") image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil handler:^(UIAction *action) { [weakSelf showGlobalSearch]; }],
        [UIAction actionWithTitle:WQML(@"BATCH_BACKUP", @"批量备份") image:[UIImage systemImageNamed:@"square.stack.3d.up"] identifier:nil handler:^(UIAction *action) { [weakSelf showBackupQueue]; }],
        [UIAction actionWithTitle:WQML(@"APP_TOOL_SHARED_DATA", @"共享数据") image:[UIImage systemImageNamed:@"shippingbox"] identifier:nil handler:^(UIAction *action) { [weakSelf showContainers]; }],
    ]];
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray new];
    if (_growthApp && _growthAmount > 0) {
        UIAction *growth = [UIAction actionWithTitle:WQML(@"APP_RECENT_GROWTH", @"最近变大")
                                               image:[UIImage systemImageNamed:@"arrow.up.right"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) { [weakSelf openRecentGrowth]; }];
        growth.subtitle = [NSString stringWithFormat:WQML(@"APP_RECENT_GROWTH_DETAIL", @"%@  %@ · 较上次扫描"),
                           _growthApp.displayName ?: _growthApp.bundleIdentifier,
                           [@"+" stringByAppendingString:WQMFormatBytes((unsigned long long)_growthAmount)]];
        [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil
                                          options:UIMenuOptionsDisplayInline children:@[growth]]];
    }
    [children addObject:tools];
    UIMenu *menu = [UIMenu menuWithTitle:WQML(@"APP_TOOLS_MENU", @"工具") children:children];
    if (!_toolsItem) {
        _toolsItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis"] menu:menu];
        _toolsItem.accessibilityIdentifier = @"apps.tools";
        _toolsItem.accessibilityLabel = WQML(@"APP_TOOLS", @"应用工具");
    } else {
        _toolsItem.menu = menu;
    }
    BOOL grew = _growthApp && _growthAmount > 0;
    if (grew) {
        UIBarButtonItemBadge *dot = [UIBarButtonItemBadge indicatorBadge];
        dot.backgroundColor = UIColor.systemRedColor;
        _toolsItem.badge = dot;
    } else {
        _toolsItem.badge = nil;
    }
    _toolsItem.accessibilityValue = grew ? WQML(@"APP_RECENT_GROWTH", @"最近变大") : nil;
}

- (BOOL)hasActiveFilter
{
    return _sizeFilter != WQMAppSizeFilterAll || _sourceFilter != WQMAppSourceFilterAll;
}

/// Refreshes everything that shows the filters and the sort: the sort and
/// filter buttons in the navigation bar (one glass group), their menus, and
/// the tokens of the active filters under the search field.
- (void)updateFilterControls
{
    NSString *sizeLabel = WQML(@"APP_FILTER_SIZE", @"占用大小");
    NSString *sourceLabel = WQML(@"APP_FILTER_SOURCE", @"来源");
    NSString *sizeValue = _sizeFilter == WQMAppSizeFilterLarge ? WQML(@"APP_SIZE_LARGE", @"大型")
        : _sizeFilter == WQMAppSizeFilterMedium ? WQML(@"APP_SIZE_MEDIUM", @"中型")
        : _sizeFilter == WQMAppSizeFilterSmall ? WQML(@"APP_SIZE_SMALL", @"小型")
        : _sizeFilter == WQMAppSizeFilterUnknown ? WQML(@"APP_SIZE_UNKNOWN", @"未知")
        : nil;
    NSString *sourceValue = _sourceFilter == WQMAppSourceFilterSystem ? WQML(@"APP_SOURCE_SYSTEM", @"系统")
        : _sourceFilter == WQMAppSourceFilterThirdParty ? WQML(@"APP_SOURCE_THIRD_PARTY", @"第三方")
        : nil;
    BOOL filtering = self.hasActiveFilter;
    __weak typeof(self) weakSelf = self;

    // Filter menu: a source section, a size section, then Clear Filters while any is on.
    UIMenu *sourceSection = [UIMenu menuWithTitle:sourceLabel image:nil identifier:nil
                                          options:UIMenuOptionsDisplayInline children:@[
        [self appSourceAction:WQMAppSourceFilterAll title:WQML(@"APP_FILTER_ALL", @"全部") symbol:@"tray.full"],
        [self appSourceAction:WQMAppSourceFilterThirdParty title:WQML(@"APP_SOURCE_THIRD_PARTY", @"第三方") symbol:@"square.grid.2x2"],
        [self appSourceAction:WQMAppSourceFilterSystem title:WQML(@"APP_SOURCE_SYSTEM", @"系统") symbol:@"apple.logo"],
    ]];
    UIMenu *sizeSection = [UIMenu menuWithTitle:sizeLabel image:nil identifier:nil
                                        options:UIMenuOptionsDisplayInline children:@[
        [self appSizeAction:WQMAppSizeFilterAll title:WQML(@"APP_FILTER_ALL", @"全部") subtitle:nil symbol:@"circle.grid.2x2"],
        [self appSizeAction:WQMAppSizeFilterLarge title:WQML(@"APP_SIZE_LARGE", @"大型")
                   subtitle:WQML(@"APP_SIZE_LARGE_HINT", @"1 GB 以上") symbol:@"arrow.up.circle"],
        [self appSizeAction:WQMAppSizeFilterMedium title:WQML(@"APP_SIZE_MEDIUM", @"中型")
                   subtitle:WQML(@"APP_SIZE_MEDIUM_HINT", @"100 MB – 1 GB") symbol:@"circle"],
        [self appSizeAction:WQMAppSizeFilterSmall title:WQML(@"APP_SIZE_SMALL", @"小型")
                   subtitle:WQML(@"APP_SIZE_SMALL_HINT", @"100 MB 以下") symbol:@"arrow.down.circle"],
        [self appSizeAction:WQMAppSizeFilterUnknown title:WQML(@"APP_SIZE_UNKNOWN", @"未知")
                   subtitle:WQML(@"APP_SIZE_UNKNOWN_HINT", @"还没算出大小") symbol:@"questionmark.circle"],
    ]];
    NSMutableArray<UIMenuElement *> *filterChildren = [@[sourceSection, sizeSection] mutableCopy];
    if (filtering) {
        UIAction *clear = [UIAction actionWithTitle:WQML(@"APP_FILTER_CLEAR", @"清除筛选")
                                              image:[UIImage systemImageNamed:@"xmark.circle"]
                                         identifier:nil
                                            handler:^(__unused UIAction *action) { [weakSelf clearFilters]; }];
        clear.attributes = UIMenuElementAttributesDestructive;
        [filterChildren addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil
                                                options:UIMenuOptionsDisplayInline children:@[clear]]];
    }

    UIMenu *sortMenu = [UIMenu menuWithTitle:WQML(@"APP_SORT", @"排序") children:@[
        [self sortActionWithTitle:WQML(@"APP_SORT_NAME", @"名称")
                          primary:WQMAppSortOrderName reverse:WQMAppSortOrderNameDescending],
        [self sortActionWithTitle:WQML(@"APP_SORT_SIZE", @"占用大小")
                          primary:WQMAppSortOrderSizeDescending reverse:WQMAppSortOrderSizeAscending],
        [self sortActionWithTitle:WQML(@"APP_SORT_DEFAULT", @"扫描顺序")
                          primary:WQMAppSortOrderDefault reverse:WQMAppSortOrderDefault],
    ]];

    // Sorting sits with the list it orders: the "⇅ 占用大小" button above the rows.
    _summaryView.sortButton.menu = sortMenu;
    _filterItem.menu = [UIMenu menuWithChildren:filterChildren];
    _filterItem.accessibilityLabel = WQML(@"APP_FILTER", @"筛选");
    NSMutableArray<NSString *> *active = [NSMutableArray new];
    if (sourceValue) [active addObject:sourceValue];
    if (sizeValue) [active addObject:sizeValue];
    _filterItem.accessibilityValue = active.count ? [active componentsJoinedByString:@", "]
                                                  : WQML(@"APP_FILTER_NONE", @"未筛选");
    // On: the funnel turns blue and carries a dot.
    _filterItem.tintColor = filtering ? WQMFilterTint() : nil;
    if (filtering) {
        UIBarButtonItemBadge *dot = [UIBarButtonItemBadge indicatorBadge];
        dot.backgroundColor = WQMFilterTint();
        _filterItem.badge = dot;
    } else {
        _filterItem.badge = nil;
    }

    // Tokens for what is on, so nobody wonders why the list is short.
    NSMutableArray<UIButton *> *tokens = [NSMutableArray new];
    if (sourceValue) {
        [tokens addObject:[self filterToken:sourceValue identifier:@"apps.filter.token.source"
                                  dimension:sourceLabel action:@selector(clearSourceFilter)]];
    }
    if (sizeValue) {
        [tokens addObject:[self filterToken:sizeValue identifier:@"apps.filter.token.size"
                                  dimension:sizeLabel action:@selector(clearSizeFilter)]];
    }
    if (tokens.count > 1) {
        WQMAppsFilterToken *clearAll = [WQMAppsFilterToken tokenWithTitle:WQML(@"APP_FILTER_CLEAR_ALL_SHORT", @"清除")
                                                               showsCross:NO];
        clearAll.accessibilityIdentifier = @"apps.filter.clear-all";
        clearAll.accessibilityLabel = WQML(@"APP_FILTER_CLEAR", @"清除筛选");
        [clearAll addTarget:self action:@selector(clearFilters) forControlEvents:UIControlEventPrimaryActionTriggered];
        [tokens addObject:clearAll];
    }
    [_summaryView setFilterTokens:tokens];
    [self.view setNeedsLayout];
}

- (UIButton *)filterToken:(NSString *)value identifier:(NSString *)identifier dimension:(NSString *)dimension action:(SEL)action
{
    WQMAppsFilterToken *token = [WQMAppsFilterToken tokenWithTitle:value showsCross:YES];
    token.accessibilityIdentifier = identifier;
    token.accessibilityLabel = value;
    token.accessibilityHint = [NSString stringWithFormat:WQML(@"APP_FILTER_CLEAR_ONE", @"清除%@筛选"), dimension];
    [token addTarget:self action:action forControlEvents:UIControlEventPrimaryActionTriggered];
    return token;
}

/// Shared tail of every filter or sort change: the caller persists the value,
/// this redraws the controls and the list.
- (void)filtersDidChange
{
    [self updateFilterControls];
    [self rebuildVisibleApps];
    [self reloadListAnimated];
}

- (void)clearSizeFilter
{
    _sizeFilter = WQMAppSizeFilterAll;
    WQMAppStoreSizeFilter(_sizeFilter);
    [self filtersDidChange];
}

- (void)clearSourceFilter
{
    _sourceFilter = WQMAppSourceFilterAll;
    WQMAppStoreSourceFilter(_sourceFilter);
    [self filtersDidChange];
}

- (void)clearFilters
{
    _sizeFilter = WQMAppSizeFilterAll;
    _sourceFilter = WQMAppSourceFilterAll;
    WQMAppStoreSizeFilter(_sizeFilter);
    WQMAppStoreSourceFilter(_sourceFilter);
    [self filtersDidChange];
}

- (UIAction *)appSizeAction:(WQMAppSizeFilter)filter
                      title:(NSString *)title
                   subtitle:(nullable NSString *)subtitle
                     symbol:(NSString *)symbol
{
    __weak typeof(self) weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:symbol]
                                      identifier:nil handler:^(__unused UIAction *action) {
        __strong typeof(self) self = weakSelf;
        if (!self) return;
        self->_sizeFilter = filter;
        WQMAppStoreSizeFilter(filter);
        [self filtersDidChange];
    }];
    action.subtitle = subtitle;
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
        [self filtersDidChange];
    }];
    action.state = filter == _sourceFilter ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

/// One row of the sort menu, covering an order and its reverse. The chosen
/// row says its direction ("大 → 小"); choosing it again flips the direction.
- (UIAction *)sortActionWithTitle:(NSString *)title primary:(WQMAppSortOrder)primary reverse:(WQMAppSortOrder)reverse
{
    BOOL chosen = _sortOrder == primary || _sortOrder == reverse;
    WQMAppSortOrder next = chosen && _sortOrder == primary ? reverse : primary;
    __weak typeof(self) weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(__unused UIAction *action) {
        __strong typeof(self) self = weakSelf;
        if (!self) return;
        self->_sortOrder = next;
        WQMAppStoreSortOrder(next);
        [self filtersDidChange];
    }];
    action.subtitle = chosen ? WQMAppSortDirectionText(_sortOrder) : nil;
    action.state = chosen ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

- (void)contentSizeDidChange
{
    // This runs while the new text size is still being handed down the view
    // tree. Rebuild the filter tokens on the next turn of the run loop, when
    // every view has the new size, so the header is measured with them.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_summaryView updateForContentSize];
        [self updateFilterControls];
        [self updateSummary];
        [self updateListTitle];
        [self.tableView reloadData];
    });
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
    [self updateListTitle];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (!_visibleApps.count) return 1;
    return _visibleApps.count;
}

/// "应用列表", or "3 / 5 个 App" while searching or filtering, with the current
/// sort on the right ("↑↓ 占用大小 · 大 → 小").
- (void)updateListTitle
{
    BOOL filtering = _query.length || self.hasActiveFilter;
    NSString *title = filtering && _apps.count
        ? [NSString stringWithFormat:WQML(@"APP_SEARCH_COUNT", @"%lu / %lu 个 App"),
           (unsigned long)_visibleApps.count, (unsigned long)_apps.count]
        : WQML(@"APP_LIST", @"应用列表");
    [_summaryView setListTitle:title sortSummary:_apps.count ? WQMAppSortSummary(_sortOrder) : nil];
    [self.view setNeedsLayout];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMAppRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"];
    if (!cell) {
        cell = [[WQMAppRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"app"];
    }

    if (!_visibleApps.count) {
        if (_apps.count) {
            __weak typeof(self) weakSelf = self;
            cell.clearFiltersHandler = ^{ [weakSelf clearFilters]; };
            [cell configureEmptyFilteredCanClearFilters:self.hasActiveFilter];
        } else {
            cell.clearFiltersHandler = nil;
            [cell configureEmptyScanning:_scanning status:_status];
        }
        return cell;
    }

    if (indexPath.row < 0 || indexPath.row >= (NSInteger)_visibleApps.count) return cell;
    WQMAppModel *app = _visibleApps[(NSUInteger)indexPath.row];
    [cell configureWithApp:app growth:app.bundleIdentifier.length
        ? _growthByApp[app.bundleIdentifier].longLongValue : 0];
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (![cell isKindOfClass:WQMAppRowCell.class] || indexPath.row >= (NSInteger)_visibleApps.count ||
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
    // On the first appearance the rows follow the cards above them.
    NSTimeInterval lead = MAX(0, _entranceStart + 0.3 - CACurrentMediaTime());
    [(WQMAppRowCell *)cell playEntranceWithDelay:lead + MIN(indexPath.row, 7) * 0.04];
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
    actions.growth = app.bundleIdentifier.length ? _growthByApp[app.bundleIdentifier].longLongValue : 0;
    actions.systemApp = WQMAppModelIsSystem(app);
    __weak typeof(self) weakSelf = self;
    actions.closeHandler = ^{ [weakSelf removeSheetBlur]; };
    actions.willDismissHandler = ^(id<UIViewControllerTransitionCoordinator> coordinator) {
        [weakSelf hideSheetBlurAlongside:coordinator];
    };
    actions.overviewHandler = ^(NSInteger route) {
        [weakSelf handleOverviewRoute:(WQMAppPanelRoute)route forApp:app];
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
    [self showSheetBlurAlongside:actions.transitionCoordinator];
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

/// "全部" beside the Tools title: every tool on its own page.
- (void)showAllTools
{
    __weak typeof(self) weakSelf = self;
    NSString *grown = _growthApp && _growthAmount > 0 ? (_growthApp.displayName ?: _growthApp.bundleIdentifier) : nil;
    WQMToolsViewController *tools = [[WQMToolsViewController alloc] initWithChange:_appDataDelta
                                                                           samples:_totalSamples ?: @[]
                                                                        growthName:grown
                                                                      growthAmount:_growthAmount
                                                                       backupCount:_backupCount
                                                                           handler:^(WQMTool tool) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        switch (tool) {
            case WQMToolRecentGrowth: [self openRecentGrowth]; break;
            case WQMToolStorageChanges: [self showStorageChanges]; break;
            case WQMToolLargeFiles: [self showFileAudit]; break;
            case WQMToolSearchFiles: [self showGlobalSearch]; break;
            case WQMToolBatchBackup: [self showBackupQueue]; break;
            case WQMToolSharedData: [self showContainers]; break;
        }
    }];
    [self.navigationController pushViewController:tools animated:YES];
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
}

/// The blur comes in with the sheet, on the sheet's own curve.
- (void)showSheetBlurAlongside:(id<UIViewControllerTransitionCoordinator>)coordinator
{
    UIVisualEffectView *blur = self.sheetBlurView;
    if (!blur) return;
    BOOL queued = coordinator && !WQMTheme.shouldReduceMotion &&
        [coordinator animateAlongsideTransitionInView:blur.superview
                                            animation:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
            blur.alpha = 0.55;
        } completion:nil];
    if (!queued) [UIView animateWithDuration:0.28 animations:^{ blur.alpha = 0.55; }];
}

/// The blur leaves with the sheet. A swipe that is taken back keeps it.
- (void)hideSheetBlurAlongside:(id<UIViewControllerTransitionCoordinator>)coordinator
{
    UIVisualEffectView *blur = self.sheetBlurView;
    if (!blur) return;
    __weak typeof(self) weakSelf = self;
    BOOL queued = coordinator && !WQMTheme.shouldReduceMotion &&
        [coordinator animateAlongsideTransitionInView:blur.superview
                                            animation:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
            blur.alpha = 0;
        } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            if (context.isCancelled) {
                blur.alpha = 0.55;
                return;
            }
            if (weakSelf.sheetBlurView == blur) weakSelf.sheetBlurView = nil;
            [blur removeFromSuperview];
        }];
    if (!queued) [self removeSheetBlur];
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

- (void)presentationControllerWillDismiss:(UIPresentationController *)presentationController
{
    [self hideSheetBlurAlongside:presentationController.presentedViewController.transitionCoordinator];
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
        if (!error) [self refreshBackupSummary];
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

