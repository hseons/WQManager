#import "WQMAppBackupsViewController.h"
#import "WQMAppIconService.h"
#import "WQMBackupActionsPresenter.h"
#import "WQMBackupFileRecoveryViewController.h"
#import "WQMBackupListCells.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMTheme.h"

/// One row of the page: a day heading or a backup inside that day's card.
@interface WQMAppBackupsRow : NSObject
@property (nonatomic, copy, nullable) NSString *heading;
@property (nonatomic, strong, nullable) WQMBackupRecord *backup;
@property (nonatomic) WQMBackupCardEdges edges;
@end

@implementation WQMAppBackupsRow
@end

@implementation WQMAppBackupsViewController {
    NSString *_bundleIdentifier;
    NSString *_displayName;
    NSArray<WQMBackupRecord *> *_backups;
    NSArray<WQMAppBackupsRow *> *_rows;
    NSUInteger _reloadGeneration;
    WQMBackupActionsPresenter *_actions;
    UIView *_header;
    WQMBackupIconDisc *_disc;
    UIStackView *_chips;
    UIView *_emptyTitleView;
    /// The content check by backup path: @[verifiedAt or NSNull, failedAt or NSNull].
    NSDictionary<NSString *, NSArray *> *_verification;
}

- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier displayName:(NSString *)displayName
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _bundleIdentifier = [bundleIdentifier copy];
        _displayName = displayName.length ? [displayName copy] : [bundleIdentifier copy];
        _backups = @[];
        _rows = @[];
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

    self.tableView.accessibilityIdentifier = @"app.backups.table";
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 24, 0);
    _actions = [[WQMBackupActionsPresenter alloc] initWithHost:self];
    __weak typeof(self) weakSelf = self;
    _actions.changeHandler = ^{ [weakSelf reloadBackups]; };
    [self buildHeader];
    [WQMAppIconService requestIconForBundleIdentifier:_bundleIdentifier displayName:_displayName];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadBackups)
                                               name:WQMBackupStoreDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(iconDidResolve:)
                                               name:WQMAppIconDidResolveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(contentSizeDidChange)
                                               name:UIContentSizeCategoryDidChangeNotification object:nil];
    [self reloadBackups];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reloadBackups];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (!header) return;
    CGSize fitting = [header systemLayoutSizeFittingSize:CGSizeMake(self.tableView.bounds.size.width, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(header.frame.size.height - fitting.height) > 0.5 || fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, fitting.height);
        self.tableView.tableHeaderView = header;
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    // Past the name in the header, the bar takes over the title.
    CGFloat top = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    UIView *titleView = top > 70 ? nil : _emptyTitleView;
    if (self.navigationItem.titleView != titleView) self.navigationItem.titleView = titleView;
}

- (void)contentSizeDidChange
{
    [self buildHeader];
    [self updateHeader];
    [self.tableView reloadData];
}

- (void)iconDidResolve:(NSNotification *)notification
{
    if (![notification.userInfo[WQMAppIconBundleIdentifierKey] isEqual:_bundleIdentifier]) return;
    [_disc setBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

#pragma mark Header

- (BOOL)largeText
{
    return UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
}

- (void)buildHeader
{
    BOOL large = [self largeText];
    _disc = [[WQMBackupIconDisc alloc] initWithDiameter:64 iconSide:44];
    _disc.backgroundColor = WQMBackupSoftColor();
    [_disc setBundleIdentifier:_bundleIdentifier displayName:_displayName];

    UILabel *name = [UILabel new];
    name.text = _displayName;
    name.font = WQMBackupFont(24, UIFontWeightBold, UIFontTextStyleTitle1, 44);
    name.numberOfLines = 0;
    name.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *bundle = [UILabel new];
    bundle.text = _bundleIdentifier;
    bundle.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular] maximumPointSize:22];
    bundle.textColor = UIColor.secondaryLabelColor;
    bundle.numberOfLines = large ? 0 : 1;
    bundle.lineBreakMode = large ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[name, bundle]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_disc, texts]];
    top.spacing = 14;
    top.alignment = UIStackViewAlignmentCenter;
    if (large) {
        top.axis = UILayoutConstraintAxisVertical;
        top.alignment = UIStackViewAlignmentLeading;
    }

    _chips = [UIStackView new];
    _chips.axis = UILayoutConstraintAxisVertical;
    _chips.alignment = UIStackViewAlignmentLeading;
    _chips.spacing = 8;
    _chips.accessibilityIdentifier = @"app.backups.chips";

    // Back up what the app holds now: the main action of the page, on a row of its own.
    UIButton *backupNow = [self pillWithTitle:WQML(@"BACKUP_CURRENT_DATA", @"备份当前数据") symbol:@"plus" primary:YES];
    backupNow.accessibilityIdentifier = @"app.backups.backup-now";
    backupNow.accessibilityHint = WQML(@"BACKUP_CURRENT_DATA_HINT", @"先在设备上找到这个 App，再选择备份范围");
    [backupNow addTarget:self action:@selector(backupCurrentData) forControlEvents:UIControlEventTouchUpInside];
    UIButton *workbench = [self pillWithTitle:WQML(@"WORKBENCH_TITLE", @"恢复工作台") symbol:@"clock.arrow.circlepath" primary:NO];
    workbench.accessibilityIdentifier = @"app.backups.workbench";
    [workbench addTarget:self action:@selector(openWorkbench) forControlEvents:UIControlEventTouchUpInside];
    UIButton *find = [self pillWithTitle:WQML(@"BACKUP_RECOVERY_TITLE", @"找回文件") symbol:@"doc.text.magnifyingglass" primary:NO];
    find.accessibilityIdentifier = @"app.backups.find-files";
    find.accessibilityHint = [NSString stringWithFormat:WQML(@"APP_BACKUPS_FIND_HINT", @"搜索“%@”的文件"), _displayName];
    [find addTarget:self action:@selector(openFileRecovery) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *pills = [[UIStackView alloc] initWithArrangedSubviews:@[workbench, find]];
    pills.spacing = 10;
    pills.distribution = UIStackViewDistributionFillEqually;
    if (large) pills.axis = UILayoutConstraintAxisVertical;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[top, _chips, backupNow, pills]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    [stack setCustomSpacing:18 afterView:_chips];
    [stack setCustomSpacing:10 afterView:backupNow];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *header = [UIView new];
    [header addSubview:stack];
    NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:header.widthAnchor constant:-36];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [stack.centerXAnchor constraintEqualToAnchor:header.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:728],
        fill,
        [stack.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-8],
    ]];
    _header = header;
    header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 260);
    self.tableView.tableHeaderView = header;
}

- (UIButton *)pillWithTitle:(NSString *)title symbol:(NSString *)symbol primary:(BOOL)primary
{
    // The primary pill is Liquid Glass; the other is plain with explicit colours.
    UIButtonConfiguration *pill = primary ? [UIButtonConfiguration glassButtonConfiguration]
                                          : [UIButtonConfiguration plainButtonConfiguration];
    pill.title = title;
    pill.image = [UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]];
    pill.imagePadding = 6;
    pill.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    pill.contentInsets = NSDirectionalEdgeInsetsMake(14, 14, 14, 14);
    pill.baseForegroundColor = UIColor.labelColor;
    if (!primary) {
        pill.background.backgroundColor = UIColor.systemBackgroundColor;
        pill.background.strokeColor = WQMBackupHairlineColor();
        pill.background.strokeWidth = 1;
    }
    pill.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMBackupFont(15, UIFontWeightSemibold, UIFontTextStyleHeadline, 30);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:pill primaryAction:nil];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:50].active = YES;
    return button;
}

- (UIView *)chipWithText:(NSString *)text symbol:(NSString *)symbol
{
    UILabel *label = [UILabel new];
    label.font = WQMBackupFont(12.5, UIFontWeightMedium, UIFontTextStyleFootnote, 24);
    label.textColor = UIColor.labelColor;
    label.numberOfLines = 0;
    if (symbol) {
        NSMutableAttributedString *value = [NSMutableAttributedString new];
        NSTextAttachment *image = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:symbol
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold]]
            imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal]];
        [value appendAttributedString:[NSAttributedString attributedStringWithAttachment:image]];
        [value appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:text]]];
        label.attributedText = value;
        label.accessibilityLabel = text;
    } else {
        label.text = text;
    }
    label.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *chip = [UIView new];
    chip.backgroundColor = WQMBackupSoftColor();
    chip.layer.cornerRadius = 14;
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    [chip addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:chip.topAnchor constant:7],
        [label.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-7],
        [label.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:11],
        [label.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-11],
    ]];
    return chip;
}

- (void)updateHeader
{
    for (UIView *view in _chips.arrangedSubviews) [view removeFromSuperview];
    unsigned long long total = 0;
    NSUInteger protectedCount = 0;
    for (WQMBackupRecord *backup in _backups) {
        total += backup.totalBytes;
        if (backup.protectedBackup) protectedCount++;
    }
    NSMutableArray<UIView *> *chips = [NSMutableArray new];
    [chips addObject:[self chipWithText:[NSString stringWithFormat:WQML(@"BACKUP_GROUP_COUNT", @"%lu 份"),
                                         (unsigned long)_backups.count] symbol:nil]];
    if (total) [chips addObject:[self chipWithText:WQMFormatBytes(total) symbol:nil]];
    if (_backups.count) {
        [chips addObject:[self chipWithText:[NSString stringWithFormat:WQML(@"APP_BACKUPS_LATEST", @"最近 %@"),
                                             WQMBackupTimestampText(_backups.firstObject.createdAt)] symbol:nil]];
    }
    UIView *protectedChip = protectedCount
        ? [self chipWithText:[NSString stringWithFormat:WQML(@"APP_BACKUPS_PROTECTED_COUNT", @"%lu 份已保护"),
                              (unsigned long)protectedCount] symbol:@"lock.fill"]
        : nil;
    if ([self largeText]) {
        for (UIView *chip in chips) [_chips addArrangedSubview:chip];
        if (protectedChip) [_chips addArrangedSubview:protectedChip];
        return;
    }
    // The facts on one line; protection, when there is any, on a second.
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:chips];
    line.spacing = 8;
    [_chips addArrangedSubview:line];
    if (protectedChip) [_chips addArrangedSubview:protectedChip];
}

#pragma mark Data

- (void)reloadBackups
{
    NSUInteger generation = ++_reloadGeneration;
    NSString *bundleIdentifier = _bundleIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMBackupRecord *> *all = [WQMBackupStore allBackups];
        NSArray<WQMBackupRecord *> *mine = [all filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"bundleIdentifier == %@", bundleIdentifier]];
        NSDictionary<NSString *, NSArray *> *verification = WQMBackupVerificationStates(mine);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_reloadGeneration) return;
            self->_backups = mine;
            self->_verification = verification;
            [self rebuildRows];
            [self updateHeader];
            [self.tableView reloadData];
            [self.view setNeedsLayout];
        });
    });
}

- (void)rebuildRows
{
    NSMutableArray<WQMAppBackupsRow *> *rows = [NSMutableArray new];
    NSInteger rank = NSNotFound;
    WQMAppBackupsRow *previous = nil;
    for (WQMBackupRecord *backup in _backups) {
        NSInteger day = WQMBackupDayRank(backup.createdAt);
        if (day != rank) {
            if (previous) previous.edges |= WQMBackupCardEdgeBottom;
            rank = day;
            WQMAppBackupsRow *heading = [WQMAppBackupsRow new];
            heading.heading = WQMBackupDayHeading(backup.createdAt);
            [rows addObject:heading];
            previous = nil;
        }
        WQMAppBackupsRow *row = [WQMAppBackupsRow new];
        row.backup = backup;
        row.edges = previous ? WQMBackupCardEdgeNone : WQMBackupCardEdgeTop;
        [rows addObject:row];
        previous = row;
    }
    if (previous) previous.edges |= WQMBackupCardEdgeBottom;
    _rows = rows;
}

#pragma mark Actions

- (void)openWorkbench
{
    // The app is looked up on the device first: found, the workbench can restore.
    if (_backups.count) [_actions openWorkbenchForBackups:_backups];
}

- (void)backupCurrentData
{
    [_actions backupCurrentDataForBundleIdentifier:_bundleIdentifier displayName:_displayName];
}

- (void)openFileRecovery
{
    [self.navigationController pushViewController:[[WQMBackupFileRecoveryViewController alloc] initWithQuery:_displayName]
                                         animated:YES];
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX((NSInteger)_rows.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_rows.count) {
        WQMBackupEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty"] ?:
            [[WQMBackupEmptyCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        [cell configureWithTitle:WQML(@"BACKUPS_EMPTY_TITLE", @"还没有备份")
                          detail:WQML(@"APP_BACKUPS_EMPTY_DETAIL", @"这个 App 的备份都已删除。")
                          symbol:@"externaldrive.badge.xmark"];
        return cell;
    }
    WQMAppBackupsRow *row = _rows[(NSUInteger)indexPath.row];
    if (row.heading) {
        WQMBackupHeadingCell *cell = [tableView dequeueReusableCellWithIdentifier:@"heading"] ?:
            [[WQMBackupHeadingCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"heading"];
        [cell configureWithText:row.heading];
        return cell;
    }
    WQMBackupVersionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"version"];
    if (!cell) {
        cell = [[WQMBackupVersionCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"version"];
        cell.filled = NO;
    }
    cell.edges = row.edges;
    cell.showsSeparator = !(row.edges & WQMBackupCardEdgeBottom);
    [cell configureWithBackup:row.backup];
    NSArray *check = _verification[row.backup.path ?: @""];
    [cell setVerifiedAt:[check.firstObject isKindOfClass:NSDate.class] ? check.firstObject : nil
               failedAt:[check.lastObject isKindOfClass:NSDate.class] ? check.lastObject : nil];
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    return indexPath.row < (NSInteger)_rows.count && _rows[(NSUInteger)indexPath.row].backup != nil;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_rows.count) return;
    WQMBackupRecord *backup = _rows[(NSUInteger)indexPath.row].backup;
    if (!backup) return;
    [_actions presentActionsForBackup:backup versions:_backups
                           sourceView:tableView sourceRect:[tableView rectForRowAtIndexPath:indexPath]];
}

@end
