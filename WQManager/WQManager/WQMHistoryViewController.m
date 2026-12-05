#import "WQMHistoryViewController.h"
#import "WQMHistoryDetailViewController.h"
#import "WQMLanguageManager.h"
#import "WQMOperationStore.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"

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

@interface WQMHistoryCell : UITableViewCell
@property (nonatomic, strong) WQMSoftSurfaceView *cardView;
@property (nonatomic, strong) UIListContentView *listContentView;
- (void)configureWithOperation:(WQMOperationRecord *)operation indented:(BOOL)indented;
- (void)configureWithGroupKind:(WQMOperationKind)kind
                         count:(NSUInteger)count
                         bytes:(unsigned long long)bytes
                        latest:(NSDate *)latest
                      expanded:(BOOL)expanded;
- (void)configureEmptyWithText:(NSString *)text detail:(NSString *)detail;
@end

@implementation WQMHistoryCell {
    UIImageView *_chevronView;
    WQMStatusBadgeView *_statusBadge;
    NSLayoutConstraint *_cardWidthConstraint;
    NSLayoutConstraint *_listTrailingToCardConstraint;
    NSLayoutConstraint *_listTrailingToBadgeConstraint;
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

        _cardView = [[WQMSoftSurfaceView alloc] initWithElevated:NO];
        _cardView.layer.cornerRadius = 20;
        _cardView.translatesAutoresizingMaskIntoConstraints = NO;

        UIListContentConfiguration *configuration = [UIListContentConfiguration subtitleCellConfiguration];
        configuration.imageProperties.maximumSize = CGSizeMake(34, 34);
        configuration.imageProperties.reservedLayoutSize = CGSizeMake(34, 34);
        configuration.textProperties.numberOfLines = 2;
        // 副标题最多两行，超出截断，避免长 scope 把行高撑到三四行。
        configuration.secondaryTextProperties.numberOfLines = 2;
        configuration.secondaryTextProperties.lineBreakMode = NSLineBreakByTruncatingTail;
        configuration.textToSecondaryTextVerticalPadding = 2;
        _listContentView = [[UIListContentView alloc] initWithConfiguration:configuration];
        _listContentView.translatesAutoresizingMaskIntoConstraints = NO;
        _listContentView.directionalLayoutMargins = NSDirectionalEdgeInsetsZero;
        // 空间不够时优先压缩内容列（换行/截断），而不是把右侧状态徽标挤扁。
        [_listContentView setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                          forAxis:UILayoutConstraintAxisHorizontal];
        [_cardView addSubview:_listContentView];

        _chevronView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.down"]];
        _chevronView.translatesAutoresizingMaskIntoConstraints = NO;
        _chevronView.contentMode = UIViewContentModeCenter;
        _chevronView.tintColor = WQMTheme.textSecondaryColor;
        _chevronView.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:13
                                                            weight:UIImageSymbolWeightSemibold];
        [_cardView addSubview:_chevronView];

        _statusBadge = [WQMStatusBadgeView new];
        _statusBadge.hidden = YES;
        [_cardView addSubview:_statusBadge];
        [self.contentView addSubview:_cardView];

        _cardWidthConstraint = [_cardView.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor
                                                                     constant:-24];
        _cardWidthConstraint.priority = 999;
        _listTrailingToCardConstraint = [_listContentView.trailingAnchor
            constraintEqualToAnchor:_cardView.trailingAnchor constant:-30];
        _listTrailingToBadgeConstraint = [_listContentView.trailingAnchor
            constraintEqualToAnchor:_statusBadge.leadingAnchor constant:-8];
        _listTrailingToBadgeConstraint.active = NO;
        [NSLayoutConstraint activateConstraints:@[
            [_cardView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_cardView.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_cardView.widthAnchor constraintLessThanOrEqualToConstant:760],
            _cardWidthConstraint,
            [_cardView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_listContentView.topAnchor constraintEqualToAnchor:_cardView.topAnchor constant:9],
            [_listContentView.leadingAnchor constraintEqualToAnchor:_cardView.leadingAnchor constant:14],
            _listTrailingToCardConstraint,
            [_listContentView.bottomAnchor constraintEqualToAnchor:_cardView.bottomAnchor constant:-9],
            [_cardView.heightAnchor constraintGreaterThanOrEqualToConstant:64],
            [_chevronView.centerYAnchor constraintEqualToAnchor:_cardView.centerYAnchor],
            [_chevronView.trailingAnchor constraintEqualToAnchor:_cardView.trailingAnchor constant:-12],
            [_chevronView.widthAnchor constraintEqualToConstant:16],
            [_chevronView.heightAnchor constraintEqualToConstant:16],
            [_statusBadge.centerYAnchor constraintEqualToAnchor:_cardView.centerYAnchor],
            [_statusBadge.trailingAnchor constraintEqualToAnchor:_cardView.trailingAnchor constant:-12],
        ]];
    }
    return self;
}

- (void)configureWithOperation:(WQMOperationRecord *)operation indented:(BOOL)indented
{
    _chevronView.hidden = YES;
    _statusBadge.hidden = NO;
    _listTrailingToCardConstraint.active = NO;
    _listTrailingToBadgeConstraint.active = YES;
    _cardWidthConstraint.constant = indented ? -56 : -24;
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    NSString *kind = [WQMOperationRecord displayNameForKind:operation.kind];
    NSString *status = [WQMOperationRecord displayNameForStatus:operation.status];
    configuration.text = [NSString stringWithFormat:@"%@ · %@", kind, operation.appName];

    NSDateFormatter *formatter = WQMHistorySharedFormatter(NSDateFormatterNoStyle, NSDateFormatterShortStyle);
    NSMutableArray<NSString *> *details = [NSMutableArray new];
    if (operation.scope.length) [details addObject:WQMHistoryLocalizedScope(operation.scope)];
    [details addObject:[formatter stringFromDate:operation.startedAt]];
    if (operation.bytes > 0) {
        [details addObject:WQMFormatBytes(operation.bytes)];
    }
    configuration.secondaryText = [details componentsJoinedByString:@" · "];

    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;

    NSString *symbol = @"clock";
    switch (operation.kind) {
        case WQMOperationKindBackup: symbol = @"arrow.up.doc.fill"; break;
        case WQMOperationKindSafetyBackup: symbol = @"shield.fill"; break;
        case WQMOperationKindRestore: symbol = @"arrow.triangle.2.circlepath"; break;
        case WQMOperationKindRollback: symbol = @"arrow.uturn.backward.circle.fill"; break;
        case WQMOperationKindRecovery: symbol = @"wrench.and.screwdriver.fill"; break;
        case WQMOperationKindExport: symbol = @"square.and.arrow.up"; break;
        case WQMOperationKindImport: symbol = @"square.and.arrow.down"; break;
        case WQMOperationKindDeleteBackup: symbol = @"trash.fill"; break;
        case WQMOperationKindDeleteFiles: symbol = @"trash.fill"; break;
        case WQMOperationKindCleanCache: symbol = @"trash"; break;
        case WQMOperationKindRestoreFiles: symbol = @"arrow.uturn.backward"; break;
    }
    configuration.image = [UIImage systemImageNamed:symbol];
    configuration.imageProperties.tintColor = WQMTheme.textPrimaryColor;
    configuration.imageProperties.maximumSize = CGSizeMake(indented ? 28 : 34, indented ? 28 : 34);
    configuration.imageProperties.reservedLayoutSize = CGSizeMake(indented ? 28 : 34, indented ? 28 : 34);
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:
        indented ? UIFontTextStyleSubheadline : UIFontTextStyleHeadline];
    self.listContentView.configuration = configuration;
    [_statusBadge configureWithText:status tint:WQMHistoryStatusTint(operation.status)];
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@",
                               configuration.text, configuration.secondaryText, status];
}

- (void)configureWithGroupKind:(WQMOperationKind)kind
                         count:(NSUInteger)count
                         bytes:(unsigned long long)bytes
                        latest:(NSDate *)latest
                      expanded:(BOOL)expanded
{
    _chevronView.hidden = NO;
    _statusBadge.hidden = YES;
    _listTrailingToBadgeConstraint.active = NO;
    _listTrailingToCardConstraint.constant = -30;
    _listTrailingToCardConstraint.active = YES;
    _cardWidthConstraint.constant = -24;
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    NSString *kindName = [WQMOperationRecord displayNameForKind:kind];
    configuration.text = [NSString stringWithFormat:WQML(@"HISTORY_GROUP_TITLE", @"%@ · %lu 次"),
                          kindName, (unsigned long)count];
    NSDateFormatter *formatter = WQMHistorySharedFormatter(NSDateFormatterNoStyle, NSDateFormatterShortStyle);
    NSString *latestText = [formatter stringFromDate:latest];
    configuration.secondaryText = (bytes > 0)
        ? [NSString stringWithFormat:WQML(@"HISTORY_GROUP_SUMMARY", @"共 %@ · 最近 %@"),
           WQMFormatBytes(bytes), latestText]
        : [NSString stringWithFormat:WQML(@"HISTORY_GROUP_SUMMARY_PLAIN", @"最近 %@"), latestText];
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    configuration.image = [UIImage systemImageNamed:@"square.stack.3d.up.fill"];
    configuration.imageProperties.maximumSize = CGSizeMake(34, 34);
    configuration.imageProperties.reservedLayoutSize = CGSizeMake(34, 34);
    configuration.imageProperties.tintColor = WQMTheme.textPrimaryColor;
    self.listContentView.configuration = configuration;
    _chevronView.transform = expanded ? CGAffineTransformMakeRotation((CGFloat)M_PI)
                                      : CGAffineTransformIdentity;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", configuration.text, configuration.secondaryText];
}

- (void)configureEmptyWithText:(NSString *)text detail:(NSString *)detail
{
    _chevronView.hidden = YES;
    _statusBadge.hidden = YES;
    _listTrailingToBadgeConstraint.active = NO;
    _listTrailingToCardConstraint.constant = -14;
    _listTrailingToCardConstraint.active = YES;
    _cardWidthConstraint.constant = -24;
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.text = text;
    configuration.secondaryText = detail;
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    configuration.image = [UIImage systemImageNamed:@"clock.badge.questionmark"];
    configuration.imageProperties.tintColor = WQMTheme.textSecondaryColor;
    configuration.imageProperties.maximumSize = CGSizeMake(34, 34);
    configuration.imageProperties.reservedLayoutSize = CGSizeMake(34, 34);
    self.listContentView.configuration = configuration;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", text, detail];
}

@end

@implementation WQMHistoryViewController {
    NSArray<NSDictionary *> *_sections;
    NSArray<WQMOperationRecord *> *_operations;
    UISearchBar *_searchBar;
    UIView *_searchHeader;
    NSString *_query;
    WQMHistoryFilter _filter;
    NSUInteger _loadGeneration;
    WQMConfirmationGate *_clearGate;
    NSMutableSet<NSString *> *_expandedKeys;
    UIBarButtonItem *_moreItem;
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
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    self.tableView.contentInset = [WQMTheme tabContentInset];

    _searchHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 56)];
    _searchBar = [[UISearchBar alloc] initWithFrame:CGRectInset(_searchHeader.bounds, 12, 4)];
    _searchBar.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _searchBar.searchBarStyle = UISearchBarStyleMinimal;
    _searchBar.placeholder = WQML(@"HISTORY_SEARCH", @"搜索 App 或操作");
    _searchBar.delegate = self;
    _searchBar.searchTextField.backgroundColor = WQMTheme.surfaceColor;
    _searchBar.searchTextField.layer.cornerRadius = 17;
    _searchBar.searchTextField.layer.cornerCurve = kCACornerCurveContinuous;
    _searchBar.searchTextField.clipsToBounds = YES;
    [_searchHeader addSubview:_searchBar];
    self.tableView.tableHeaderView = _searchHeader;
    UITapGestureRecognizer *dismissTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard:)];
    dismissTap.cancelsTouchesInView = NO;
    dismissTap.delegate = self;
    [self.tableView addGestureRecognizer:dismissTap];

    [self updateFilterButton];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(reloadOperations)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];
    [self reloadOperations];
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
    [_searchBar resignFirstResponder];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch
{
    if (gestureRecognizer.view == self.tableView &&
        [touch.view isDescendantOfView:_searchBar]) {
        return NO;
    }
    return YES;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGRect frame = _searchHeader.frame;
    frame.size.width = self.tableView.bounds.size.width;
    frame.size.height = 56;
    _searchHeader.frame = frame;
    _searchBar.frame = CGRectInset(_searchHeader.bounds, 12, 4);
    if (self.tableView.tableHeaderView != _searchHeader) {
        self.tableView.tableHeaderView = _searchHeader;
    }
}

- (void)updateFilterButton
{
    NSString *title = _filter == WQMHistoryFilterAll ? WQML(@"HISTORY_FILTER", @"筛选")
        : _filter == WQMHistoryFilterSuccess ? WQML(@"HISTORY_SUCCESS", @"成功")
        : _filter == WQMHistoryFilterFailure ? WQML(@"HISTORY_FAILURE", @"失败")
        : WQML(@"HISTORY_ROLLED_BACK", @"已回滚");
    __weak typeof(self) weakSelf = self;
    UIMenu *menu = [UIMenu menuWithChildren:@[
        [UIAction actionWithTitle:WQML(@"HISTORY_ALL", @"全部") image:[UIImage systemImageNamed:@"tray.full"]
                       identifier:nil handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_filter = WQMHistoryFilterAll;
            [self updateFilterButton];
            [self rebuildSections];
        }],
        [UIAction actionWithTitle:WQML(@"HISTORY_SUCCESS", @"成功") image:[UIImage systemImageNamed:@"checkmark.circle"]
                       identifier:nil handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_filter = WQMHistoryFilterSuccess;
            [self updateFilterButton];
            [self rebuildSections];
        }],
        [UIAction actionWithTitle:WQML(@"HISTORY_FAILURE", @"失败") image:[UIImage systemImageNamed:@"xmark.circle"]
                       identifier:nil handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_filter = WQMHistoryFilterFailure;
            [self updateFilterButton];
            [self rebuildSections];
        }],
        [UIAction actionWithTitle:WQML(@"HISTORY_ROLLED_BACK", @"已回滚") image:[UIImage systemImageNamed:@"arrow.uturn.backward.circle"]
                       identifier:nil handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_filter = WQMHistoryFilterRollback;
            [self updateFilterButton];
            [self rebuildSections];
        }],
    ]];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setImage:[UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"] forState:UIControlStateNormal];
    [button addTarget:self action:@selector(searchControlTouched)
     forControlEvents:UIControlEventTouchDown];
    button.menu = menu;
    button.showsMenuAsPrimaryAction = YES;
    UIBarButtonItem *filterItem = [[UIBarButtonItem alloc] initWithCustomView:button];
    UIButton *moreButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [moreButton setImage:[UIImage systemImageNamed:@"ellipsis.circle"] forState:UIControlStateNormal];
    [moreButton addTarget:self action:@selector(searchControlTouched)
         forControlEvents:UIControlEventTouchDown];
    moreButton.menu = [UIMenu menuWithChildren:@[
        [UIAction actionWithTitle:WQML(@"HISTORY_EXPAND_ALL", @"展开全部分组")
                            image:[UIImage systemImageNamed:@"chevron.down.circle"]
                       identifier:nil handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            [self expandAllGroups];
        }],
        [UIAction actionWithTitle:WQML(@"HISTORY_COLLAPSE_ALL", @"收起全部分组")
                            image:[UIImage systemImageNamed:@"chevron.up.circle"]
                       identifier:nil handler:^(__unused UIAction *action) {
            __strong typeof(weakSelf) self = weakSelf;
            [self collapseAllGroups];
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
    UIBarButtonItem *moreItem = [[UIBarButtonItem alloc] initWithCustomView:moreButton];
    _moreItem = moreItem;
    self.navigationItem.rightBarButtonItems = @[moreItem, filterItem];
}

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
    for (NSDictionary *section in _sections) {
        for (NSDictionary *row in section[@"items"]) {
            if ([row[@"type"] isEqualToString:@"group"]) [_expandedKeys addObject:row[@"key"]];
        }
    }
    [self rebuildSections];
}

- (void)collapseAllGroups
{
    [_expandedKeys removeAllObjects];
    [self rebuildSections];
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

- (void)reloadOperations
{
    NSUInteger generation = ++_loadGeneration;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMOperationRecord *> *operations = [WQMOperationStore allOperations];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_loadGeneration) return;
            self->_operations = operations;
            [self rebuildSections];
        });
    });
}

- (NSArray<NSDictionary *> *)buildSections
{
    NSArray<WQMOperationRecord *> *filtered = [_operations filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMOperationRecord *record, NSDictionary *__unused bindings) {
            BOOL matchesText = !self->_query.length ||
                [record.appName localizedCaseInsensitiveContainsString:self->_query] ||
                [record.bundleIdentifier localizedCaseInsensitiveContainsString:self->_query] ||
                [[WQMOperationRecord displayNameForKind:record.kind] localizedCaseInsensitiveContainsString:self->_query];
            BOOL matchesFilter = self->_filter == WQMHistoryFilterAll ||
                (self->_filter == WQMHistoryFilterSuccess && record.status == WQMOperationStatusSuccess) ||
                (self->_filter == WQMHistoryFilterFailure &&
                 (record.status == WQMOperationStatusFailure || record.status == WQMOperationStatusInterrupted)) ||
                (self->_filter == WQMHistoryFilterRollback && record.status == WQMOperationStatusRolledBack);
            return matchesText && matchesFilter;
        }]];
    if (!_expandedKeys) _expandedKeys = [NSMutableSet new];
#if DEBUG
    BOOL expandAll = NSProcessInfo.processInfo.environment[@"WQM_UI_HISTORY_EXPAND"].boolValue;
#else
    BOOL expandAll = NO;
#endif

    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSMutableArray<NSDictionary *> *sections = [NSMutableArray new];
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

        NSMutableArray<NSDictionary *> *rows = [NSMutableArray new];
        for (NSNumber *kind in kinds) {
            NSArray<WQMOperationRecord *> *records = byKind[kind];
            if (records.count == 1) {
                [rows addObject:@{@"type": @"record", @"record": records.firstObject, @"indented": @NO}];
                continue;
            }
            NSString *key = [NSString stringWithFormat:@"%.0f-%ld",
                             day.timeIntervalSince1970, (long)kind.integerValue];
            BOOL expanded = expandAll || self->_query.length > 0 || [_expandedKeys containsObject:key];
            [rows addObject:@{@"type": @"group", @"kind": kind, @"records": records,
                              @"key": key, @"expanded": @(expanded)}];
            if (expanded) {
                for (WQMOperationRecord *record in records) {
                    [rows addObject:@{@"type": @"record", @"record": record, @"indented": @YES}];
                }
            }
        }
        [sections addObject:@{@"title": title, @"items": rows}];
    }
    return sections;
}

- (void)rebuildSections
{
    _sections = [self buildSections];
    [self.tableView reloadData];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText
{
    _query = [searchText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [self rebuildSections];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar
{
    [self dismissSearchKeyboard];
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar
{
    [searchBar setShowsCancelButton:YES animated:YES];
}

- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar
{
    [searchBar setShowsCancelButton:NO animated:NO];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar
{
    searchBar.text = @"";
    _query = nil;
    [self rebuildSections];
    [self dismissSearchKeyboard];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return MAX((NSInteger)_sections.count, 1);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (!_sections.count) return 1;
    return [_sections[(NSUInteger)section][@"items"] count];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return _sections.count
        ? _sections[(NSUInteger)section][@"title"]
        : WQML(@"OPERATION_HISTORY", @"操作记录");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMHistoryCell *cell = [tableView dequeueReusableCellWithIdentifier:@"history"];
    if (!cell) {
        cell = [[WQMHistoryCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"history"];
    }
    if (!_sections.count) {
        [cell configureEmptyWithText:(_operations.count
            ? WQML(@"HISTORY_NO_MATCH", @"没有符合筛选的记录")
            : WQML(@"HISTORY_EMPTY", @"还没有操作记录"))
                              detail:(_operations.count
            ? WQML(@"HISTORY_ADJUST_FILTER", @"调整搜索或筛选条件")
            : WQML(@"HISTORY_EMPTY_DETAIL", @"备份和恢复操作会显示在这里"))];
        return cell;
    }
    NSDictionary *section = _sections[(NSUInteger)indexPath.section];
    NSDictionary *row = section[@"items"][(NSUInteger)indexPath.row];
    if ([row[@"type"] isEqualToString:@"group"]) {
        NSArray<WQMOperationRecord *> *records = row[@"records"];
        unsigned long long bytes = 0;
        for (WQMOperationRecord *record in records) bytes += record.bytes;
        [cell configureWithGroupKind:(WQMOperationKind)[row[@"kind"] integerValue]
                               count:records.count
                               bytes:bytes
                              latest:records.firstObject.startedAt
                            expanded:[row[@"expanded"] boolValue]];
    } else {
        [cell configureWithOperation:row[@"record"] indented:[row[@"indented"] boolValue]];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!_sections.count) return;
    [self dismissSearchKeyboard];
    NSDictionary *row = _sections[(NSUInteger)indexPath.section][@"items"][(NSUInteger)indexPath.row];
    if ([row[@"type"] isEqualToString:@"group"]) {
        NSString *key = row[@"key"];
        if ([_expandedKeys containsObject:key]) [_expandedKeys removeObject:key];
        else [_expandedKeys addObject:key];
        _sections = [self buildSections];
        [tableView reloadSections:[NSIndexSet indexSetWithIndex:(NSUInteger)indexPath.section]
                 withRowAnimation:UITableViewRowAnimationAutomatic];
        return;
    }
    WQMOperationRecord *record = row[@"record"];
    if (![record isKindOfClass:WQMOperationRecord.class]) return;
    // 记录行进详情页：那里能继续查看备份、导出、打开 App，比一段只读文字有用。
    WQMHistoryDetailViewController *detail =
        [[WQMHistoryDetailViewController alloc] initWithOperation:record];
    [self.navigationController pushViewController:detail animated:YES];
}

- (WQMOperationRecord *)recordAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section >= (NSInteger)_sections.count) return nil;
    NSArray *items = _sections[(NSUInteger)indexPath.section][@"items"];
    if (indexPath.row >= (NSInteger)items.count) return nil;
    NSDictionary *row = items[(NSUInteger)indexPath.row];
    if (![row[@"type"] isEqualToString:@"record"]) return nil;
    id record = row[@"record"];
    return [record isKindOfClass:WQMOperationRecord.class] ? record : nil;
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

