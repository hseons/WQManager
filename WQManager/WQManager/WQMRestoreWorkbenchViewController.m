#import "WQMRestoreWorkbenchViewController.h"
#import "WQMKeyAuthenticator.h"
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

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    // Leaving the check without restoring: its verification ends here.
    if (_backup.encrypted && (self.isMovingFromParentViewController || self.navigationController.isBeingDismissed)) {
        [WQMKeyAuthenticator endOperation];
    }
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
    NSString *count = [NSString localizedStringWithFormat:WQML(@"BACKUP_RECOVERY_VERSION_COUNT", @"%lu 份备份"), (unsigned long)_backups.count];
    NSString *line = _restore ? [NSString stringWithFormat:@"%@ · %@", count, WQML(@"WORKBENCH_PICK_TIME", @"选一个时间点恢复")]
                              : [NSString stringWithFormat:@"%@ · %@", count, WQML(@"WORKBENCH_VIEW_ONLY", @"从「应用」打开这个 App 才能恢复")];
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMWorkbenchLabel(name, 22, UIFontWeightBold, WQMTheme.textPrimaryColor),
        WQMWorkbenchLabel(line, 13.5, UIFontWeightRegular, WQMTheme.textSecondaryColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    head.spacing = 14;
    head.alignment = UIStackViewAlignmentCenter;
    [_content addArrangedSubview:head];

    if (!_backups.count) {
        [_content addArrangedSubview:WQMWorkbenchLabel(WQML(@"RESTORE_NO_BACKUPS_TITLE", @"没有可用备份"), 15, UIFontWeightRegular, WQMTheme.textSecondaryColor)];
        return;
    }
    // One axis down the left, a day label on it where the day changes, a node per
    // backup with its card beside it (mu/WQManager-恢复时间线-demo-v3.html, S1).
    NSMutableArray<NSArray *> *days = [NSMutableArray new];   // @[dayKey, label, NSMutableArray<index>]
    NSCalendar *calendar = NSCalendar.currentCalendar;
    [_backups enumerateObjectsUsingBlock:^(WQMBackupRecord *backup, NSUInteger index, BOOL *stop) {
        NSDate *day = [calendar startOfDayForDate:backup.createdAt ?: NSDate.distantPast];
        if (![days.lastObject[0] isEqual:day]) [days addObject:@[day, [self dayText:day], [NSMutableArray new]]];
        [days.lastObject[2] addObject:@(index)];
    }];
    UIStackView *timeline = [UIStackView new];
    timeline.axis = UILayoutConstraintAxisVertical;
    NSUInteger total = 0;
    for (NSArray *day in days) total += 1 + [day[2] count];
    NSUInteger position = 0;
    for (NSArray *day in days) {
        BOOL firstRow = position == 0;
        position += 1;
        [timeline addArrangedSubview:[self axisRow:[self dayRow:day[1] count:[day[2] count]] node:nil
                                             first:firstRow last:position == total]];
        for (NSNumber *index in day[2]) {
            WQMBackupRecord *backup = _backups[index.unsignedIntegerValue];
            position += 1;
            [timeline addArrangedSubview:[self axisRow:[self versionCard:backup index:index.unsignedIntegerValue]
                                                 node:[self nodeFor:backup index:index.unsignedIntegerValue]
                                                first:NO last:position == total]];
        }
    }
    [_content addArrangedSubview:timeline];
    if (_restore) {
        UILabel *foot = WQMWorkbenchLabel(WQML(@"WORKBENCH_SAFE_FOOT", @"恢复前会先自动保存当前数据，随时可以退回。"),
                                          12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[foot]];
        wrap.layoutMargins = UIEdgeInsetsMake(0, 6, 0, 6);
        wrap.layoutMarginsRelativeArrangement = YES;
        [_content addArrangedSubview:wrap];
    }
}

static const CGFloat kWQMAxisGutter = 46, kWQMAxisX = 16;

- (NSString *)dayText:(NSDate *)day
{
    NSCalendar *calendar = NSCalendar.currentCalendar;
    if ([calendar isDateInToday:day]) return WQML(@"WORKBENCH_TODAY", @"今天");
    if ([calendar isDateInYesterday:day]) return WQML(@"WORKBENCH_YESTERDAY", @"昨天");
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = WQMLanguageManager.sharedManager.locale;
    BOOL thisYear = [calendar component:NSCalendarUnitYear fromDate:day] == [calendar component:NSCalendarUnitYear fromDate:NSDate.date];
    [formatter setLocalizedDateFormatFromTemplate:thisYear ? @"MMMdEEE" : @"yMMMdEEE"];
    return [formatter stringFromDate:day];
}

/// A row on the axis: the axis line (left out above the first row and below the last),
/// an optional node centred on the content, and the content beside the axis.
- (UIView *)axisRow:(UIView *)content node:(nullable UIView *)node first:(BOOL)first last:(BOOL)last
{
    UIView *row = [UIView new];
    UIView *up = [UIView new], *down = [UIView new];
    for (UIView *line in @[up, down]) {
        line.backgroundColor = UIColor.systemGray4Color;
        line.translatesAutoresizingMaskIntoConstraints = NO;
        line.userInteractionEnabled = NO;
        [row addSubview:line];
    }
    up.hidden = first;
    down.hidden = last;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:content];
    BOOL isDay = node == nil;
    // A day label sits on the axis itself; a card sits to its right.
    CGFloat leading = isDay ? 0 : kWQMAxisGutter;
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:leading],
        [content.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:row.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:isDay ? -8 : -10],
        [up.widthAnchor constraintEqualToConstant:2], [down.widthAnchor constraintEqualToConstant:2],
        [up.centerXAnchor constraintEqualToAnchor:row.leadingAnchor constant:kWQMAxisX],
        [down.centerXAnchor constraintEqualToAnchor:row.leadingAnchor constant:kWQMAxisX],
        [up.topAnchor constraintEqualToAnchor:row.topAnchor],
        [up.bottomAnchor constraintEqualToAnchor:content.centerYAnchor],
        [down.topAnchor constraintEqualToAnchor:content.centerYAnchor],
        [down.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
    ]];
    if (node) {
        node.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:node];
        [NSLayoutConstraint activateConstraints:@[
            [node.centerXAnchor constraintEqualToAnchor:row.leadingAnchor constant:kWQMAxisX],
            [node.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        ]];
    }
    [row bringSubviewToFront:content];
    if (node) [row bringSubviewToFront:node];
    return row;
}

/// "今天" on a solid pill over the axis, the count at the right.
- (UIView *)dayRow:(NSString *)title count:(NSUInteger)count
{
    UILabel *label = WQMWorkbenchLabel(title, 12, UIFontWeightSemibold, WQMTheme.textPrimaryColor);
    label.numberOfLines = 1;
    UIView *pill = [UIView new];
    pill.backgroundColor = UIColor.systemGray5Color;   // solid: the axis passes behind it
    pill.layer.cornerRadius = 10;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:10],
        [label.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-10],
        [label.topAnchor constraintEqualToAnchor:pill.topAnchor constant:3],
        [label.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-3],
    ]];
    UILabel *number = WQMWorkbenchLabel([NSString localizedStringWithFormat:WQML(@"WORKBENCH_COUNT", @"%lu 份"), (unsigned long)count],
                                        12, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    number.textAlignment = NSTextAlignmentRight;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[pill, number]];
    row.alignment = UIStackViewAlignmentCenter;
    [pill setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, number.text];
    row.accessibilityTraits = UIAccessibilityTraitHeader;
    return row;
}

typedef NS_ENUM(NSInteger, WQMTimelineKind) { WQMTimelineKindPlain, WQMTimelineKindLatest, WQMTimelineKindSafety, WQMTimelineKindDoubtful };

/// Where a backup came from says more than being the latest; the latest is marked
/// only when it is an ordinary backup of this device.
- (WQMTimelineKind)kindFor:(WQMBackupRecord *)backup index:(NSUInteger)index
{
    if (backup.origin == WQMBackupOriginSafety) return WQMTimelineKindSafety;
    if (backup.origin == WQMBackupOriginImported || backup.origin == WQMBackupOriginUnverified) return WQMTimelineKindDoubtful;
    return index == 0 ? WQMTimelineKindLatest : WQMTimelineKindPlain;
}

/// A solid disc with a white symbol: blue clock (latest), green shield (saved before a
/// restore), orange exclamation mark (from elsewhere or not verified), grey box.
- (UIView *)nodeFor:(WQMBackupRecord *)backup index:(NSUInteger)index
{
    WQMTimelineKind kind = [self kindFor:backup index:index];
    NSString *symbol = kind == WQMTimelineKindLatest ? @"clock" : kind == WQMTimelineKindSafety ? @"checkmark.shield"
                     : kind == WQMTimelineKindDoubtful ? @"exclamationmark" : @"archivebox";
    UIColor *tint = kind == WQMTimelineKindLatest ? UIColor.systemBlueColor : kind == WQMTimelineKindSafety ? UIColor.systemGreenColor
                  : kind == WQMTimelineKindDoubtful ? UIColor.systemOrangeColor : UIColor.systemGrayColor;
    // A ring in the page colour (a view, so it follows light and dark) keeps the axis
    // from touching the disc.
    UIView *node = [UIView new];
    node.backgroundColor = WQMTheme.canvasColor;
    node.layer.cornerRadius = 17;
    node.userInteractionEnabled = NO;
    UIView *disc = [UIView new];
    disc.backgroundColor = tint;
    disc.layer.cornerRadius = 14;
    disc.translatesAutoresizingMaskIntoConstraints = NO;
    [node addSubview:disc];
    UIImageView *glyph = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightBold]]];
    glyph.tintColor = UIColor.whiteColor;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [node addSubview:glyph];
    [NSLayoutConstraint activateConstraints:@[
        [node.widthAnchor constraintEqualToConstant:34], [node.heightAnchor constraintEqualToConstant:34],
        [disc.widthAnchor constraintEqualToConstant:28], [disc.heightAnchor constraintEqualToConstant:28],
        [disc.centerXAnchor constraintEqualToAnchor:node.centerXAnchor], [disc.centerYAnchor constraintEqualToAnchor:node.centerYAnchor],
        [glyph.centerXAnchor constraintEqualToAnchor:node.centerXAnchor], [glyph.centerYAnchor constraintEqualToAnchor:node.centerYAnchor],
    ]];
    return node;
}

/// One backup: its time, "encrypted · where from · scope · size", how long ago.
- (UIView *)versionCard:(WQMBackupRecord *)backup index:(NSUInteger)index
{
    UIControl *card = [UIControl new];
    card.backgroundColor = WQMTheme.surfaceColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.accessibilityIdentifier = [NSString stringWithFormat:@"restore.version.%lu", (unsigned long)index];
    card.isAccessibilityElement = YES;
    card.accessibilityTraits = UIAccessibilityTraitButton;

    NSDateFormatter *clock = [NSDateFormatter new];
    clock.locale = WQMLanguageManager.sharedManager.locale;
    [clock setLocalizedDateFormatFromTemplate:@"jm"];
    UILabel *time = WQMWorkbenchLabel([clock stringFromDate:backup.createdAt ?: NSDate.distantPast], 16, UIFontWeightBold, WQMTheme.textPrimaryColor);
    time.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightBold];

    WQMTimelineKind kind = [self kindFor:backup index:index];
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    if (kind == WQMTimelineKindSafety) [parts addObject:WQML(@"WORKBENCH_TAG_SAFETY", @"恢复前自动保存")];
    if (kind == WQMTimelineKindDoubtful) {
        [parts addObject:backup.origin == WQMBackupOriginImported ? WQML(@"WORKBENCH_TAG_IMPORTED", @"来自其他设备")
                                                                  : WQML(@"WORKBENCH_TAG_UNVERIFIED", @"来源未验证")];
    }
    if (backup.scopeName.length) [parts addObject:backup.scopeName];
    [parts addObject:WQMFormatBytes(backup.totalBytes)];
    NSMutableAttributedString *detail = [NSMutableAttributedString new];
    UIFont *small = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 21);
    if (backup.encrypted) {
        NSTextAttachment *lock = [NSTextAttachment textAttachmentWithImage:[[UIImage systemImageNamed:@"lock.fill"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold]]
                imageWithTintColor:UIColor.systemGreenColor renderingMode:UIImageRenderingModeAlwaysOriginal]];
        [detail appendAttributedString:[NSAttributedString attributedStringWithAttachment:lock]];
        [detail appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:WQML(@"WORKBENCH_TAG_ENCRYPTED", @"已加密")]
            attributes:@{NSFontAttributeName: small, NSForegroundColorAttributeName: UIColor.systemGreenColor}]];
        [detail appendAttributedString:[[NSAttributedString alloc] initWithString:@" · "
            attributes:@{NSFontAttributeName: small, NSForegroundColorAttributeName: WQMTheme.textSecondaryColor}]];
    }
    [detail appendAttributedString:[[NSAttributedString alloc] initWithString:[parts componentsJoinedByString:@" · "]
        attributes:@{NSFontAttributeName: small, NSForegroundColorAttributeName: WQMTheme.textSecondaryColor}]];
    UILabel *sub = WQMWorkbenchLabel(@"", 13, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    sub.attributedText = detail;
    sub.numberOfLines = 1;
    sub.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableArray<UIView *> *lines = [NSMutableArray arrayWithObjects:time, sub, nil];
    if (backup.note.length) {
        UILabel *note = WQMWorkbenchLabel(backup.note, 12.5, UIFontWeightRegular, WQMTheme.textSecondaryColor);
        note.numberOfLines = 2;
        [lines addObject:note];
    }
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:lines];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 2;
    texts.userInteractionEnabled = NO;

    NSRelativeDateTimeFormatter *relative = [NSRelativeDateTimeFormatter new];
    relative.locale = WQMLanguageManager.sharedManager.locale;
    relative.unitsStyle = NSRelativeDateTimeFormatterUnitsStyleFull;
    NSString *agoText = backup.createdAt ? [relative localizedStringForDate:backup.createdAt relativeToDate:NSDate.date] : @"";
    UILabel *ago = WQMWorkbenchLabel(agoText, 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    ago.numberOfLines = 1;
    [ago setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [ago setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
    chevron.tintColor = UIColor.tertiaryLabelColor;
    [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    for (UIView *view in @[texts, ago, chevron]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        view.userInteractionEnabled = NO;
        [card addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [texts.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [texts.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [texts.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [ago.leadingAnchor constraintGreaterThanOrEqualToAnchor:texts.trailingAnchor constant:8],
        [ago.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [chevron.leadingAnchor constraintEqualToAnchor:ago.trailingAnchor constant:8],
        [chevron.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [chevron.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
    ]];
    card.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", time.text, detail.string, agoText];
    [card addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        WQMRestoreWorkbenchViewController *inspection = [[WQMRestoreWorkbenchViewController alloc]
            initWithBackup:backup targetApp:self->_app restore:self->_restore];
        [self.navigationController pushViewController:inspection animated:YES];
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [UIView animateWithDuration:0.12 animations:^{ card.transform = CGAffineTransformMakeScale(0.97, 0.97); }];
    }] forControlEvents:UIControlEventTouchDown];
    [card addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [UIView animateWithDuration:0.2 animations:^{ card.transform = CGAffineTransformIdentity; }];
    }] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return card;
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
    if (_backup.encrypted && !WQMKeyAuthenticator.operationActive) {
        // Checking opens the backup: with verification on, the owner is asked once here, and
        // the restore that follows from this page uses the same verification.
        [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_INSPECT", @"检查加密的备份")
                                           completion:^(BOOL allowed, NSError *error) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (allowed) { [self inspectVerified]; return; }
            self->_verified = NO;
            self->_message = [WQMKeyAuthenticator messageForError:error];
            self->_finished = YES;
            [self updateInspection];
        }];
        return;
    }
    [self inspectVerified];
}

- (void)inspectVerified
{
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
