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

/// The soft grey of the home screen's cards, shared by the panel's rows and tiles.
static UIColor *WQMActionsSoftColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.086 green:0.086 blue:0.094 alpha:1]
            : [UIColor colorWithRed:0.957 green:0.957 blue:0.965 alpha:1];
    }];
}

static UIColor *WQMActionsHairlineColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:1 alpha:0.12] : [UIColor colorWithWhite:0 alpha:0.08];
    }];
}

static UIFont *WQMActionsFont(CGFloat size, UIFontWeight weight, UIFontTextStyle style, CGFloat maximum)
{
    return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:[UIFont systemFontOfSize:size weight:weight]
                                                       maximumPointSize:maximum];
}

/// A symbol on a white disc, as the home screen draws app icons.
static UIView *WQMActionsDisc(NSString *symbol, CGFloat side)
{
    UIView *disc = [UIView new];
    disc.backgroundColor = UIColor.systemBackgroundColor;
    disc.layer.cornerRadius = side / 2;
    disc.userInteractionEnabled = NO;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:side * 0.38 weight:UIImageSymbolWeightMedium]]];
    image.tintColor = UIColor.labelColor;
    image.translatesAutoresizingMaskIntoConstraints = NO;
    [disc addSubview:image];
    [NSLayoutConstraint activateConstraints:@[
        [disc.widthAnchor constraintEqualToConstant:side],
        [disc.heightAnchor constraintEqualToConstant:side],
        [image.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
        [image.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
    ]];
    return disc;
}

/// A tappable grey card holding one action: a row (title and explanation
/// beside the disc) or a tile (title under the disc).
@interface WQMActionCard : UIControl
- (instancetype)initWithTitle:(NSString *)title subtitle:(nullable NSString *)subtitle
                       symbol:(NSString *)symbol tile:(BOOL)tile;
@end

@implementation WQMActionCard

- (instancetype)initWithTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol tile:(BOOL)tile
{
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.backgroundColor = WQMActionsSoftColor();
        self.layer.cornerRadius = tile ? 22 : 28;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityLabel = title;
        self.accessibilityHint = subtitle;

        UIView *disc = WQMActionsDisc(symbol, tile ? 42 : 44);
        UILabel *titleLabel = [UILabel new];
        titleLabel.text = title;
        titleLabel.textColor = UIColor.labelColor;
        titleLabel.numberOfLines = 0;
        titleLabel.font = tile ? WQMActionsFont(12.5, UIFontWeightMedium, UIFontTextStyleFootnote, 26)
                               : WQMActionsFont(15.5, UIFontWeightSemibold, UIFontTextStyleBody, 32);
        titleLabel.textAlignment = tile ? NSTextAlignmentCenter : NSTextAlignmentNatural;

        UIStackView *stack;
        if (tile) {
            stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, titleLabel]];
            stack.axis = UILayoutConstraintAxisVertical;
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 10;
        } else {
            UILabel *subtitleLabel = [UILabel new];
            subtitleLabel.text = subtitle;
            subtitleLabel.textColor = UIColor.secondaryLabelColor;
            subtitleLabel.numberOfLines = 0;
            subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
            subtitleLabel.adjustsFontForContentSizeCategory = YES;
            UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, subtitleLabel]];
            texts.axis = UILayoutConstraintAxisVertical;
            texts.spacing = 2;
            UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward"
                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
            chevron.tintColor = UIColor.tertiaryLabelColor;
            [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts, chevron]];
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 14;
        }
        stack.userInteractionEnabled = NO;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        CGFloat inset = tile ? 16 : 12;
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:inset],
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:tile ? 8 : 12],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:tile ? -8 : -18],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-inset],
        ]];
    }
    return self;
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [WQMTheme animatePress:self pressed:highlighted];
}

@end

@implementation WQMAppActionsViewController {
    WQMAppModel *_app;
    UIScrollView *_scrollView;
    UIStackView *_stack;
    BOOL _didEnter;
    CFTimeInterval _enteredAt;
    /// 「当前情况」：体积、7 天变化、备份、缓存与回收站，点按后关闭面板再跳转。
    WQMAppCompactOverviewView *_overviewView;
    WQMAppPanelSummaryLoader *_summaryLoader;
    WQMAppPanelSummary *_summary;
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
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    self.sheetPresentationController.detents = @[
        UISheetPresentationControllerDetent.mediumDetent,
        UISheetPresentationControllerDetent.largeDetent,
    ];
    self.sheetPresentationController.prefersGrabberVisible = YES;
    self.sheetPresentationController.preferredCornerRadius = WQMTheme.largeRadius;
    self.sheetPresentationController.prefersScrollingExpandsWhenScrolledToEdge = YES;

    _stack = [UIStackView new];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 10;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView = [UIScrollView new];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:_scrollView];
    [_scrollView addSubview:_stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = _scrollView.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:28],
        [_stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [_stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [_stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-32],
        [_stack.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor constant:-40],
    ]];
    _summaryLoader = [WQMAppPanelSummaryLoader new];
    __weak typeof(self) weakSelf = self;
    void (^apply)(WQMAppPanelSummary *) = ^(WQMAppPanelSummary *summary) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_summary = summary;
        [self->_overviewView updateWithSummary:summary];
    };
    [_summaryLoader loadForApp:_app progress:apply completion:apply];
    [self buildContent];
    // The tiles change from three to two columns at accessibility text sizes.
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class]
                       withTarget:self
                           action:@selector(buildContent)];
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_didEnter) return;
    _didEnter = YES;
    _enteredAt = CACurrentMediaTime();
    [self playEntrance];
}

/// As the panel comes up its blocks rise into place one after another, and the app's icon pops.
/// Layer animations, not view ones: the panel is not on screen yet when this runs,
/// and a view animation started that early ends at once.
- (void)playEntrance
{
    if (WQMTheme.shouldReduceMotion) return;
    CFTimeInterval now = CACurrentMediaTime();
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithControlPoints:0.22 :1 :0.36 :1];
    NSArray<UIView *> *blocks = _stack.arrangedSubviews;
    [blocks enumerateObjectsUsingBlock:^(UIView *block, NSUInteger index, __unused BOOL *stop) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0;
        fade.toValue = @1;
        CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        rise.fromValue = @20;
        rise.toValue = @0;
        CAAnimationGroup *enter = [CAAnimationGroup animation];
        enter.animations = @[fade, rise];
        enter.duration = 0.5;
        // Late enough that the sheet has uncovered a block before it comes in.
        enter.beginTime = now + 0.16 + index * 0.055;
        enter.fillMode = kCAFillModeBackwards;
        enter.timingFunction = ease;
        [block.layer addAnimation:enter forKey:@"wqm.enter"];
    }];
    UIView *header = blocks.firstObject;
    UIView *disc = [header isKindOfClass:UIStackView.class] ? ((UIStackView *)header).arrangedSubviews.firstObject : nil;
    if (!disc) return;
    CASpringAnimation *pop = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.6;
    pop.toValue = @1;
    pop.mass = 1;
    pop.stiffness = 260;
    pop.damping = 17;
    pop.duration = pop.settlingDuration;
    pop.beginTime = now + 0.18;
    pop.fillMode = kCAFillModeBackwards;
    [disc.layer addAnimation:pop forKey:@"wqm.pop"];
}

- (BOOL)usesAccessibilityTextSize
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

- (void)buildContent
{
    for (UIView *view in _stack.arrangedSubviews.copy) [view removeFromSuperview];
    BOOL large = [self usesAccessibilityTextSize];

    UIView *header = [self headerView];
    UIView *meta = [self metaView];
    UIView *overview = [self overviewView];
    UIStackView *pills = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self pillWithTitle:WQML(@"QUICK_BACKUP", @"快速备份") subtitle:WQML(@"QUICK_BACKUP_SUB", @"Documents 和 Library")
                     symbol:@"arrow.down.doc" primary:YES action:WQMAppActionQuickBackup],
        [self pillWithTitle:WQML(@"FULL_BACKUP", @"完整备份") subtitle:WQML(@"FULL_BACKUP_SUB", @"额外包含 tmp")
                     symbol:@"externaldrive.badge.plus" primary:NO action:WQMAppActionFullBackup],
    ]];
    pills.spacing = 12;
    pills.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    pills.distribution = large ? UIStackViewDistributionFill : UIStackViewDistributionFillEqually;

    UIView *restore = [self cardWithTitle:WQML(@"WORKBENCH_TITLE", @"恢复工作台") subtitle:WQML(@"WORKBENCH_ACTION_SUB", @"校验备份并预览恢复范围")
                                   symbol:@"arrow.triangle.2.circlepath" tile:NO action:WQMAppActionRestore];
    UIView *space = [self cardWithTitle:WQML(@"LENS_TITLE", @"空间透镜") subtitle:WQML(@"LENS_SUB", @"查看容器里谁占空间")
                                 symbol:@"circle.grid.2x2" tile:NO action:WQMAppActionInspectSpace];

    NSArray<UIView *> *tiles = @[
        [self cardWithTitle:WQML(@"CUSTOM_BACKUP", @"自定义备份") subtitle:WQML(@"CUSTOM_BACKUP_SUBTITLE", @"选择需要保留的目录")
                     symbol:@"folder.badge.gearshape" tile:YES action:WQMAppActionCustomBackup],
        [self cardWithTitle:WQML(@"FILE_FINDER", @"文件查找") subtitle:WQML(@"FILE_FINDER_SUBTITLE", @"大文件、搜索与类型筛选")
                     symbol:@"doc.text.magnifyingglass" tile:YES action:WQMAppActionFindFiles],
        [self cardWithTitle:WQML(@"EXPORT_CENTER_TITLE", @"数据导出") subtitle:WQML(@"EXPORT_CENTER_SUBTITLE", @"按类型选择并批量导出文件")
                     symbol:@"square.and.arrow.up.on.square" tile:YES action:WQMAppActionExportCenter],
        [self cardWithTitle:WQML(@"COPY_BUNDLE", @"复制 Bundle ID") subtitle:_app.bundleIdentifier
                     symbol:@"doc.on.doc" tile:YES action:WQMAppActionCopyBundleID],
        [self cardWithTitle:WQML(@"APP_REFRESH_ONE", @"刷新这个 App") subtitle:WQML(@"APP_REFRESH_ONE_SUB", @"重新核对身份与统计大小")
                     symbol:@"arrow.clockwise" tile:YES action:WQMAppActionRefresh],
        [self cardWithTitle:WQML(@"ACCESS_TITLE", @"访问能力") subtitle:WQML(@"ACCESS_SETTINGS_SUB", @"检查受限原因与导出脱敏报告")
                     symbol:@"stethoscope" tile:YES action:WQMAppActionDiagnose],
    ];
    UIView *grid = [self gridWithViews:tiles columns:large ? 2 : 3];

    for (UIView *view in @[header, meta, overview, pills,
                           [self sectionLabel:WQML(@"APP_ACTIONS_RESTORE_SECTION", @"恢复与查看")], restore, space,
                           [self sectionLabel:WQML(@"APP_ACTIONS_MORE_SECTION", @"更多")], grid]) {
        [_stack addArrangedSubview:view];
    }
    [_stack setCustomSpacing:6 afterView:header];
    [_stack setCustomSpacing:12 afterView:meta];
    [_stack setCustomSpacing:22 afterView:overview];
    // Rebuilt while the panel is still coming up: the new blocks make the entrance too.
    if (_didEnter && CACurrentMediaTime() - _enteredAt < 0.3) [self playEntrance];
}

#pragma mark Pieces

- (UIView *)headerView
{
    UIView *disc = [UIView new];
    disc.backgroundColor = WQMActionsSoftColor();
    disc.layer.cornerRadius = 32;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [WQMAppIconService iconForBundleIdentifier:_app.bundleIdentifier displayName:_app.displayName]];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [disc addSubview:icon];
    [NSLayoutConstraint activateConstraints:@[
        [disc.widthAnchor constraintEqualToConstant:64],
        [disc.heightAnchor constraintEqualToConstant:64],
        [icon.widthAnchor constraintEqualToConstant:44],
        [icon.heightAnchor constraintEqualToConstant:44],
        [icon.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
    ]];

    UILabel *name = [UILabel new];
    name.text = _app.displayName ?: _app.bundleIdentifier;
    name.font = WQMActionsFont(22, UIFontWeightSemibold, UIFontTextStyleTitle2, 40);
    name.textColor = UIColor.labelColor;
    name.numberOfLines = 0;
    name.accessibilityTraits = UIAccessibilityTraitHeader;

    UILabel *bundle = [UILabel new];
    bundle.text = _app.bundleIdentifier.length ? _app.bundleIdentifier : WQML(@"NO_BUNDLE_ID", @"无 Bundle ID");
    bundle.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular] maximumPointSize:22];
    bundle.textColor = UIColor.secondaryLabelColor;
    // One line with "复制" beside it; long identifiers lose their middle.
    // At accessibility sizes it wraps instead, with "复制" on the next line.
    BOOL wraps = [self usesAccessibilityTextSize];
    bundle.numberOfLines = wraps ? 0 : 1;
    bundle.lineBreakMode = wraps ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;
    [bundle setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 1
                                            forAxis:UILayoutConstraintAxisHorizontal];
    NSMutableArray<UIView *> *bundleRow = [@[bundle] mutableCopy];
    if (_app.bundleIdentifier.length) {
        UIButtonConfiguration *copy = [UIButtonConfiguration plainButtonConfiguration];
        copy.title = WQML(@"APP_ACTIONS_COPY_SHORT", @"复制");
        copy.baseForegroundColor = UIColor.labelColor;
        copy.background.backgroundColor = WQMActionsSoftColor();
        copy.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        copy.contentInsets = NSDirectionalEdgeInsetsMake(3, 9, 3, 9);
        copy.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
            NSMutableDictionary *attributes = [incoming mutableCopy];
            attributes[NSFontAttributeName] = WQMActionsFont(12, UIFontWeightSemibold, UIFontTextStyleCaption1, 22);
            return attributes;
        };
        UIButton *copyButton = [UIButton buttonWithConfiguration:copy primaryAction:nil];
        copyButton.tag = WQMAppActionCopyBundleID;
        copyButton.accessibilityIdentifier = @"app.action.copyBundleID.inline";
        copyButton.accessibilityLabel = WQML(@"COPY_BUNDLE", @"复制 Bundle ID");
        [copyButton addTarget:self action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
        [copyButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [copyButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [bundleRow addObject:copyButton];
    }
    // "复制" right after the identifier, not pushed to the far edge.
    [bundle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (![self usesAccessibilityTextSize]) [bundleRow addObject:[UIView new]];
    UIStackView *bundleStack = [[UIStackView alloc] initWithArrangedSubviews:bundleRow];
    bundleStack.spacing = 8;
    bundleStack.alignment = UIStackViewAlignmentCenter;
    if ([self usesAccessibilityTextSize]) {
        bundleStack.axis = UILayoutConstraintAxisVertical;
        bundleStack.alignment = UIStackViewAlignmentLeading;
    }
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[name, bundleStack]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 4;

    UIButtonConfiguration *close = [UIButtonConfiguration plainButtonConfiguration];
    close.image = [UIImage systemImageNamed:@"xmark"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]];
    close.baseForegroundColor = UIColor.secondaryLabelColor;
    close.background.backgroundColor = WQMActionsSoftColor();
    close.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *closeButton = [UIButton buttonWithConfiguration:close primaryAction:nil];
    closeButton.accessibilityIdentifier = @"app.action.close";
    closeButton.accessibilityLabel = WQML(@"CLOSE", @"关闭");
    [closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [closeButton.widthAnchor constraintEqualToConstant:44],
        [closeButton.heightAnchor constraintEqualToConstant:44],
    ]];

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts, closeButton]];
    header.spacing = 14;
    header.alignment = UIStackViewAlignmentTop;
    [texts setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    return header;
}

/// Size, source and access as one grey line under the header; growth lives in the overview.
- (UIView *)metaView
{
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    UIFont *font = WQMActionsFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    NSDictionary *plain = @{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.secondaryLabelColor};
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:_app.formattedSize];
    [parts addObject:self.systemApp ? WQML(@"APP_SOURCE_SYSTEM", @"系统") : WQML(@"APP_SOURCE_THIRD_PARTY", @"第三方")];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:[parts componentsJoinedByString:@" · "]
                                                                 attributes:plain]];
    if (!_app.accessAvailable) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" · " attributes:plain]];
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:WQML(@"APP_LEGEND_LIMITED", @"访问受限")
                attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.systemOrangeColor}]];
    }
    UILabel *label = [UILabel new];
    label.attributedText = text;
    label.numberOfLines = 0;
    label.accessibilityIdentifier = @"app.action.meta";
    return label;
}

/// 「当前情况」四格：7 天变化 / 备份 / 缓存 / 回收站（回收站为空时是数据）。
- (UIView *)overviewView
{
    _overviewView = [WQMAppCompactOverviewView new];
    _overviewView.columns = [self usesAccessibilityTextSize] ? 2 : 4;
    __weak typeof(self) weakSelf = self;
    _overviewView.routeHandler = ^(WQMAppPanelRoute route) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        void (^handler)(NSInteger) = self.overviewHandler;
        [self dismissViewControllerAnimated:YES completion:^{
            [self notifyDismissal];
            if (handler) handler((NSInteger)route);
        }];
        if (self.willDismissHandler) self.willDismissHandler(self.transitionCoordinator);
    };
    if (_summary) [_overviewView updateWithSummary:_summary];
    return _overviewView;
}

- (UIButton *)pillWithTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol
                    primary:(BOOL)primary action:(WQMAppAction)action
{
    // The primary pill is Liquid Glass; the other is plain with our own colours
    // (the filled style recolours its text inside a sheet).
    UIButtonConfiguration *pill = primary ? [UIButtonConfiguration glassButtonConfiguration]
                                          : [UIButtonConfiguration plainButtonConfiguration];
    pill.title = title;
    pill.subtitle = subtitle;
    pill.image = [UIImage systemImageNamed:symbol];
    pill.imagePadding = 8;
    pill.titlePadding = 1;
    pill.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    pill.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    pill.contentInsets = NSDirectionalEdgeInsetsMake(14, 14, 14, 14);
    pill.baseForegroundColor = UIColor.labelColor;
    if (!primary) {
        pill.background.backgroundColor = UIColor.systemBackgroundColor;
        pill.background.strokeColor = WQMActionsHairlineColor();
        pill.background.strokeWidth = 1;
    }
    pill.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMActionsFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 30);
        return attributes;
    };
    pill.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMActionsFont(11, UIFontWeightRegular, UIFontTextStyleCaption2, 22);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:pill primaryAction:nil];
    button.tag = action;
    button.accessibilityIdentifier = WQMAppActionAccessibilityIdentifier(action);
    [button addTarget:self action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:62].active = YES;
    return button;
}

- (UIView *)cardWithTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol
                     tile:(BOOL)tile action:(WQMAppAction)action
{
    WQMActionCard *card = [[WQMActionCard alloc] initWithTitle:title subtitle:subtitle symbol:symbol tile:tile];
    card.tag = action;
    card.accessibilityIdentifier = WQMAppActionAccessibilityIdentifier(action);
    [card addTarget:self action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
    return card;
}

- (UIView *)gridWithViews:(NSArray<UIView *> *)views columns:(NSUInteger)columns
{
    UIStackView *grid = [UIStackView new];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 10;
    for (NSUInteger start = 0; start < views.count; start += columns) {
        NSMutableArray<UIView *> *row = [[views subarrayWithRange:NSMakeRange(start, MIN(columns, views.count - start))] mutableCopy];
        // Keep a short last row in the same columns.
        while (row.count < columns) [row addObject:[UIView new]];
        UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:row];
        line.spacing = 10;
        line.distribution = UIStackViewDistributionFillEqually;
        line.alignment = UIStackViewAlignmentFill;
        [grid addArrangedSubview:line];
    }
    return grid;
}

- (UIView *)sectionLabel:(NSString *)text
{
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = UIColor.secondaryLabelColor;
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    // Room above the section, then the label sits close to its cards.
    UIView *holder = [UIView new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [holder addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:holder.topAnchor constant:24],
        [label.bottomAnchor constraintEqualToAnchor:holder.bottomAnchor],
        [label.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor constant:4],
        [label.trailingAnchor constraintEqualToAnchor:holder.trailingAnchor],
    ]];
    return holder;
}

#pragma mark Actions

- (void)dealloc
{
    [_summaryLoader cancel];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    // A swipe down closes the panel without any of the handlers below.
    if (self.isBeingDismissed || !self.presentingViewController) [self notifyDismissal];
}

- (void)notifyDismissal
{
    [_summaryLoader cancel];
    dispatch_block_t handler = self.dismissalHandler;
    self.dismissalHandler = nil;
    if (handler) handler();
}

- (void)closeTapped
{
    dispatch_block_t closed = self.closeHandler;
    [self dismissViewControllerAnimated:YES completion:^{
        [self notifyDismissal];
        if (closed) closed();
    }];
    if (self.willDismissHandler) self.willDismissHandler(self.transitionCoordinator);
}

- (void)actionTapped:(UIControl *)sender
{
    WQMAppAction action = (WQMAppAction)sender.tag;
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    void (^handler)(WQMAppAction) = self.actionHandler;
    [self dismissViewControllerAnimated:YES completion:^{
        [self notifyDismissal];
        if (handler) handler(action);
    }];
    if (self.willDismissHandler) self.willDismissHandler(self.transitionCoordinator);
}

@end
