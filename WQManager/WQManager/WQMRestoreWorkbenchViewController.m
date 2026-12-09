#import "WQMRestoreWorkbenchViewController.h"
#import "WQMAppIconService.h"
#import "WQMAppModel.h"
#import "WQMBackupStore.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreService.h"
#import "WQMTheme.h"

/// Each backup of an app on a timeline (pick a time to restore to), and for one backup
/// the check before restoring: is it intact, what changes (mu/WQManager-恢复流程-demo.html).
@implementation WQMRestoreWorkbenchViewController {
    NSArray<WQMBackupRecord *> *_backups;
    WQMBackupRecord *_backup;
    WQMAppModel *_app;
    void (^_restore)(WQMBackupRecord *);
    NSDictionary<NSString *, NSNumber *> *_impacts;
    NSString *_message;
    NSProgress *_inspection;
    NSTimer *_progressTimer;
    BOOL _finished;
    BOOL _verified;
    UIScrollView *_scroll;
    UIStackView *_content;
    UIView *_dock;
    UIButton *_continue;
    UIView *_checkCard;
    WQMFlowBar *_checkBar;
    UIView *_impactBlock;
}

- (instancetype)initWithBackups:(NSArray<WQMBackupRecord *> *)backups
                      targetApp:(WQMAppModel *)app
                        restore:(void (^)(WQMBackupRecord *))restore
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _backups = [backups copy];
        _app = app;
        _restore = [restore copy];
        self.hidesBottomBarWhenPushed = YES;
    }
    return self;
}

- (instancetype)initWithBackup:(WQMBackupRecord *)backup
                      targetApp:(WQMAppModel *)app
                        restore:(void (^)(WQMBackupRecord *))restore
{
    self = [self initWithBackups:@[backup] targetApp:app restore:restore];
    if (self) _backup = backup;
    return self;
}

- (void)dealloc
{
    [_inspection cancel];
    [_progressTimer invalidate];
}

#pragma mark Building blocks

static UILabel *WQMWorkbenchLabel(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color)
{
    return WQMFlowLabel(text ?: @"", size, weight, color);
}

/// A white rounded card holding `views` one under the other.
static UIStackView *WQMWorkbenchCard(NSArray<UIView *> *views, CGFloat spacing)
{
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:views];
    card.axis = UILayoutConstraintAxisVertical;
    card.spacing = spacing;
    card.layoutMargins = UIEdgeInsetsMake(14, 16, 14, 16);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = 22;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    return card;
}

static UIView *WQMWorkbenchTag(NSString *text, UIColor *textColor, UIColor *background)
{
    UILabel *label = WQMWorkbenchLabel(text, 11, UIFontWeightSemibold, textColor);
    label.numberOfLines = 1;
    // As wide as its text: the row gives the spare width to the texts beside it.
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIView *tag = [UIView new];
    tag.backgroundColor = background;
    tag.layer.cornerRadius = 7;
    tag.layer.cornerCurve = kCACornerCurveContinuous;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [tag addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:tag.leadingAnchor constant:7],
        [label.trailingAnchor constraintEqualToAnchor:tag.trailingAnchor constant:-7],
        [label.topAnchor constraintEqualToAnchor:tag.topAnchor constant:2],
        [label.bottomAnchor constraintEqualToAnchor:tag.bottomAnchor constant:-2],
    ]];
    [tag setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [tag setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return tag;
}

static UILabel *WQMWorkbenchSection(NSString *text)
{
    UILabel *label = WQMWorkbenchLabel(text, 13, UIFontWeightSemibold, WQMTheme.textSecondaryColor);
    return label;
}

- (NSString *)timeText:(NSDate *)date
{
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = WQMLanguageManager.sharedManager.locale;
    formatter.dateStyle = NSDateFormatterMediumStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    formatter.doesRelativeDateFormatting = YES;
    return date ? [formatter stringFromDate:date] : @"";
}

#pragma mark Page

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = _backup ? WQML(@"WORKBENCH_CHECK_TITLE", @"恢复前检查") : nil;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.view.accessibilityIdentifier = _backup ? @"restore.inspection" : @"restore.workbench";

    _scroll = [UIScrollView new];
    _scroll.alwaysBounceVertical = YES;
    _content = [UIStackView new];
    _content.axis = UILayoutConstraintAxisVertical;
    _content.spacing = 14;
    _content.layoutMargins = UIEdgeInsetsMake(8, 18, 30, 18);
    _content.layoutMarginsRelativeArrangement = YES;
    for (UIView *view in @[_scroll, _content]) view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_scroll];
    [_scroll addSubview:_content];
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_content.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor],
        [_content.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor],
        [_content.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor],
        [_content.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
        [_content.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor],
    ]];
    if (_backup) {
        [self buildInspection];
        [self inspect];
    } else {
        [self buildTimeline];
    }
}

#pragma mark Timeline

- (void)buildTimeline
{
    WQMBackupRecord *first = _backups.firstObject;
    NSString *bundleID = _app.bundleIdentifier ?: first.bundleIdentifier;
    NSString *name = _app.displayName ?: first.displayName ?: bundleID;
    UIImageView *icon = [[UIImageView alloc] initWithImage:[WQMAppIconService iconForBundleIdentifier:bundleID displayName:name]];
    icon.layer.cornerRadius = 14;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    [icon.widthAnchor constraintEqualToConstant:58].active = YES;
    [icon.heightAnchor constraintEqualToConstant:58].active = YES;
    [WQMAppIconService requestIconForBundleIdentifier:bundleID displayName:name];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMWorkbenchLabel(name, 22, UIFontWeightBold, WQMTheme.textPrimaryColor),
        WQMWorkbenchLabel(_restore ? WQML(@"WORKBENCH_PICK_TIME", @"选一个时间点恢复")
                                   : WQML(@"WORKBENCH_VIEW_ONLY", @"从「应用」打开这个 App 才能恢复"),
                          13.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    head.spacing = 14;
    head.alignment = UIStackViewAlignmentCenter;
    [_content addArrangedSubview:head];

    UILabel *count = WQMWorkbenchSection([NSString localizedStringWithFormat:WQML(@"WORKBENCH_COUNT", @"%lu 份"), (unsigned long)_backups.count]);
    count.textAlignment = NSTextAlignmentRight;
    UIStackView *section = [[UIStackView alloc] initWithArrangedSubviews:@[WQMWorkbenchSection(WQML(@"WORKBENCH_BACKUPS", @"备份")), count]];
    section.layoutMargins = UIEdgeInsetsMake(6, 4, 0, 4);
    section.layoutMarginsRelativeArrangement = YES;
    [_content addArrangedSubview:section];

    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    [_backups enumerateObjectsUsingBlock:^(WQMBackupRecord *backup, NSUInteger index, BOOL *stop) {
        [rows addObject:[self versionRow:backup index:index]];
    }];
    if (!rows.count) [rows addObject:WQMWorkbenchLabel(WQML(@"RESTORE_NO_BACKUPS_TITLE", @"没有可用备份"), 15, UIFontWeightRegular, WQMTheme.textSecondaryColor)];
    UIStackView *card = WQMWorkbenchCard(rows, 0);
    card.layoutMargins = UIEdgeInsetsMake(4, 0, 4, 0);
    [_content addArrangedSubview:card];
    if (_restore) {
        UILabel *foot = WQMWorkbenchLabel(WQML(@"WORKBENCH_SAFE_FOOT", @"恢复前会先自动保存当前数据，随时可以退回。"),
                                          12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[foot]];
        wrap.layoutMargins = UIEdgeInsetsMake(0, 6, 0, 6);
        wrap.layoutMarginsRelativeArrangement = YES;
        [_content addArrangedSubview:wrap];
    }
}

/// One time on the timeline: a dot on the line, the time with its marks, scope and size.
- (UIView *)versionRow:(WQMBackupRecord *)backup index:(NSUInteger)index
{
    BOOL firstRow = index == 0, lastRow = index + 1 == _backups.count;
    UIControl *row = [UIControl new];
    row.accessibilityIdentifier = [NSString stringWithFormat:@"restore.version.%lu", (unsigned long)index];
    row.isAccessibilityElement = YES;
    row.accessibilityTraits = UIAccessibilityTraitButton;
    // The line through the dots: above the first and below the last are left out.
    UIView *lineUp = [UIView new], *lineDown = [UIView new], *dot = [UIView new];
    for (UIView *line in @[lineUp, lineDown]) {
        line.backgroundColor = UIColor.tertiarySystemFillColor;
        line.userInteractionEnabled = NO;
    }
    lineUp.hidden = firstRow;
    lineDown.hidden = lastRow;
    dot.layer.cornerRadius = 8;
    dot.layer.borderWidth = 3;
    dot.layer.borderColor = (firstRow ? WQMTheme.inverseSurfaceColor : UIColor.tertiaryLabelColor).CGColor;
    dot.backgroundColor = firstRow ? WQMTheme.inverseSurfaceColor : WQMTheme.surfaceColor;
    dot.userInteractionEnabled = NO;

    UIStackView *titleRow = [[UIStackView alloc] initWithArrangedSubviews:@[WQMWorkbenchLabel([self timeText:backup.createdAt], 16, UIFontWeightSemibold, WQMTheme.textPrimaryColor)]];
    titleRow.spacing = 6;
    titleRow.alignment = UIStackViewAlignmentCenter;
    if (firstRow && _backups.count > 1) {
        [titleRow addArrangedSubview:WQMWorkbenchTag(WQML(@"WORKBENCH_TAG_LATEST", @"最新"), WQMTheme.inverseTextColor, WQMTheme.inverseSurfaceColor)];
    }
    if (backup.encrypted) {
        [titleRow addArrangedSubview:WQMWorkbenchTag(WQML(@"WORKBENCH_TAG_ENCRYPTED", @"已加密"), UIColor.systemGreenColor,
                                                     [UIColor.systemGreenColor colorWithAlphaComponent:0.16])];
    }
    // Where it came from (§9.3): only when it is worth a look.
    NSString *origin = backup.origin == WQMBackupOriginSafety ? WQML(@"WORKBENCH_TAG_SAFETY", @"恢复前自动保存")
                     : backup.origin == WQMBackupOriginImported ? WQML(@"WORKBENCH_TAG_IMPORTED", @"来自其他设备")
                     : backup.origin == WQMBackupOriginUnverified ? WQML(@"WORKBENCH_TAG_UNVERIFIED", @"来源未验证") : nil;
    if (origin) {
        BOOL warn = backup.origin != WQMBackupOriginSafety;
        [titleRow addArrangedSubview:WQMWorkbenchTag(origin, warn ? UIColor.systemOrangeColor : WQMTheme.textSecondaryColor,
                                                     warn ? [UIColor.systemOrangeColor colorWithAlphaComponent:0.18] : UIColor.tertiarySystemFillColor)];
    }
    [titleRow addArrangedSubview:[UIView new]];
    NSString *detail = [NSString stringWithFormat:@"%@ · %@", backup.scopeName ?: @"", WQMFormatBytes(backup.totalBytes)];
    if (backup.note.length) detail = [detail stringByAppendingFormat:@"\n%@", backup.note];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[titleRow,
        WQMWorkbenchLabel(detail, 13, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3;
    texts.userInteractionEnabled = NO;
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
    chevron.tintColor = UIColor.tertiaryLabelColor;
    UIView *separator = [UIView new];
    separator.backgroundColor = WQMTheme.separatorColor;
    separator.hidden = lastRow;
    for (UIView *view in @[lineUp, lineDown, dot, texts, chevron, separator]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [dot.widthAnchor constraintEqualToConstant:16], [dot.heightAnchor constraintEqualToConstant:16],
        [dot.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:18], [dot.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [lineUp.widthAnchor constraintEqualToConstant:2], [lineUp.centerXAnchor constraintEqualToAnchor:dot.centerXAnchor],
        [lineUp.topAnchor constraintEqualToAnchor:row.topAnchor], [lineUp.bottomAnchor constraintEqualToAnchor:dot.centerYAnchor],
        [lineDown.widthAnchor constraintEqualToConstant:2], [lineDown.centerXAnchor constraintEqualToAnchor:dot.centerXAnchor],
        [lineDown.topAnchor constraintEqualToAnchor:dot.centerYAnchor], [lineDown.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [texts.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:16],
        [texts.topAnchor constraintEqualToAnchor:row.topAnchor constant:13], [texts.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-13],
        [chevron.leadingAnchor constraintEqualToAnchor:texts.trailingAnchor constant:10],
        [chevron.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16], [chevron.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [separator.leadingAnchor constraintEqualToAnchor:texts.leadingAnchor], [separator.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [separator.bottomAnchor constraintEqualToAnchor:row.bottomAnchor], [separator.heightAnchor constraintEqualToConstant:0.5],
    ]];
    row.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", [self timeText:backup.createdAt], detail];
    [row addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        WQMRestoreWorkbenchViewController *inspection = [[WQMRestoreWorkbenchViewController alloc]
            initWithBackup:backup targetApp:self->_app restore:self->_restore];
        [self.navigationController pushViewController:inspection animated:YES];
    }] forControlEvents:UIControlEventTouchUpInside];
    [row addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        row.backgroundColor = UIColor.tertiarySystemFillColor;
    }] forControlEvents:UIControlEventTouchDown];
    [row addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [UIView animateWithDuration:0.25 animations:^{ row.backgroundColor = UIColor.clearColor; }];
    }] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return row;
}

#pragma mark Check before restoring

- (void)buildInspection
{
    // Which backup.
    UIImageView *clock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"clock"]];
    clock.tintColor = WQMTheme.textSecondaryColor;
    clock.contentMode = UIViewContentModeCenter;
    clock.backgroundColor = UIColor.tertiarySystemFillColor;
    clock.layer.cornerRadius = 12;
    [clock.widthAnchor constraintEqualToConstant:40].active = YES;
    [clock.heightAnchor constraintEqualToConstant:40].active = YES;
    NSString *detail = [NSString stringWithFormat:@"%@ · %@", _backup.scopeName ?: @"", WQMFormatBytes(_backup.totalBytes)];
    if (_backup.encrypted) detail = [detail stringByAppendingFormat:@" · %@", WQML(@"WORKBENCH_TAG_ENCRYPTED", @"已加密")];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMWorkbenchLabel([self timeText:_backup.createdAt], 16, UIFontWeightSemibold, WQMTheme.textPrimaryColor),
        WQMWorkbenchLabel(detail, 13, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    UIStackView *which = [[UIStackView alloc] initWithArrangedSubviews:@[clock, texts]];
    which.spacing = 12;
    which.alignment = UIStackViewAlignmentCenter;
    [_content addArrangedSubview:WQMWorkbenchCard(@[which], 0)];

    _checkCard = WQMWorkbenchCard(@[], 0);
    [_content addArrangedSubview:_checkCard];

    _impactBlock = [UIStackView new];
    [_content addArrangedSubview:_impactBlock];

    if (_restore) {
        _dock = [UIView new];
        _dock.backgroundColor = WQMTheme.canvasColor;
        _dock.translatesAutoresizingMaskIntoConstraints = NO;
        __weak typeof(self) weakSelf = self;
        _continue = WQMFlowButton(WQML(@"WORKBENCH_RESTORE_TO", @"恢复到这个时间点"), YES, ^{
            typeof(self) self = weakSelf;
            if (self && [self canContinue]) self->_restore(self->_backup);
        });
        _continue.accessibilityIdentifier = @"restore.inspection.continue";
        _continue.enabled = NO;
        _continue.translatesAutoresizingMaskIntoConstraints = NO;
        [_dock addSubview:_continue];
        [self.view addSubview:_dock];
        [NSLayoutConstraint activateConstraints:@[
            [_dock.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [_dock.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [_dock.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
            [_continue.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:18],
            [_continue.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-18],
            [_continue.topAnchor constraintEqualToAnchor:_dock.topAnchor constant:12],
            [_continue.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-10],
        ]];
        _scroll.contentInset = UIEdgeInsetsMake(0, 0, 90, 0);
    }
}

- (void)inspect
{
    _finished = NO;
    _verified = NO;
    [self updateInspection];
    __weak typeof(self) weakSelf = self;
    _inspection = [WQMRestoreService inspectBackup:_backup targetApp:_app
        completion:^(BOOL verified, NSDictionary<NSString *, NSNumber *> *impacts, NSString *message) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_progressTimer invalidate];
        self->_progressTimer = nil;
        self->_inspection = nil;
        self->_verified = verified;
        self->_impacts = impacts;
        self->_message = message;
        self->_finished = YES;
        [self updateInspection];
        if (self.viewIfLoaded.window) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
    }];
    [_progressTimer invalidate];
    _progressTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self->_inspection) { [timer invalidate]; return; }
        self->_checkBar.fraction = self->_inspection.fractionCompleted;
    }];
}

- (BOOL)canContinue
{
    return _restore && _verified && _impacts.count == _backup.requestedParts.count &&
        _impacts.count > 0 && ![_impacts.allValues containsObject:@(WQMRestorePartImpactUnknown)];
}

/// The check card and what will change, for where the check is.
- (void)updateInspection
{
    for (UIView *view in ((UIStackView *)_checkCard).arrangedSubviews) [view removeFromSuperview];
    UIView *status;
    if (!_finished) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        [spinner.widthAnchor constraintEqualToConstant:26].active = YES;
        _checkBar = [WQMFlowBar new];
        [_checkBar.heightAnchor constraintEqualToConstant:4].active = YES;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
            WQMWorkbenchLabel(_backup.encrypted ? WQML(@"WORKBENCH_CHECKING_ENCRYPTED", @"正在解密并校验…") : WQML(@"WORKBENCH_CHECKING_PLAIN", @"正在校验…"),
                              15, UIFontWeightSemibold, WQMTheme.textPrimaryColor), _checkBar]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 8;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, texts]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        status = row;
    } else {
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:_verified ? @"checkmark.circle.fill" : @"exclamationmark.circle.fill"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]]];
        mark.tintColor = _verified ? UIColor.systemGreenColor : UIColor.systemRedColor;
        mark.contentMode = UIViewContentModeScaleAspectFit;
        [mark.widthAnchor constraintEqualToConstant:26].active = YES;   // not stretched by the row
        [mark.heightAnchor constraintEqualToConstant:26].active = YES;
        NSString *title = _verified ? WQML(@"WORKBENCH_OK", @"完整，可以恢复") : WQML(@"WORKBENCH_NOT_OK", @"校验没有通过");
        NSString *detail = _verified ? (_backup.encrypted ? WQML(@"WORKBENCH_OK_ENCRYPTED", @"每一段都解密核对过")
                                                          : WQML(@"WORKBENCH_OK_PLAIN", @"内容与备份时一致"))
                                     : (_message ?: WQML(@"RESTORE_ERROR_BACKUP_VALIDATION", @"备份校验失败。"));
        if (_verified && _message.length) detail = _message;   // intact, but the app cannot be compared
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
            WQMWorkbenchLabel(title, 15, UIFontWeightSemibold, WQMTheme.textPrimaryColor),
            WQMWorkbenchLabel(detail, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[mark, texts]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        if (!_verified) {
            __weak typeof(self) weakSelf = self;
            UIButton *again = WQMFlowButton(WQML(@"WORKBENCH_RECHECK", @"重新检查"), NO, ^{ [weakSelf inspect]; });
            [row addArrangedSubview:again];
        }
        status = row;
    }
    status.accessibilityIdentifier = @"restore.inspection.status";
    [(UIStackView *)_checkCard addArrangedSubview:status];

    // What will change, faint until the check is done.
    UIStackView *block = (UIStackView *)_impactBlock;
    for (UIView *view in block.arrangedSubviews) [view removeFromSuperview];
    block.axis = UILayoutConstraintAxisVertical;
    block.spacing = 14;
    if (!_app) {
        if (_finished && _verified) {
            [block addArrangedSubview:WQMWorkbenchLabel(WQML(@"WORKBENCH_OPEN_APPS", @"要查看与当前数据的差异，请从「应用」打开该 App 的恢复工作台。"),
                                                        12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)];
        }
        return;
    }
    UIStackView *section = [[UIStackView alloc] initWithArrangedSubviews:@[WQMWorkbenchSection(WQML(@"WORKBENCH_AFTER", @"恢复后"))]];
    section.layoutMargins = UIEdgeInsetsMake(4, 4, -6, 4);
    section.layoutMarginsRelativeArrangement = YES;
    [block addArrangedSubview:section];
    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    for (NSString *part in _backup.requestedParts) [rows addObject:[self impactRow:part]];
    UIStackView *card = WQMWorkbenchCard(rows, 14);
    card.alpha = _finished && _verified ? 1 : 0.35;
    [block addArrangedSubview:card];
    NSString *foot = WQML(@"WORKBENCH_ONLY_THESE", @"只改这几个文件夹，其余数据不动。");
    if (_backup.excludedPaths.count) {
        foot = [foot stringByAppendingString:WQML(@"WORKBENCH_CACHES", @"缓存不在快速备份里，恢复后由 App 自己重建。")];
    }
    UIStackView *footWrap = [[UIStackView alloc] initWithArrangedSubviews:@[WQMWorkbenchLabel(foot, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    footWrap.layoutMargins = UIEdgeInsetsMake(-4, 6, 0, 6);
    footWrap.layoutMarginsRelativeArrangement = YES;
    [block addArrangedSubview:footWrap];
    if (_restore) {
        UIImageView *shield = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.shield.fill"]];
        shield.tintColor = UIColor.systemGreenColor;
        [shield setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *safe = [[UIStackView alloc] initWithArrangedSubviews:@[shield,
            WQMWorkbenchLabel(WQML(@"WORKBENCH_SAFE", @"恢复前先自动保存当前数据，出问题会退回原样。"), 13.5, UIFontWeightRegular, WQMTheme.textPrimaryColor)]];
        safe.spacing = 10;
        safe.alignment = UIStackViewAlignmentCenter;
        safe.layoutMargins = UIEdgeInsetsMake(12, 14, 12, 14);
        safe.layoutMarginsRelativeArrangement = YES;
        safe.backgroundColor = [UIColor.systemGreenColor colorWithAlphaComponent:0.12];
        safe.layer.cornerRadius = 16;
        safe.layer.cornerCurve = kCACornerCurveContinuous;
        [block addArrangedSubview:safe];
    }
    _continue.enabled = [self canContinue];
}

- (UIView *)impactRow:(NSString *)part
{
    NSString *detail = WQML(@"WORKBENCH_COMPARING", @"正在比较…");
    NSString *badgeText = nil;
    UIColor *tint = WQMTheme.textSecondaryColor;
    if (_finished && _verified) {
        switch ((WQMRestorePartImpact)_impacts[part].integerValue) {
            case WQMRestorePartImpactUnchanged:
                detail = WQML(@"WORKBENCH_SAME_DETAIL", @"和备份一样"); badgeText = WQML(@"WORKBENCH_SAME_BADGE", @"不变"); break;
            case WQMRestorePartImpactReplace:
                detail = WQML(@"RESTORE_FLOW_REPLACE_DETAIL", @"换成备份里的内容"); badgeText = WQML(@"RESTORE_FLOW_REPLACE", @"替换");
                tint = UIColor.systemOrangeColor; break;
            case WQMRestorePartImpactAdd:
                detail = WQML(@"WORKBENCH_ADD_DETAIL", @"从备份加回来"); badgeText = WQML(@"WORKBENCH_ADD_BADGE", @"新增");
                tint = UIColor.systemBlueColor; break;
            case WQMRestorePartImpactClear:
                detail = WQML(@"RESTORE_FLOW_CLEAR_DETAIL", @"备份里没有，会清空"); badgeText = WQML(@"RESTORE_FLOW_CLEAR", @"清空");
                tint = UIColor.systemRedColor; break;
            case WQMRestorePartImpactEmpty:
                detail = WQML(@"WORKBENCH_EMPTY_DETAIL", @"现在是空的，备份里也没有"); badgeText = WQML(@"WORKBENCH_SAME_BADGE", @"不变"); break;
            default:
                detail = WQML(@"WORKBENCH_UNKNOWN", @"当前内容无法完整比较"); badgeText = WQML(@"WORKBENCH_UNKNOWN_BADGE", @"未知"); break;
        }
    }
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"folder"]];
    icon.tintColor = WQMTheme.textSecondaryColor;
    icon.contentMode = UIViewContentModeCenter;
    [icon.widthAnchor constraintEqualToConstant:26].active = YES;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMWorkbenchLabel(part, 15, UIFontWeightSemibold, WQMTheme.textPrimaryColor),
        WQMWorkbenchLabel(detail, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.spacing = 12;
    row.alignment = UIStackViewAlignmentCenter;
    if (badgeText) {
        BOOL neutral = [tint isEqual:WQMTheme.textSecondaryColor];
        [row addArrangedSubview:WQMWorkbenchTag(badgeText, tint, neutral ? UIColor.tertiarySystemFillColor : [tint colorWithAlphaComponent:0.16])];
    }
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", part, detail];
    return row;
}

@end
