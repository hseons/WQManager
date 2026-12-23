//
//  WQMHistoryDetailViewController.m
//  WQManager
//

#import "WQMHistoryDetailViewController.h"

#import "WQMAccessViewController.h"
#import "WQMAppLocator.h"
#import "WQMAppModel.h"
#import "WQMBackupStore.h"
#import "WQMFilesViewController.h"
#import "WQMLanguageManager.h"
#import "WQMNextSteps.h"
#import "WQMRestoreWorkbenchViewController.h"
#import "WQMRestoreConfirmationPresenter.h"
#import "WQAccess.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQMTrashStore.h"
#import "WQMTrashViewController.h"

#pragma mark - 行的数据模型

static NSString *const kWQMDetailRows = @"rows";
static NSString *const kWQMDetailSectionTitle = @"title";

static NSString *const kWQMDetailRowKind = @"kind";
static NSString *const kWQMDetailRowTitle = @"title";
static NSString *const kWQMDetailRowValue = @"value";
static NSString *const kWQMDetailRowSymbol = @"symbol";
static NSString *const kWQMDetailRowCopyable = @"copyable";
static NSString *const kWQMDetailRowDanger = @"danger";
static NSString *const kWQMDetailRowAction = @"action";
static NSString *const kWQMDetailRowPrimary = @"primary";
static NSString *const kWQMDetailRowMenuActions = @"menuActions";

static NSString *const kWQMDetailRowKindStatus = @"status";
static NSString *const kWQMDetailRowKindValue = @"value";
static NSString *const kWQMDetailRowKindNote = @"note";
static NSString *const kWQMDetailRowKindAction = @"action";

#pragma mark - 小工具

/// 状态颜色。和记录列表保持同一套语义：成功绿、失败红、回滚/中断橙、其余灰。
static UIColor *WQMDetailStatusTint(WQMOperationStatus status)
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

static NSString *WQMDetailKindSymbol(WQMOperationKind kind)
{
    switch (kind) {
        case WQMOperationKindBackup: return @"arrow.up.doc.fill";
        case WQMOperationKindSafetyBackup: return @"shield.fill";
        case WQMOperationKindRestore: return @"arrow.triangle.2.circlepath";
        case WQMOperationKindRollback: return @"arrow.uturn.backward.circle.fill";
        case WQMOperationKindRecovery: return @"wrench.and.screwdriver.fill";
        case WQMOperationKindExport: return @"square.and.arrow.up";
        case WQMOperationKindImport: return @"square.and.arrow.down";
        case WQMOperationKindDeleteBackup: return @"trash.fill";
        case WQMOperationKindDeleteFiles: return @"trash.fill";
        case WQMOperationKindCleanCache: return @"trash";
        case WQMOperationKindRestoreFiles: return @"arrow.uturn.backward";
        case WQMOperationKindCrash: return @"exclamationmark.triangle.fill";
        case WQMOperationKindMoveFiles: return @"arrow.right.doc.on.clipboard";
        case WQMOperationKindCopyFiles: return @"doc.on.doc";
    }
    return @"clock";
}

/// 记录里的 scope 是写入时保存的中文/英文原文，展示前先归到当前语言。
static NSString *WQMDetailLocalizedScope(NSString *scope)
{
    if (!scope.length) return @"";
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

/// 记录里的 message 同样是落盘时的原文，常见几条按语言表翻一遍。
static NSString *WQMDetailLocalizedMessage(NSString *message)
{
    if (!message.length) return @"";
    NSDictionary<NSString *, NSString *> *translations = @{
        @"缓存已清理": @"CLEAN_SUCCESS_MESSAGE",
        @"Cache cleaned": @"CLEAN_SUCCESS_MESSAGE",
        @"部分缓存未能删除": @"CLEAN_PARTIAL_MESSAGE",
        @"Some caches could not be deleted": @"CLEAN_PARTIAL_MESSAGE",
        @"导出失败": @"ARCHIVE_EXPORT_FAILED",
        @"Export failed": @"ARCHIVE_EXPORT_FAILED",
        @"备份包已生成": @"ARCHIVE_EXPORTED",
        @"Backup package created": @"ARCHIVE_EXPORTED",
        @"导入失败": @"ARCHIVE_IMPORT_FAILED",
        @"Import failed": @"ARCHIVE_IMPORT_FAILED",
        @"备份已导入": @"ARCHIVE_IMPORTED",
        @"Backup imported": @"ARCHIVE_IMPORTED",
        @"删除备份失败": @"ARCHIVE_DELETE_FAILED",
        @"Could not delete backup": @"ARCHIVE_DELETE_FAILED",
        @"备份已删除": @"ARCHIVE_DELETED",
        @"Backup deleted": @"ARCHIVE_DELETED",
        @"上次运行在操作完成前结束": @"OPERATION_INTERRUPTED_PREVIOUS",
        @"The previous run ended before the operation completed": @"OPERATION_INTERRUPTED_PREVIOUS",
    };
    NSString *key = translations[message];
    return key ? WQML(key, message) : message;
}

/// 耗时只按「秒 / 分 / 小时」三档给，够读也不会因为本地化变得很长。
static NSString *WQMDetailDurationText(NSTimeInterval interval)
{
    NSUInteger seconds = (NSUInteger)MAX(interval, 0);
    if (seconds < 60) {
        return [NSString stringWithFormat:WQML(@"HISTORY_DETAIL_DURATION_SECONDS", @"%lu 秒"),
                (unsigned long)seconds];
    }
    if (seconds < 3600) {
        return [NSString stringWithFormat:WQML(@"HISTORY_DETAIL_DURATION_MINUTES", @"%lu 分 %lu 秒"),
                (unsigned long)(seconds / 60), (unsigned long)(seconds % 60)];
    }
    return [NSString stringWithFormat:WQML(@"HISTORY_DETAIL_DURATION_HOURS", @"%lu 小时 %lu 分"),
            (unsigned long)(seconds / 3600), (unsigned long)((seconds % 3600) / 60)];
}

#pragma mark - 状态徽标

@interface WQMDetailBadgeView : UIView
- (void)configureWithText:(NSString *)text tint:(UIColor *)tint;
@end

@implementation WQMDetailBadgeView {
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
        _label.numberOfLines = 1;
        // 徽标必须完整显示，宁可让左侧标题换行。
        [_label setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];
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

#pragma mark - 顶部状态卡

@interface WQMDetailHeaderCell : UITableViewCell
- (void)configureWithRecord:(WQMOperationRecord *)record timeText:(NSString *)timeText;
@end

@implementation WQMDetailHeaderCell {
    UIView *_iconContainer;
    UIImageView *_iconView;
    UILabel *_titleLabel;
    UILabel *_timeLabel;
    UILabel *_appLabel;
    UILabel *_bundleLabel;
    WQMDetailBadgeView *_badge;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = WQMTheme.surfaceColor;

        _iconContainer = [UIView new];
        _iconContainer.translatesAutoresizingMaskIntoConstraints = NO;
        _iconContainer.layer.cornerRadius = 13;
        _iconContainer.layer.cornerCurve = kCACornerCurveContinuous;
        _iconContainer.backgroundColor = [WQMTheme.textPrimaryColor colorWithAlphaComponent:0.07];

        _iconView = [UIImageView new];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = WQMTheme.textPrimaryColor;
        _iconView.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightMedium];
        [_iconContainer addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle3]
                            scaledFontForFont:[UIFont systemFontOfSize:20 weight:UIFontWeightSemibold]];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = WQMTheme.textPrimaryColor;
        _titleLabel.numberOfLines = 0;
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];

        _badge = [WQMDetailBadgeView new];

        _timeLabel = [UILabel new];
        _timeLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _timeLabel.adjustsFontForContentSizeCategory = YES;
        _timeLabel.textColor = WQMTheme.textSecondaryColor;
        _timeLabel.numberOfLines = 0;

        _appLabel = [UILabel new];
        _appLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _appLabel.adjustsFontForContentSizeCategory = YES;
        _appLabel.textColor = WQMTheme.textPrimaryColor;
        _appLabel.numberOfLines = 0;

        _bundleLabel = [UILabel new];
        _bundleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        _bundleLabel.adjustsFontForContentSizeCategory = YES;
        _bundleLabel.textColor = WQMTheme.textSecondaryColor;
        _bundleLabel.numberOfLines = 0;

        // 标题和徽标排一行，徽标靠右；标题太长就自己换行。
        UIView *titleSpacer = [UIView new];
        [titleSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                                       forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *titleRow = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, titleSpacer, _badge]];
        titleRow.axis = UILayoutConstraintAxisHorizontal;
        titleRow.alignment = UIStackViewAlignmentCenter;
        titleRow.spacing = 8;

        UIStackView *titleColumn = [[UIStackView alloc] initWithArrangedSubviews:@[titleRow, _timeLabel]];
        titleColumn.axis = UILayoutConstraintAxisVertical;
        titleColumn.alignment = UIStackViewAlignmentFill;
        titleColumn.spacing = 4;

        UIStackView *topRow = [[UIStackView alloc] initWithArrangedSubviews:@[_iconContainer, titleColumn]];
        topRow.axis = UILayoutConstraintAxisHorizontal;
        topRow.alignment = UIStackViewAlignmentTop;
        topRow.spacing = 12;

        UIStackView *root = [[UIStackView alloc] initWithArrangedSubviews:@[topRow, _appLabel, _bundleLabel]];
        root.translatesAutoresizingMaskIntoConstraints = NO;
        root.axis = UILayoutConstraintAxisVertical;
        root.alignment = UIStackViewAlignmentFill;
        root.spacing = 6;
        [root setCustomSpacing:10 afterView:topRow];
        [self.contentView addSubview:root];

        [NSLayoutConstraint activateConstraints:@[
            [root.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:16],
            [root.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-16],
            [root.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [root.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [_iconContainer.widthAnchor constraintEqualToConstant:44],
            [_iconContainer.heightAnchor constraintEqualToConstant:44],
            [_iconView.centerXAnchor constraintEqualToAnchor:_iconContainer.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:_iconContainer.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:24],
            [_iconView.heightAnchor constraintEqualToConstant:24],
        ]];
    }
    return self;
}

- (void)configureWithRecord:(WQMOperationRecord *)record timeText:(NSString *)timeText
{
    _iconView.image = [UIImage systemImageNamed:WQMDetailKindSymbol(record.kind)];
    _titleLabel.text = [WQMOperationRecord displayNameForKind:record.kind];
    [_badge configureWithText:[WQMOperationRecord displayNameForStatus:record.status]
                         tint:WQMDetailStatusTint(record.status)];
    _timeLabel.text = timeText;

    NSString *appName = record.appName.length ? record.appName : record.bundleIdentifier;
    _appLabel.text = appName.length ? appName : WQML(@"UNKNOWN_APP", @"未知 App");
    _appLabel.hidden = NO;
    _bundleLabel.text = record.bundleIdentifier.length ? record.bundleIdentifier : nil;
    _bundleLabel.hidden = record.bundleIdentifier.length == 0;

    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@",
                               _titleLabel.text,
                               [WQMOperationRecord displayNameForStatus:record.status],
                               _appLabel.text ?: @""];
}

@end

#pragma mark - 摘要 / 位置行

@interface WQMDetailValueCell : UITableViewCell
@property (nonatomic, copy, nullable) void (^copyHandler)(void);
- (void)configureWithTitle:(NSString *)title
                     value:(NSString *)value
                  copyable:(BOOL)copyable
                    danger:(BOOL)danger;
@end

@implementation WQMDetailValueCell {
    UILabel *_titleLabel;
    UILabel *_valueLabel;
    UIImageView *_copyView;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = WQMTheme.surfaceColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _titleLabel = [UILabel new];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = WQMTheme.textSecondaryColor;
        _titleLabel.numberOfLines = 1;

        _valueLabel = [UILabel new];
        _valueLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _valueLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _valueLabel.adjustsFontForContentSizeCategory = YES;
        _valueLabel.textColor = WQMTheme.textPrimaryColor;
        // 长 errorMessage 和长路径都必须能整段换行读，不能截断。
        _valueLabel.numberOfLines = 0;
        _valueLabel.lineBreakMode = NSLineBreakByCharWrapping;

        _copyView = [UIImageView new];
        _copyView.translatesAutoresizingMaskIntoConstraints = NO;
        _copyView.image = [UIImage systemImageNamed:@"doc.on.doc"];
        _copyView.tintColor = WQMTheme.textSecondaryColor;
        _copyView.contentMode = UIViewContentModeScaleAspectFit;
        _copyView.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightRegular];
        [_copyView setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_copyView setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisVertical];

        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_valueLabel];
        [self.contentView addSubview:_copyView];

        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],

            [_valueLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:3],
            [_valueLabel.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [_valueLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12],

            [_copyView.leadingAnchor constraintEqualToAnchor:_valueLabel.trailingAnchor constant:8],
            [_copyView.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [_copyView.centerYAnchor constraintEqualToAnchor:_valueLabel.firstBaselineAnchor
                                                  constant:-4],
            [_copyView.widthAnchor constraintEqualToConstant:16],
            [_copyView.heightAnchor constraintEqualToConstant:16],
        ]];

        UILongPressGestureRecognizer *longPress =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
        [self.contentView addGestureRecognizer:longPress];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title
                     value:(NSString *)value
                  copyable:(BOOL)copyable
                    danger:(BOOL)danger
{
    _titleLabel.text = title;
    _valueLabel.text = value;
    _valueLabel.textColor = danger ? WQMTheme.dangerColor : WQMTheme.textPrimaryColor;
    _copyView.hidden = !copyable;
    // 复制提示只在真的能复制时露出，避免长按一片空白也「复制成功」。
    self.accessibilityHint = copyable ? WQML(@"HISTORY_DETAIL_COPY_HINT", @"点按或长按复制") : nil;
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture
{
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    if (_copyView.hidden) return;
    if (self.copyHandler) self.copyHandler();
}

@end

#pragma mark - 说明行

@interface WQMDetailNoteCell : UITableViewCell
- (void)configureWithText:(NSString *)text symbol:(NSString *)symbol;
@end

@implementation WQMDetailNoteCell {
    UILabel *_label;
    UIImageView *_iconView;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = WQMTheme.surfaceColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _iconView = [UIImageView new];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.tintColor = WQMTheme.textSecondaryColor;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium];

        _label = [UILabel new];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _label.adjustsFontForContentSizeCategory = YES;
        _label.textColor = WQMTheme.textSecondaryColor;
        _label.numberOfLines = 0;

        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [_iconView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:13],
            [_iconView.widthAnchor constraintEqualToConstant:15],
            [_iconView.heightAnchor constraintEqualToConstant:15],

            [_label.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:7],
            [_label.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [_label.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
            [_label.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12],
        ]];
    }
    return self;
}

- (void)configureWithText:(NSString *)text symbol:(NSString *)symbol
{
    _iconView.image = [UIImage systemImageNamed:symbol ?: @"info.circle"];
    _label.text = text;
    self.accessibilityLabel = text;
}

@end

#pragma mark - 动作按钮行

@interface WQMDetailActionCell : UITableViewCell
- (void)configureWithTitle:(NSString *)title
                    symbol:(NSString *)symbol
                   primary:(BOOL)primary
                      menu:(nullable UIMenu *)menu
              actionHandler:(nullable void (^)(void))actionHandler;
@end

@implementation WQMDetailActionCell {
    UIButton *_button;
    void (^_actionHandler)(void);
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = WQMTheme.surfaceColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _button = [UIButton buttonWithType:UIButtonTypeSystem];
        _button.translatesAutoresizingMaskIntoConstraints = NO;
        _button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        [_button addTarget:self action:@selector(buttonTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_button];
        [NSLayoutConstraint activateConstraints:@[
            [_button.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
            [_button.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6],
            [_button.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [_button.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [_button.heightAnchor constraintGreaterThanOrEqualToConstant:46],
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title
                    symbol:(NSString *)symbol
                   primary:(BOOL)primary
                      menu:(UIMenu *)menu
              actionHandler:(void (^)(void))actionHandler
{
    UIButtonConfiguration *configuration = primary
        ? [UIButtonConfiguration filledButtonConfiguration]
        : [UIButtonConfiguration grayButtonConfiguration];
    configuration.title = title;
    configuration.image = [UIImage systemImageNamed:symbol];
    configuration.imagePlacement = NSDirectionalRectEdgeLeading;
    configuration.imagePadding = 10;
    configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(10, 14, 10, 14);
    // 主操作用反色实心块，次操作用画布色，和 App 详情页的按钮是同一套皮肤。
    configuration.baseBackgroundColor = primary ? WQMTheme.inverseSurfaceColor : WQMTheme.canvasColor;
    configuration.baseForegroundColor = primary ? WQMTheme.inverseTextColor : WQMTheme.textPrimaryColor;
    configuration.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary *updated = [attributes mutableCopy];
        updated[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        return updated;
    };
    _button.configuration = configuration;
    _button.accessibilityLabel = title;
    _actionHandler = [actionHandler copy];

    if (menu) {
        // 「更多」行点开是菜单，不再走按钮回调。
        _button.menu = menu;
        _button.showsMenuAsPrimaryAction = YES;
        _button.accessibilityHint = WQML(@"HISTORY_ACTION_MORE_HINT", @"展开其余操作");
    } else {
        _button.menu = nil;
        _button.showsMenuAsPrimaryAction = NO;
        _button.accessibilityHint = nil;
    }
}

- (void)buttonTapped
{
    if (_actionHandler) _actionHandler();
}

@end

#pragma mark - 详情页

@interface WQMHistoryDetailViewController () <UITableViewDataSource, UITableViewDelegate>
@end

@implementation WQMHistoryDetailViewController {
    WQMOperationRecord *_record;
    NSArray<NSDictionary *> *_sections;

    BOOL _backupAvailable;
    BOOL _safetyBackupAvailable;
    BOOL _availabilityLoaded;
    BOOL _recordGone;
    BOOL _trashAvailable;

    WQMAppModel *_app;
    BOOL _appLookupStarted;
    WQScanCancellation *_workbenchLookup;
    WQMRestoreConfirmationPresenter *_restorePresenter;

    NSUInteger _loadGeneration;
    NSDateFormatter *_formatter;
    UIView *_toastView;
}

- (instancetype)initWithOperation:(WQMOperationRecord *)record
{
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _record = record;
    }
    return self;
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_workbenchLookup cancel];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"HISTORY_DETAILS_TITLE", @"操作详情");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    self.tableView.sectionHeaderTopPadding = 12;
    self.tableView.contentInset = [WQMTheme tabContentInset];
    self.tableView.verticalScrollIndicatorInsets = [WQMTheme tabContentInset];

    _formatter = [NSDateFormatter new];
    _formatter.locale = [WQMLanguageManager sharedManager].locale;
    _formatter.dateStyle = NSDateFormatterShortStyle;
    _formatter.timeStyle = NSDateFormatterShortStyle;

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];

    [self loadLatestRecord];
    [self resolveAppIfNeeded];
    [self rebuildSections];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // 回到这一页时记录可能已经从「进行中」变成「成功」，按钮要跟着长出来。
    [self loadLatestRecord];
    [self resolveAppIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [_workbenchLookup cancel];
    [_toastView removeFromSuperview];
    _toastView = nil;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    [self updateBottomInset];
}

/// 主 TabBar 是自绘的悬浮条，系统不会为它调整滚动视图的 safe area，
/// 所以底部内边距要按 TabBar 实际压住的高度补，最后一段动作按钮才不会藏在条下面。
- (void)updateBottomInset
{
    UIEdgeInsets base = [WQMTheme tabContentInset];
    CGFloat bottom = base.bottom;
    UITabBar *tabBar = self.tabBarController.tabBar;
    BOOL controllerTabBarHidden = NO;
    if (@available(iOS 18.0, *)) controllerTabBarHidden = self.tabBarController.tabBarHidden;
    if (tabBar && !tabBar.isHidden && !controllerTabBarHidden) {
        CGRect barFrame = [tabBar convertRect:tabBar.bounds toView:self.tableView];
        CGFloat overlap = CGRectGetMaxY(self.tableView.bounds) - CGRectGetMinY(barFrame);
        if (overlap > 0 && overlap < 240) {
            // 系统已经给的安全区内边距要扣掉，只补缺口，避免重复留白。
            CGFloat systemBottom = self.tableView.adjustedContentInset.bottom
                - self.tableView.contentInset.bottom;
            CGFloat extra = MAX(0, overlap + 12 - systemBottom);
            bottom = MAX(bottom, extra);
        }
    }
    UIEdgeInsets inset = UIEdgeInsetsMake(base.top, base.left, bottom, base.right);
    if (UIEdgeInsetsEqualToEdgeInsets(self.tableView.contentInset, inset)) return;
    self.tableView.contentInset = inset;
    self.tableView.verticalScrollIndicatorInsets = inset;
}

#pragma mark 数据

/// 记录状态变化：只有同一个 identifier 才刷新，`clear` 这种没有 record 的通知忽略。
- (void)operationStoreDidChange:(NSNotification *)notification
{
    id changed = notification.userInfo[WQMOperationStoreRecordKey];
    if (![changed isKindOfClass:WQMOperationRecord.class]) return;
    WQMOperationRecord *record = changed;
    if (!record.identifier.length || ![record.identifier isEqualToString:_record.identifier]) return;
    _record = record;
    _recordGone = NO;
    [self loadLatestRecord];
}

/// 重新取最新记录 + 两份备份是否还在。磁盘检查放后台，主线程只改 UI。
- (void)loadLatestRecord
{
    NSString *identifier = _record.identifier;
    NSString *backupPath = _record.backupPath;
    NSString *safetyPath = _record.safetyBackupPath;
    NSArray<NSString *> *trashPaths = _record.trashSessionPaths ?: @[];
    NSUInteger generation = ++_loadGeneration;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQMOperationRecord *latest = nil;
        if (identifier.length) {
            for (WQMOperationRecord *candidate in [WQMOperationStore allOperations]) {
                if ([candidate.identifier isEqualToString:identifier]) {
                    latest = candidate;
                    break;
                }
            }
        }
        NSArray<NSString *> *effectiveTrash = latest ? (latest.trashSessionPaths ?: @[]) : trashPaths;
        // recordAtPath: 会做清单检查，慢，只能在这里做。
        BOOL hasBackup = backupPath.length ? ([WQMBackupRecord recordAtPath:backupPath error:NULL] != nil) : NO;
        BOOL hasSafety = safetyPath.length ? ([WQMBackupRecord recordAtPath:safetyPath error:NULL] != nil) : NO;
        BOOL hasTrash = NO;
        if (effectiveTrash.count) {
            NSMutableSet<NSString *> *wantedNames = [NSMutableSet new];
            for (NSString *path in effectiveTrash) {
                if (path.lastPathComponent.length) [wantedNames addObject:path.lastPathComponent];
            }
            for (WQMTrashSession *session in [WQMTrashStore sessions]) {
                if ([wantedNames containsObject:session.name] && session.items.count > 0) {
                    hasTrash = YES;
                    break;
                }
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_loadGeneration) return;
            if (latest) self->_record = latest;
            self->_recordGone = identifier.length > 0 && latest == nil;
            self->_backupAvailable = hasBackup;
            self->_safetyBackupAvailable = hasSafety;
            self->_trashAvailable = hasTrash;
            self->_availabilityLoaded = YES;
            [self rebuildSections];
        });
    });
}

/// App 现查。索引校验不过会退回整表扫描，所以只在第一次进页面做一次。
- (void)resolveAppIfNeeded
{
    if (_app || _appLookupStarted) return;
    NSString *bundleIdentifier = _record.bundleIdentifier;
    if (!bundleIdentifier.length) return;
    _appLookupStarted = YES;
    __weak typeof(self) weakSelf = self;
    [WQMAppLocator locateAppForBundleIdentifier:bundleIdentifier
                                   cancellation:nil
                                     completion:^(WQMAppModel *app) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_app = app;
        [self rebuildSections];
    }];
}

#pragma mark 分节

- (void)rebuildSections
{
    NSMutableArray<NSDictionary *> *sections = [NSMutableArray array];

    [sections addObject:@{kWQMDetailSectionTitle: @"",
                          kWQMDetailRows: @[@{kWQMDetailRowKind: kWQMDetailRowKindStatus}]}];

    NSArray<NSDictionary *> *summary = [self summaryRows];
    if (summary.count) {
        [sections addObject:@{kWQMDetailSectionTitle: WQML(@"HISTORY_DETAIL_SECTION_SUMMARY", @"摘要"),
                              kWQMDetailRows: summary}];
    }
    NSArray<NSDictionary *> *location = [self locationRows];
    if (location.count) {
        [sections addObject:@{kWQMDetailSectionTitle: WQML(@"HISTORY_DETAIL_SECTION_LOCATION", @"位置"),
                              kWQMDetailRows: location}];
    }
    NSArray<NSDictionary *> *actions = [self actionRows];
    if (actions.count) {
        [sections addObject:@{kWQMDetailSectionTitle: WQML(@"HISTORY_DETAIL_SECTION_ACTIONS", @"可以继续做的事"),
                              kWQMDetailRows: actions}];
    }

    _sections = sections;
    [self.tableView reloadData];
}

- (NSDictionary *)valueRowWithTitle:(NSString *)title
                              value:(NSString *)value
                           copyable:(BOOL)copyable
                             danger:(BOOL)danger
{
    return @{kWQMDetailRowKind: kWQMDetailRowKindValue,
             kWQMDetailRowTitle: title,
             kWQMDetailRowValue: value,
             kWQMDetailRowCopyable: @(copyable),
             kWQMDetailRowDanger: @(danger)};
}

- (NSDictionary *)noteRowWithText:(NSString *)text symbol:(NSString *)symbol
{
    return @{kWQMDetailRowKind: kWQMDetailRowKindNote,
             kWQMDetailRowValue: text,
             kWQMDetailRowSymbol: symbol};
}

- (NSArray<NSDictionary *> *)summaryRows
{
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];

    if (_recordGone) {
        [rows addObject:[self noteRowWithText:
            WQML(@"HISTORY_DETAIL_SNAPSHOT", @"这条记录已经被清空，下面是当时保存的快照。")
                                       symbol:@"clock.badge.questionmark"]];
    }

    NSString *message = WQMDetailLocalizedMessage(_record.message);
    if (message.length) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_MESSAGE", @"结果说明")
                                          value:message
                                       copyable:NO
                                         danger:NO]];
    }
    if (_record.bytes > 0) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_SIZE", @"大小")
                                          value:WQMFormatBytes(_record.bytes)
                                       copyable:NO
                                         danger:NO]];
    }
    if (_record.errorMessage.length) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_ERROR", @"错误")
                                          value:_record.errorMessage
                                       copyable:YES
                                         danger:YES]];
    }
    if (_record.kind == WQMOperationKindDeleteFiles &&
        _record.status == WQMOperationStatusSuccess) {
        // 删除只是移到回收站，空间不会立刻回来，这句话必须在摘要里说清楚。
        [rows addObject:[self noteRowWithText:
            WQML(@"HISTORY_DETAIL_TRASH_NOTE",
                 @"已移入回收站，占用仍保留 —— 手机可用空间不会因为这次操作立刻增加。")
                                       symbol:@"info.circle"]];
    }
    return rows;
}

- (NSArray<NSDictionary *> *)locationRows
{
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    if (_record.backupPath.length) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_BACKUP_PATH", @"备份路径")
                                          value:_record.backupPath
                                       copyable:YES
                                         danger:NO]];
    }
    if (_record.safetyBackupPath.length) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_SAFETY_PATH", @"安全备份路径")
                                          value:_record.safetyBackupPath
                                       copyable:YES
                                         danger:NO]];
    }
    if (_record.trashSessionPaths.count == 1) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_TRASH_SESSION", @"回收站会话")
                                          value:_record.trashSessionPaths.firstObject
                                       copyable:YES
                                         danger:NO]];
    } else if (_record.trashSessionPaths.count > 1) {
        for (NSUInteger i = 0; i < _record.trashSessionPaths.count; i++) {
            NSString *label = [NSString stringWithFormat:WQML(@"HISTORY_DETAIL_TRASH_SESSION_INDEX", @"回收站会话 %lu"),
                               (unsigned long)(i + 1)];
            [rows addObject:[self valueRowWithTitle:label
                                              value:_record.trashSessionPaths[i]
                                           copyable:YES
                                             danger:NO]];
        }
    }
    if (_record.journalPath.length) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_JOURNAL_PATH", @"恢复日志")
                                          value:_record.journalPath
                                       copyable:YES
                                         danger:NO]];
    }
    if (_record.scope.length) {
        [rows addObject:[self valueRowWithTitle:WQML(@"HISTORY_DETAIL_SCOPE", @"范围")
                                          value:WQMDetailLocalizedScope(_record.scope)
                                       copyable:NO
                                         danger:NO]];
    }
    return rows;
}

/// 动作推导是纯函数（见头文件），这里只做运行期过滤：App 已经不在了就别给点进去只会错的入口。
- (NSArray<NSNumber *> *)visibleActions
{
    NSArray<NSNumber *> *derived = WQMHistoryDetailActionsForRecordWithTrash(_record,
                                                                             _backupAvailable,
                                                                             _safetyBackupAvailable,
                                                                             _trashAvailable);
    NSMutableArray<NSNumber *> *visible = [NSMutableArray array];
    for (NSNumber *number in derived) {
        WQMHistoryDetailAction action = (WQMHistoryDetailAction)number.integerValue;
        if ((action == WQMHistoryDetailActionOpenFiles ||
             action == WQMHistoryDetailActionOpenAccess) && !_app) {
            continue;
        }
        [visible addObject:number];
    }
    return visible;
}

- (NSArray<NSDictionary *> *)actionRows
{
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];

    // 还在跑的时候这一块不留白：用一行提示占住位置，跑完按钮会自己长出来。
    if (_record.status == WQMOperationStatusRunning) {
        [rows addObject:[self noteRowWithText:
            WQML(@"HISTORY_DETAIL_RUNNING_NOTE", @"操作还在进行，完成后这里会出现可以继续做的事。")
                                       symbol:@"hourglass"]];
        return rows;
    }

    BOOL waitingForBackupCheck = !_availabilityLoaded &&
        (_record.backupPath.length > 0 || _record.safetyBackupPath.length > 0 || _record.trashSessionPaths.count > 0);

    if (WQMHistoryDetailBackupIsGone(_record, _backupAvailable)) {
        [rows addObject:[self noteRowWithText:
            WQML(@"HISTORY_DETAIL_BACKUP_GONE",
                 @"备份已删除：这份备份已经不在备份目录里，无法再查看或导出。")
                                       symbol:@"trash"]];
    }
    if (WQMHistoryDetailSafetyBackupIsGone(_record, _safetyBackupAvailable)) {
        [rows addObject:[self noteRowWithText:
            WQML(@"HISTORY_DETAIL_SAFETY_GONE",
                 @"安全备份已删除：恢复前的快照已经不在了。")
                                       symbol:@"trash"]];
    }
    if (_availabilityLoaded && WQMHistoryDetailTrashIsGone(_record, _trashAvailable)) {
        [rows addObject:[self noteRowWithText:
            WQML(@"HISTORY_DETAIL_TRASH_GONE",
                 @"回收站中的相关文件已清空或已还原。")
                                       symbol:@"trash"]];
    }
    if (waitingForBackupCheck) {
        [rows addObject:[self noteRowWithText:WQML(@"HISTORY_DETAIL_CHECKING",
                                                   @"正在确认备份是否还在…")
                                       symbol:@"arrow.triangle.2.circlepath"]];
    }

    NSArray<NSNumber *> *actions = [self visibleActions];
    NSUInteger inlineCount = MIN(actions.count, (NSUInteger)2);
    for (NSUInteger index = 0; index < inlineCount; index++) {
        WQMHistoryDetailAction action = (WQMHistoryDetailAction)actions[index].integerValue;
        [rows addObject:@{kWQMDetailRowKind: kWQMDetailRowKindAction,
                          kWQMDetailRowTitle: [self titleForAction:action],
                          kWQMDetailRowSymbol: [self symbolForAction:action],
                          kWQMDetailRowAction: @(action),
                          kWQMDetailRowPrimary: @(index == 0)}];
    }
    if (actions.count > inlineCount) {
        NSArray<NSNumber *> *rest = [actions subarrayWithRange:
            NSMakeRange(inlineCount, actions.count - inlineCount)];
        [rows addObject:@{kWQMDetailRowKind: kWQMDetailRowKindAction,
                          kWQMDetailRowTitle: WQML(@"HISTORY_ACTION_MORE", @"更多操作"),
                          kWQMDetailRowSymbol: @"ellipsis.circle",
                          kWQMDetailRowMenuActions: rest,
                          kWQMDetailRowPrimary: @NO}];
    }
    return rows;
}

- (NSString *)titleForAction:(WQMHistoryDetailAction)action
{
    switch (action) {
        case WQMHistoryDetailActionViewBackup:
            return WQML(@"HISTORY_ACTION_VIEW_BACKUP", @"查看这份备份");
        case WQMHistoryDetailActionExportBackup:
            return WQML(@"HISTORY_ACTION_EXPORT_BACKUP", @"导出这份备份");
        case WQMHistoryDetailActionViewSafetyBackup:
            return WQML(@"HISTORY_ACTION_VIEW_SAFETY", @"查看恢复前的安全备份");
        case WQMHistoryDetailActionOpenApp:
            return WQML(@"HISTORY_ACTION_OPEN_APP", @"打开这个 App");
        case WQMHistoryDetailActionOpenTrash:
            return WQML(@"HISTORY_ACTION_OPEN_TRASH", @"查看这批文件");
        case WQMHistoryDetailActionOpenFiles:
            return WQML(@"HISTORY_ACTION_OPEN_FILES", @"查看这个 App 的文件");
        case WQMHistoryDetailActionOpenCleaner:
            return WQML(@"HISTORY_ACTION_OPEN_CACHE", @"查看这个 App 的缓存");
        case WQMHistoryDetailActionReviewFailure:
            return WQML(@"HISTORY_ACTION_REVIEW_FAILURE", @"查看失败对象");
        case WQMHistoryDetailActionCopyError:
            return WQML(@"HISTORY_ACTION_COPY_ERROR", @"复制错误信息");
        case WQMHistoryDetailActionOpenAccess:
            return WQML(@"HISTORY_ACTION_OPEN_ACCESS", @"打开访问能力");
    }
    return WQML(@"OPERATION", @"操作");
}

- (NSString *)symbolForAction:(WQMHistoryDetailAction)action
{
    switch (action) {
        case WQMHistoryDetailActionViewBackup: return @"arrow.triangle.2.circlepath";
        case WQMHistoryDetailActionExportBackup: return @"square.and.arrow.up";
        case WQMHistoryDetailActionViewSafetyBackup: return @"shield";
        case WQMHistoryDetailActionOpenApp: return @"square.grid.2x2";
        case WQMHistoryDetailActionOpenTrash: return @"trash";
        case WQMHistoryDetailActionOpenFiles: return @"folder";
        case WQMHistoryDetailActionOpenCleaner: return @"folder";
        case WQMHistoryDetailActionReviewFailure: return @"exclamationmark.magnifyingglass";
        case WQMHistoryDetailActionCopyError: return @"doc.on.doc";
        case WQMHistoryDetailActionOpenAccess: return @"lock.open";
    }
    return @"arrow.right";
}

#pragma mark UITableView

/// 统一的越界保护：通知触发的刷新可能让 _sections 变短，取行前必须确认还在范围内。
- (nullable NSDictionary *)rowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section < 0 || indexPath.section >= (NSInteger)_sections.count) return nil;
    NSArray *rows = _sections[(NSUInteger)indexPath.section][kWQMDetailRows];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)rows.count) return nil;
    id row = rows[(NSUInteger)indexPath.row];
    return [row isKindOfClass:NSDictionary.class] ? row : nil;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section < 0 || section >= (NSInteger)_sections.count) return 0;
    return (NSInteger)[_sections[(NSUInteger)section][kWQMDetailRows] count];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (section <= 0 || section >= (NSInteger)_sections.count) return nil;
    NSString *title = _sections[(NSUInteger)section][kWQMDetailSectionTitle];
    return title.length ? title : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSDictionary *row = [self rowAtIndexPath:indexPath];
    NSString *kind = row[kWQMDetailRowKind];

    if ([kind isEqualToString:kWQMDetailRowKindStatus]) {
        WQMDetailHeaderCell *cell = [tableView dequeueReusableCellWithIdentifier:@"header"];
        if (!cell) {
            cell = [[WQMDetailHeaderCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"header"];
        }
        [cell configureWithRecord:_record timeText:[self timeText]];
        return cell;
    }

    if ([kind isEqualToString:kWQMDetailRowKindValue]) {
        WQMDetailValueCell *cell = [tableView dequeueReusableCellWithIdentifier:@"value"];
        if (!cell) {
            cell = [[WQMDetailValueCell alloc] initWithStyle:UITableViewCellStyleDefault
                                            reuseIdentifier:@"value"];
        }
        BOOL copyable = [row[kWQMDetailRowCopyable] boolValue];
        NSString *value = row[kWQMDetailRowValue];
        [cell configureWithTitle:row[kWQMDetailRowTitle]
                           value:value
                        copyable:copyable
                          danger:[row[kWQMDetailRowDanger] boolValue]];
        if (copyable) {
            __weak typeof(self) weakSelf = self;
            cell.copyHandler = ^{
                __strong typeof(weakSelf) self = weakSelf;
                [self copyText:value];
            };
        } else {
            cell.copyHandler = nil;
        }
        return cell;
    }

    if ([kind isEqualToString:kWQMDetailRowKindNote]) {
        WQMDetailNoteCell *cell = [tableView dequeueReusableCellWithIdentifier:@"note"];
        if (!cell) {
            cell = [[WQMDetailNoteCell alloc] initWithStyle:UITableViewCellStyleDefault
                                            reuseIdentifier:@"note"];
        }
        [cell configureWithText:row[kWQMDetailRowValue] symbol:row[kWQMDetailRowSymbol]];
        return cell;
    }

    WQMDetailActionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"action"];
    if (!cell) {
        cell = [[WQMDetailActionCell alloc] initWithStyle:UITableViewCellStyleDefault
                                          reuseIdentifier:@"action"];
    }
    NSArray<NSNumber *> *menuActions = row[kWQMDetailRowMenuActions];
    WQMHistoryDetailAction action = (WQMHistoryDetailAction)[row[kWQMDetailRowAction] integerValue];
    __weak typeof(self) weakSelf = self;
    void (^handler)(void) = nil;
    if (!menuActions.count) {
        handler = ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
            [self performAction:action sourceView:self.view];
        };
    }
    [cell configureWithTitle:row[kWQMDetailRowTitle]
                     symbol:row[kWQMDetailRowSymbol]
                    primary:[row[kWQMDetailRowPrimary] boolValue]
                       menu:menuActions.count ? [self menuForActions:menuActions] : nil
              actionHandler:handler];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSDictionary *row = [self rowAtIndexPath:indexPath];
    NSString *kind = row[kWQMDetailRowKind];
    if (!row) return;
    if (![kind isEqualToString:kWQMDetailRowKindValue] &&
        ![kind isEqualToString:kWQMDetailRowKindAction]) {
        return;
    }
    if (![row[kWQMDetailRowCopyable] boolValue] && ![kind isEqualToString:kWQMDetailRowKindAction]) {
        return;
    }
    if ([kind isEqualToString:kWQMDetailRowKindAction] && ((NSArray *)row[kWQMDetailRowMenuActions]).count) {
        // 菜单行由按钮自己弹菜单。
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([kind isEqualToString:kWQMDetailRowKindValue]) {
        [self copyText:row[kWQMDetailRowValue]];
        return;
    }
    WQMHistoryDetailAction action = (WQMHistoryDetailAction)[row[kWQMDetailRowAction] integerValue];
    [self performAction:action sourceView:[tableView cellForRowAtIndexPath:indexPath]];
}

- (UIMenu *)menuForActions:(NSArray<NSNumber *> *)actions
{
    NSMutableArray<UIAction *> *items = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSNumber *number in actions) {
        WQMHistoryDetailAction action = (WQMHistoryDetailAction)number.integerValue;
        [items addObject:[UIAction actionWithTitle:[self titleForAction:action]
                                            image:[UIImage systemImageNamed:[self symbolForAction:action]]
                                       identifier:nil
                                          handler:^(__unused UIAction *uiAction) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self performAction:action sourceView:self.view];
        }]];
    }
    return [UIMenu menuWithTitle:@"" children:items];
}

#pragma mark 动作

- (void)performAction:(WQMHistoryDetailAction)action sourceView:(UIView *)sourceView
{
    switch (action) {
        case WQMHistoryDetailActionViewBackup:
            [self openBackupAtPath:_record.backupPath];
            break;
        case WQMHistoryDetailActionViewSafetyBackup:
            [self openBackupAtPath:_record.safetyBackupPath];
            break;
        case WQMHistoryDetailActionExportBackup:
            [self exportBackupAtPath:_record.backupPath sourceView:sourceView];
            break;
        case WQMHistoryDetailActionOpenApp:
            [self openSpaceLens];
            break;
        case WQMHistoryDetailActionOpenFiles:
            [self openFiles];
            break;
        case WQMHistoryDetailActionOpenCleaner:
            [self openCleaner];
            break;
        case WQMHistoryDetailActionOpenTrash:
            [self pushViewController:[[WQMTrashViewController alloc] initWithHighlightedSessionPaths:_record.trashSessionPaths]];
            break;
        case WQMHistoryDetailActionReviewFailure:
            [self reviewFailure];
            break;
        case WQMHistoryDetailActionCopyError:
            [self copyText:_record.errorMessage];
            break;
        case WQMHistoryDetailActionOpenAccess:
            [self openAccess];
            break;
    }
}

- (void)pushViewController:(UIViewController *)controller
{
    if (!controller) return;
    if (!self.navigationController) return;
    [self.navigationController pushViewController:controller animated:YES];
}

/// 备份详情必须先确认这份备份现在还在，否则工作台打开即报错。
- (void)openBackupAtPath:(NSString *)path
{
    if (!path.length) {
        [self showToast:WQML(@"HISTORY_DETAIL_BACKUP_GONE", @"备份已删除")];
        return;
    }
    [_workbenchLookup cancel];
    WQScanCancellation *token = [WQScanCancellation new];
    _workbenchLookup = token;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *loadError = nil;
        WQMBackupRecord *backup = [WQMBackupRecord recordAtPath:path error:&loadError];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || token.isCancelled || self->_workbenchLookup != token) return;
            if (!backup) {
                [self markBackupMissingAtPath:path];
                [self showToast:WQML(@"HISTORY_DETAIL_BACKUP_GONE", @"备份已删除")];
                return;
            }
            // 点击时重新找当前容器，不能沿用详情页最初解析到的 App 快照。
            [WQMAppLocator locateAppForBundleIdentifier:backup.bundleIdentifier cancellation:token
                                             completion:^(WQMAppModel *app) {
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || token.isCancelled || self->_workbenchLookup != token ||
                    self.navigationController.topViewController != self) return;
                self->_workbenchLookup = nil;
                void (^restore)(WQMBackupRecord *) = nil;
                if (app) restore = ^(WQMBackupRecord *selected) {
                    __strong typeof(weakSelf) self = weakSelf;
                    if (!self) return;
                    self->_restorePresenter = [[WQMRestoreConfirmationPresenter alloc]
                        initWithNavigationController:self.navigationController];
                    [self->_restorePresenter beginForBackup:selected app:app completion:^(BOOL __unused restored) {
                        [weakSelf loadLatestRecord];
                    }];
                };
                WQMRestoreWorkbenchViewController *workbench =
                    [[WQMRestoreWorkbenchViewController alloc] initWithBackup:backup targetApp:app restore:restore];
                [self pushViewController:workbench];
            }];
        });
    });
}

- (void)exportBackupAtPath:(NSString *)path sourceView:(UIView *)sourceView
{
    if (!path.length) {
        [self showToast:WQML(@"HISTORY_DETAIL_BACKUP_GONE", @"备份已删除")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *loadError = nil;
        WQMBackupRecord *backup = [WQMBackupRecord recordAtPath:path error:&loadError];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (!backup) {
                [self markBackupMissingAtPath:path];
                [self showToast:WQML(@"HISTORY_DETAIL_BACKUP_GONE", @"备份已删除")];
                return;
            }
            [WQMNextSteps exportBackup:backup from:self sourceView:sourceView];
        });
    });
}

- (void)markBackupMissingAtPath:(NSString *)path
{
    if ([path isEqualToString:_record.backupPath]) _backupAvailable = NO;
    if ([path isEqualToString:_record.safetyBackupPath]) _safetyBackupAvailable = NO;
    [self rebuildSections];
}

- (void)reviewFailure
{
    // 优先指向这次操作留下的备份；备份已经不在时退到 App，再退到错误原文。
    if (_record.backupPath.length && _backupAvailable) {
        [self openBackupAtPath:_record.backupPath];
        return;
    }
    if (_record.safetyBackupPath.length && _safetyBackupAvailable) {
        [self openBackupAtPath:_record.safetyBackupPath];
        return;
    }
    if (_record.bundleIdentifier.length) {
        if (_app) {
            [self openSpaceLens];
        } else {
            [self showToast:WQML(@"HISTORY_DETAIL_APP_GONE", @"这个 App 已不在设备上")];
        }
        return;
    }
    [self copyText:_record.errorMessage];
}

- (void)openSpaceLens
{
    if (!_app) {
        [self showToast:WQML(@"HISTORY_DETAIL_APP_GONE", @"这个 App 已不在设备上")];
        return;
    }
    [self pushViewController:[[WQMSpaceLensViewController alloc] initWithApp:_app]];
}

- (void)openFiles
{
    if (!_app) {
        [self showToast:WQML(@"HISTORY_DETAIL_APP_GONE", @"这个 App 已不在设备上")];
        return;
    }
    [self pushViewController:[[WQMFilesViewController alloc] initWithApp:_app]];
}

- (void)openCleaner
{
    if (!_app) {
        [self showToast:WQML(@"HISTORY_DETAIL_APP_GONE", @"这个 App 已不在设备上")];
        return;
    }
    [self pushViewController:[[WQMSpaceLensViewController alloc] initWithCacheForApp:_app]];
}

- (void)openAccess
{
    if (!_app) return;
    [self pushViewController:[[WQMAccessViewController alloc] initWithApp:_app]];
}

#pragma mark 复制与轻提示

- (void)copyText:(NSString *)text
{
    if (!text.length) return;
    UIPasteboard.generalPasteboard.string = text;
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [self showToast:WQML(@"HISTORY_DETAIL_COPIED", @"已复制")];
}

/// 一行轻提示：不打断操作，也不留弹窗要用户点掉。
- (void)showToast:(NSString *)text
{
    if (!text.length) return;
    [_toastView removeFromSuperview];

    UIView *container = [UIView new];
    container.translatesAutoresizingMaskIntoConstraints = NO;
    container.backgroundColor = WQMTheme.inverseSurfaceColor;
    container.layer.cornerRadius = 14;
    container.layer.cornerCurve = kCACornerCurveContinuous;
    container.alpha = 0;
    container.userInteractionEnabled = NO;

    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = WQMTheme.inverseTextColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    [container addSubview:label];
    [self.view addSubview:container];

    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:container.topAnchor constant:8],
        [label.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-8],
        [label.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-16],
        [container.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [container.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-24],
        [container.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.leadingAnchor constant:24],
        [container.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-24],
    ]];
    _toastView = container;

    [UIView animateWithDuration:0.18 animations:^{
        container.alpha = 1;
    }];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_toastView != container) return;
        [UIView animateWithDuration:0.24 animations:^{
            container.alpha = 0;
        } completion:^(__unused BOOL finished) {
            [container removeFromSuperview];
            if (self->_toastView == container) self->_toastView = nil;
        }];
    });
}

#pragma mark 时间

- (NSString *)timeText
{
    if (!_record.startedAt) return @"";
    NSString *start = [_formatter stringFromDate:_record.startedAt];
    if (!_record.finishedAt) {
        return [NSString stringWithFormat:WQML(@"HISTORY_DETAIL_TIME_STARTED", @"%@ 开始"), start];
    }
    NSString *end = [_formatter stringFromDate:_record.finishedAt];
    NSString *range = [NSString stringWithFormat:WQML(@"HISTORY_DETAIL_TIME_RANGE", @"%@ – %@"),
                       start, end];
    NSTimeInterval duration = [_record.finishedAt timeIntervalSinceDate:_record.startedAt];
    if (duration < 1) return range;
    return [NSString stringWithFormat:WQML(@"HISTORY_DETAIL_TIME_RANGE_WITH_DURATION", @"%@ · 耗时 %@"),
            range, WQMDetailDurationText(duration)];
}

@end
