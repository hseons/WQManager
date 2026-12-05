#import "WQMAppOverviewView.h"

#import "WQMAppPanelSummary.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Compact overview

/// 头部右侧的小瓦片：一行一个指标，点一下去对应的页面。
@interface WQMAppOverviewTile : UIControl
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, strong) UILabel *captionLabel;
@property (nonatomic) WQMAppPanelRoute route;
@end

@implementation WQMAppOverviewTile

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.backgroundColor = [WQMTheme.textSecondaryColor colorWithAlphaComponent:0.10];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _valueLabel = [UILabel new];
    _valueLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _valueLabel.textColor = WQMTheme.textPrimaryColor;
    _valueLabel.adjustsFontSizeToFitWidth = YES;
    _valueLabel.minimumScaleFactor = 0.7;
    _valueLabel.textAlignment = NSTextAlignmentCenter;
    _valueLabel.translatesAutoresizingMaskIntoConstraints = NO;

    _captionLabel = [UILabel new];
    _captionLabel.font = [UIFont systemFontOfSize:9 weight:UIFontWeightMedium];
    _captionLabel.textColor = WQMTheme.textSecondaryColor;
    _captionLabel.textAlignment = NSTextAlignmentCenter;
    _captionLabel.translatesAutoresizingMaskIntoConstraints = NO;

    [self addSubview:_valueLabel];
    [self addSubview:_captionLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_valueLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:4],
        [_valueLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
        [_valueLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
        [_captionLabel.topAnchor constraintEqualToAnchor:_valueLabel.bottomAnchor constant:1],
        [_captionLabel.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
        [_captionLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
        [_captionLabel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-4],
    ]];

    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    return self;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.6 : 1.0;
}

@end

@implementation WQMAppCompactOverviewView {
    WQMAppOverviewTile *_growthTile;
    WQMAppOverviewTile *_backupTile;
    WQMAppOverviewTile *_cacheTile;
    WQMAppOverviewTile *_lastTile;   // 有回收站内容时是回收站，否则是数据
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _growthTile = [self tileWithRoute:WQMAppPanelRouteGrowth identifier:@"app.overview.growth"];
    _backupTile = [self tileWithRoute:WQMAppPanelRouteBackups identifier:@"app.overview.backups"];
    _cacheTile = [self tileWithRoute:WQMAppPanelRouteCache identifier:@"app.overview.cache"];
    _lastTile = [self tileWithRoute:WQMAppPanelRouteTrash identifier:@"app.overview.trash"];
    _lastTile.accessibilityIdentifier = @"app.overview.trash";

    UIStackView *topRow = [self rowWithTiles:@[_growthTile, _backupTile]];
    UIStackView *bottomRow = [self rowWithTiles:@[_cacheTile, _lastTile]];
    UIStackView *grid = [[UIStackView alloc] initWithArrangedSubviews:@[topRow, bottomRow]];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 6;
    grid.distribution = UIStackViewDistributionFillEqually;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:grid];
    [NSLayoutConstraint activateConstraints:@[
        [grid.topAnchor constraintEqualToAnchor:self.topAnchor],
        [grid.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [grid.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [grid.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    return self;
}

- (UIStackView *)rowWithTiles:(NSArray<WQMAppOverviewTile *> *)tiles
{
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:tiles];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 6;
    row.distribution = UIStackViewDistributionFillEqually;
    return row;
}

- (WQMAppOverviewTile *)tileWithRoute:(WQMAppPanelRoute)route identifier:(NSString *)identifier
{
    WQMAppOverviewTile *tile = [WQMAppOverviewTile new];
    tile.route = route;
    tile.accessibilityIdentifier = identifier;
    [tile addTarget:self action:@selector(tileTapped:) forControlEvents:UIControlEventTouchUpInside];
    [tile.heightAnchor constraintEqualToConstant:38].active = YES;
    [tile.widthAnchor constraintGreaterThanOrEqualToConstant:66].active = YES;
    return tile;
}

- (void)tileTapped:(WQMAppOverviewTile *)tile
{
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    void (^handler)(WQMAppPanelRoute) = self.routeHandler;
    if (handler) handler(tile.route);
}

- (void)updateWithSummary:(WQMAppPanelSummary *)summary
{
    _growthTile.captionLabel.text = WQML(@"APP_OVERVIEW_ROW_GROWTH", @"变化");
    NSString *growthValue = [summary compactGrowthValue];
    _growthTile.valueLabel.text = growthValue;
    _growthTile.valueLabel.textColor = [growthValue hasPrefix:@"+"]
        ? WQMTheme.warningColor : WQMTheme.textPrimaryColor;
    _growthTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _growthTile.captionLabel.text, _growthTile.valueLabel.text];

    _backupTile.captionLabel.text = WQML(@"APP_OVERVIEW_ROW_BACKUPS", @"备份");
    _backupTile.valueLabel.text = [summary compactBackupValue];
    _backupTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _backupTile.captionLabel.text, _backupTile.valueLabel.text];

    _cacheTile.captionLabel.text = WQML(@"APP_OVERVIEW_ROW_CACHE", @"缓存");
    _cacheTile.valueLabel.text = [summary compactCacheValue];
    _cacheTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _cacheTile.captionLabel.text, _cacheTile.valueLabel.text];

    // 第四格优先放回收站；没有回收站内容时改放数据，避免点进去是空的。
    BOOL hasTrash = summary.trashItemCount > 0;
    _lastTile.route = hasTrash ? WQMAppPanelRouteTrash : WQMAppPanelRouteSpace;
    _lastTile.accessibilityIdentifier = hasTrash ? @"app.overview.trash" : @"app.overview.space";
    _lastTile.captionLabel.text = hasTrash ? WQML(@"APP_OVERVIEW_ROW_TRASH", @"回收站")
                                          : WQML(@"APP_OVERVIEW_ROW_DATA", @"数据");
    _lastTile.valueLabel.text = hasTrash ? [summary compactTrashValue]
                                         : [summary compactDataValue];
    _lastTile.accessibilityLabel = [NSString stringWithFormat:@"%@ %@",
        _lastTile.captionLabel.text, _lastTile.valueLabel.text];
}

@end
