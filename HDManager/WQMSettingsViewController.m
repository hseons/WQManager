#import "WQMSettingsViewController.h"
#import "WQMProjectLinks.h"
#import "WQMAppCache.h"
#import "WQMAppIconService.h"
#import "WQMConsentStore.h"
#import "WQMLanguageManager.h"
#import "WQMCreditsViewController.h"
#import "WQMMarkdownRenderer.h"
#import "WQMStorageViewController.h"
#import "WQMBackupStorageViewController.h"
#import "WQMBackupEncryptionViewController.h"
#import "WQMBackupStorage.h"
#import "WQMTrashViewController.h"
#import "WQMTrashStore.h"
#import "WQMPreferences.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQMBackupStore.h"
#import "WQMStorageService.h"
#import "WQMRestoreService.h"
#import "WQMAccessViewController.h"
#import "WQMTextDocumentViewController.h"
#import "WQMBackupListCells.h"

static NSString *WQMBackupRetentionName(NSInteger limit)
{
    if (limit <= 0) return WQML(@"BACKUP_RETENTION_ALL", @"全部保留");
    return [NSString stringWithFormat:WQML(@"BACKUP_RETENTION_COUNT", @"每个 App 保留 %ld 份"), (long)limit];
}

static NSString *WQMLoadProfileName(WQMLoadProfile profile)
{
    switch (profile) {
        case WQMLoadProfileStandard: return WQML(@"LOAD_PROFILE_STANDARD", @"标准");
        case WQMLoadProfileLowLoad: return WQML(@"LOAD_PROFILE_LOWLOAD", @"低负载");
        case WQMLoadProfileAutomatic:
        default: return WQML(@"LOAD_PROFILE_AUTOMATIC", @"自动");
    }
}

@implementation WQMTextDocumentViewController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = self.documentTitle;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = WQMTheme.canvasColor;

    UITextView *textView = [UITextView new];
    textView.editable = NO;
    textView.selectable = YES;
    textView.backgroundColor = WQMTheme.surfaceColor;
    textView.textColor = WQMTheme.textPrimaryColor;
    textView.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    textView.dataDetectorTypes = UIDataDetectorTypeLink;
    textView.linkTextAttributes = @{
        NSForegroundColorAttributeName: WQMTheme.textPrimaryColor,
        NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
    };
    if (self.reflowPlainText) {
        textView.attributedText = [self reflowedLicenseText:self.documentText];
        textView.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    } else {
        textView.attributedText = [WQMMarkdownRenderer attributedStringFromMarkdown:self.documentText];
    }
    textView.textContainerInset = UIEdgeInsetsMake(18, 16, 22, 16);
    textView.layer.cornerRadius = WQMTheme.mediumRadius;
    textView.layer.cornerCurve = kCACornerCurveContinuous;
    textView.layer.borderWidth = 1;
    textView.layer.borderColor = WQMTheme.separatorColor.CGColor;
    // A CGColor is fixed when it is read: take it again when the appearance changes.
    if (@available(iOS 17.0, *)) {
        [textView registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                                  withHandler:^(UITextView *view, __unused UITraitCollection *previous) {
                view.layer.borderColor = [WQMTheme.separatorColor resolvedColorWithTraitCollection:view.traitCollection].CGColor;
            }];
    }
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:textView];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [textView.topAnchor constraintEqualToAnchor:guide.topAnchor constant:16],
        [textView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [textView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [textView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-16],
    ]];
}

- (NSAttributedString *)reflowedLicenseText:(NSString *)text
{
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    NSArray<NSString *> *paragraphs = [text componentsSeparatedByString:@"\n\n"];
    NSMutableParagraphStyle *bodyStyle = [NSMutableParagraphStyle new];
    bodyStyle.paragraphSpacing = 12;
    bodyStyle.lineSpacing = 4;
    for (NSString *raw in paragraphs) {
        NSString *paragraph = [[raw componentsSeparatedByCharactersInSet:
                                NSCharacterSet.whitespaceAndNewlineCharacterSet]
                               componentsJoinedByString:@" "];
        paragraph = [paragraph stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!paragraph.length) continue;
        BOOL heading = (paragraph.length < 100 && [paragraph isEqualToString:paragraph.uppercaseString]) ||
            [paragraph isEqualToString:@"Preamble"] ||
            [paragraph hasPrefix:@"How to Apply"] ||
            [paragraph rangeOfString:@"^\\d+\\. [A-Z]" options:NSRegularExpressionSearch].location != NSNotFound;
        NSDictionary *attributes = @{
            NSFontAttributeName: heading
                ? [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline]
                : [UIFont preferredFontForTextStyle:UIFontTextStyleBody],
            NSForegroundColorAttributeName: WQMTheme.textPrimaryColor,
            NSParagraphStyleAttributeName: bodyStyle,
        };
        if (result.length) [result appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
        [result appendAttributedString:[[NSAttributedString alloc] initWithString:paragraph
                                                                       attributes:attributes]];
    }
    return result;
}

@end

typedef NS_ENUM(NSInteger, WQMSettingsRow) {
    WQMSettingsRowBackupStorage = 0,
    WQMSettingsRowRetention,
    WQMSettingsRowLoadProfile,
    WQMSettingsRowBackupEncryption,
    WQMSettingsRowCleanConfirmation,
    WQMSettingsRowSafety,
    WQMSettingsRowLanguage,
    WQMSettingsRowAccess,
    WQMSettingsRowIndex,
    WQMSettingsRowOperations,
    WQMSettingsRowStorage,
    WQMSettingsRowTrash,
    WQMSettingsRowTelegram,
    WQMSettingsRowGitHub,
    WQMSettingsRowDisclaimer,
    WQMSettingsRowLicense,
    WQMSettingsRowNotices,
};

typedef NS_ENUM(NSInteger, WQMSettingsSection) {
    WQMSettingsSectionBackup = 0,
    WQMSettingsSectionSecurity,
    WQMSettingsSectionApp,
    WQMSettingsSectionStorage,
    WQMSettingsSectionAbout,
};

/// The rows of each section, top to bottom. Version, signing and the update
/// check live on the card above the list.
static NSArray<NSArray<NSNumber *> *> *WQMSettingsSections(void)
{
    static NSArray<NSArray<NSNumber *> *> *sections;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sections = @[
            @[@(WQMSettingsRowBackupStorage), @(WQMSettingsRowRetention), @(WQMSettingsRowLoadProfile)],
            @[@(WQMSettingsRowBackupEncryption), @(WQMSettingsRowCleanConfirmation), @(WQMSettingsRowSafety)],
            @[@(WQMSettingsRowLanguage), @(WQMSettingsRowAccess), @(WQMSettingsRowIndex), @(WQMSettingsRowOperations)],
            @[@(WQMSettingsRowStorage), @(WQMSettingsRowTrash)],
            @[@(WQMSettingsRowTelegram), @(WQMSettingsRowGitHub), @(WQMSettingsRowDisclaimer),
              @(WQMSettingsRowLicense), @(WQMSettingsRowNotices)],
        ];
    });
    return sections;
}

#pragma mark - Row

/// One setting: a symbol on a white disc, a title and what it is set to.
@interface WQMSettingsCell : UITableViewCell
@property (nonatomic, strong, readonly) UILabel *titleLabel;
- (void)setSymbol:(nullable NSString *)symbol image:(nullable UIImage *)image animated:(BOOL)animated;
/// Animated, a new value slides in where the old one was.
- (void)setDetail:(nullable NSString *)detail animated:(BOOL)animated;
@end

@implementation WQMSettingsCell {
    UIImageView *_icon;
    UILabel *_detailLabel;
    NSString *_symbol;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = WQMSoftFillColor();
        UIView *pressed = [UIView new];
        pressed.backgroundColor = UIColor.tertiarySystemFillColor;
        self.selectedBackgroundView = pressed;
        self.separatorInset = UIEdgeInsetsMake(0, 58, 0, 14);

        UIView *disc = [UIView new];
        disc.backgroundColor = UIColor.systemBackgroundColor;
        disc.layer.cornerRadius = 18;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        _icon = [UIImageView new];
        _icon.tintColor = UIColor.labelColor;
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _icon.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        [disc addSubview:_icon];

        _titleLabel = [UILabel new];
        _titleLabel.font = WQMScaledFont(16, UIFontWeightMedium, UIFontTextStyleBody, 30);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _detailLabel = [UILabel new];
        _detailLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _detailLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts]];
        stack.spacing = 12;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        NSLayoutConstraint *height = [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:58];
        height.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [disc.widthAnchor constraintEqualToConstant:36],
            [disc.heightAnchor constraintEqualToConstant:36],
            [_icon.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [_icon.widthAnchor constraintLessThanOrEqualToConstant:24],
            [_icon.heightAnchor constraintLessThanOrEqualToConstant:24],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:10],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],
            [stack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [stack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:9],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-9],
            height,
        ]];
    }
    return self;
}

- (void)setSymbol:(NSString *)symbol image:(UIImage *)image animated:(BOOL)animated
{
    NSString *name = symbol ?: @"";
    UIImage *picture = image ?: (symbol.length ? [UIImage systemImageNamed:symbol] : nil);
    BOOL changed = ![name isEqualToString:_symbol ?: @""];
    _symbol = name;
    if (!animated || !changed || !self.window || WQMTheme.shouldReduceMotion) {
        _icon.image = picture;
        return;
    }
    // The old symbol shrinks away and the new one pops in its place.
    UIImageView *icon = _icon;
    [UIView animateWithDuration:0.12 delay:0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        icon.alpha = 0;
        icon.transform = CGAffineTransformMakeScale(0.5, 0.5);
    } completion:^(__unused BOOL finished) {
        icon.image = picture;
        icon.alpha = 1;
        icon.transform = CGAffineTransformIdentity;
        WQMMotionPopIn(icon, 0.5, 0);
    }];
}

- (void)setDetail:(NSString *)detail animated:(BOOL)animated
{
    NSString *text = detail ?: @"";
    BOOL changed = ![text isEqualToString:_detailLabel.text ?: @""];
    BOOL wasHidden = _detailLabel.hidden;
    _detailLabel.hidden = text.length == 0;
    if (!changed) return;
    if (animated && !wasHidden && text.length && self.window) {
        UILabel *label = _detailLabel;
        WQMMotionSwapText(label, ^{ label.text = text; });
    } else {
        _detailLabel.text = text;
    }
}

@end

#pragma mark - Overview

static UIImage *WQMSettingsAppIcon(NSString *name)
{
    NSDictionary *primary = NSBundle.mainBundle.infoDictionary[@"CFBundleIcons"][@"CFBundlePrimaryIcon"];
    NSArray<NSString *> *files = [primary[@"CFBundleIconFiles"] isKindOfClass:NSArray.class] ? primary[@"CFBundleIconFiles"] : nil;
    UIImage *image = files.lastObject.length ? [UIImage imageNamed:files.lastObject] : nil;
    NSString *catalogName = [primary[@"CFBundleIconName"] isKindOfClass:NSString.class] ? primary[@"CFBundleIconName"] : nil;
    if (!image && catalogName.length) image = [UIImage imageNamed:catalogName];
    return image ?: [WQMAppIconService iconForBundleIdentifier:NSBundle.mainBundle.bundleIdentifier displayName:name];
}

/// The update check beside the version: a small round button that answers
/// touches over 44 points, like any other control.
@interface WQMSettingsUpdateButton : UIButton
@end

@implementation WQMSettingsUpdateButton

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
    CGFloat dx = MAX(0, (44 - self.bounds.size.width) / 2);
    CGFloat dy = MAX(0, (44 - self.bounds.size.height) / 2);
    return CGRectContainsPoint(CGRectInset(self.bounds, -dx, -dy), point);
}

@end

/// The white card over the settings: the app, its version with the update
/// check beside it, and whether it is signed with an App Group.
@interface WQMSettingsOverviewView : UIView
@property (nonatomic, strong, readonly) UIButton *updateButton;
- (void)setVersionText:(NSString *)text;
- (void)setSigningText:(NSString *)text configured:(BOOL)configured animated:(BOOL)animated;
/// Checking, the arrows turn; the button cannot be pressed again until the check ends.
- (void)setChecking:(BOOL)checking;
- (void)playEntrance;
@end

@implementation WQMSettingsOverviewView {
    WQMHeroCardView *_card;
    UIImageView *_iconView;
    UILabel *_versionLabel;
    UIView *_dot;
    UILabel *_signingLabel;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _card = [WQMHeroCardView new];
        _card.layer.cornerRadius = 28;

        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        NSString *name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"WQManager";
        _iconView = [[UIImageView alloc] initWithImage:WQMSettingsAppIcon(name)];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.layer.cornerRadius = 13;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        _iconView.clipsToBounds = YES;
        _iconView.isAccessibilityElement = NO;
        UILabel *nameLabel = [UILabel new];
        nameLabel.font = WQMScaledFont(19, UIFontWeightBold, UIFontTextStyleTitle3, 32);
        nameLabel.adjustsFontForContentSizeCategory = YES;
        nameLabel.textColor = UIColor.labelColor;
        nameLabel.numberOfLines = 0;
        nameLabel.text = name;
        nameLabel.accessibilityTraits = UIAccessibilityTraitHeader;
        _versionLabel = [UILabel new];
        _versionLabel.font = WQMScaledFont(13.5, UIFontWeightRegular, UIFontTextStyleSubheadline, 26);
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.textColor = UIColor.secondaryLabelColor;
        _versionLabel.numberOfLines = 0;
        _versionLabel.accessibilityIdentifier = @"settings.version";
        [_versionLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIButtonConfiguration *icon = [UIButtonConfiguration plainButtonConfiguration];
        icon.image = [UIImage systemImageNamed:@"arrow.triangle.2.circlepath"];
        icon.preferredSymbolConfigurationForImage =
            [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
        icon.baseForegroundColor = UIColor.secondaryLabelColor;
        icon.background.backgroundColor = UIColor.tertiarySystemFillColor;
        icon.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        icon.contentInsets = NSDirectionalEdgeInsetsZero;
        _updateButton = [WQMSettingsUpdateButton buttonWithConfiguration:icon primaryAction:nil];
        _updateButton.accessibilityIdentifier = @"settings.check-update";
        _updateButton.accessibilityLabel = WQML(@"SETTINGS_CHECK_UPDATE", @"检测更新");
        UIView *rest = [UIView new];
        [rest setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *versionRow = [[UIStackView alloc] initWithArrangedSubviews:@[_versionLabel, _updateButton, rest]];
        versionRow.spacing = 6;
        versionRow.alignment = UIStackViewAlignmentCenter;
        UIStackView *names = [[UIStackView alloc] initWithArrangedSubviews:@[nameLabel, versionRow]];
        names.axis = UILayoutConstraintAxisVertical;
        names.spacing = 1;
        UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, names]];
        head.spacing = 13;
        head.alignment = UIStackViewAlignmentCenter;

        _dot = [UIView new];
        _dot.layer.cornerRadius = 3.5;
        _dot.backgroundColor = UIColor.systemOrangeColor;
        _signingLabel = [UILabel new];
        _signingLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _signingLabel.adjustsFontForContentSizeCategory = YES;
        _signingLabel.textColor = UIColor.secondaryLabelColor;
        _signingLabel.numberOfLines = 0;
        _signingLabel.accessibilityIdentifier = @"settings.signing";
        UIStackView *signing = [[UIStackView alloc] initWithArrangedSubviews:@[_dot, _signingLabel]];
        signing.spacing = 6;
        signing.alignment = UIStackViewAlignmentCenter;

        UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[head, signing]];
        content.axis = UILayoutConstraintAxisVertical;
        content.spacing = 13;
        content.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:content];
        _card.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_card];
        NSLayoutConstraint *fill = [_card.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        NSLayoutConstraint *bottom = [_card.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-2];
        bottom.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:52],
            [_iconView.heightAnchor constraintEqualToConstant:52],
            [_dot.widthAnchor constraintEqualToConstant:7],
            [_dot.heightAnchor constraintEqualToConstant:7],
            [_updateButton.widthAnchor constraintEqualToConstant:26],
            [_updateButton.heightAnchor constraintEqualToConstant:26],
            [content.topAnchor constraintEqualToAnchor:_card.topAnchor constant:18],
            [content.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:18],
            [content.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-18],
            [content.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-18],
            [_card.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [_card.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_card.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill, bottom,
        ]];
    }
    return self;
}

- (void)setVersionText:(NSString *)text
{
    _versionLabel.text = text;
}

- (void)setSigningText:(NSString *)text configured:(BOOL)configured animated:(BOOL)animated
{
    UIColor *color = configured ? UIColor.systemGreenColor : UIColor.systemOrangeColor;
    BOOL changed = ![text isEqualToString:_signingLabel.text ?: @""];
    if (animated && changed && self.window && !WQMTheme.shouldReduceMotion) {
        UILabel *label = _signingLabel;
        WQMMotionSwapText(label, ^{ label.text = text; });
        [UIView animateWithDuration:0.3 animations:^{ self->_dot.backgroundColor = color; }];
    } else {
        _signingLabel.text = text;
        _dot.backgroundColor = color;
    }
}

/// The button is smaller than a finger: touches near it still reach it.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIButton *button = _updateButton;
    if (button.userInteractionEnabled && !button.hidden && button.window &&
        [button pointInside:[self convertPoint:point toView:button] withEvent:event]) {
        return button;
    }
    return [super hitTest:point withEvent:event];
}

- (void)setChecking:(BOOL)checking
{
    UIButton *button = _updateButton;
    button.userInteractionEnabled = !checking;
    button.accessibilityValue = checking ? WQML(@"SETTINGS_CHECKING_UPDATE", @"正在检查…") : nil;
    [button layoutIfNeeded];
    CALayer *arrows = button.imageView.layer;
    [arrows removeAnimationForKey:@"wqm.turn"];
    // Without the turning arrows, the button dims while the check runs.
    button.alpha = (checking && WQMTheme.shouldReduceMotion) ? 0.45 : 1;
    if (!checking || WQMTheme.shouldReduceMotion) return;
    CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    turn.fromValue = @0;
    turn.toValue = @(2 * M_PI);
    turn.duration = 0.9;
    turn.repeatCount = HUGE_VALF;
    [arrows addAnimation:turn forKey:@"wqm.turn"];
}

- (void)playEntrance
{
    if (WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_card, 0.56, 0);
    WQMMotionPopIn(_iconView, 0.7, 0.16);
}

@end

#pragma mark - Controller

@implementation WQMSettingsViewController {
    NSString *_versionText;
    BOOL _presentedFixtureTrash;
    NSString *_signingText;
    BOOL _indexCleared;
    BOOL _hasAppGroup;
    BOOL _presentedFixtureDocument;
    BOOL _checkingUpdate;
    WQMSettingsOverviewView *_overview;
    BOOL _stateLoaded;
    BOOL _didEnter;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"TAB_SETTINGS", @"设置");
    [self installNavigationBar];
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [self.tableView registerClass:WQMSettingsCell.class forCellReuseIdentifier:@"setting"];

    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *version = info[@"CFBundleShortVersionString"] ?: @"0.1";
    NSString *build = info[@"CFBundleVersion"] ?: @"1";
    _versionText = [NSString stringWithFormat:@"%@ (%@)", version, build];
    _signingText = WQML(@"DETECTING", @"检测中");

    _overview = [[WQMSettingsOverviewView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 190)];
    [_overview setVersionText:[NSString stringWithFormat:@"%@ %@", WQML(@"VERSION", @"版本"), _versionText]];
    [_overview setSigningText:_signingText configured:NO animated:NO];
    [_overview.updateButton addTarget:self action:@selector(checkForUpdates)
                     forControlEvents:UIControlEventTouchUpInside];
    self.tableView.tableHeaderView = _overview;
    [self reloadState];
}

- (void)installNavigationBar
{
    UINavigationItem *item = self.navigationItem;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    item.titleView = [UIView new];
    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = WQMScaledFont(20, UIFontWeightSemibold, UIFontTextStyleTitle3, 28);
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UIBarButtonItem *titleItem = [[UIBarButtonItem alloc] initWithCustomView:title];
    if (@available(iOS 26.0, *)) titleItem.hidesSharedBackground = YES;
    item.leftBarButtonItem = titleItem;
    // The pages pushed from here keep the plain title in their back button.
    item.backButtonTitle = self.title;

    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithTransparentBackground];
    item.standardAppearance = appearance;
    item.compactAppearance = appearance;
    item.scrollEdgeAppearance = appearance;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    CGSize fitting = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(header.frame.size.height - fitting.height) > 0.5 || fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, fitting.height);
        self.tableView.tableHeaderView = header;
    }
}

- (void)viewIsAppearing:(BOOL)animated
{
    [super viewIsAppearing:animated];
    if (_didEnter) return;
    _didEnter = YES;
    if (WQMTheme.shouldReduceMotion) return;
    // The card first, then the groups one after another.
    [_overview playEntrance];
    UITableView *table = self.tableView;
    [table layoutIfNeeded];
    for (NSIndexPath *indexPath in table.indexPathsForVisibleRows) {
        UITableViewCell *cell = [table cellForRowAtIndexPath:indexPath];
        WQMMotionRiseIn(cell, 0.52, 0.14 + indexPath.section * 0.07 + indexPath.row * 0.015);
    }
    for (NSInteger section = 0; section < table.numberOfSections; section++) {
        WQMMotionRiseIn([table headerViewForSection:section], 0.52, 0.14 + section * 0.07);
    }
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    // Back from elsewhere, the index may have been built again: it can be cleared again.
    if (_indexCleared) {
        _indexCleared = NO;
        [self refreshRow:WQMSettingsRowIndex animated:NO];
    }
    [self reloadState];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_TRASH"] boolValue] && !_presentedFixtureTrash) {
        _presentedFixtureTrash = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if ([NSProcessInfo.processInfo.environment[@"WQM_UI_TRASH_EMPTY"] boolValue]) {
                [WQMTrashStore emptyAll];
            }
            UIViewController *trash = [WQMTrashViewController new];
            trash.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:trash animated:NO];
        });
    }
#endif
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"WQM_UI_SETTINGS_SCROLL"] boolValue]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            CGFloat bottom = self.tableView.contentSize.height - self.tableView.bounds.size.height
                           + self.tableView.adjustedContentInset.bottom + 96;
            if (bottom > 0) [self.tableView setContentOffset:CGPointMake(0, bottom) animated:NO];
        });
    }
#endif
#if DEBUG
    // 0 disclaimer, 1 safety, 2 license, 3 notices.
    NSString *fixtureRow = NSProcessInfo.processInfo.environment[@"WQM_UI_SETTINGS_DOC"];
    NSArray<NSNumber *> *documents = @[@(WQMSettingsRowDisclaimer), @(WQMSettingsRowSafety),
                                       @(WQMSettingsRowLicense), @(WQMSettingsRowNotices)];
    NSInteger fixtureIndex = fixtureRow.integerValue;
    if (fixtureRow.length && fixtureIndex >= 0 && fixtureIndex < (NSInteger)documents.count && !_presentedFixtureDocument) {
        _presentedFixtureDocument = YES;
        NSIndexPath *indexPath = [self indexPathForRow:documents[(NSUInteger)fixtureIndex].integerValue];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self tableView:self.tableView didSelectRowAtIndexPath:indexPath];
        });
    }
#endif
}

- (void)reloadState
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *group = wq_app_group();
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_signingText = group.length
                ? [NSString stringWithFormat:@"App Group · %@", group]
                : WQML(@"NO_APP_GROUP", @"未配置 App Group");
            self->_hasAppGroup = group.length > 0;
            // The first values just appear; later changes slide in where they are.
            BOOL animated = self->_stateLoaded;
            self->_stateLoaded = YES;
            [self->_overview setSigningText:self->_signingText configured:self->_hasAppGroup animated:animated];
            [self refreshVisibleRowsAnimated:animated];
        });
    });
}

- (WQMSettingsRow)rowAtIndexPath:(NSIndexPath *)indexPath
{
    return WQMSettingsSections()[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row].integerValue;
}

- (NSIndexPath *)indexPathForRow:(WQMSettingsRow)row
{
    NSArray<NSArray<NSNumber *> *> *sections = WQMSettingsSections();
    for (NSUInteger section = 0; section < sections.count; section++) {
        NSUInteger index = [sections[section] indexOfObject:@(row)];
        if (index != NSNotFound) return [NSIndexPath indexPathForRow:(NSInteger)index inSection:(NSInteger)section];
    }
    return nil;
}

- (nullable WQMSettingsCell *)visibleCellForRow:(WQMSettingsRow)row
{
    NSIndexPath *indexPath = [self indexPathForRow:row];
    UITableViewCell *cell = indexPath ? [self.tableView cellForRowAtIndexPath:indexPath] : nil;
    return [cell isKindOfClass:WQMSettingsCell.class] ? (WQMSettingsCell *)cell : nil;
}

/// Brings one row up to date where it stands, without reloading the table.
- (void)refreshRow:(WQMSettingsRow)row animated:(BOOL)animated
{
    WQMSettingsCell *cell = [self visibleCellForRow:row];
    if (cell) [self configureCell:cell row:row animated:animated];
}

- (void)refreshVisibleRowsAnimated:(BOOL)animated
{
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
        if ([cell isKindOfClass:WQMSettingsCell.class]) {
            [self configureCell:(WQMSettingsCell *)cell row:[self rowAtIndexPath:indexPath] animated:animated];
        }
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return (NSInteger)WQMSettingsSections().count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)WQMSettingsSections()[(NSUInteger)section].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    switch ((WQMSettingsSection)section) {
        case WQMSettingsSectionBackup: return WQML(@"SETTINGS_SECTION_BACKUP", @"备份");
        case WQMSettingsSectionSecurity: return WQML(@"SETTINGS_SECTION_SECURITY", @"安全");
        case WQMSettingsSectionApp: return WQML(@"SETTINGS_APP", @"应用");
        case WQMSettingsSectionStorage: return WQML(@"SETTINGS_SECTION_STORAGE", @"存储与清理");
        case WQMSettingsSectionAbout: return WQML(@"SETTINGS_ABOUT", @"关于");
    }
    return nil;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section
{
    if (![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    UIListContentConfiguration *content;
    if (@available(iOS 18.0, *)) {
        content = [UIListContentConfiguration headerConfiguration];
    } else {
        content = [UIListContentConfiguration groupedHeaderConfiguration];
    }
    content.text = [self tableView:tableView titleForHeaderInSection:section];
    content.textProperties.font = WQMScaledFont(13.5, UIFontWeightMedium, UIFontTextStyleFootnote, 26);
    content.textProperties.color = UIColor.secondaryLabelColor;
    content.textProperties.transform = UIListContentTextTransformNone;
    // In line with the day headings of the other lists: a little inside the group's edge.
    CGFloat edge = 16;
    if ([tableView numberOfRowsInSection:section] > 0) {
        edge = CGRectGetMinX([tableView rectForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:section]]);
    }
    content.axesPreservingSuperviewLayoutMargins = UIAxisNeither;
    NSDirectionalEdgeInsets margins = content.directionalLayoutMargins;
    margins.leading = edge + 4;
    margins.trailing = edge + 4;
    content.directionalLayoutMargins = margins;
    header.contentConfiguration = content;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == WQMSettingsSectionAbout) return [NSString stringWithFormat:WQML(@"DEVELOPMENT_FOOTER", @"WQManager %@ 为开发预览版本。"), _versionText ?: @""];
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:@"setting" forIndexPath:indexPath];
    [self configureCell:cell row:[self rowAtIndexPath:indexPath] animated:NO];
    return cell;
}

- (void)configureCell:(WQMSettingsCell *)cell row:(WQMSettingsRow)row animated:(BOOL)animated
{
    NSString *title = nil, *detail = nil, *symbol = nil;
    UIImage *image = nil;
    BOOL opens = YES;      // A chevron: the row leads somewhere or offers a choice.
    BOOL selectable = YES;
    cell.accessibilityIdentifier = nil;
    // A line under the title only where the title alone does not say what the row is for.
    switch (row) {
        case WQMSettingsRowBackupStorage:
            title = WQML(@"BACKUP_STORAGE_TITLE", @"备份存储");
            detail = WQML(@"SETTINGS_BACKUP_STORAGE_DESC", @"选择备份放在哪里、是否进 iCloud 备份");
            symbol = @"externaldrive.badge.icloud";
            cell.accessibilityIdentifier = @"settings.backupStorage";
            break;
        case WQMSettingsRowRetention:
            title = WQML(@"SETTINGS_BACKUP_RETENTION", @"备份保留");
            detail = WQML(@"SETTINGS_BACKUP_RETENTION_DESC", @"每个 App 最多留几份，多的自动删除");
            symbol = @"archivebox";
            break;
        case WQMSettingsRowLoadProfile:
            title = WQML(@"SETTINGS_LOAD_PROFILE", @"备份与恢复负载");
            detail = WQML(@"SETTINGS_LOAD_PROFILE_DESC", @"手机发烫时，可以放慢备份和恢复");
            symbol = @"thermometer.medium";
            break;
        case WQMSettingsRowBackupEncryption:
            title = WQML(@"BACKUP_ENCRYPTION_TITLE", @"备份加密");
            detail = WQML(@"SETTINGS_BACKUP_ENCRYPTION_DESC", @"加密密钥、打开前验证和恢复密码");
            symbol = @"lock";
            cell.accessibilityIdentifier = @"settings.backupEncryption";
            break;
        case WQMSettingsRowCleanConfirmation:
            title = WQML(@"SETTINGS_CLEAN_CONFIRM", @"清理二次确认");
            detail = WQML(@"SETTINGS_CLEAN_CONFIRM_DESC", @"删除前多确认一步，防止误删");
            symbol = WQMCleanDoubleConfirmEnabled() ? @"checkmark.shield" : @"shield";
            opens = NO;
            selectable = NO;
            break;
        case WQMSettingsRowSafety:
            title = WQML(@"SAFETY", @"安全说明");
            symbol = @"lock.shield";
            break;
        case WQMSettingsRowLanguage:
            title = WQML(@"LANGUAGE", @"语言");
            symbol = @"globe";
            break;
        case WQMSettingsRowAccess:
            title = WQML(@"ACCESS_TITLE", @"访问能力");
            detail = WQML(@"SETTINGS_ACCESS_DESC", @"检查能读取哪些数据、为什么受限");
            symbol = @"stethoscope";
            cell.accessibilityIdentifier = @"settings.access";
            break;
        case WQMSettingsRowIndex:
            title = WQML(@"APP_INDEX", @"App 索引");
            detail = WQML(@"APP_INDEX_DESC", @"记住扫过的 App，应用页打开更快");
            symbol = @"bolt.horizontal.circle";
            opens = NO;
            selectable = NO;
            break;
        case WQMSettingsRowOperations:
            title = WQML(@"OPERATION_RECORDS", @"操作记录");
            detail = WQML(@"OPERATION_RECORDS_DESC", @"备份、恢复和清理的历史，在「记录」页查看");
            symbol = @"clock.arrow.circlepath";
            opens = NO;
            selectable = NO;
            break;
        case WQMSettingsRowStorage:
            title = WQML(@"SETTINGS_STORAGE", @"存储占用");
            symbol = @"internaldrive";
            break;
        case WQMSettingsRowTrash:
            title = WQML(@"SETTINGS_TRASH", @"空间透镜回收站");
            symbol = @"trash";
            cell.accessibilityIdentifier = @"settings.trash";
            break;
        case WQMSettingsRowTelegram:
            title = WQML(@"TELEGRAM_CHANNEL", @"Telegram 频道");
            symbol = @"paperplane.fill";
            break;
        case WQMSettingsRowGitHub: {
            title = @"GitHub";
            UIImage *star = [UIImage imageNamed:@"Star"];
            image = [star imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
            symbol = @"star.fill";
            break;
        }
        case WQMSettingsRowDisclaimer:
            title = WQML(@"DISCLAIMER", @"免责协议");
            symbol = @"exclamationmark.shield";
            break;
        case WQMSettingsRowLicense:
            title = WQML(@"LICENSE", @"开源许可证");
            symbol = @"doc.text";
            break;
        case WQMSettingsRowNotices:
            title = WQML(@"THIRD_PARTY", @"第三方项目致谢");
            symbol = @"heart.text.square";
            break;
    }
    cell.titleLabel.text = title;
    [cell setDetail:detail animated:animated];
    [cell setSymbol:symbol image:image animated:animated];
    cell.selectionStyle = selectable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    cell.accessoryType = opens ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    if (row == WQMSettingsRowCleanConfirmation) {
        UISwitch *toggle = [cell.accessoryView isKindOfClass:UISwitch.class] ? (UISwitch *)cell.accessoryView : nil;
        if (!toggle) {
            toggle = [UISwitch new];
            toggle.onTintColor = UIColor.systemGreenColor;
            [toggle addTarget:self
                       action:@selector(cleanDoubleConfirmToggled:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        }
        toggle.on = WQMCleanDoubleConfirmEnabled();
        toggle.accessibilityLabel = title;
    } else if (row == WQMSettingsRowIndex) {
        UIButton *clear = [cell.accessoryView isKindOfClass:UIButton.class] ? (UIButton *)cell.accessoryView : nil;
        if (!clear) {
            clear = [UIButton buttonWithConfiguration:[UIButtonConfiguration filledButtonConfiguration] primaryAction:nil];
            clear.accessibilityIdentifier = @"settings.clearIndex";
            [clear addTarget:self action:@selector(clearIndexTapped) forControlEvents:UIControlEventTouchUpInside];
            cell.accessoryView = clear;
        }
        [self configureClearIndexButton:clear];
    } else {
        cell.accessoryView = nil;
    }
}

/// 「清除」 on the index row, on the same white disc as the symbols; once used, 「已清除」 until
/// the page shows again.
- (void)configureClearIndexButton:(UIButton *)button
{
    UIButtonConfiguration *pill = [UIButtonConfiguration filledButtonConfiguration];
    pill.title = _indexCleared ? WQML(@"APP_INDEX_CLEARED", @"已清除") : WQML(@"CLEAR", @"清除");
    pill.baseBackgroundColor = UIColor.systemBackgroundColor;
    pill.baseForegroundColor = UIColor.labelColor;
    pill.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    pill.contentInsets = NSDirectionalEdgeInsetsMake(6, 13, 6, 13);
    pill.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleFootnote, 22);
        return attributes;
    };
    button.configuration = pill;
    button.enabled = !_indexCleared;
    button.accessibilityLabel = _indexCleared ? WQML(@"APP_INDEX_CLEARED", @"已清除")
                                              : WQML(@"CLEAR_INDEX", @"清除 App 索引缓存");
    [button sizeToFit];
    [button.superview setNeedsLayout];
}

- (void)clearIndexTapped
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"CLEAR_INDEX_TITLE", @"清除 App 索引？")
                                                                   message:WQML(@"CLEAR_INDEX_MESSAGE", @"只删除索引缓存，不会删除备份或 App 数据。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CLEAR", @"清除") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [WQMAppCache clear];
        [WQMAppIconService clearCache];
        self->_indexCleared = YES;
        [self refreshRow:WQMSettingsRowIndex animated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    WQMSettingsRow row = [self rowAtIndexPath:indexPath];
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    switch (row) {
        case WQMSettingsRowLanguage:
            [self showLanguageSelectorFromCell:cell];
            return;
        case WQMSettingsRowAccess:
            [self.navigationController pushViewController:[WQMAccessViewController new] animated:YES];
            return;
        case WQMSettingsRowCleanConfirmation: {
            UISwitch *toggle = [cell.accessoryView isKindOfClass:UISwitch.class]
                ? (UISwitch *)cell.accessoryView : nil;
            [toggle setOn:!toggle.isOn animated:YES];
            [self cleanDoubleConfirmToggled:toggle];
            return;
        }
        case WQMSettingsRowLoadProfile:
            [self showLoadProfileSelectorFromCell:cell];
            return;
        case WQMSettingsRowRetention:
            [self showBackupRetentionSelectorFromCell:cell];
            return;
        case WQMSettingsRowStorage: {
            // This page has a compact title; the ones it opens keep their large one.
            UIViewController *controller = [WQMStorageViewController new];
            controller.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:controller animated:YES];
            return;
        }
        case WQMSettingsRowBackupEncryption: {
            UIViewController *controller = [WQMBackupEncryptionViewController new];
            controller.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:controller animated:YES];
            return;
        }
        case WQMSettingsRowBackupStorage: {
            UIViewController *controller = [WQMBackupStorageViewController new];
            controller.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:controller animated:YES];
            return;
        }
        case WQMSettingsRowTrash: {
            UIViewController *controller = [WQMTrashViewController new];
            controller.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
            [self.navigationController pushViewController:controller animated:YES];
            return;
        }
        case WQMSettingsRowTelegram: {
            NSURL *url = [NSURL URLWithString:WQM_TELEGRAM_CHANNEL_URL];
            if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
            return;
        }
        case WQMSettingsRowGitHub: {
            NSURL *url = [NSURL URLWithString:WQM_REPOSITORY_URL];
            if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
            return;
        }
        case WQMSettingsRowNotices:
            [self.navigationController pushViewController:[WQMCreditsViewController new] animated:YES];
            return;
        case WQMSettingsRowIndex:
        case WQMSettingsRowOperations:
            return;
        case WQMSettingsRowDisclaimer:
        case WQMSettingsRowSafety:
        case WQMSettingsRowLicense:
            break;
    }

    // The three documents.
    NSString *documentTitle = @"GNU GPL v3";
    NSString *resource = @"LICENSE";
    if (row == WQMSettingsRowDisclaimer) {
        documentTitle = WQML(@"DISCLAIMER", @"免责协议");
        resource = @"DISCLAIMER";
    } else if (row == WQMSettingsRowSafety) {
        documentTitle = WQML(@"SAFETY", @"安全说明");
        resource = @"SAFETY";
    }
    BOOL english = [[WQMLanguageManager sharedManager].languageCode isEqualToString:[WQMLanguageManager english]];
    if (!english && row != WQMSettingsRowLicense) resource = [resource stringByAppendingString:@"_zh-Hans"];
    NSString *path = [NSBundle.mainBundle pathForResource:resource ofType:@"md"];
    NSString *text = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
    if (!text.length && row == WQMSettingsRowDisclaimer) text = [WQMConsentStore disclaimerText];
    if (!text.length) text = WQML(@"DOC_NOT_FOUND", @"文档资源未找到。");
    WQMTextDocumentViewController *controller = [WQMTextDocumentViewController new];
    controller.documentTitle = documentTitle;
    controller.documentText = text;
    controller.reflowPlainText = row == WQMSettingsRowLicense;
    [self.navigationController pushViewController:controller animated:YES];
}

- (void)checkForUpdates
{
    if (_checkingUpdate) return;
    _checkingUpdate = YES;
    [_overview setChecking:YES];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[WQM_REPOSITORY_RELEASES_URL stringByAppendingString:@"/latest"]]];
    request.timeoutInterval = 12;
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) WQManager"
   forHTTPHeaderField:@"User-Agent"];
    __weak typeof(self) weakSelf = self;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(__unused NSData *data, NSURLResponse *response, NSError *error) {
        NSString *tag = nil;
        NSString *page = nil;
        if (!error) {
            NSURL *finalURL = response.URL;
            NSString *path = finalURL.path ?: @"";
            NSRange marker = [path rangeOfString:@"/releases/tag/"];
            if (marker.location != NSNotFound) {
                tag = [path substringFromIndex:NSMaxRange(marker)];
                page = finalURL.absoluteString;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            WQMSettingsViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_checkingUpdate = NO;
            [strongSelf->_overview setChecking:NO];
            if (!tag.length) {
                [strongSelf showUpdateAlertWithTitle:WQML(@"UPDATE_FAILED_TITLE", @"检测失败")
                                             message:WQML(@"UPDATE_FAILED_MESSAGE",
                                                          @"无法连接 GitHub，请稍后重试。")
                                                 url:nil];
                return;
            }
            // The visible version stays 0.4; release revisions keep update detection monotonic.
            NSString *releaseVersion = NSBundle.mainBundle.infoDictionary[@"WQMReleaseVersion"] ?: strongSelf->_versionText;
            if ([strongSelf versionTag:tag isNewerThan:releaseVersion]) {
                [strongSelf showUpdateAlertWithTitle:
                    [NSString stringWithFormat:WQML(@"UPDATE_AVAILABLE_TITLE", @"发现新版本 %@"), tag]
                                             message:[NSString stringWithFormat:
                                                      WQML(@"UPDATE_AVAILABLE_MESSAGE",
                                                           @"当前 %@，是否前往 GitHub 查看？"),
                                                      strongSelf->_versionText]
                                                 url:page ?: WQM_REPOSITORY_RELEASES_URL];
            } else {
                [strongSelf showUpdateAlertWithTitle:WQML(@"UPDATE_UP_TO_DATE_TITLE", @"已是最新版本")
                                             message:[NSString stringWithFormat:
                                                      WQML(@"UPDATE_UP_TO_DATE_MESSAGE",
                                                           @"当前 %@ 已是最新版本。"),
                                                      strongSelf->_versionText]
                                                 url:nil];
            }
        });
    }] resume];
}

- (BOOL)versionTag:(NSString *)tag isNewerThan:(NSString *)current
{
    NSString *clean = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
    clean = [[clean componentsSeparatedByCharactersInSet:
              [NSCharacterSet characterSetWithCharactersInString:@" -+"]].firstObject
             stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSString *currentClean = [[current componentsSeparatedByString:@" "].firstObject
                              stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSArray<NSString *> *newParts = [clean componentsSeparatedByString:@"."];
    NSArray<NSString *> *oldParts = [currentClean componentsSeparatedByString:@"."];
    NSUInteger count = MAX(newParts.count, oldParts.count);
    for (NSUInteger index = 0; index < count; index++) {
        NSInteger newValue = index < newParts.count ? newParts[index].integerValue : 0;
        NSInteger oldValue = index < oldParts.count ? oldParts[index].integerValue : 0;
        if (newValue != oldValue) return newValue > oldValue;
    }
    return NO;
}

- (void)showUpdateAlertWithTitle:(NSString *)title message:(NSString *)message url:(NSString *)urlString
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    if (urlString.length) {
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"UPDATE_OPEN", @"前往查看")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            NSURL *url = [NSURL URLWithString:urlString];
            if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        }]];
    }
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showLoadProfileSelectorFromCell:(UITableViewCell *)cell
{
    WQMLoadProfile current = WQMLoadProfileCurrent();
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:WQML(@"LOAD_PROFILE_TITLE", @"备份与恢复负载")
                         message:WQML(@"LOAD_PROFILE_FOOTER",
                                      @"低负载模式会更慢，但能降低备份和恢复时的发热。"
                                       "安全备份、SHA-256 校验、恢复日志和回滚始终保留。")
                  preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSNumber *> *profiles = @[@(WQMLoadProfileAutomatic),
                                      @(WQMLoadProfileLowLoad),
                                      @(WQMLoadProfileStandard)];
    for (NSNumber *number in profiles) {
        WQMLoadProfile profile = number.integerValue;
        NSString *title = [NSString stringWithFormat:@"%@%@",
                           profile == current ? @"✓ " : @"",
                           WQMLoadProfileName(profile)];
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            WQMLoadProfileSetCurrent(profile);
            [self refreshRow:WQMSettingsRowLoadProfile animated:YES];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell ?: self.tableView;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectZero;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showBackupRetentionSelectorFromCell:(UITableViewCell *)cell
{
    NSInteger current = WQMBackupRetentionLimit();
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:WQML(@"SETTINGS_BACKUP_RETENTION", @"备份保留")
                         message:WQML(@"BACKUP_RETENTION_FOOTER",
                                      @"超出保留数量的旧备份会被自动删除。"
                                       "恢复前自动安全备份不受影响，仍按自己的规则保留最新一份。")
                  preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *number in @[@0, @1, @3, @5, @10]) {
        NSInteger limit = number.integerValue;
        NSString *title = [NSString stringWithFormat:@"%@%@",
                           limit == current ? @"✓ " : @"",
                           WQMBackupRetentionName(limit)];
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            [self applyBackupRetentionLimit:limit];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell ?: self.tableView;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectZero;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)applyBackupRetentionLimit:(NSInteger)limit
{
    WQMBackupRetentionSetLimit(limit);
    [self refreshRow:WQMSettingsRowRetention animated:YES];
    if (limit <= 0) {
        [self reloadState];
        return;
    }
    UIAlertController *confirm = [UIAlertController
        alertControllerWithTitle:WQML(@"BACKUP_RETENTION_CONFIRM_TITLE", @"立即清理旧备份？")
                         message:[NSString stringWithFormat:
                                  WQML(@"BACKUP_RETENTION_CONFIRM_MESSAGE",
                                       @"将按“%@”删除更旧的备份，删除后无法恢复。"),
                                  WQMBackupRetentionName(limit)]
                  preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                               style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_RETENTION_APPLY", @"立即清理")
                                               style:UIAlertActionStyleDestructive
                                               handler:^(__unused UIAlertAction *action) {
        [self pruneBackupsForRetentionLimit:limit];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)pruneBackupsForRetentionLimit:(NSInteger)limit
{
    NSSet<NSString *> *protectedPaths = [NSSet setWithArray:[WQMRestoreService pendingRecoveryBackupPaths]];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSUInteger removed = [WQMStorageService pruneBackupsKeeping:(NSUInteger)limit
                                                         excluding:protectedPaths
                                                      deletedBytes:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (removed) {
                [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification
                                                                 object:nil];
            }
            NSString *message = removed
                ? [NSString stringWithFormat:WQML(@"BACKUP_RETENTION_CLEANED", @"已清理 %lu 份旧备份"),
                   (unsigned long)removed]
                : WQML(@"BACKUP_RETENTION_NOTHING", @"没有需要清理的备份");
            UIAlertController *done = [UIAlertController
                alertControllerWithTitle:WQML(@"SETTINGS_BACKUP_RETENTION", @"备份保留")
                                 message:message
                          preferredStyle:UIAlertControllerStyleAlert];
            [done addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好")
                                                     style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:done animated:YES completion:nil];
        });
    });
}

- (void)cleanDoubleConfirmToggled:(UISwitch *)sender
{
    if (!sender) return;
    WQMCleanDoubleConfirmSetEnabled(sender.isOn);
    // The shield gains or loses its tick with the switch.
    [self refreshRow:WQMSettingsRowCleanConfirmation animated:YES];
}

- (void)showLanguageSelectorFromCell:(UITableViewCell *)cell
{
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:WQML(@"LANGUAGE", @"语言")
                         message:nil
                  preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"LANGUAGE_ZH", @"简体中文")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        [[WQMLanguageManager sharedManager] setLanguageCode:[WQMLanguageManager simplifiedChinese]];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"LANGUAGE_EN", @"English")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        [[WQMLanguageManager sharedManager] setLanguageCode:[WQMLanguageManager english]];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                             style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell;
    sheet.popoverPresentationController.sourceRect = cell.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

@end

