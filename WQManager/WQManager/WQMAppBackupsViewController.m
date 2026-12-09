#import "WQMAppBackupsViewController.h"
#import "WQMAppIconService.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMBackupCapability.h"
#import "WQMKeyStore.h"
#import "WQMBackupFileRecoveryViewController.h"
#import "WQMBackupStore.h"
#import "WQMBackupTimelineView.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

@interface WQMAppBackupsViewController () <UIScrollViewDelegate>
@end

@implementation WQMAppBackupsViewController {
    NSString *_bundleIdentifier;
    NSString *_displayName;
    NSArray<WQMBackupRecord *> *_backups;
    BOOL _loaded;
    NSUInteger _reloadGeneration;
    WQMBackupActionsPresenter *_actions;
    UIScrollView *_scroll;
    UIStackView *_content;
    UIImageView *_icon;
    UIView *_emptyTitleView;
}

- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _bundleIdentifier = [bundleIdentifier copy];
        _displayName = displayName.length ? [displayName copy] : [bundleIdentifier copy];
        _backups = @[];
    }
    return self;
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = _displayName;
    self.view.backgroundColor = WQMTheme.canvasColor;
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // The name is in the header; the bar shows it only once the header scrolls away.
    _emptyTitleView = [UIView new];
    item.titleView = _emptyTitleView;
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;

    _scroll = [UIScrollView new];
    _scroll.alwaysBounceVertical = YES;
    _scroll.delegate = self;
    _scroll.accessibilityIdentifier = @"app.backups.scroll";
    _content = [UIStackView new];
    _content.axis = UILayoutConstraintAxisVertical;
    _content.spacing = 14;
    _content.layoutMargins = UIEdgeInsetsMake(6, 18, 30, 18);
    _content.layoutMarginsRelativeArrangement = YES;
    for (UIView *view in @[_scroll, _content]) view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_scroll];
    [_scroll addSubview:_content];
    NSLayoutConstraint *fill = [_content.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_content.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor],
        [_content.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
        [_content.centerXAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.centerXAnchor],
        [_content.widthAnchor constraintLessThanOrEqualToConstant:728],
        fill,
    ]];

    _actions = [[WQMBackupActionsPresenter alloc] initWithHost:self];
    __weak typeof(self) weakSelf = self;
    _actions.changeHandler = ^{ [weakSelf reloadBackups]; };
    [WQMAppIconService requestIconForBundleIdentifier:_bundleIdentifier displayName:_displayName];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadBackups)
                                               name:WQMBackupStoreDidChangeNotification object:nil];
    // A key found lost turns encrypted backups into "cannot be opened".
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadBackups)
                                               name:WQMKeyStoreDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(iconDidResolve:)
                                               name:WQMAppIconDidResolveNotification object:nil];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(rebuild)];
    [self rebuild];
    [self reloadBackups];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // "8 分钟前" moves on while another page is on top.
    if (_loaded) [self reloadBackups];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    // Past the name in the header, the bar takes over the title.
    CGFloat top = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    UIView *titleView = top > 70 ? nil : _emptyTitleView;
    if (self.navigationItem.titleView != titleView) self.navigationItem.titleView = titleView;
}

- (void)iconDidResolve:(NSNotification *)notification
{
    if (![notification.userInfo[WQMAppIconBundleIdentifierKey] isEqual:_bundleIdentifier]) return;
    _icon.image = [WQMAppIconService iconForBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

- (BOOL)largeText
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

#pragma mark Data

- (void)reloadBackups
{
    // The store's change notice may come from a background thread: the generation and the
    // backups are only touched on the main thread.
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self reloadBackups]; });
        return;
    }
    NSUInteger generation = ++_reloadGeneration;
    NSString *bundleIdentifier = _bundleIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMBackupRecord *> *all = [WQMBackupStore allBackups];
        WQMBackupCapabilityRefreshKeyState();
        NSArray<WQMBackupRecord *> *mine = [all filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"bundleIdentifier == %@", bundleIdentifier]];
#if DEBUG
        // UI checks (SceneDelegate): the made-up backup named here shows as encrypted.
        const char *encrypted = getenv("WQM_UI_BACKUP_PAGE_ENCRYPTED");
        if (encrypted) {
            for (WQMBackupRecord *record in mine) {
                if ([record.path.lastPathComponent isEqualToString:@(encrypted)]) record.encrypted = YES;
            }
        }
#endif
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_reloadGeneration) return;
            self->_backups = mine;
            self->_loaded = YES;
            [self rebuild];
        });
    });
}

#pragma mark Page

- (void)rebuild
{
    if (!_content) return;
    for (UIView *view in _content.arrangedSubviews) [view removeFromSuperview];
    [_content addArrangedSubview:[self header]];
    [_content addArrangedSubview:[self statistics]];
    [_content addArrangedSubview:[self buttons]];
    if (!_loaded) return;   // no empty state before the backups are read
    if (!_backups.count) {
        [_content addArrangedSubview:[self emptyState]];
        return;
    }
    WQMBackupTimelineView *timeline = [[WQMBackupTimelineView alloc] initWithBackups:_backups];
    timeline.cardIdentifierPrefix = @"app.backups.version";
    __weak typeof(self) weakSelf = self;
    timeline.selectHandler = ^(WQMBackupRecord *backup, __unused NSUInteger index) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self->_actions openDetailForBackup:backup versions:self->_backups];
    };
    [_content addArrangedSubview:timeline];
    UILabel *foot = WQMFlowLabel(WQML(@"APP_BACKUPS_FOOT", @"点一份备份查看详情或恢复。恢复前会先自动保存当前数据。"),
                                 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[foot]];
    wrap.layoutMargins = UIEdgeInsetsMake(-4, 6, 0, 6);
    wrap.layoutMarginsRelativeArrangement = YES;
    [_content addArrangedSubview:wrap];
}

- (UIView *)header
{
    BOOL large = [self largeText];
    _icon = [[UIImageView alloc] initWithImage:[WQMAppIconService iconForBundleIdentifier:_bundleIdentifier displayName:_displayName]];
    _icon.contentMode = UIViewContentModeScaleAspectFit;
    _icon.layer.cornerRadius = 15;
    _icon.layer.cornerCurve = kCACornerCurveContinuous;
    _icon.clipsToBounds = YES;
    [_icon.widthAnchor constraintEqualToConstant:62].active = YES;
    [_icon.heightAnchor constraintEqualToConstant:62].active = YES;

    UILabel *name = WQMFlowLabel(_displayName, 24, UIFontWeightBold, WQMTheme.textPrimaryColor);
    name.font = WQMScaledFont(24, UIFontWeightBold, UIFontTextStyleTitle1, 44);
    name.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *bundle = WQMFlowLabel(_bundleIdentifier, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    bundle.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular] maximumPointSize:22];
    bundle.numberOfLines = large ? 0 : 1;
    bundle.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[name, bundle]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_icon, texts]];
    top.spacing = 14;
    top.alignment = UIStackViewAlignmentCenter;
    if (large) {
        top.axis = UILayoutConstraintAxisVertical;
        top.alignment = UIStackViewAlignmentLeading;
        top.spacing = 10;
    }
    UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[top]];
    wrap.layoutMargins = UIEdgeInsetsMake(0, 2, 0, 2);
    wrap.layoutMarginsRelativeArrangement = YES;
    return wrap;
}

/// "3 份备份 | 282 MB 共占用 | 8 分钟前 最近一次" in one card.
- (UIView *)statistics
{
    BOOL large = [self largeText];
    unsigned long long total = 0;
    for (WQMBackupRecord *backup in _backups) total += backup.totalBytes;
    BOOL any = _backups.count > 0;
    NSString *dash = @"—";
    NSArray<NSArray<NSString *> *> *items = @[
        @[[NSString localizedStringWithFormat:@"%lu", (unsigned long)_backups.count],
          large ? WQML(@"APP_BACKUPS_STAT_COUNT_LONG", @"份数") : WQML(@"APP_BACKUPS_STAT_COUNT", @"份备份")],
        @[any ? WQMFormatBytes(total) : dash, WQML(@"APP_BACKUPS_STAT_SIZE", @"共占用")],
        @[any ? WQMBackupRelativeText(_backups.firstObject.createdAt) : dash, WQML(@"APP_BACKUPS_STAT_LATEST", @"最近一次")],
    ];
    if (!_loaded) items = @[@[dash, items[0][1]], @[dash, items[1][1]], @[dash, items[2][1]]];
    NSMutableArray<UIView *> *views = [NSMutableArray new];
    for (NSArray<NSString *> *pair in items) {
        if (views.count) {
            UIView *line = [UIView new];
            line.backgroundColor = UIColor.separatorColor;
            CGFloat hair = 1.0 / MAX(self.traitCollection.displayScale, 1);
            [(large ? line.heightAnchor : line.widthAnchor) constraintEqualToConstant:hair].active = YES;
            [views addObject:line];
        }
        BOOL empty = [pair[0] isEqualToString:dash];
        UILabel *value = WQMFlowLabel(pair[0], large ? 21 : 17, UIFontWeightBold,
                                      empty ? UIColor.tertiaryLabelColor : WQMTheme.textPrimaryColor);
        value.font = WQMMotionTabularFont(value.font);
        value.adjustsFontForContentSizeCategory = NO;   // the page is built again when the text size changes
        value.numberOfLines = large ? 0 : 1;
        value.adjustsFontSizeToFitWidth = !large;
        value.minimumScaleFactor = 0.7;
        UILabel *caption = WQMFlowLabel(pair[1], 11.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        UIStackView *stat;
        if (large) {
            // One line each: what it is at the left, the figure at the right.
            value.textAlignment = NSTextAlignmentRight;
            [caption setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            stat = [[UIStackView alloc] initWithArrangedSubviews:@[caption, value]];
            stat.alignment = UIStackViewAlignmentFirstBaseline;
            stat.spacing = 12;
            stat.layoutMargins = UIEdgeInsetsMake(10, 0, 10, 0);
            stat.layoutMarginsRelativeArrangement = YES;
        } else {
            value.textAlignment = NSTextAlignmentCenter;
            caption.textAlignment = NSTextAlignmentCenter;
            caption.numberOfLines = 1;
            caption.adjustsFontSizeToFitWidth = YES;
            stat = [[UIStackView alloc] initWithArrangedSubviews:@[value, caption]];
            stat.axis = UILayoutConstraintAxisVertical;
            stat.spacing = 1;
            stat.layoutMargins = UIEdgeInsetsMake(0, 4, 0, 4);
            stat.layoutMarginsRelativeArrangement = YES;
        }
        stat.isAccessibilityElement = YES;
        stat.accessibilityLabel = pair[1];
        stat.accessibilityValue = empty ? WQML(@"APP_BACKUPS_STAT_NONE", @"无") : pair[0];
        [views addObject:stat];
    }
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:views];
    card.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    card.alignment = UIStackViewAlignmentFill;
    card.layoutMargins = large ? UIEdgeInsetsMake(4, 14, 4, 14) : UIEdgeInsetsMake(12, 4, 12, 4);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.accessibilityIdentifier = @"app.backups.stats";
    if (!large) {
        // Three equal columns.
        UIView *first = views.firstObject;
        for (UIView *view in views) {
            if (view != first && ![view isKindOfClass:UIStackView.class]) continue;
            if (view != first) [view.widthAnchor constraintEqualToAnchor:first.widthAnchor].active = YES;
        }
    }
    return card;
}

- (UIButton *)pillWithTitle:(NSString *)title symbol:(NSString *)symbol primary:(BOOL)primary
{
    UIButtonConfiguration *pill = primary ? [UIButtonConfiguration filledButtonConfiguration]
                                          : [UIButtonConfiguration plainButtonConfiguration];
    pill.title = title;
    pill.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    pill.background.backgroundColor = primary ? WQMTheme.inverseSurfaceColor : WQMTheme.surfaceColor;
    pill.baseForegroundColor = primary ? WQMTheme.inverseTextColor : WQMTheme.textPrimaryColor;
    pill.image = [UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]];
    pill.imagePadding = 7;
    pill.contentInsets = NSDirectionalEdgeInsetsMake(14, 12, 14, 12);
    pill.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = WQMScaledFont(15.5, UIFontWeightSemibold, UIFontTextStyleHeadline, 30);
        return result;
    };
    UIButton *button = [UIButton buttonWithConfiguration:pill primaryAction:nil];
    button.pointerInteractionEnabled = YES;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:50].active = YES;
    return button;
}

- (UIView *)buttons
{
    // Back up what the app holds now: the main action of the page.
    UIButton *backupNow = [self pillWithTitle:WQML(@"BACKUP_CURRENT_DATA", @"备份当前数据") symbol:@"plus" primary:YES];
    backupNow.accessibilityIdentifier = @"app.backups.backup-now";
    backupNow.accessibilityHint = WQML(@"BACKUP_CURRENT_DATA_HINT", @"先在设备上找到这个 App，再选择备份范围");
    [backupNow addTarget:self action:@selector(backupCurrentData) forControlEvents:UIControlEventTouchUpInside];
    UIButton *find = [self pillWithTitle:WQML(@"BACKUP_RECOVERY_TITLE", @"找回文件") symbol:@"doc.text.magnifyingglass" primary:NO];
    find.accessibilityIdentifier = @"app.backups.find-files";
    find.accessibilityHint = [NSString stringWithFormat:WQML(@"APP_BACKUPS_FIND_HINT", @"搜索“%@”的文件"), _displayName];
    [find addTarget:self action:@selector(openFileRecovery) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[backupNow, find]];
    row.spacing = 10;
    row.distribution = UIStackViewDistributionFillEqually;
    if ([self largeText]) row.axis = UILayoutConstraintAxisVertical;
    return row;
}

- (UIView *)emptyState
{
    UIView *disc = WQMMakeSymbolDisc(52, UIColor.tertiarySystemFillColor, @"externaldrive.badge.xmark", 22,
                                     UIImageSymbolWeightRegular, NULL);
    for (UIView *view in disc.subviews) view.tintColor = WQMTheme.textSecondaryColor;
    UILabel *title = WQMFlowLabel(WQML(@"BACKUPS_EMPTY_TITLE", @"还没有备份"), 16, UIFontWeightSemibold, WQMTheme.textPrimaryColor);
    NSString *detailText = [NSString stringWithFormat:@"%@\n%@", WQML(@"APP_BACKUPS_EMPTY_DETAIL", @"这个 App 的备份都已删除。"),
                            WQML(@"APP_BACKUPS_EMPTY_HINT", @"点「备份当前数据」留一份。")];
    UILabel *detail = WQMFlowLabel(detailText, 13.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    title.textAlignment = NSTextAlignmentCenter;
    detail.textAlignment = NSTextAlignmentCenter;
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:@[disc, title, detail]];
    card.axis = UILayoutConstraintAxisVertical;
    card.alignment = UIStackViewAlignmentCenter;
    card.spacing = 4;
    [card setCustomSpacing:12 afterView:disc];
    card.layoutMargins = UIEdgeInsetsMake(28, 20, 28, 20);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = 20;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.accessibilityIdentifier = @"app.backups.empty";
    return card;
}

#pragma mark Actions

- (void)backupCurrentData
{
    [_actions backupCurrentDataForBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

- (void)openFileRecovery
{
    [self.navigationController pushViewController:[[WQMBackupFileRecoveryViewController alloc] initWithQuery:_displayName]
                                         animated:YES];
}

@end
