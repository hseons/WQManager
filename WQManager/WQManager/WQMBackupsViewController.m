#import "WQMFilesViewController.h"
#import "WQMBackupsViewController.h"
#import "WQMBackupFileRecoveryViewController.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMRestoreConfirmationPresenter.h"
#import "WQMAppLocator.h"
#import "WQAccess.h"
#import "WQMBackupArchiveService.h"
#import "WQMMigrationReceiveViewController.h"
#import "WQMWiFiShareViewController.h"
#import "WQMAppModel.h"
#import "WQMAppPickerViewController.h"
#import "WQMBackupSelectionViewController.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMNextSteps.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMLanguageManager.h"
#import "WQMRestoreService.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *WQMBackupReasonText(NSString *reason)
{
    if ([reason isEqualToString:@"恢复前自动安全备份"] ||
        [reason isEqualToString:@"Automatic safety backup before restore"]) {
        return WQML(@"RESTORE_SAFETY_REASON", @"恢复前自动安全备份");
    }
    return reason;
}

// 备份行会反复配置，NSDateFormatter 按语言缓存复用；时间按「今天 / 昨天 / 日期」自动降级，
// 这样同一 App 的多份备份一眼就能看出先后，也不会顶满整行。
static NSDateFormatter *WQMBackupSharedFormatter(NSDateFormatterStyle dateStyle, NSDateFormatterStyle timeStyle)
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

static NSString *WQMBackupDateText(NSDate *date, NSString *template);

static NSString *WQMBackupTimestampText(NSDate *date)
{
    if (!date) return @"";
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSDateFormatter *timeFormatter = WQMBackupSharedFormatter(NSDateFormatterNoStyle,
                                                              NSDateFormatterShortStyle);
    NSString *timeText = [timeFormatter stringFromDate:date];
    if ([calendar isDateInToday:date]) {
        return [NSString stringWithFormat:WQML(@"TIMESTAMP_TODAY_FORMAT", @"今天 %@"), timeText];
    }
    if ([calendar isDateInYesterday:date]) {
        return [NSString stringWithFormat:WQML(@"TIMESTAMP_YESTERDAY_FORMAT", @"昨天 %@"), timeText];
    }
    BOOL sameYear = [calendar component:NSCalendarUnitYear fromDate:date] ==
                    [calendar component:NSCalendarUnitYear fromDate:NSDate.date];
    NSString *dateText = WQMBackupDateText(date, sameYear ? @"MMMd" : @"yMMMd");
    return [NSString stringWithFormat:@"%@ %@", dateText, timeText];
}

// 按本地化模板生成日期串（中文「11月15日」、英文「Nov 15」），同样按语言缓存。
static NSString *WQMBackupDateText(NSDate *date, NSString *template)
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
    NSString *key = [NSString stringWithFormat:@"%@|%@", localeIdentifier, template];
    NSDateFormatter *formatter = cache[key];
    if (!formatter) {
        formatter = [NSDateFormatter new];
        formatter.locale = locale;
        [formatter setLocalizedDateFormatFromTemplate:template];
        cache[key] = formatter;
    }
    return [formatter stringFromDate:date];
}

// 校验时间只用来给用户一个「什么时候验过」的锚点，固定成 MM-dd HH:mm 比本地化
// 长短格式更省行宽，也不会因为语言切换把「内容校验通过」挤掉。
static NSString *WQMBackupVerificationTimestampText(NSDate *date)
{
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"MM-dd HH:mm";
    });
    return [formatter stringFromDate:date];
}

@interface WQMBackupsSummaryView : UIView
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UISearchBar *searchBar;
/// 有异常备份但正常备份为空时，摘要也要说明「不是没有东西」，否则和下面的
/// 异常节自相矛盾。
@property (nonatomic) NSUInteger anomalyCount;
- (void)setBackups:(NSArray<WQMBackupRecord *> *)backups;
@end

@implementation WQMBackupsSummaryView {
    WQMSoftSurfaceView *_card;
    BOOL _playedEntrance;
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
        caption.text = WQML(@"LOCAL_BACKUPS", @"本地备份");
        caption.font = [WQMTheme sectionTitleFont];
        caption.textColor = WQMTheme.textSecondaryColor;

        _valueLabel = [UILabel new];
        _valueLabel.text = @"0";
        _valueLabel.font = [WQMTheme displayNumberFont];
        _valueLabel.textColor = WQMTheme.textPrimaryColor;
        _valueLabel.adjustsFontForContentSizeCategory = YES;

        _detailLabel = [UILabel new];
        _detailLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _detailLabel.textColor = WQMTheme.textSecondaryColor;
        _detailLabel.numberOfLines = 2;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[caption, _valueLabel, _detailLabel]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 6;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [stack setCustomSpacing:3 afterView:caption];
        [_card addSubview:stack];
        UIStackView *outer = [[UIStackView alloc] initWithArrangedSubviews:@[_searchBar, _card]];
        outer.axis = UILayoutConstraintAxisVertical;
        outer.spacing = 8;
        outer.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:outer];

        NSLayoutConstraint *headerFill = [outer.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-24];
        headerFill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_searchBar.heightAnchor constraintGreaterThanOrEqualToConstant:48],
            [stack.topAnchor constraintEqualToAnchor:_card.topAnchor constant:19],
            [stack.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:20],
            [stack.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-20],
            [stack.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-17],
            [outer.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [outer.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [outer.widthAnchor constraintLessThanOrEqualToConstant:760],
            headerFill,
            [outer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8],
        ]];
    }
    return self;
}

- (void)setBackups:(NSArray<WQMBackupRecord *> *)backups
{
    unsigned long long total = 0;
    for (WQMBackupRecord *backup in backups) total += backup.totalBytes;
    [WQMTheme animateLabelChange:self.valueLabel update:^{
        self.valueLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)backups.count];
    }];
    NSString *size = WQMFormatBytes(total);
    [WQMTheme animateLabelChange:self.detailLabel update:^{
        if (!backups.count && self.anomalyCount) {
            self.detailLabel.text = [NSString stringWithFormat:
                WQML(@"BACKUPS_ANOMALY_ONLY_DETAIL",
                     @"%lu 个备份目录无法读取，可在下方查看原因。"),
                (unsigned long)self.anomalyCount];
        } else if (!backups.count) {
            self.detailLabel.text = WQML(@"BACKUPS_EMPTY_DETAIL",
                                         @"还没有备份。可在“应用”页面选择 App 创建。");
        } else if (total == 0) {
            self.detailLabel.text = WQML(@"BACKUPS_LEGACY_SIZE",
                                         @"清单完整 · 旧备份体积待统计");
        } else {
            self.detailLabel.text = [NSString stringWithFormat:
                                     WQML(@"BACKUPS_VALIDATED_DETAIL", @"%@ · 清单完整且已校验"), size];
        }
    }];
    if (!_playedEntrance) {
        _playedEntrance = YES;
        [WQMTheme animateEntrance:_card delay:0.02];
    }
}

@end

@interface WQMBackupsCompactSummaryView : UIVisualEffectView
@property (nonatomic, strong) UILabel *countLabel;
@property (nonatomic, strong) UILabel *sizeLabel;
- (void)updateCountText:(NSString *)countText sizeText:(NSString *)sizeText;
@end

@implementation WQMBackupsCompactSummaryView {
    UIView *_iconBackground;
    UIImageView *_iconView;
    UIView *_separatorDot;
}

- (instancetype)init
{
    self = [super initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
    if (self) {
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.cornerRadius = 19;
        self.layer.borderWidth = 0.5;
        self.clipsToBounds = YES;

        _iconBackground = [UIView new];
        _iconBackground.translatesAutoresizingMaskIntoConstraints = NO;
        _iconBackground.backgroundColor = WQMTheme.inverseSurfaceColor;
        _iconBackground.layer.cornerRadius = 12;

        _iconView = [[UIImageView alloc] initWithImage:
                     [UIImage systemImageNamed:@"externaldrive.fill"]];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = WQMTheme.inverseTextColor;
        _iconView.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:12
                                                           weight:UIImageSymbolWeightSemibold];
        [_iconBackground addSubview:_iconView];

        _countLabel = [UILabel new];
        _countLabel.font = [UIFont monospacedDigitSystemFontOfSize:13
                                                            weight:UIFontWeightSemibold];
        _countLabel.textColor = WQMTheme.textPrimaryColor;

        _separatorDot = [UIView new];
        _separatorDot.translatesAutoresizingMaskIntoConstraints = NO;
        _separatorDot.backgroundColor = WQMTheme.textSecondaryColor;
        _separatorDot.layer.cornerRadius = 1.5;

        _sizeLabel = [UILabel new];
        _sizeLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        _sizeLabel.textColor = WQMTheme.textSecondaryColor;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
            _iconBackground, _countLabel, _separatorDot, _sizeLabel
        ]];
        stack.axis = UILayoutConstraintAxisHorizontal;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 6;
        [stack setCustomSpacing:7 afterView:_iconBackground];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];

        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:7],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-11],
            [stack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconBackground.widthAnchor constraintEqualToConstant:24],
            [_iconBackground.heightAnchor constraintEqualToConstant:24],
            [_iconView.centerXAnchor constraintEqualToAnchor:_iconBackground.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:_iconBackground.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:14],
            [_iconView.heightAnchor constraintEqualToConstant:14],
            [_separatorDot.widthAnchor constraintEqualToConstant:3],
            [_separatorDot.heightAnchor constraintEqualToConstant:3],
        ]];
        [self updateAppearance];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class,
                                        UITraitAccessibilityContrast.class]
                           withTarget:self
                               action:@selector(updateAppearance)];
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(updateAppearance)
                                                   name:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                                                 object:nil];
    }
    return self;
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (CGSize)intrinsicContentSize
{
    CGFloat width = 7 + 24 + 7;
    width += ceil(_countLabel.intrinsicContentSize.width);
    width += 6 + 3 + 6;
    width += ceil(_sizeLabel.intrinsicContentSize.width);
    width += 11;
    return CGSizeMake(width, 36);
}

- (void)updateAppearance
{
    UIVisualEffect *effect = UIAccessibilityIsReduceTransparencyEnabled()
        ? nil
        : [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    self.effect = effect;
    self.backgroundColor = effect
        ? UIColor.clearColor
        : [WQMTheme.raisedSurfaceColor colorWithAlphaComponent:0.97];
    self.layer.borderColor =
        [WQMTheme.separatorColor colorWithAlphaComponent:0.72].CGColor;
}

- (void)updateCountText:(NSString *)countText sizeText:(NSString *)sizeText
{
    self.countLabel.text = countText ?: @"";
    self.sizeLabel.text = sizeText ?: @"";
    [self invalidateIntrinsicContentSize];
}

@end

@interface WQMBackupCardCell : UITableViewCell
@property (nonatomic, strong) WQMSoftSurfaceView *cardView;
@property (nonatomic, strong) UIListContentView *listContentView;
- (void)configureWithBackup:(WQMBackupRecord *)backup verifiedAt:(nullable NSDate *)verifiedAt
                  failedAt:(nullable NSDate *)failedAt;
- (void)configureWithAnomalyName:(NSString *)name reason:(NSString *)reason;
- (void)configureEmpty;
- (void)configureEmptyFiltered;
- (void)playEntranceWithDelay:(NSTimeInterval)delay;
@end

@implementation WQMBackupCardCell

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
        configuration.image = [UIImage systemImageNamed:@"externaldrive.fill"];
        configuration.imageProperties.maximumSize = CGSizeMake(46, 46);
        configuration.imageProperties.reservedLayoutSize = CGSizeMake(46, 46);
        configuration.imageProperties.cornerRadius = 14;
        configuration.imageProperties.tintColor = WQMTheme.textPrimaryColor;
        _listContentView = [[UIListContentView alloc] initWithConfiguration:configuration];
        _listContentView.translatesAutoresizingMaskIntoConstraints = NO;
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
            [_listContentView.topAnchor constraintEqualToAnchor:_cardView.topAnchor constant:10],
            [_listContentView.leadingAnchor constraintEqualToAnchor:_cardView.leadingAnchor constant:14],
            [_listContentView.trailingAnchor constraintEqualToAnchor:_cardView.trailingAnchor constant:-14],
            [_listContentView.bottomAnchor constraintEqualToAnchor:_cardView.bottomAnchor constant:-10],
            [_cardView.heightAnchor constraintGreaterThanOrEqualToConstant:70],
        ]];
    }
    return self;
}

- (void)configureWithBackup:(WQMBackupRecord *)backup verifiedAt:(nullable NSDate *)verifiedAt
                  failedAt:(nullable NSDate *)failedAt
{
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    NSString *reason = WQMBackupReasonText(backup.reason);
    configuration.text = backup.note.length ? backup.note : (reason.length ? reason : backup.scopeName);
    NSString *symbol = @"externaldrive.fill";
    if ([reason isEqualToString:WQML(@"RESTORE_SAFETY_REASON", @"恢复前自动安全备份")]) {
        symbol = @"shield.fill";
    } else if ([backup.scopeCode isEqualToString:@"quick"]) {
        symbol = @"bolt.fill";
    }
    if (backup.protectedBackup) symbol = @"lock.shield.fill";
    configuration.image = [UIImage systemImageNamed:symbol];
    NSString *sizeText = backup.totalBytes
        ? WQMFormatBytes(backup.totalBytes)
        : WQML(@"BACKUP_SIZE_PENDING", @"大小待统计");
    configuration.secondaryText = [NSString stringWithFormat:@"%@ · %@%@",
                                   WQMBackupTimestampText(backup.createdAt),
                                   sizeText,
                                   backup.scopeName.length && !reason.length
                                       ? [NSString stringWithFormat:@" · %@", backup.scopeName]
                                       : @""];
    if (backup.protectedBackup) configuration.secondaryText = [configuration.secondaryText stringByAppendingFormat:@" · %@", WQML(@"BACKUP_PROTECTED", @"重要备份已保护")];
    if (failedAt) {
        configuration.secondaryText = [configuration.secondaryText stringByAppendingFormat:
            @" · %@", [NSString stringWithFormat:WQML(@"BACKUP_CONTENT_FAILED_SUFFIX", @"内容校验未通过 %@"),
                       WQMBackupVerificationTimestampText(failedAt)]];
    } else if (verifiedAt) {
        configuration.secondaryText = [configuration.secondaryText stringByAppendingFormat:
            @" · %@", [NSString stringWithFormat:WQML(@"BACKUP_CONTENT_VERIFIED_SUFFIX",
                                                       @"内容校验通过 %@"),
                       WQMBackupVerificationTimestampText(verifiedAt)]];
    }
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    self.listContentView.configuration = configuration;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@",
                               backup.displayName, configuration.secondaryText, configuration.text];
    self.accessibilityTraits = UIAccessibilityTraitButton;
}

- (void)configureWithAnomalyName:(NSString *)name reason:(NSString *)reason
{
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.text = name.length ? name : WQML(@"BACKUP_ANOMALY_UNNAMED", @"未命名的备份目录");
    configuration.secondaryText = reason;
    configuration.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
    configuration.imageProperties.tintColor = WQMTheme.warningColor;
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    self.listContentView.configuration = configuration;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", configuration.text, reason ?: @""];
    self.accessibilityTraits = UIAccessibilityTraitButton;
}

- (void)configureEmptyFiltered
{
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.text = WQML(@"BACKUPS_NO_MATCH", @"没有符合搜索的备份");
    configuration.secondaryText = WQML(@"BACKUPS_ADJUST_SEARCH", @"换个 App 名称或 Bundle ID 试试。");
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    configuration.image = [UIImage systemImageNamed:@"magnifyingglass"];
    self.listContentView.configuration = configuration;
    self.accessibilityLabel = WQML(@"BACKUPS_NO_MATCH", @"没有符合搜索的备份");
}

- (void)configureEmpty
{
    UIListContentConfiguration *configuration = (UIListContentConfiguration *)self.listContentView.configuration;
    configuration.text = WQML(@"BACKUPS_EMPTY_TITLE", @"还没有备份");
    configuration.secondaryText = WQML(@"BACKUPS_EMPTY_HINT_V2",
                                       @"点左上角“新建备份”，或从应用页选择 App。");
    configuration.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    configuration.textProperties.color = WQMTheme.textPrimaryColor;
    configuration.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    configuration.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    configuration.image = [UIImage systemImageNamed:@"externaldrive.badge.xmark"];
    self.listContentView.configuration = configuration;
    self.accessibilityLabel = WQML(@"BACKUPS_EMPTY_TITLE", @"还没有备份");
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

/// 分组头：左边显示「名称 · N 份 · 总大小」，右边备份这个 App 的当前数据。
/// 用独立视图是为了不把按钮塞进 cell（否则行索引和点击语义都会乱）。
@interface WQMBackupSectionHeaderView : UITableViewHeaderFooterView
- (void)configureWithTitle:(nullable NSString *)title
               actionTitle:(nullable NSString *)actionTitle
                    action:(nullable dispatch_block_t)action;
- (void)setActionButtonIdentifier:(nullable NSString *)identifier;
@end

@implementation WQMBackupSectionHeaderView {
    UILabel *_titleLabel;
    UIButton *_actionButton;
    dispatch_block_t _action;
}

- (instancetype)initWithReuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithReuseIdentifier:reuseIdentifier];
    if (self) {
        self.contentView.backgroundColor = UIColor.clearColor;

        _titleLabel = [UILabel new];
        _titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        _titleLabel.textColor = WQMTheme.textSecondaryColor;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisHorizontal];

        _actionButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _actionButton.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton.hidden = YES;
        [_actionButton addTarget:self action:@selector(invokeAction)
                forControlEvents:UIControlEventTouchUpInside];
        [_actionButton setContentHuggingPriority:UILayoutPriorityRequired
                                 forAxis:UILayoutConstraintAxisHorizontal];

        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:24],
            [_titleLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_actionButton.leadingAnchor
                                                                 constant:-8],
            [_actionButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:_titleLabel.trailingAnchor
                                                                     constant:8],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor
                                                         constant:-16],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_actionButton.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title
               actionTitle:(NSString *)actionTitle
                    action:(dispatch_block_t)action
{
    _titleLabel.text = title;
    _action = [action copy];
    _actionButton.hidden = actionTitle.length == 0 || action == nil;
    if (_actionButton.hidden) return;

    UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
    configuration.baseForegroundColor = WQMTheme.textPrimaryColor;
    configuration.attributedTitle = [[NSAttributedString alloc] initWithString:actionTitle
        attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: WQMTheme.textPrimaryColor,
        }];
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(4, 10, 4, 10);
    configuration.background.backgroundColor = WQMTheme.surfaceColor;
    configuration.background.strokeColor = WQMTheme.separatorColor;
    configuration.background.strokeWidth = 1;
    configuration.background.cornerRadius = 10;
    configuration.background.backgroundInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 0);
    _actionButton.configuration = configuration;
    _actionButton.accessibilityHint = WQML(@"BACKUP_CURRENT_DATA_HINT",
        @"选择这个 App 当前数据的备份范围，确认后新建一份备份");
}

- (void)setActionButtonIdentifier:(NSString *)identifier
{
    _actionButton.accessibilityIdentifier = identifier;
}

- (void)invokeAction
{
    if (_action) _action();
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    _action = nil;
    _actionButton.hidden = YES;
}

@end

@implementation WQMBackupsViewController {
    NSArray<WQMBackupRecord *> *_backups;
    NSArray<WQMBackupGroup *> *_groups;
    NSArray<WQMBackupGroup *> *_visibleGroups;
    NSString *_query;
    WQMConfirmationGate *_recoveryGate;
    BOOL _recoveryPrompted;
    WQMBackupsSummaryView *_summaryView;
    WQMBackupsCompactSummaryView *_compactSummaryView;
    NSMutableSet<NSString *> *_animatedBackups;
    NSUInteger _reloadGeneration;
    WQMBackupArchiveService *_archiveService;
    WQMConfirmationGate *_deleteGate;
    NSURL *_temporaryExportURL;
    BOOL _importing;
    NSProgress *_packingMigration;
    WQMRestoreConfirmationPresenter *_restorePresenter;
    WQScanCancellation *_locateCancellation;
    WQScanCancellation *_backupLocateCancellation;
    WQScanCancellation *_importLocateCancellation;
    NSArray<NSDictionary<NSString *, id> *> *_anomalies;
    NSArray<NSDictionary<NSString *, id> *> *_visibleAnomalies;
    NSMutableDictionary<NSString *, NSDate *> *_verificationDates;
    NSMutableDictionary<NSString *, NSDate *> *_verificationFailures;
    NSMutableDictionary<NSString *, NSDate *> *_unsavedVerificationFailures;
    NSString *_pendingFilterBundleIdentifier;
    BOOL _didLoadBackups;
    BOOL _allowsCompactSummary;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)dealloc
{
    [_compactSummaryView removeFromSuperview];
    [_packingMigration cancel];
    [_locateCancellation cancel];
    [_backupLocateCancellation cancel];
    [_importLocateCancellation cancel];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"TAB_BACKUPS", @"备份");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.tableView.accessibilityIdentifier = @"backups.table";
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 90;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.contentInset = [WQMTheme tabContentInset];
    _animatedBackups = [NSMutableSet new];
    _verificationDates = [NSMutableDictionary new];
    _anomalies = @[];
    _visibleAnomalies = @[];
    _archiveService = [WQMBackupArchiveService new];
    _summaryView = [[WQMBackupsSummaryView alloc] initWithFrame:
                    CGRectMake(0, 0, self.tableView.bounds.size.width, 138)];
    _summaryView.searchBar.delegate = self;
    _summaryView.searchBar.accessibilityIdentifier = @"backups.search";
    self.tableView.tableHeaderView = _summaryView;
    _compactSummaryView = [WQMBackupsCompactSummaryView new];
    _compactSummaryView.userInteractionEnabled = NO;
    _compactSummaryView.isAccessibilityElement = YES;
    _compactSummaryView.accessibilityIdentifier = @"backups.compact-summary";
    self.refreshControl = [UIRefreshControl new];
    [WQMTheme styleRefreshControl:self.refreshControl];
    [self.refreshControl addTarget:self action:@selector(reloadBackups) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(reloadBackups)
                                               name:WQMBackupStoreDidChangeNotification
                                             object:nil];
#if DEBUG
    NSString *fixtureQuery = [NSProcessInfo.processInfo.environment[@"WQM_UI_BACKUP_QUERY"] copy];
    if (fixtureQuery.length) {
        _summaryView.searchBar.text = fixtureQuery;
        _query = fixtureQuery;
    }
#endif
    [self reloadBackups];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    _allowsCompactSummary = YES;
    self.navigationItem.title = WQML(@"TAB_BACKUPS", @"备份");
    if (_compactSummaryView.superview) {
        _compactSummaryView.hidden = YES;
        _compactSummaryView.alpha = 0;
        [_compactSummaryView removeFromSuperview];
    }
    [self reloadBackups];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    _allowsCompactSummary = NO;
    _compactSummaryView.hidden = YES;
    _compactSummaryView.alpha = 0;
    [_compactSummaryView removeFromSuperview];
    self.navigationItem.title = WQML(@"TAB_BACKUPS", @"备份");
    [_summaryView.searchBar resignFirstResponder];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (!_recoveryPrompted && [WQMRestoreService activeRecoverySummary]) {
        _recoveryPrompted = YES;
        [self showRecoveryConfirmation];
    }
}

- (void)reloadBackups
{
    NSUInteger generation = ++_reloadGeneration;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMBackupRecord *> *backups = [WQMBackupStore allBackups];
        // 异常目录与校验时间都在后台读：清单解析要碰文件系统，不能放到主线程。
        NSArray<NSDictionary<NSString *, id> *> *anomalies = [WQMBackupStore anomalousBackups];
        NSMutableDictionary<NSString *, NSDate *> *verificationDates = [NSMutableDictionary new];
        NSMutableDictionary<NSString *, NSDate *> *verificationFailures = [NSMutableDictionary new];
        for (WQMBackupRecord *backup in backups) {
            NSDate *verifiedAt = [WQMBackupStore contentVerifiedAtForPath:backup.path];
            if (verifiedAt) verificationDates[backup.path] = verifiedAt;
            NSDate *failedAt = [WQMBackupStore contentVerificationFailedAtForPath:backup.path];
            if (failedAt) verificationFailures[backup.path] = failedAt;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_reloadGeneration) return;
            // 即使磁盘写入失败，本次会话也不能继续展示刚刚失效的通过标记。
            for (WQMBackupRecord *backup in backups) {
                NSDate *unsavedFailure = self->_unsavedVerificationFailures[backup.path];
                if (!unsavedFailure) continue;
                [verificationDates removeObjectForKey:backup.path];
                verificationFailures[backup.path] = unsavedFailure;
            }
            self->_backups = backups;
            self->_groups = [WQMBackupStore groupsForRecords:backups];
            self->_anomalies = anomalies;
            self->_verificationDates = verificationDates;
            self->_verificationFailures = verificationFailures;
            [self->_animatedBackups removeAllObjects];
            self->_summaryView.anomalyCount = anomalies.count;
            [self->_summaryView setBackups:backups];
            [self updateCompactSummaryText:backups];
            self->_didLoadBackups = YES;
            NSString *recovery = [WQMRestoreService activeRecoverySummary];
            UIBarButtonItem *find = [[UIBarButtonItem alloc] initWithTitle:WQML(@"BACKUP_RECOVERY_TITLE", @"找回文件")
                style:UIBarButtonItemStylePlain target:self action:@selector(findBackupFiles)];
            find.accessibilityIdentifier = @"backups.find-files";
            if (recovery) {
                UIBarButtonItem *repair = [[UIBarButtonItem alloc] initWithTitle:WQML(@"RECOVERY_ACTION", @"修复中断")
                    style:UIBarButtonItemStylePlain target:self action:@selector(showRecoveryConfirmation)];
                self.navigationItem.rightBarButtonItems = @[find, repair];
            } else {
                self.navigationItem.rightBarButtonItems = @[find];
            }
            __weak typeof(self) weakSelf = self;
            UIAction *create = [UIAction actionWithTitle:WQML(@"BACKUP_NEW", @"新建备份") image:[UIImage systemImageNamed:@"plus"]
                identifier:nil handler:^(__unused UIAction *action) { [weakSelf presentNewBackupPicker]; }];
            UIAction *files = [UIAction actionWithTitle:WQML(@"OPERATION_IMPORT", @"导入备份") image:[UIImage systemImageNamed:@"folder"]
                identifier:nil handler:^(__unused UIAction *action) { [weakSelf importBackup]; }];
            UIAction *receive = [UIAction actionWithTitle:WQML(@"MIGRATION_RECEIVE", @"接收备份") image:[UIImage systemImageNamed:@"qrcode.viewfinder"]
                identifier:nil handler:^(__unused UIAction *action) { [weakSelf receiveMigration]; }];
            UIBarButtonItem *import = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"square.and.arrow.down"]
                menu:[UIMenu menuWithChildren:@[create, files, receive]]];
            import.accessibilityLabel = WQML(@"OPERATION_IMPORT", @"导入备份");
            import.accessibilityIdentifier = @"backups.import-menu";
            self.navigationItem.leftBarButtonItem = import;
            [self.refreshControl endRefreshing];
            // 应用详情可能在本页数据还没读完时就跳过来，这里把待处理的过滤落下去。
            [self applyPendingBundleFilter];
            [self rebuildVisibleGroups];
#if DEBUG
            NSString *fixtureOffset =
                NSProcessInfo.processInfo.environment[@"WQM_UI_BACKUPS_SCROLL_OFFSET"];
            if (fixtureOffset.length) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    CGFloat offset = fixtureOffset.doubleValue;
                    CGFloat topInset = self.tableView.adjustedContentInset.top;
                    [self.tableView setContentOffset:CGPointMake(0, -topInset + offset)
                                            animated:YES];
                    [self updateCompactSummaryForScrollView];
                });
            }
#endif
        });
    });
}

- (void)findBackupFiles
{
    [_summaryView.searchBar resignFirstResponder];
    [self.navigationController pushViewController:[WQMBackupFileRecoveryViewController new] animated:YES];
}

- (void)receiveMigration
{
    [self presentMigrationReceiverWithCode:nil];
}

- (void)receiveMigrationWithCode:(NSString *)code
{
    [self presentMigrationReceiverWithCode:code];
}

- (void)presentMigrationReceiverWithCode:(NSString *)code
{
    [_summaryView.searchBar resignFirstResponder];
    void (^imported)(WQMMigrationReceiveViewController *, WQMBackupRecord *) =
        ^(WQMMigrationReceiveViewController *receiver, WQMBackupRecord *backup) {
            __weak typeof(self) weakSelf = self;
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            UIViewController *preview = self.migrationPreviewProvider ? self.migrationPreviewProvider(backup) :
                [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:nil restore:nil];
            [receiver.navigationController pushViewController:preview animated:YES];
        };
    WQMMigrationReceiveViewController *receiver = code.length ?
        [[WQMMigrationReceiveViewController alloc] initWithImportedBackup:imported initialCode:code] :
        [[WQMMigrationReceiveViewController alloc] initWithImportedBackup:imported];
    [self presentMigrationScreen:receiver];
}

- (void)shareMigrationForBackup:(WQMBackupRecord *)backup
{
    if (_packingMigration) return;
    __weak typeof(self) weakSelf = self;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"MIGRATION_PACKING", @"正在准备迁移包…")
        status:WQML(@"IMPORT_VERIFYING", @"校验备份包…") cancelHandler:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self) [self->_packingMigration cancel];
        }]) return;
    _packingMigration = [_archiveService prepareMigrationForBackup:backup completion:^(NSURL *file, NSString *digest, NSError *error) {
        [WQMLongOperationBanner.shared hideWithCompletion:^{
            __strong typeof(weakSelf) self = weakSelf;
            BOOL cancelled = !self || self->_packingMigration.cancelled;
            if (self) self->_packingMigration = nil;
            if (cancelled || self.navigationController.topViewController != self || !self.viewIfLoaded.window ||
                UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
                if (file) [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
                return;
            }
            if (!file || !digest) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") message:error.localizedDescription];
                return;
            }
            [self presentMigrationScreen:[[WQMWiFiShareViewController alloc] initWithStagedFile:file migrationDigest:digest]];
        }];
    }];
}

- (void)presentMigrationScreen:(UIViewController *)screen
{
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:screen];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    navigation.preferredContentSize = screen.preferredContentSize;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)importBackup
{
    UTType *type = [UTType typeWithIdentifier:[WQMBackupArchiveService backupContentTypeIdentifier]];
    if (!type) type = UTTypeFolder;
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[type] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)presentImportPicker
{
    [self loadViewIfNeeded];
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:NO completion:^{ [self importBackup]; }];
    } else {
        [self importBackup];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
 didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (!url) return;
    [self importBackupAtURL:url];
}

static void WQMRemoveSharedImportSource(NSURL *url)
{
    if (!url.isFileURL) return;
    NSString *temporaryRoot = NSTemporaryDirectory().stringByStandardizingPath;
    NSString *path = url.path.stringByStandardizingPath;
    if (![path hasPrefix:[temporaryRoot stringByAppendingString:@"/"]]) return;
    if (![url.lastPathComponent hasPrefix:@"WQMSharedImport-"]) return;
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
}

- (void)importBackupAtURL:(NSURL *)url
{
    if (!url.isFileURL || _importing) return;
    [self loadViewIfNeeded];
    _importing = YES;
    void (^startImport)(void) = ^{
        if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"IMPORT_PROGRESS_TITLE", @"正在导入")
                                                      status:WQML(@"IMPORT_VERIFYING", @"校验备份包…")
                                               cancelHandler:nil]) {
            self->_importing = NO;
            return;
        }
        WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
        [self->_archiveService importBackupAtURL:url completion:^(WQMBackupRecord *backup, NSError *error) {
            WQMRemoveSharedImportSource(url);
            self->_importing = NO;
            [banner hideWithCompletion:^{
                [self reloadBackups];
                if (error || !backup) {
                    UIAlertController *result = [UIAlertController
                        alertControllerWithTitle:WQML(@"IMPORT_FAILED_TITLE", @"导入失败")
                                         message:error.localizedDescription
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                               style:UIAlertActionStyleDefault handler:nil]];
                    [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
                    return;
                }
                [self presentImportNextStepsForBackup:backup];
            }];
        }];
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:NO completion:startImport];
    } else {
        startImport();
    }
}

#pragma mark - 新建备份 / 备份当前数据

/// 备份页自己的新建入口：先选 App，再走和应用页完全相同的「范围 → 确认 → 备份」链路。
- (void)presentNewBackupPicker
{
    if (self.presentedViewController) return;
    __weak typeof(self) weakSelf = self;
    WQMAppPickerViewController *picker = [[WQMAppPickerViewController alloc]
        initWithCompletion:^(WQMAppModel * _Nullable app) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || !app) return;
            [self beginBackupFlowForApp:app];
        }];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:picker];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)beginBackupFlowForApp:(WQMAppModel *)app
{
    if (!app) return;
    // 选择页会先 pop 自己再回调，这里只在备份页仍处于栈顶时继续，避免在别的页面
    // 上凭空弹出确认框。
    if (self.navigationController.topViewController != self) return;
    __weak typeof(self) weakSelf = self;
    WQMBackupSelectionViewController *selection =
        [[WQMBackupSelectionViewController alloc] initWithApp:app
                                                   completion:^(WQMBackupScopeDescriptor *descriptor) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self && descriptor) [self confirmBackupForApp:app scope:descriptor];
        }];
    [self.navigationController pushViewController:selection animated:YES];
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
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_START", @"开始备份")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self startBackupForApp:app scope:scope];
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
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self reloadBackups];
            if (error || !backup) {
                UIAlertController *result = [UIAlertController
                    alertControllerWithTitle:WQML(@"BACKUP_FAILED_TITLE", @"备份失败")
                                     message:error.localizedDescription
                                               ?: WQML(@"BACKUP_FAILED_UNKNOWN", @"备份没有完成，请重试。")
                              preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                           style:UIAlertActionStyleDefault handler:nil]];
                [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
                return;
            }
            [self presentBackupNextStepsForBackup:backup];
        }];
    }];
}

/// 备份成功的下一步。主操作直接打开这份备份的详情：用 recordAtPath 现读记录，
/// 不依赖刚 reload 出来的数组下标，避免列表还没刷新完时拿错行。
- (void)presentBackupNextStepsForBackup:(WQMBackupRecord *)backup
{
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [WQMNextSteps
        alertWithTitle:WQML(@"BACKUP_COMPLETE_TITLE", @"备份完成")
               message:[NSString stringWithFormat:@"%@ · %@", backup.displayName, backup.scopeName]
          primaryTitle:WQML(@"BACKUP_VIEW_THIS", @"查看这份备份")
        primaryHandler:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            // recordAtPath 要读清单，不能在主线程做；读不到就退回服务返回的记录。
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                WQMBackupRecord *record = [WQMBackupRecord recordAtPath:backup.path error:NULL];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!self || self.navigationController.topViewController != self) return;
                    [self showDetailsForBackup:record ?: backup];
                });
            });
        }
      secondaryTitle:WQML(@"EXPORT_BACKUP", @"导出备份包")
    secondaryHandler:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [WQMNextSteps exportBackup:backup from:self sourceView:self.view];
    }];
    [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

/// 分组头的「备份当前数据」：备份只记 Bundle ID，落盘前必须现查设备上的容器。
- (void)prepareRebackupForGroup:(WQMBackupGroup *)group
{
    if (!group.bundleIdentifier.length || _backupLocateCancellation) return;
    WQScanCancellation *token = [WQScanCancellation new];
    _backupLocateCancellation = token;
    BOOL bannerShown = [WQMLongOperationBanner
        tryStartOperationWithTitle:WQML(@"BACKUP_LOCATE_APP", @"正在查找 App")
                         status:group.displayName
                  cancelHandler:^{ [token cancel]; }];

    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:group.bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel * _Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_backupLocateCancellation != token || token.isCancelled) return;
        self->_backupLocateCancellation = nil;
        void (^next)(void) = ^{
            if (!self || self.navigationController.topViewController != self || !self.viewIfLoaded.window) return;
            if (!app) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_APP_MISSING_TITLE", @"这个 App 已不在设备上")
                                                 message:WQML(@"BACKUP_APP_MISSING_MESSAGE",
                                                              @"可能是被卸载或容器发生了变化。可在应用页刷新列表，或改为导入已有备份。")];
                return;
            }
            [self beginBackupFlowForApp:app];
        };
        if (bannerShown) [WQMLongOperationBanner.shared hideWithCompletion:next];
        else next();
    }];
}

#pragma mark - 校验与异常备份

- (void)verifyContentForBackup:(WQMBackupRecord *)backup
{
    if (!backup) return;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_VERIFY_TITLE", @"正在校验备份内容")
                                                  status:WQML(@"IMPORT_VERIFYING", @"校验备份包…")
                                           cancelHandler:nil]) return;
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    __weak typeof(self) weakSelf = self;
    [WQMRestoreService inspectBackup:backup targetApp:nil
                          completion:^(BOOL verified,
                                       NSDictionary<NSString *,NSNumber *> * __unused impacts,
                                       NSString * _Nullable message) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        // 写时间戳要碰文件系统，放后台；写完再回主线程刷新列表。
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSError *error = nil;
            BOOL saved = verified
                ? [WQMBackupStore recordContentVerifiedForPath:backup.path error:&error]
                : [WQMBackupStore recordContentVerificationFailedForPath:backup.path error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!verified && !saved) {
                    if (!self->_unsavedVerificationFailures) self->_unsavedVerificationFailures = [NSMutableDictionary new];
                    self->_unsavedVerificationFailures[backup.path] = NSDate.date;
                } else if (saved) {
                    [self->_unsavedVerificationFailures removeObjectForKey:backup.path];
                }
                [banner hideWithCompletion:^{
                    if (self.navigationController.topViewController != self) return;
                    [self reloadBackups];
                    if (!verified) {
                        NSString *failureMessage = message ?: WQML(@"BACKUP_VERIFY_FAILED_MESSAGE",
                            @"备份内容与清单不一致，请重新备份或导入。");
                        if (!saved) failureMessage = [failureMessage stringByAppendingFormat:@"\n\n%@",
                            WQML(@"BACKUP_VERIFY_FAILURE_SAVE_FAILED", @"未能保存本次校验失败状态，请勿依据旧的通过时间判断备份有效。")];
                        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_VERIFY_FAILED_TITLE", @"内容校验未通过")
                                                         message:failureMessage];
                        return;
                    }
                    if (!saved) {
                        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_VERIFY_SAVE_FAILED", @"校验通过，但没能记下时间")
                                                         message:error.localizedDescription];
                        return;
                    }
                    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                    UIAlertController *result = [UIAlertController
                        alertControllerWithTitle:WQML(@"BACKUP_VERIFY_PASSED_TITLE", @"内容校验通过")
                                         message:WQML(@"BACKUP_VERIFY_PASSED_MESSAGE",
                                                      @"备份内容与清单一致，校验时间已记录。")
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                               style:UIAlertActionStyleDefault handler:nil]];
                    [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
                }];
            });
        });
    }];
}

- (void)showAnomalyForItem:(NSDictionary<NSString *, id> *)item
{
    NSString *message = [NSString stringWithFormat:
                         WQML(@"BACKUP_ANOMALY_MESSAGE",
                              @"路径：%@\n\n原因：%@\n\n这份备份不会出现在恢复、导出和对比里。"
                               "复制路径后可自行检查或删除。"),
                         item[@"path"], item[@"reason"]];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:item[@"name"]
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"COPY_PATH", @"复制路径")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = item[@"path"];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLOSE", @"关闭")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - 应用详情跳转

- (NSString *)displayNameForBundleIdentifier:(NSString *)bundleIdentifier
{
    for (WQMBackupGroup *group in _groups) {
        if ([group.bundleIdentifier isEqualToString:bundleIdentifier]) return group.displayName;
    }
    for (WQMBackupRecord *backup in _backups) {
        if ([backup.bundleIdentifier isEqualToString:bundleIdentifier]) return backup.displayName;
    }
    return nil;
}

/// 数据还没读完时保留 pending，等 reloadBackups 完成再落过滤；否则刚切到备份页
/// 时会先显示全量、随后才变，看起来像搜索没生效。
- (void)applyPendingBundleFilter
{
    if (!_pendingFilterBundleIdentifier.length || !_didLoadBackups) return;
    NSString *displayName = [self displayNameForBundleIdentifier:_pendingFilterBundleIdentifier];
    _pendingFilterBundleIdentifier = nil;
    // 找不到这个 App 的备份就回到全部列表：详情面板可能刚删掉最后一份，
    // 不能把用户留在「没有符合搜索」的空页上。
    NSString *query = displayName.length ? displayName : @"";
    _query = query;
    _summaryView.searchBar.text = query;
}

- (void)showBackupsForBundleIdentifier:(NSString *)bundleIdentifier
{
    [self loadViewIfNeeded];
    [self.navigationController popToRootViewControllerAnimated:NO];
    if (!bundleIdentifier.length) {
        _pendingFilterBundleIdentifier = nil;
        _query = @"";
        _summaryView.searchBar.text = @"";
        [self rebuildVisibleGroups];
    } else {
        _pendingFilterBundleIdentifier = [bundleIdentifier copy];
        [self applyPendingBundleFilter];
        [self rebuildVisibleGroups];
    }
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top)
                            animated:NO];
}

#pragma mark - 导入完成

- (void)presentImportNextStepsForBackup:(WQMBackupRecord *)backup
{
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [WQMNextSteps
        alertWithTitle:WQML(@"IMPORT_COMPLETE_TITLE", @"导入完成")
               message:[NSString stringWithFormat:@"%@ · %@", backup.displayName, backup.scopeName]
          primaryTitle:WQML(@"RESTORE_ENTER_WORKBENCH", @"进入恢复工作台")
        primaryHandler:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self) [self openWorkbenchForImportedBackup:backup];
        }
      secondaryTitle:WQML(@"EXPORT_BACKUP", @"导出备份包")
    secondaryHandler:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [WQMNextSteps exportBackup:backup from:self sourceView:self.view];
    }];
    [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

/// 导入的备份可能来自另一台设备，Bundle ID 在本机不一定存在；找不到就带着 nil
/// 进工作台，页面会只读展示并说明不能恢复的原因。
- (void)openWorkbenchForImportedBackup:(WQMBackupRecord *)backup
{
    if (!backup || _importLocateCancellation) return;
    WQScanCancellation *token = [WQScanCancellation new];
    _importLocateCancellation = token;
    BOOL bannerShown = [WQMLongOperationBanner
        tryStartOperationWithTitle:WQML(@"RESTORE_LOCATE_TITLE", @"正在查找 App")
                         status:backup.displayName
                  cancelHandler:^{ [token cancel]; }];

    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:backup.bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel * _Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_importLocateCancellation != token || token.isCancelled) return;
        self->_importLocateCancellation = nil;
        void (^push)(void) = ^{
            if (!self || self.navigationController.topViewController != self || !self.viewIfLoaded.window) return;
            WQMRestoreWorkbenchViewController *workbench = [[WQMRestoreWorkbenchViewController alloc]
                initWithBackup:backup targetApp:app restore:nil];
            [self.navigationController pushViewController:workbench animated:YES];
        };
        if (bannerShown) [WQMLongOperationBanner.shared hideWithCompletion:push];
        else push();
    }];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGSize fitting = [_summaryView systemLayoutSizeFittingSize:
                      CGSizeMake(self.tableView.bounds.size.width, UILayoutFittingCompressedSize.height)
                                        withHorizontalFittingPriority:UILayoutPriorityRequired
                                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(self.tableView.tableHeaderView.frame.size.height - fitting.height) > 0.5) {
        UIView *header = self.tableView.tableHeaderView;
        CGRect frame = header.frame;
        frame.size.width = self.tableView.bounds.size.width;
        frame.size.height = fitting.height;
        header.frame = frame;
        self.tableView.tableHeaderView = header;
    }
    [self updateCompactSummaryForScrollView];
}

- (void)updateCompactSummaryText:(NSArray<WQMBackupRecord *> *)backups
{
    unsigned long long total = 0;
    for (WQMBackupRecord *backup in backups) total += backup.totalBytes;
    NSString *countText = [NSString stringWithFormat:
                           WQML(@"BACKUPS_COMPACT_COUNT", @"%lu 份"),
                           (unsigned long)backups.count];
    NSString *sizeText = total > 0 ? WQMFormatBytes(total) : @"";
    [_compactSummaryView updateCountText:countText sizeText:sizeText];
    _compactSummaryView.accessibilityLabel = total > 0
        ? [NSString stringWithFormat:
           WQML(@"BACKUPS_COMPACT_ACCESSIBILITY", @"备份 %lu 份 · %@"),
           (unsigned long)backups.count, sizeText]
        : countText;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    if (scrollView == self.tableView) [self updateCompactSummaryForScrollView];
}

- (void)updateCompactSummaryForScrollView
{
    if (!_allowsCompactSummary || self.navigationController.topViewController != self ||
        self.viewIfLoaded.window == nil) {
        _compactSummaryView.hidden = YES;
        [_compactSummaryView removeFromSuperview];
        return;
    }
    if (!_summaryView || !_compactSummaryView) return;
    UINavigationController *navigationController = self.navigationController;
    UINavigationBar *navigationBar = navigationController.navigationBar;
    UIView *hostView = navigationController.view;
    if (!navigationBar || !hostView) return;

    CGFloat scrollDistance = self.tableView.contentOffset.y +
        self.tableView.adjustedContentInset.top;
    CGFloat headerHeight = CGRectGetHeight(self.tableView.tableHeaderView.bounds);
    if (headerHeight < 180) headerHeight = 288;
    CGFloat start = MAX(120, headerHeight * 0.55);
    CGFloat end = MAX(start + 90, headerHeight + 20);
    CGFloat progress = (scrollDistance - start) / MAX(end - start, 1);
    progress = MIN(MAX(progress, 0), 1);

    BOOL installed = _compactSummaryView.superview == hostView &&
        !_compactSummaryView.hidden;
    BOOL shouldShow = progress > 0.08 || (installed && progress > 0.02);
    if (shouldShow && !installed) {
        [self attachCompactSummaryViewToNavigationController:navigationController];
        _compactSummaryView.hidden = NO;
        _compactSummaryView.alpha = 0;
        _compactSummaryView.transform = WQMTheme.shouldReduceMotion
            ? CGAffineTransformIdentity
            : CGAffineTransformMakeScale(0.84, 0.84);
        self.navigationItem.title = @"";
        [hostView bringSubviewToFront:_compactSummaryView];
    } else if (!shouldShow && installed) {
        _compactSummaryView.alpha = 0;
        _compactSummaryView.hidden = YES;
        self.navigationItem.title = WQML(@"TAB_BACKUPS", @"备份");
        return;
    }
    if (!shouldShow) return;

    CGFloat eased = 1 - pow(1 - progress, 3);
    _compactSummaryView.alpha = MIN(1, progress / 0.45);
    _compactSummaryView.transform = WQMTheme.shouldReduceMotion
        ? CGAffineTransformIdentity
        : CGAffineTransformMakeScale(0.84 + 0.16 * eased,
                                     0.84 + 0.16 * eased);
}

- (void)attachCompactSummaryViewToNavigationController:(UINavigationController *)navigationController
{
    UIView *hostView = navigationController.view;
    UINavigationBar *navigationBar = navigationController.navigationBar;
    if (!hostView || !navigationBar ||
        _compactSummaryView.superview == hostView) {
        return;
    }
    _compactSummaryView.translatesAutoresizingMaskIntoConstraints = NO;
    [hostView addSubview:_compactSummaryView];
    [NSLayoutConstraint activateConstraints:@[
        [_compactSummaryView.centerXAnchor constraintEqualToAnchor:hostView.centerXAnchor],
        [_compactSummaryView.bottomAnchor constraintEqualToAnchor:navigationBar.bottomAnchor
                                                         constant:-4],
        [_compactSummaryView.leadingAnchor constraintGreaterThanOrEqualToAnchor:hostView.leadingAnchor
                                                                       constant:20],
        [_compactSummaryView.trailingAnchor constraintLessThanOrEqualToAnchor:hostView.trailingAnchor
                                                                      constant:-20],
        [_compactSummaryView.heightAnchor constraintEqualToConstant:36],
    ]];
}

- (void)showRecoveryConfirmation
{
    NSString *summary = [WQMRestoreService activeRecoverySummary];
    if (!summary) return;
    _recoveryGate = [WQMConfirmationGate new];
    NSString *operation = [@"recover:" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (![_recoveryGate beginForOperation:operation]) return;

    UIAlertController *scope = [UIAlertController
        alertControllerWithTitle:WQML(@"RECOVERY_FOUND_TITLE", @"发现中断的恢复")
                         message:[NSString stringWithFormat:
                                  WQML(@"RECOVERY_FOUND_MESSAGE",
                                       @"%@ 上次恢复没有正常完成。\n\n"
                                        "可尝试用自动安全备份回滚目标数据。请先关闭目标 App。"),
                                  summary]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_LATER", @"稍后处理") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_recoveryGate cancel];
    }]];
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_CONTINUE", @"继续修复") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_recoveryGate acknowledgeScopeForOperation:operation]) return;
        [self showFinalRecoveryConfirmation:operation];
    }]];
    [self presentViewController:scope animated:YES completion:nil];
}

- (void)showFinalRecoveryConfirmation:(NSString *)operation
{
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"RECOVERY_FINAL_TITLE", @"最终确认：回滚中断恢复")
                         message:WQML(@"RECOVERY_FINAL_MESSAGE",
                                      @"第二次确认。执行后会再次清空目标目录，并从恢复前自动安全备份复制数据。")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self->_recoveryGate cancel];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_EXECUTE", @"执行回滚")
                                             style:UIAlertActionStyleDestructive
                                           handler:^(__unused UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_recoveryGate authorizeExecutionForOperation:operation]) return;
        [self runRecovery];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)runRecovery
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"RECOVERY_PROGRESS_TITLE", @"正在修复")
                                                  status:WQML(@"PREPARING", @"准备中…")
                                           cancelHandler:nil]) return;
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    [WQMRestoreService recoverActiveRecoveryWithProgress:^(NSString *status) {
        [banner updateStatus:status];
    } completion:^(BOOL success, NSString *message, NSError *error) {
        [banner hideWithCompletion:^{
            self->_recoveryPrompted = YES;
            [self reloadBackups];
            UIAlertController *result = [UIAlertController
                alertControllerWithTitle:success
                    ? WQML(@"RECOVERY_COMPLETE_TITLE", @"修复完成")
                    : WQML(@"RECOVERY_INCOMPLETE_TITLE", @"修复未完成")
                                 message:message ?: error.localizedDescription
                          preferredStyle:UIAlertControllerStyleAlert];
            [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                       style:UIAlertActionStyleDefault handler:nil]];
            [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
        }];
    }];
}

- (WQMBackupRecord *)backupAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section >= (NSInteger)_visibleGroups.count) return nil;
    WQMBackupGroup *group = _visibleGroups[(NSUInteger)indexPath.section];
    if (indexPath.row >= (NSInteger)group.backups.count) return nil;
    return group.backups[(NSUInteger)indexPath.row];
}

/// 异常节永远排在所有正常分组之后，index 就是正常分组数，normal 分组的上标
/// 不受它影响；`backupAtIndexPath:` 也因此在异常节返回 nil。
- (BOOL)isAnomalySection:(NSInteger)section
{
    return _visibleAnomalies.count > 0 && section == (NSInteger)_visibleGroups.count;
}

- (NSDictionary<NSString *, id> *)anomalyAtIndexPath:(NSIndexPath *)indexPath
{
    if (![self isAnomalySection:indexPath.section]) return nil;
    if (indexPath.row >= (NSInteger)_visibleAnomalies.count) return nil;
    return _visibleAnomalies[(NSUInteger)indexPath.row];
}

- (void)rebuildVisibleGroups
{
    NSString *query = _query ?: @"";
    if (!query.length) {
        _visibleGroups = _groups;
        _visibleAnomalies = _anomalies;
    } else {
        NSMutableArray<WQMBackupGroup *> *visible = [NSMutableArray new];
        for (WQMBackupGroup *group in _groups) {
            if ([group.displayName rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [group.bundleIdentifier rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [[WQMAppModel searchInitialsForName:group.displayName] rangeOfString:query.lowercaseString].location != NSNotFound) {
                [visible addObject:group];
            }
        }
        _visibleGroups = visible;
        // 异常目录没有 displayName，只能按目录名和失效原因搜；否则搜索时它
        // 会一直挂在底部，和过滤结果对不上。
        NSMutableArray<NSDictionary<NSString *, id> *> *filtered = [NSMutableArray new];
        for (NSDictionary<NSString *, id> *item in _anomalies) {
            NSString *name = item[@"name"] ?: @"";
            NSString *reason = item[@"reason"] ?: @"";
            if ([name rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [reason rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [filtered addObject:item];
            }
        }
        _visibleAnomalies = filtered;
    }
    [self.tableView reloadData];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText
{
    _query = [searchText stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [self rebuildVisibleGroups];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar
{
    [searchBar resignFirstResponder];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    NSInteger count = (NSInteger)_visibleGroups.count + (_visibleAnomalies.count ? 1 : 0);
    return MAX(count, 1);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if ([self isAnomalySection:section]) return (NSInteger)_visibleAnomalies.count;
    if (section >= (NSInteger)_visibleGroups.count) return 1;
    return MAX((NSInteger)_visibleGroups[(NSUInteger)section].backups.count, 1);
}

/// 分组标题只由自定义 header 渲染：一旦同时实现 titleForHeaderInSection，
/// UIKit 还会把标题写进 header 的默认文本，出现「微信 · 3 份」和默认标题叠在一起的重影。
- (NSString *)headerTitleForSection:(NSInteger)section
{
    if ([self isAnomalySection:section]) {
        return [NSString stringWithFormat:WQML(@"BACKUP_ANOMALY_SECTION", @"异常备份 · %lu"),
                (unsigned long)_visibleAnomalies.count];
    }
    if (!_visibleGroups.count) {
        return _query.length ? nil : WQML(@"BACKUP_BOX", @"备份箱");
    }
    WQMBackupGroup *group = _visibleGroups[(NSUInteger)section];
    NSString *count = [NSString stringWithFormat:WQML(@"BACKUP_GROUP_COUNT", @"%lu 份"),
                       (unsigned long)group.backups.count];
    if (group.totalBytes == 0) return [NSString stringWithFormat:@"%@ · %@", group.displayName, count];
    return [NSString stringWithFormat:@"%@ · %@ · %@",
            group.displayName, count, WQMFormatBytes(group.totalBytes)];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section
{
    if (!_visibleGroups.count && !_visibleAnomalies.count && _query.length) return CGFLOAT_MIN;
    return 44;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    if (!_visibleGroups.count && !_visibleAnomalies.count && _query.length) return nil;
    WQMBackupSectionHeaderView *header =
        [tableView dequeueReusableHeaderFooterViewWithIdentifier:@"backup-header"];
    if (!header) {
        header = [[WQMBackupSectionHeaderView alloc] initWithReuseIdentifier:@"backup-header"];
    }
    NSString *title = [self headerTitleForSection:section];
    if ([self isAnomalySection:section]) {
        [header configureWithTitle:title actionTitle:nil action:nil];
        header.accessibilityIdentifier = @"backups.anomaly-header";
        return header;
    }
    __weak typeof(self) weakSelf = self;
    WQMBackupGroup *group = section < (NSInteger)_visibleGroups.count
        ? _visibleGroups[(NSUInteger)section] : nil;
    dispatch_block_t action = group ? ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self prepareRebackupForGroup:group];
    } : nil;
    [header configureWithTitle:title actionTitle:WQML(@"BACKUP_AGAIN", @"备份当前数据") action:action];
    header.accessibilityIdentifier = @"backups.group-header";
    [header setActionButtonIdentifier:[NSString stringWithFormat:@"backups.group-rebackup.%ld",
                                       (long)section]];
    return header;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMBackupCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"backup"];
    if (!cell) {
        cell = [[WQMBackupCardCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"backup"];
    }
    cell.accessibilityIdentifier = nil;
    if ([self isAnomalySection:indexPath.section]) {
        NSDictionary<NSString *, id> *item = [self anomalyAtIndexPath:indexPath];
        if (item) {
            [cell configureWithAnomalyName:item[@"name"] reason:item[@"reason"]];
            cell.accessibilityIdentifier = [NSString stringWithFormat:@"backups.anomaly.%ld",
                                            (long)indexPath.row];
        }
        return cell;
    }
    WQMBackupRecord *backup = [self backupAtIndexPath:indexPath];
    if (!backup) {
        if (_backups.count) [cell configureEmptyFiltered];
        else [cell configureEmpty];
        return cell;
    }
    [cell configureWithBackup:backup verifiedAt:_verificationDates[backup.path]
                    failedAt:_verificationFailures[backup.path]];
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (![cell isKindOfClass:WQMBackupCardCell.class]) return;
    WQMBackupRecord *backup = [self backupAtIndexPath:indexPath];
    if (!backup) return;
    if ([_animatedBackups containsObject:backup.path]) return;
    [_animatedBackups addObject:backup.path];
    [(WQMBackupCardCell *)cell playEntranceWithDelay:MIN(indexPath.row, 6) * 0.03];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self isAnomalySection:indexPath.section]) {
        NSDictionary<NSString *, id> *item = [self anomalyAtIndexPath:indexPath];
        if (!item) return;
        [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
        [self showAnomalyForItem:item];
        return;
    }
    WQMBackupRecord *backup = [self backupAtIndexPath:indexPath];
    if (!backup) return;
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:backup.displayName
                         message:[NSString stringWithFormat:@"%@ · %@",
                                  backup.scopeName,
                                  WQMFormatBytes(backup.totalBytes)]
                  preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"EXPORT_BACKUP", @"导出备份包") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [self exportBackup:backup];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) { [self shareMigrationForBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"VIEW_DETAILS", @"查看详情") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [self showDetailsForBackup:backup];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_VERIFY_CONTENT", @"校验备份内容")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [self verifyContentForBackup:backup];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_BROWSE", @"浏览备份内容") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self.navigationController pushViewController:[[WQMFilesViewController alloc] initWithBackup:backup] animated:YES];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"WORKBENCH_TITLE", @"恢复工作台")
                                             style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [self openRestoreWorkbenchForBackup:backup];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_COMPARE", @"备份对比") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [self chooseComparisonForBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_EDIT_NOTE", @"编辑备注") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [self editNoteForBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:backup.protectedBackup ? WQML(@"BACKUP_UNPROTECT", @"取消重要备份保护") : WQML(@"BACKUP_PROTECT", @"保护重要备份") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self updateMetadataForBackup:backup note:backup.note protected:!backup.protectedBackup];
    }]];
    if (!backup.protectedBackup) [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"DELETE_BACKUP", @"删除备份") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) { [self confirmDeleteBackup:backup]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = tableView;
    sheet.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
    [self presentViewController:sheet animated:YES completion:nil];
}

/// 从备份页恢复：先把备份对回设备上「当前」的那个 App，再带着它进工作台。
///
/// 备份本身只记着 Bundle ID，恢复必须落到一个能写入的容器上；容器身份
/// 又可能在两次扫描之间变化，所以这里现查一次，拿不到就保持只读并说明原因。
- (void)openRestoreWorkbenchForBackup:(WQMBackupRecord *)backup
{
    if (!backup) return;
    [_locateCancellation cancel];
    _locateCancellation = [WQScanCancellation new];
    WQScanCancellation *token = _locateCancellation;

    BOOL bannerShown = [WQMLongOperationBanner startOperationWithTitle:WQML(@"RESTORE_LOCATE_TITLE", @"正在查找 App")
                                                                status:nil cancelHandler:^{
        [token cancel];
    }];

    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:backup.bundleIdentifier cancellation:token
                                     completion:^(WQMAppModel * _Nullable app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_locateCancellation != token || token.isCancelled) return;
        self->_locateCancellation = nil;
        void (^push)(void) = ^{
            if (self.navigationController.topViewController != self || !self.viewIfLoaded.window) return;
            NSArray<WQMBackupRecord *> *versions = [self->_backups filteredArrayUsingPredicate:
                [NSPredicate predicateWithFormat:@"bundleIdentifier == %@", backup.bundleIdentifier]];
            if (!versions.count) versions = @[backup];
            WQMRestoreWorkbenchViewController *workbench = nil;
            if (app) {
                workbench = [[WQMRestoreWorkbenchViewController alloc]
                    initWithBackups:versions targetApp:app restore:^(WQMBackupRecord *selected) {
                        [self beginRestoreForBackup:selected app:app];
                    }];
            } else {
                // 找不到可写入的 App：仍然让他看内容，但页面会写明为什么不能恢复。
                workbench = [[WQMRestoreWorkbenchViewController alloc]
                    initWithBackups:versions targetApp:nil restore:nil];
            }
            [self.navigationController pushViewController:workbench animated:YES];
        };
        if (bannerShown) [WQMLongOperationBanner.shared hideWithCompletion:push];
        else push();
    }];
}

- (void)beginRestoreForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app
{
    _restorePresenter = [[WQMRestoreConfirmationPresenter alloc]
        initWithNavigationController:self.navigationController];
    __weak typeof(self) weakSelf = self;
    [_restorePresenter beginForBackup:backup app:app completion:^(BOOL restored) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self reloadBackups];
        if (restored) [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    }];
}

- (void)editNoteForBackup:(WQMBackupRecord *)backup
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_EDIT_NOTE", @"编辑备注") message:WQML(@"BACKUP_NOTE_LIMIT", @"最多 300 字。备注随备份包导出；保护状态也会保留。") preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) { field.text = backup.note; field.placeholder = WQML(@"BACKUP_NOTE_PLACEHOLDER", @"例如：更新前、通关存档"); }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"SAVE", @"保存") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self updateMetadataForBackup:backup note:alert.textFields.firstObject.text ?: @"" protected:backup.protectedBackup];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)updateMetadataForBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_METADATA_SAVING", @"保存备份信息") status:nil cancelHandler:nil]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        BOOL saved = [WQMBackupStore updateBackup:backup note:note protected:protectedBackup error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                if (!saved) [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_METADATA_FAILED", @"保存失败") message:error.localizedDescription];
                [self reloadBackups];
            }];
        });
    });
}

- (void)chooseComparisonForBackup:(WQMBackupRecord *)backup
{
    NSMutableArray *candidates = [NSMutableArray new];
    for (WQMBackupRecord *other in _backups) {
        if ([other.path isEqual:backup.path] || ![other.bundleIdentifier isEqual:backup.bundleIdentifier] || ![other.requestedParts isEqualToArray:backup.requestedParts]) continue;
        [candidates addObject:other];
    }
    if (!candidates.count) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_COMPARE", @"备份对比") message:WQML(@"BACKUP_COMPARE_NEEDS_PAIR", @"需要同一 App、相同目录范围的另一份备份。这样新增和删除才有可比性。")];
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_COMPARE_PICK", @"选择另一份备份") message:WQML(@"BACKUP_COMPARE_PICK_HINT", @"列出最近 30 份相同范围的备份。") preferredStyle:UIAlertControllerStyleActionSheet];
    for (WQMBackupRecord *other in [candidates subarrayWithRange:NSMakeRange(0, MIN(candidates.count, 30))]) {
        NSString *date = [NSDateFormatter localizedStringFromDate:other.createdAt dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
        NSString *name = other.note.length ? [NSString stringWithFormat:@"%@ · %@", other.note, date] : date;
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            BOOL selectedOlder = [backup.createdAt compare:other.createdAt] != NSOrderedDescending;
            [self.navigationController pushViewController:[[WQMFilesViewController alloc] initComparingOlder:selectedOlder ? backup : other newer:selectedOlder ? other : backup] animated:YES];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = self.view.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showDetailsForBackup:(WQMBackupRecord *)backup
{
    NSString *reason = WQMBackupReasonText(backup.reason);
    NSString *message = [NSString stringWithFormat:
                         WQML(@"BACKUP_DETAILS_MESSAGE",
                              @"Bundle ID: %@\n范围: %@\n原因: %@\n目录: %@\n系统: %@\n\n%@"),
                         backup.bundleIdentifier,
                         backup.scopeName,
                         reason.length ? reason : WQML(@"BACKUP_REASON_USER", @"用户备份"),
                         [backup.parts componentsJoinedByString:@", "],
                         backup.systemVersion,
                         backup.path];
    message = [message stringByAppendingFormat:@"\n\n%@\n%@", backup.note, backup.protectedBackup ? WQML(@"BACKUP_PROTECTED", @"重要备份已保护") : @""];
    // 清单检查能读出 record 就算通过；内容校验是额外跑一遍哈希，两者分开写，
    // 用户才知道「能打开」和「内容没坏」不是一回事。
    NSDate *verifiedAt = _verificationDates[backup.path];
    NSDate *failedAt = _verificationFailures[backup.path];
    NSString *contentLine = verifiedAt
        ? [NSString stringWithFormat:WQML(@"BACKUP_DETAILS_CONTENT_VERIFIED", @"内容校验：通过 · %@"),
           WQMBackupVerificationTimestampText(verifiedAt)]
        : WQML(@"BACKUP_DETAILS_CONTENT_UNVERIFIED", @"内容校验：未校验");
    if (failedAt) contentLine = [NSString stringWithFormat:
        WQML(@"BACKUP_DETAILS_CONTENT_FAILED", @"内容校验：未通过 · %@"),
        WQMBackupVerificationTimestampText(failedAt)];
    message = [message stringByAppendingFormat:@"\n\n%@\n%@",
               WQML(@"BACKUP_DETAILS_MANIFEST_PASSED", @"清单检查：通过"), contentLine];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"BACKUP_DETAILS_TITLE", @"备份详情")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"COPY_PATH", @"复制路径") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = backup.path;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLOSE", @"关闭") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)exportBackup:(WQMBackupRecord *)backup
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"EXPORT_PROGRESS_TITLE", @"正在准备导出")
                                                  status:WQML(@"EXPORT_PROGRESS_MESSAGE", @"校验并复制备份包…")
                                           cancelHandler:nil]) return;
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    [_archiveService prepareExportForBackup:backup completion:^(NSURL *exportURL, NSError *error) {
        [banner hideWithCompletion:^{
            if (!exportURL) {
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:WQML(@"EXPORT_FAILED_TITLE", @"导出失败")
                                     message:error.localizedDescription
                              preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleDefault handler:nil]];
                [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
                return;
            }
            self->_temporaryExportURL = exportURL;
            UIActivityViewController *share = [[UIActivityViewController alloc]
                initWithActivityItems:@[exportURL] applicationActivities:nil];
            share.popoverPresentationController.sourceView = self.view;
            share.popoverPresentationController.sourceRect = self.view.bounds;
            __weak typeof(self) weakSelf = self;
            share.completionWithItemsHandler = ^(UIActivityType __unused type, BOOL __unused completed,
                                                 NSArray *__unused items, NSError *__unused activityError) {
                [[NSFileManager defaultManager] removeItemAtURL:exportURL.URLByDeletingLastPathComponent error:nil];
                __strong typeof(weakSelf) self = weakSelf;
                self->_temporaryExportURL = nil;
            };
            [WQMAlertPresenter presentViewController:share animated:YES completion:nil];
        }];
    }];
}

- (void)confirmDeleteBackup:(WQMBackupRecord *)backup
{
    if (backup.protectedBackup) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_PROTECTED", @"重要备份已保护") message:WQML(@"BACKUP_PROTECTED_DELETE", @"请先取消重要备份保护，再删除这份备份。")];
        return;
    }
    _deleteGate = [WQMConfirmationGate new];
    NSString *operation = [@"delete-backup:" stringByAppendingString:backup.path];
    if (![_deleteGate beginForOperation:operation]) return;
    UIAlertController *scope = [UIAlertController
        alertControllerWithTitle:WQML(@"DELETE_BACKUP", @"删除备份")
                         message:[NSString stringWithFormat:
                                  WQML(@"DELETE_BACKUP_MESSAGE",
                                       @"将永久删除 %@ 的 %@ 备份。\n\n删除后无法恢复。"),
                                  backup.displayName, backup.scopeName]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        [self->_deleteGate cancel];
    }]];
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"CONTINUE", @"继续") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_deleteGate acknowledgeScopeForOperation:operation]) return;
        UIAlertController *final = [UIAlertController
            alertControllerWithTitle:WQML(@"DELETE_BACKUP_FINAL_TITLE", @"最终确认：删除备份")
                             message:WQML(@"DELETE_BACKUP_FINAL_MESSAGE",
                                          @"这是第二次确认。备份内容删除后无法恢复。")
                      preferredStyle:UIAlertControllerStyleAlert];
        [final addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                                handler:^(__unused UIAlertAction *a) {
            [self->_deleteGate cancel];
        }]];
        [final addAction:[UIAlertAction actionWithTitle:WQML(@"DELETE_PERMANENTLY", @"永久删除") style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *a) {
            if (![self->_deleteGate authorizeExecutionForOperation:operation]) return;
            NSString *standardized = backup.path.stringByStandardizingPath;
            for (NSString *pending in [WQMRestoreService pendingRecoveryBackupPaths]) {
                if ([pending.stringByStandardizingPath isEqualToString:standardized]) {
                    [WQMAlertPresenter presentAlertWithTitle:WQML(@"DELETE_BACKUP_REFERENCED_TITLE", @"无法删除")
                                                     message:WQML(@"DELETE_BACKUP_REFERENCED_MESSAGE",
                                                                  @"该备份正被一次未完成的恢复引用，请先完成修复后再删除。")];
                    return;
                }
            }
            if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"DELETE_PROGRESS_TITLE", @"正在删除")
                                                          status:nil
                                                   cancelHandler:nil]) return;
            [self->_archiveService deleteBackup:backup completion:^(BOOL success, NSError *error) {
                [WQMLongOperationBanner.shared hideWithCompletion:^{
                    [self reloadBackups];
                    UIAlertController *result = [UIAlertController
                        alertControllerWithTitle:success
                            ? WQML(@"DELETED_TITLE", @"已删除")
                            : WQML(@"DELETE_FAILED_TITLE", @"删除失败")
                                         message:error.localizedDescription
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                               style:UIAlertActionStyleDefault handler:nil]];
                    [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
                }];
            }];
        }]];
        [self presentViewController:final animated:YES completion:nil];
    }]];
    [self presentViewController:scope animated:YES completion:nil];
}

@end
