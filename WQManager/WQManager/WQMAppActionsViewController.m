#import "WQMAppActionsViewController.h"
#import "WQMAppIconService.h"
#import "WQMAppModel.h"
#import "WQMAppOverviewView.h"
#import "WQMAppPanelSummary.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

static NSString *WQMAppActionAccessibilityIdentifier(WQMAppAction action)
{
    switch (action) {
        case WQMAppActionQuickBackup: return @"app.action.quickBackup";
        case WQMAppActionFullBackup: return @"app.action.fullBackup";
        case WQMAppActionRestore: return @"app.action.restore";
        case WQMAppActionInspectSpace: return @"app.action.inspectSpace";
        case WQMAppActionCopyBundleID: return @"app.action.copyBundleID";
        case WQMAppActionFindFiles: return @"app.action.findFiles";
        case WQMAppActionCustomBackup: return @"app.action.customBackup";
        case WQMAppActionExportCenter: return @"app.action.exportCenter";
        case WQMAppActionRefresh: return @"app.action.refresh";
        case WQMAppActionDiagnose: return @"app.action.diagnose";
    }
    return @"app.action.unknown";
}

@implementation WQMAppActionsViewController {
    WQMAppModel *_app;
    UIScrollView *_scrollView;
    UIStackView *_advancedStack;
    UIButton *_moreToolsButton;
    NSUInteger _advancedActionCount;
    BOOL _moreToolsExpanded;
    WQMAppCompactOverviewView *_overviewView;
    UIStackView *_contentStack;
    CGFloat _fittingContentHeight;
    WQMAppPanelSummaryLoader *_summaryLoader;
}

- (instancetype)initWithApp:(WQMAppModel *)app
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _app = app;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    self.sheetPresentationController.detents = @[
        UISheetPresentationControllerDetent.mediumDetent,
        UISheetPresentationControllerDetent.largeDetent,
    ];
    self.sheetPresentationController.prefersGrabberVisible = YES;
    self.sheetPresentationController.preferredCornerRadius = WQMTheme.largeRadius;
    self.sheetPresentationController.prefersScrollingExpandsWhenScrolledToEdge = YES;

    UIImageView *icon = [UIImageView new];
    icon.image = [WQMAppIconService iconForBundleIdentifier:_app.bundleIdentifier
                                                 displayName:_app.displayName];
    icon.tintColor = WQMTheme.textPrimaryColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.layer.cornerRadius = 15;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    [icon.widthAnchor constraintEqualToConstant:58].active = YES;
    [icon.heightAnchor constraintEqualToConstant:58].active = YES;

    UILabel *name = [UILabel new];
    name.text = _app.displayName;
    name.font = [WQMTheme titleFont];
    name.textColor = WQMTheme.textPrimaryColor;

    UILabel *detail = [UILabel new];
    detail.text = [NSString stringWithFormat:@"%@\n%@", _app.formattedSize, _app.bundleIdentifier];
    detail.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    detail.textColor = WQMTheme.textSecondaryColor;
    detail.numberOfLines = 2;

    UIStackView *nameStack = [[UIStackView alloc] initWithArrangedSubviews:@[name, detail]];
    nameStack.axis = UILayoutConstraintAxisVertical;
    nameStack.spacing = 4;

    _overviewView = [WQMAppCompactOverviewView new];
    [_overviewView.widthAnchor constraintEqualToConstant:150].active = YES;
    __weak typeof(self) weakSelf = self;
    _overviewView.routeHandler = ^(WQMAppPanelRoute route) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        void (^handler)(NSInteger) = self.overviewHandler;
        [self dismissViewControllerAnimated:YES completion:^{
            [self notifyDismissal];
            if (handler) handler((NSInteger)route);
        }];
    };
    // 概览放在名字右边（不再单独占一行），下面的备份/恢复按钮回到原来的位置。
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[icon, nameStack, _overviewView]];
    header.axis = UILayoutConstraintAxisHorizontal;
    header.alignment = UIStackViewAlignmentCenter;
    header.spacing = 14;
    [nameStack setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                               forAxis:UILayoutConstraintAxisHorizontal];

    _summaryLoader = [WQMAppPanelSummaryLoader new];
    [_summaryLoader loadForApp:_app progress:^(WQMAppPanelSummary *summary) {
        __strong typeof(weakSelf) self = weakSelf;
        [self->_overviewView updateWithSummary:summary];
    } completion:^(WQMAppPanelSummary *summary) {
        __strong typeof(weakSelf) self = weakSelf;
        [self->_overviewView updateWithSummary:summary];
    }];

    UIButton *quick = [self actionButtonWithTitle:WQML(@"QUICK_BACKUP", @"快速备份")
                                         subtitle:WQML(@"QUICK_BACKUP_SUB", @"Documents 和 Library")
                                           symbol:@"arrow.up.doc.fill"
                                          primary:YES
                                           action:WQMAppActionQuickBackup];
    UIButton *full = [self actionButtonWithTitle:WQML(@"FULL_BACKUP", @"完整备份")
                                        subtitle:WQML(@"FULL_BACKUP_SUB", @"额外包含 tmp")
                                          symbol:@"externaldrive.fill.badge.plus"
                                         primary:NO
                                          action:WQMAppActionFullBackup];
    UIButton *restore = [self actionButtonWithTitle:WQML(@"WORKBENCH_TITLE", @"恢复工作台")
                                           subtitle:WQML(@"WORKBENCH_ACTION_SUB", @"校验备份并预览恢复范围")
                                             symbol:@"arrow.triangle.2.circlepath"
                                            primary:NO
                                             action:WQMAppActionRestore];
    UIButton *space = [self actionButtonWithTitle:WQML(@"LENS_TITLE", @"空间透镜")
                                         subtitle:WQML(@"LENS_SUB", @"查看容器里谁占空间")
                                           symbol:@"circle.grid.2x2"
                                          primary:NO
                                           action:WQMAppActionInspectSpace];
    UIButton *find = [self actionButtonWithTitle:WQML(@"FILE_FINDER", @"文件查找")
                                        subtitle:WQML(@"FILE_FINDER_SUBTITLE", @"大文件、搜索与类型筛选")
                                          symbol:@"doc.text.magnifyingglass" primary:NO action:WQMAppActionFindFiles];
    UIButton *custom = [self actionButtonWithTitle:WQML(@"CUSTOM_BACKUP", @"自定义备份")
                                          subtitle:WQML(@"CUSTOM_BACKUP_SUBTITLE", @"选择需要保留的目录")
                                            symbol:@"folder.badge.gearshape" primary:NO action:WQMAppActionCustomBackup];
    UIButton *export = [self actionButtonWithTitle:WQML(@"EXPORT_CENTER_TITLE", @"数据导出")
                                          subtitle:WQML(@"EXPORT_CENTER_SUBTITLE", @"按类型选择并批量导出文件")
                                            symbol:@"square.and.arrow.up.on.square" primary:NO action:WQMAppActionExportCenter];
    UIButton *copy = [self actionButtonWithTitle:WQML(@"COPY_BUNDLE", @"复制 Bundle ID")
                                        subtitle:_app.bundleIdentifier
                                          symbol:@"doc.on.doc"
                                         primary:NO
                                          action:WQMAppActionCopyBundleID];

    UIButton *refresh = [self actionButtonWithTitle:WQML(@"APP_REFRESH_ONE", @"刷新这个 App") subtitle:WQML(@"APP_REFRESH_ONE_SUB", @"重新核对身份与统计大小") symbol:@"arrow.clockwise" primary:NO action:WQMAppActionRefresh];
    UIButton *diagnose = [self actionButtonWithTitle:WQML(@"ACCESS_TITLE", @"访问能力") subtitle:WQML(@"ACCESS_SETTINGS_SUB", @"检查受限原因与导出脱敏报告") symbol:@"stethoscope" primary:NO action:WQMAppActionDiagnose];
    NSArray<UIButton *> *advancedButtons = @[custom, find, export, refresh, diagnose, copy];
    _advancedActionCount = advancedButtons.count;

    UILabel *advancedTitle = [UILabel new];
    advancedTitle.text = WQML(@"APP_ACTIONS_MORE_TITLE", @"更多工具");
    advancedTitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    advancedTitle.textColor = WQMTheme.textSecondaryColor;
    advancedTitle.accessibilityIdentifier = @"app.action.moreTitle";

    UIStackView *advancedStack = [[UIStackView alloc] initWithArrangedSubviews:
        [@[advancedTitle] arrayByAddingObjectsFromArray:advancedButtons]];
    advancedStack.axis = UILayoutConstraintAxisVertical;
    advancedStack.spacing = 10;
    advancedStack.hidden = YES;
    advancedStack.alpha = 0;
    _advancedStack = advancedStack;

    NSString *moreSubtitle = [NSString stringWithFormat:
        WQML(@"APP_ACTIONS_MORE_SUBTITLE", @"自定义备份、文件查找、访问能力等 %lu 项"),
        (unsigned long)_advancedActionCount];
    UIButton *more = [self configuredButtonWithTitle:WQML(@"APP_ACTIONS_MORE_TITLE", @"更多工具")
                                            subtitle:moreSubtitle
                                              symbol:@"ellipsis.circle"
                                             primary:NO];
    more.accessibilityIdentifier = @"app.action.more";
    more.accessibilityLabel = [NSString stringWithFormat:
        WQML(@"APP_ACTIONS_MORE_A11Y", @"更多工具，共 %lu 项"), (unsigned long)_advancedActionCount];
    [more addTarget:self action:@selector(toggleMoreTools:) forControlEvents:UIControlEventTouchUpInside];
    _moreToolsButton = more;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        header, quick, full, restore, space, more, advancedStack
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [stack setCustomSpacing:18 afterView:header];
    _contentStack = stack;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsVerticalScrollIndicator = YES;
    scroll.alwaysBounceVertical = YES;
    // 卡片不要贴着 sheet 底边，滚到底时最后一项下面也留出空间。
    scroll.contentInset = UIEdgeInsetsMake(0, 0, 12, 0);
    scroll.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, 12, 0);
    _scrollView = scroll;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-36],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-2],
    ]];
    UILayoutGuide *guide = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:18],
        [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-18],
        [quick.heightAnchor constraintGreaterThanOrEqualToConstant:60],
        [full.heightAnchor constraintGreaterThanOrEqualToConstant:60],
        [restore.heightAnchor constraintGreaterThanOrEqualToConstant:60],
        [space.heightAnchor constraintGreaterThanOrEqualToConstant:60],
        [more.heightAnchor constraintGreaterThanOrEqualToConstant:60],
        [copy.heightAnchor constraintGreaterThanOrEqualToConstant:56],
    ]];
    for (UIButton *button in advancedButtons) {
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:60].active = YES;
    }
    [WQMTheme animateEntrance:stack delay:0.02];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    [self updateFittingDetentIfNeeded];
#if DEBUG
    static BOOL expandedForFixture;
    if (!expandedForFixture &&
        [NSProcessInfo.processInfo.environment[@"WQM_UI_PANEL_EXPAND"] boolValue] &&
        self.view.window) {
        expandedForFixture = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self toggleMoreTools:self->_moreToolsButton]; });
    }
#endif
}

/// medium detent 比内容矮，最后一张卡会被 sheet 边缘切掉。
/// 这里按内容实际高度申请一个自定义 detent：能放下就全部显示，
/// 放不下（内容超过屏幕）时仍然可滚动，并保留 large 供展开。
- (void)updateFittingDetentIfNeeded
{
    UISheetPresentationController *sheet = self.sheetPresentationController;
    if (!sheet || !_contentStack) return;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) return;

    CGSize fitted = [_contentStack systemLayoutSizeFittingSize:CGSizeMake(width - 36, CGFLOAT_MAX)
                       withHorizontalFittingPriority:UILayoutPriorityRequired
                             verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    // 上内边距 18 + 下贴齐安全区 2；其余留白交给底部安全区，不能再额外加。
    CGFloat height = ceil(fitted.height) + 18 + 2;
    if (fabs(height - _fittingContentHeight) < 1.0 && sheet.detents.count) return;
    _fittingContentHeight = height;

    UISheetPresentationControllerDetent *fit =
        [UISheetPresentationControllerDetent customDetentWithIdentifier:@"wqm.content"
                                                               resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            return MIN(context.maximumDetentValue, height);
        }];
    sheet.detents = @[fit, UISheetPresentationControllerDetent.largeDetent];
    // 展开「更多工具」时页面主动停在 large，这里不要把它抢回来。
    if (!_moreToolsExpanded) sheet.selectedDetentIdentifier = fit.identifier;
    sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
}

- (UIButton *)actionButtonWithTitle:(NSString *)title
                           subtitle:(NSString *)subtitle
                             symbol:(NSString *)symbol
                            primary:(BOOL)primary
                             action:(WQMAppAction)action
{
    UIButton *button = [self configuredButtonWithTitle:title
                                               subtitle:subtitle
                                                 symbol:symbol
                                                primary:primary];
    button.tag = action;
    button.accessibilityIdentifier = WQMAppActionAccessibilityIdentifier(action);
    [button addTarget:self action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIButton *)configuredButtonWithTitle:(NSString *)title
                               subtitle:(NSString *)subtitle
                                 symbol:(NSString *)symbol
                                primary:(BOOL)primary
{
    UIButtonConfiguration *configuration = primary
        ? [UIButtonConfiguration filledButtonConfiguration]
        : [UIButtonConfiguration grayButtonConfiguration];
    configuration.title = title;
    configuration.subtitle = subtitle;
    configuration.image = [UIImage systemImageNamed:symbol];
    configuration.imagePlacement = NSDirectionalRectEdgeLeading;
    configuration.imagePadding = 12;
    configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(10, 14, 10, 14);
    configuration.baseBackgroundColor = primary ? WQMTheme.inverseSurfaceColor : WQMTheme.surfaceColor;
    configuration.baseForegroundColor = primary ? WQMTheme.inverseTextColor : WQMTheme.textPrimaryColor;
    configuration.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary *updated = [attributes mutableCopy];
        updated[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        return updated;
    };
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    return button;
}

- (void)toggleMoreTools:(UIButton *)sender
{
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    _moreToolsExpanded = !_moreToolsExpanded;
    UISheetPresentationController *sheet = self.sheetPresentationController;

    if (_moreToolsExpanded) {
        UIButtonConfiguration *configuration = _moreToolsButton.configuration;
        configuration.title = WQML(@"APP_ACTIONS_LESS_TITLE", @"收起工具");
        configuration.subtitle = WQML(@"APP_ACTIONS_LESS_SUBTITLE", @"返回常用操作");
        configuration.image = [UIImage systemImageNamed:@"chevron.up.circle"];
        _moreToolsButton.configuration = configuration;
        _moreToolsButton.accessibilityLabel = WQML(@"APP_ACTIONS_LESS_A11Y", @"收起更多工具");

        _advancedStack.hidden = NO;
        _advancedStack.alpha = 0;
        [sheet animateChanges:^{
            sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
        }];
        [UIView animateWithDuration:0.28 delay:0.08 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self->_advancedStack.alpha = 1;
        } completion:^(__unused BOOL finished) {
            UIView *first = self->_advancedStack.arrangedSubviews.firstObject;
            UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, first);
            CGRect target = [self->_scrollView convertRect:first.bounds fromView:first];
            [self->_scrollView scrollRectToVisible:target animated:YES];
        }];
        return;
    }

    UIButtonConfiguration *configuration = _moreToolsButton.configuration;
    configuration.title = WQML(@"APP_ACTIONS_MORE_TITLE", @"更多工具");
    configuration.subtitle = [NSString stringWithFormat:
        WQML(@"APP_ACTIONS_MORE_SUBTITLE", @"自定义备份、文件查找、访问能力等 %lu 项"),
        (unsigned long)_advancedActionCount];
    configuration.image = [UIImage systemImageNamed:@"ellipsis.circle"];
    _moreToolsButton.configuration = configuration;
    _moreToolsButton.accessibilityLabel = [NSString stringWithFormat:
        WQML(@"APP_ACTIONS_MORE_A11Y", @"更多工具，共 %lu 项"), (unsigned long)_advancedActionCount];
    [UIView animateWithDuration:0.18 animations:^{
        self->_advancedStack.alpha = 0;
    } completion:^(__unused BOOL finished) {
        self->_advancedStack.hidden = YES;
        [sheet animateChanges:^{
            sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
        }];
        UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, self->_moreToolsButton);
    }];
}

- (void)dealloc
{
    [_summaryLoader cancel];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || !self.presentingViewController) [self notifyDismissal];
}

- (void)notifyDismissal
{
    [_summaryLoader cancel];
    dispatch_block_t handler = self.dismissalHandler;
    self.dismissalHandler = nil;
    if (handler) handler();
}

- (void)actionTapped:(UIButton *)sender
{
    WQMAppAction action = (WQMAppAction)sender.tag;
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    void (^handler)(WQMAppAction) = self.actionHandler;
    [self dismissViewControllerAnimated:YES completion:^{
        [self notifyDismissal];
        if (handler) handler(action);
    }];
}

@end

