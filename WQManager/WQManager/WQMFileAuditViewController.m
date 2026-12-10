#import "WQMFileAuditViewController.h"
#import "WQMFileIndex.h"
#import "WQMScanConcurrency.h"
#import "WQBulkListing.h"
#import "WQMPerf.h"
#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMDuplicateGroupViewController.h"
#import "WQMFileAudit.h"
#import "WQMFileCatalog.h"
#import "WQMFilePreviewViewController.h"
#import "WQMFileTreemapView.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMNavigationTitle.h"
#import "WQMSlidingSegmentView.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import "WQAppsSupport.h"
#import "WQMContainerAccess.h"

static const unsigned long long WQMLargeFileMinimum = 50ULL * 1024ULL * 1024ULL;
static const unsigned long long WQMDuplicateMinimum = 1ULL * 1024ULL * 1024ULL;
/// How many of the largest files the treemap draws.
static const NSUInteger WQMTreemapLimit = 12;

#pragma mark - Look

/// A capsule that has just been located from the treemap.
static UIColor *WQMAuditFlashColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.2 green:0.2 blue:0.22 alpha:1]
            : [UIColor colorWithRed:0.88 green:0.88 blue:0.9 alpha:1];
    }];
}

typedef NS_ENUM(NSInteger, WQMAuditKind) {
    WQMAuditKindVideo = 0,
    WQMAuditKindImage,
    WQMAuditKindDatabase,
    WQMAuditKindArchive,
    WQMAuditKindAudio,
    WQMAuditKindOther,
    WQMAuditKindCount,
};

static WQMAuditKind WQMAuditKindForPath(NSString *path)
{
    static NSDictionary<NSString *, NSNumber *> *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *map = [NSMutableDictionary new];
        for (NSString *ext in @[@"mp4", @"mov", @"m4v", @"m4s", @"avi", @"mkv"]) map[ext] = @(WQMAuditKindVideo);
        for (NSString *ext in @[@"jpg", @"jpeg", @"png", @"heic", @"gif", @"webp"]) map[ext] = @(WQMAuditKindImage);
        for (NSString *ext in @[@"db", @"sqlite", @"sqlite3", @"realm"]) map[ext] = @(WQMAuditKindDatabase);
        for (NSString *ext in @[@"zip", @"rar", @"7z", @"tar", @"gz"]) map[ext] = @(WQMAuditKindArchive);
        for (NSString *ext in @[@"mp3", @"m4a", @"aac", @"wav", @"flac"]) map[ext] = @(WQMAuditKindAudio);
        kinds = map;
    });
    NSNumber *kind = kinds[path.pathExtension.lowercaseString];
    return kind ? (WQMAuditKind)kind.integerValue : WQMAuditKindOther;
}

static UIColor *WQMAuditKindColor(WQMAuditKind kind)
{
    switch (kind) {
        case WQMAuditKindVideo: return [UIColor colorWithRed:1.0 green:0.35 blue:0.12 alpha:1];
        case WQMAuditKindImage:
        case WQMAuditKindDatabase: return [UIColor colorWithRed:0.24 green:0.55 blue:1.0 alpha:1];
        case WQMAuditKindArchive:
        case WQMAuditKindAudio: return [UIColor colorWithRed:0.69 green:0.29 blue:1.0 alpha:1];
        default: return UIColor.systemGrayColor;
    }
}

static NSString *WQMAuditKindName(WQMAuditKind kind)
{
    switch (kind) {
        case WQMAuditKindVideo: return WQML(@"EXPORT_CATEGORY_VIDEO", @"视频");
        case WQMAuditKindImage: return WQML(@"EXPORT_CATEGORY_IMAGE", @"图片");
        case WQMAuditKindDatabase: return WQML(@"AUDIT_KIND_DATABASE", @"数据库");
        case WQMAuditKindArchive: return WQML(@"EXPORT_CATEGORY_ARCHIVE", @"压缩包");
        case WQMAuditKindAudio: return WQML(@"EXPORT_CATEGORY_AUDIO", @"音频");
        default: return WQML(@"AUDIT_KIND_OTHER", @"其他");
    }
}

/// "MOV", "JPG", "DB": the extension in capitals, at most four letters.
static NSString *WQMAuditBadge(NSString *path)
{
    NSString *ext = path.pathExtension.uppercaseString;
    if (!ext.length) return @"FILE";
    return ext.length > 4 ? [ext substringToIndex:4] : ext;
}

/// "8.08 GB" as a bold figure and a grey unit.
static NSAttributedString *WQMAuditSizeText(NSString *formatted, UIFont *numberFont, UIFont *unitFont)
{
    NSRange space = [formatted rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet options:NSBackwardsSearch];
    NSString *number = space.location == NSNotFound ? formatted : [formatted substringToIndex:space.location];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:number attributes:@{
        NSFontAttributeName: numberFont, NSForegroundColorAttributeName: UIColor.labelColor, NSKernAttributeName: @(-0.6)}];
    if (space.location != NSNotFound) {
        [text appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@" " stringByAppendingString:[formatted substringFromIndex:NSMaxRange(space)]]
                attributes:@{NSFontAttributeName: unitFont, NSForegroundColorAttributeName: UIColor.tertiaryLabelColor}]];
    }
    return text;
}

#pragma mark - Cells

/// "从大到小" with a small hint on the trailing side.
@interface WQMAuditHeadingCell : UITableViewCell
- (void)configureWithTitle:(NSString *)title hint:(NSString *)hint;
@end

@implementation WQMAuditHeadingCell {
    UILabel *_title;
    UILabel *_hint;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _title = WQMMakeLabel(WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 34), UIColor.labelColor, 0);
        _title.accessibilityTraits = UIAccessibilityTraitHeader;
        _hint = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 1);
        [_hint setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _hint]];
        stack.alignment = UIStackViewAlignmentFirstBaseline;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:18],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title hint:(NSString *)hint
{
    _title.text = title;
    _hint.text = hint;
}

@end

/// One large file on a soft grey capsule: a type square, name, app and folder,
/// size, and a thin line along the bottom for its share of the largest file.
@interface WQMAuditFileCell : UITableViewCell
- (void)configureWithFile:(WQMAuditFile *)file fraction:(CGFloat)fraction;
- (void)revealMeterAfter:(NSTimeInterval)delay;
- (void)flash;
@property (nonatomic, strong, readonly) UIView *capsule;
@end

@implementation WQMAuditFileCell {
    UILabel *_badge;
    UIView *_square;
    UILabel *_name;
    UILabel *_detail;
    UILabel *_size;
    UIView *_meter;
    CGFloat _fraction;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _capsule = [UIView new];
        _capsule.backgroundColor = WQMSoftFillColor();
        _capsule.layer.cornerRadius = 26;
        _capsule.layer.cornerCurve = kCACornerCurveContinuous;
        _capsule.clipsToBounds = YES;
        _capsule.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_capsule];

        _square = [UIView new];
        _square.layer.cornerRadius = 14;
        _square.layer.cornerCurve = kCACornerCurveContinuous;
        _square.translatesAutoresizingMaskIntoConstraints = NO;
        _badge = WQMMakeLabel([UIFont systemFontOfSize:11 weight:UIFontWeightBold], UIColor.whiteColor, 1);
        _badge.adjustsFontForContentSizeCategory = NO;
        _badge.textAlignment = NSTextAlignmentCenter;
        _badge.adjustsFontSizeToFitWidth = YES;
        _badge.minimumScaleFactor = 0.7;
        _badge.translatesAutoresizingMaskIntoConstraints = NO;
        [_square addSubview:_badge];

        _name = WQMMakeLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor, 1);
        _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _detail = WQMMakeLabel(WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20), UIColor.secondaryLabelColor, 1);
        _detail.lineBreakMode = NSLineBreakByTruncatingMiddle;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _detail]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        _size = WQMMakeLabel(WQMMotionTabularFont(WQMScaledFont(14, UIFontWeightBold, UIFontTextStyleSubheadline, 24)), UIColor.labelColor, 1);
        [_size setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_size setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_square, texts, _size]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [_capsule addSubview:row];

        _meter = [UIView new];
        _meter.layer.cornerRadius = 1.5;
        _meter.userInteractionEnabled = NO;
        [_capsule addSubview:_meter];

        [NSLayoutConstraint activateConstraints:@[
            [_capsule.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_capsule.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_capsule.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_capsule.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [_square.widthAnchor constraintEqualToConstant:44],
            [_square.heightAnchor constraintEqualToConstant:44],
            [_badge.centerXAnchor constraintEqualToAnchor:_square.centerXAnchor],
            [_badge.centerYAnchor constraintEqualToAnchor:_square.centerYAnchor],
            [_badge.widthAnchor constraintLessThanOrEqualToAnchor:_square.widthAnchor constant:-6],
            [row.topAnchor constraintEqualToAnchor:_capsule.topAnchor constant:9],
            [row.leadingAnchor constraintEqualToAnchor:_capsule.leadingAnchor constant:9],
            [row.trailingAnchor constraintEqualToAnchor:_capsule.trailingAnchor constant:-14],
            [row.bottomAnchor constraintEqualToAnchor:_capsule.bottomAnchor constant:-9],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (void)configureWithFile:(WQMAuditFile *)file fraction:(CGFloat)fraction
{
    WQMAuditKind kind = WQMAuditKindForPath(file.relativePath);
    UIColor *color = WQMAuditKindColor(kind);
    _square.backgroundColor = color;
    _badge.text = WQMAuditBadge(file.relativePath);
    _name.text = file.relativePath.lastPathComponent;
    NSString *folder = file.relativePath.stringByDeletingLastPathComponent;
    _detail.text = folder.length ? [NSString stringWithFormat:@"%@ · %@", file.appName, folder] : file.appName;
    _size.text = WQMFormatBytes(file.bytes);
    _meter.backgroundColor = [color colorWithAlphaComponent:0.55];
    _fraction = MIN(MAX(fraction, 0), 1);
    _capsule.backgroundColor = WQMSoftFillColor();
    [_capsule.layer removeAllAnimations];
    _meter.layer.mask = nil;
    self.accessibilityLabel = _name.text;
    self.accessibilityValue = [NSString stringWithFormat:@"%@，%@", _size.text, _detail.text];
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect bounds = _capsule.bounds;
    _meter.frame = CGRectMake(0, bounds.size.height - 3, round(bounds.size.width * _fraction), 3);
}

- (void)revealMeterAfter:(NSTimeInterval)delay
{
    [self layoutIfNeeded];
    WQMMotionReveal(_meter, 0.9, delay);
}

/// Picked out from the treemap: a darker grey that fades back after a second.
- (void)flash
{
    _capsule.backgroundColor = WQMAuditFlashColor();
    [UIView animateWithDuration:0.6 delay:1.0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        self->_capsule.backgroundColor = WQMSoftFillColor();
    } completion:nil];
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    WQMMotionPress(_capsule, highlighted);
}

@end

/// A group of same-size files as a pile of cards: two pale cards peek out
/// behind the front one, which says how much the group could free.
@interface WQMAuditPileCell : UITableViewCell
- (void)configureWithGroup:(NSArray<WQMAuditFile *> *)group;
@property (nonatomic, strong, readonly) UIView *pile;
@end

@implementation WQMAuditPileCell {
    UIView *_far;
    UIView *_near;
    UILabel *_title;
    UILabel *_detail;
    UILabel *_save;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _pile = [UIView new];
        _pile.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_pile];

        _far = [UIView new];
        _near = [UIView new];
        UIView *front = [UIView new];
        for (UIView *card in @[_far, _near, front]) {
            card.backgroundColor = WQMSoftFillColor();
            card.layer.cornerRadius = 24;
            card.layer.cornerCurve = kCACornerCurveContinuous;
            card.translatesAutoresizingMaskIntoConstraints = NO;
            card.userInteractionEnabled = NO;
            [_pile addSubview:card];
        }
        _far.alpha = 0.5;
        _near.alpha = 0.8;

        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"doc.on.doc"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium]]];
        icon.tintColor = UIColor.labelColor;
        icon.contentMode = UIViewContentModeCenter;
        icon.backgroundColor = UIColor.systemBackgroundColor;
        icon.layer.cornerRadius = 21;
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        _title = WQMMakeLabel(WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26), UIColor.labelColor, 0);
        _detail = WQMMakeLabel(WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20), UIColor.secondaryLabelColor, 2);
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _detail]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;

        _save = WQMMakeLabel(WQMScaledFont(12.5, UIFontWeightSemibold, UIFontTextStyleFootnote, 22), WQMTheme.accentColor, 1);
        _save.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *saveBox = [UIView new];
        saveBox.backgroundColor = UIColor.systemBackgroundColor;
        saveBox.layer.cornerRadius = 14;
        saveBox.layer.cornerCurve = kCACornerCurveContinuous;
        [saveBox addSubview:_save];
        [saveBox setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [saveBox setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_save setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts, saveBox]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [front addSubview:row];

        [NSLayoutConstraint activateConstraints:@[
            [_pile.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_pile.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_pile.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_pile.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-14],
            [_far.topAnchor constraintEqualToAnchor:_pile.topAnchor],
            [_far.leadingAnchor constraintEqualToAnchor:_pile.leadingAnchor constant:14],
            [_far.trailingAnchor constraintEqualToAnchor:_pile.trailingAnchor constant:-14],
            [_far.heightAnchor constraintEqualToConstant:50],
            [_near.topAnchor constraintEqualToAnchor:_pile.topAnchor constant:6],
            [_near.leadingAnchor constraintEqualToAnchor:_pile.leadingAnchor constant:7],
            [_near.trailingAnchor constraintEqualToAnchor:_pile.trailingAnchor constant:-7],
            [_near.heightAnchor constraintEqualToConstant:50],
            [front.topAnchor constraintEqualToAnchor:_pile.topAnchor constant:12],
            [front.leadingAnchor constraintEqualToAnchor:_pile.leadingAnchor],
            [front.trailingAnchor constraintEqualToAnchor:_pile.trailingAnchor],
            [front.bottomAnchor constraintEqualToAnchor:_pile.bottomAnchor],
            [icon.widthAnchor constraintEqualToConstant:42],
            [icon.heightAnchor constraintEqualToConstant:42],
            [_save.topAnchor constraintEqualToAnchor:saveBox.topAnchor constant:6],
            [_save.bottomAnchor constraintEqualToAnchor:saveBox.bottomAnchor constant:-6],
            [_save.leadingAnchor constraintEqualToAnchor:saveBox.leadingAnchor constant:10],
            [_save.trailingAnchor constraintEqualToAnchor:saveBox.trailingAnchor constant:-10],
            [row.topAnchor constraintEqualToAnchor:front.topAnchor constant:12],
            [row.leadingAnchor constraintEqualToAnchor:front.leadingAnchor constant:12],
            [row.trailingAnchor constraintEqualToAnchor:front.trailingAnchor constant:-14],
            [row.bottomAnchor constraintEqualToAnchor:front.bottomAnchor constant:-12],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (void)configureWithGroup:(NSArray<WQMAuditFile *> *)group
{
    unsigned long long each = group.firstObject.bytes;
    unsigned long long save = group.count > 1 ? each * (group.count - 1) : 0;
    NSMutableOrderedSet<NSString *> *apps = [NSMutableOrderedSet new];
    for (WQMAuditFile *file in group) if (file.appName.length) [apps addObject:file.appName];
    _title.text = [NSString stringWithFormat:WQML(@"AUDIT_PILE_TITLE", @"%lu 个同大小文件"), (unsigned long)group.count];
    _detail.text = [NSString stringWithFormat:WQML(@"AUDIT_PILE_DETAIL", @"每个 %@ · %@"),
                    WQMFormatBytes(each), [apps.array componentsJoinedByString:@"、"]];
    _save.text = [NSString stringWithFormat:WQML(@"AUDIT_PILE_SAVE", @"最多省 %@"), WQMFormatBytes(save)];
    _far.transform = CGAffineTransformIdentity;
    _near.transform = CGAffineTransformIdentity;
    self.accessibilityLabel = _title.text;
    self.accessibilityValue = [NSString stringWithFormat:@"%@，%@", _detail.text, _save.text];
}

/// Pressed, the cards behind slide up out of the pile; let go, they settle back.
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    if (WQMTheme.shouldReduceMotion) return;
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.6 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self->_far.transform = highlighted ? CGAffineTransformMakeTranslation(0, -6) : CGAffineTransformIdentity;
        self->_near.transform = highlighted ? CGAffineTransformMakeTranslation(0, -3) : CGAffineTransformIdentity;
    } completion:nil];
}

@end

/// A line of small print under the list.
@interface WQMAuditNoteCell : UITableViewCell
- (void)configureWithText:(NSString *)text;
@end

@implementation WQMAuditNoteCell {
    UILabel *_label;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _label = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 0);
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_label.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:2],
            [_label.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:22],
            [_label.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-22],
            [_label.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
        ]];
    }
    return self;
}

- (void)configureWithText:(NSString *)text
{
    _label.text = text;
}

@end

/// Nothing to list: a symbol on a soft disc, a line and a smaller line, centred.
@interface WQMAuditEmptyCell : UITableViewCell
- (void)configureWithSymbol:(NSString *)symbol title:(NSString *)title detail:(nullable NSString *)detail busy:(BOOL)busy;
@end

@implementation WQMAuditEmptyCell {
    UIImageView *_icon;
    UIActivityIndicatorView *_spinner;
    UILabel *_title;
    UILabel *_detail;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        UIView *disc = [UIView new];
        disc.backgroundColor = WQMSoftFillColor();
        disc.layer.cornerRadius = 32;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        _icon = [UIImageView new];
        _icon.tintColor = UIColor.secondaryLabelColor;
        _icon.contentMode = UIViewContentModeCenter;
        _icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightMedium];
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.translatesAutoresizingMaskIntoConstraints = NO;
        [disc addSubview:_icon];
        [disc addSubview:_spinner];
        _title = WQMMakeLabel(WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 28), UIColor.labelColor, 0);
        _title.textAlignment = NSTextAlignmentCenter;
        _detail = WQMMakeLabel([UIFont preferredFontForTextStyle:UIFontTextStyleFootnote], UIColor.secondaryLabelColor, 0);
        _detail.textAlignment = NSTextAlignmentCenter;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, _title, _detail]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 6;
        [stack setCustomSpacing:14 afterView:disc];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [disc.widthAnchor constraintEqualToConstant:64],
            [disc.heightAnchor constraintEqualToConstant:64],
            [_icon.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [_spinner.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [_spinner.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:36],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:40],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-40],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-24],
        ]];
    }
    return self;
}

- (void)configureWithSymbol:(NSString *)symbol title:(NSString *)title detail:(NSString *)detail busy:(BOOL)busy
{
    _icon.image = busy ? nil : [UIImage systemImageNamed:symbol];
    if (busy) [_spinner startAnimating]; else [_spinner stopAnimating];
    _title.text = title;
    _detail.text = detail;
    _detail.hidden = detail.length == 0;
}

@end

#pragma mark - Controller

@implementation WQMFileAuditViewController {
    NSArray<WQMAppModel *> *_apps;
    NSDictionary<NSString *, WQMAppModel *> *_appsByBundle;
    WQMFileCatalogCancellation *_cancellation;
    NSArray<WQMAuditFile *> *_largeFiles;
    NSArray<NSArray<WQMAuditFile *> *> *_duplicateGroups;
    UIView *_header;
    UILabel *_captionLabel;
    UILabel *_cacheLabel;
    UILabel *_totalLabel;
    WQMFileTreemapView *_treemap;
    UILabel *_legendLabel;
    WQMSlidingSegmentView *_modes;
    WQMMotionCounter *_counter;
    BOOL _duplicateMode;
    BOOL _loading;
    BOOL _cancelled;
    BOOL _needsRescan;
    BOOL _entered;
    NSUInteger _generation;
}

- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _apps = [apps copy];
        NSMutableDictionary *byBundle = [NSMutableDictionary new];
        for (WQMAppModel *app in apps) if (app.bundleIdentifier.length) byBundle[app.bundleIdentifier] = app;
        _appsByBundle = byBundle;
        _counter = [WQMMotionCounter new];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"AUDIT_LARGE_FILES", @"大文件");
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 70;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 24, 0);
    self.tableView.accessibilityIdentifier = @"file-audit.table";
    [self.tableView registerClass:WQMAuditHeadingCell.class forCellReuseIdentifier:@"heading"];
    [self.tableView registerClass:WQMAuditFileCell.class forCellReuseIdentifier:@"file"];
    [self.tableView registerClass:WQMAuditPileCell.class forCellReuseIdentifier:@"pile"];
    [self.tableView registerClass:WQMAuditNoteCell.class forCellReuseIdentifier:@"note"];
    [self.tableView registerClass:WQMAuditEmptyCell.class forCellReuseIdentifier:@"empty"];
    self.refreshControl = [UIRefreshControl new];
    [WQMTheme styleRefreshControl:self.refreshControl];
    [self.refreshControl addTarget:self action:@selector(loadAudit) forControlEvents:UIControlEventValueChanged];
    [self configureHeader];
    [self loadAudit];
}

- (void)dealloc
{
    [_cancellation cancel];
    [_counter stop];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (_needsRescan) {
        _needsRescan = NO;
        [self loadAudit];
    }
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) [_cancellation cancel];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (!_header || width <= 0) return;
    CGSize size = [_header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                         withHorizontalFittingPriority:UILayoutPriorityRequired
                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (_header.frame.size.width != width || _header.frame.size.height != ceil(size.height)) {
        _header.frame = CGRectMake(0, 0, width, ceil(size.height));
        self.tableView.tableHeaderView = _header;
    }
}

#pragma mark Header

/// The white overview card (caption, total, treemap, legend) and the mode switch under it.
- (void)configureHeader
{
    UIFont *small = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _captionLabel = WQMMakeLabel(small, UIColor.secondaryLabelColor, 0);
    _cacheLabel = WQMMakeLabel(small, UIColor.secondaryLabelColor, 1);
    _cacheLabel.text = WQML(@"AUDIT_HERO_NO_CACHE", @"不含缓存");
    [_cacheLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_cacheLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *caption = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _cacheLabel]];
    caption.spacing = 8;
    caption.alignment = UIStackViewAlignmentFirstBaseline;

    _totalLabel = [UILabel new];
    _totalLabel.accessibilityIdentifier = @"file-audit.total";
    _treemap = [WQMFileTreemapView new];
    _treemap.accessibilityIdentifier = @"file-audit.treemap";
    [_treemap.heightAnchor constraintEqualToConstant:156].active = YES;
    __weak typeof(self) weakSelf = self;
    _treemap.selectionHandler = ^(NSUInteger index) { [weakSelf focusFileAtIndex:index]; };
    _legendLabel = WQMMakeLabel(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleCaption1, 20), UIColor.secondaryLabelColor, 0);

    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[caption, _totalLabel, _treemap, _legendLabel]];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 2;
    [content setCustomSpacing:10 afterView:_totalLabel];
    [content setCustomSpacing:10 afterView:_treemap];
    content.translatesAutoresizingMaskIntoConstraints = NO;

    WQMHeroCardView *card = [WQMHeroCardView new];
    card.layer.cornerRadius = 24;
    [card addSubview:content];

    _modes = [[WQMSlidingSegmentView alloc] initWithTitles:@[WQML(@"AUDIT_LARGE_FILES", @"大文件"),
                                                             WQML(@"AUDIT_MODE_DUPLICATES", @"重复候选")]];
    _modes.accessibilityIdentifier = @"file-audit.modes";
    [_modes addTarget:self action:@selector(modeChanged:) forControlEvents:UIControlEventValueChanged];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[card, _modes]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    _header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 320)];
    [_header addSubview:stack];
    NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:_header.widthAnchor constant:-32];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
        [stack.topAnchor constraintEqualToAnchor:_header.topAnchor constant:6],
        [stack.centerXAnchor constraintEqualToAnchor:_header.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
        fill,
        [stack.bottomAnchor constraintEqualToAnchor:_header.bottomAnchor constant:-4],
    ]];
    self.tableView.tableHeaderView = _header;
    [self updateHeroAnimated:NO];
}

- (unsigned long long)largeTotal
{
    unsigned long long total = 0;
    for (WQMAuditFile *file in _largeFiles) total += file.bytes;
    return total;
}

- (void)renderTotal:(double)bytes
{
    UIFont *number = WQMMotionTabularFont(WQMScaledFont(34, UIFontWeightBold, UIFontTextStyleLargeTitle, 56));
    UIFont *unit = WQMScaledFont(22, UIFontWeightSemibold, UIFontTextStyleTitle2, 38);
    if (_loading || (!_largeFiles.count && bytes < 1)) {
        _totalLabel.attributedText = [[NSAttributedString alloc] initWithString:@"—" attributes:@{
            NSFontAttributeName: number, NSForegroundColorAttributeName: UIColor.labelColor}];
    } else {
        _totalLabel.attributedText = WQMAuditSizeText(WQMFormatBytes((unsigned long long)bytes), number, unit);
    }
}

/// Caption, total, treemap and legend for where the scan stands.
- (void)updateHeroAnimated:(BOOL)animated
{
    _cacheLabel.hidden = _loading;
    if (_loading) {
        _captionLabel.text = WQML(@"AUDIT_SCANNING", @"正在扫描可访问的 App…");
    } else if (_cancelled) {
        _captionLabel.text = WQML(@"AUDIT_CANCELLED", @"扫描已取消。");
    } else {
        _captionLabel.text = [NSString stringWithFormat:WQML(@"AUDIT_HERO_CAPTION", @"前 %lu 个大文件 · 最低 50 MB"),
                              (unsigned long)_largeFiles.count];
    }

    unsigned long long total = [self largeTotal];
    [_counter stop];
    if (animated && total > 0 && !WQMTheme.shouldReduceMotion) {
        __weak typeof(self) weakSelf = self;
        [_counter countFrom:0 to:(double)total duration:0.9 update:^(double value, __unused BOOL finished) {
            [weakSelf renderTotal:value];
        }];
    } else {
        [self renderTotal:(double)total];
    }
    _totalLabel.accessibilityLabel = _loading || !_largeFiles.count ? nil : WQMFormatBytes(total);

    _treemap.loading = _loading;
    NSMutableArray<WQMTreemapItem *> *items = [NSMutableArray new];
    if (!_loading) {
        for (WQMAuditFile *file in _largeFiles) {
            if (items.count >= WQMTreemapLimit) break;
            WQMTreemapItem *item = [WQMTreemapItem new];
            item.value = (double)file.bytes;
            item.color = WQMAuditKindColor(WQMAuditKindForPath(file.relativePath));
            item.title = file.relativePath.lastPathComponent;
            item.detail = WQMFormatBytes(file.bytes);
            [items addObject:item];
        }
        [_treemap setItems:items animated:animated];
    }
    _treemap.hidden = !_loading && !items.count;

    // Legend: one swatch per kind present, largest share first.
    unsigned long long byKind[WQMAuditKindCount] = {0};
    for (WQMAuditFile *file in _largeFiles) byKind[WQMAuditKindForPath(file.relativePath)] += file.bytes;
    NSMutableArray<NSNumber *> *kinds = [NSMutableArray new];
    for (NSInteger kind = 0; kind < WQMAuditKindCount; kind++) if (byKind[kind]) [kinds addObject:@(kind)];
    // Largest share first (a simple insertion sort: blocks cannot capture the C array).
    for (NSUInteger i = 1; i < kinds.count; i++) {
        for (NSUInteger j = i; j > 0 && byKind[kinds[j].integerValue] > byKind[kinds[j - 1].integerValue]; j--) {
            [kinds exchangeObjectAtIndex:j withObjectAtIndex:j - 1];
        }
    }
    NSMutableAttributedString *legend = [NSMutableAttributedString new];
    UIFont *legendFont = _legendLabel.font;
    for (NSNumber *kind in kinds) {
        if (legend.length) [legend appendAttributedString:[[NSAttributedString alloc] initWithString:@"    "]];
        [legend appendAttributedString:[[NSAttributedString alloc] initWithString:@"■\u00A0\u2060" attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:legendFont.pointSize * 0.8],
            NSForegroundColorAttributeName: WQMAuditKindColor((WQMAuditKind)kind.integerValue)}]];
        NSString *plain = [NSString stringWithFormat:@"%@\u00A0%@", WQMAuditKindName((WQMAuditKind)kind.integerValue),
                           WQMFormatBytes(byKind[kind.integerValue])];
        // One legend item never breaks across lines: word joiners between its characters.
        NSMutableString *text = [NSMutableString new];
        [plain enumerateSubstringsInRange:NSMakeRange(0, plain.length) options:NSStringEnumerationByComposedCharacterSequences
                               usingBlock:^(NSString *character, __unused NSRange range, __unused NSRange enclosing, __unused BOOL *stop) {
            if (text.length) [text appendString:@"\u2060"];
            [text appendString:[character isEqualToString:@" "] ? @"\u00A0" : character];
        }];
        [legend appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: legendFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    }
    _legendLabel.attributedText = legend;
    _legendLabel.hidden = _loading || !legend.length;

    if (_loading) {
        [_modes setTitle:WQML(@"AUDIT_LARGE_FILES", @"大文件") atIndex:0];
        [_modes setTitle:WQML(@"AUDIT_MODE_DUPLICATES", @"重复候选") atIndex:1];
    } else {
        [_modes setTitle:[NSString stringWithFormat:WQML(@"AUDIT_MODE_LARGE_COUNT", @"大文件 %lu"),
                          (unsigned long)_largeFiles.count] atIndex:0];
        [_modes setTitle:[NSString stringWithFormat:WQML(@"AUDIT_MODE_DUPLICATES_COUNT", @"重复候选 %lu 组"),
                          (unsigned long)_duplicateGroups.count] atIndex:1];
    }
    [self.view setNeedsLayout];
}

#pragma mark Loading

- (void)modeChanged:(WQMSlidingSegmentView *)sender
{
    _duplicateMode = sender.selectedIndex == 1;
    [self reloadListAnimated:YES];
}

/// A crossfade between the two lists, then the new rows rise in one after another.
- (void)reloadListAnimated:(BOOL)animated
{
    if (!animated || WQMTheme.shouldReduceMotion || !self.view.window) {
        [self.tableView reloadData];
        return;
    }
    [UIView transitionWithView:self.tableView duration:0.25
                       options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ [self.tableView reloadData]; } completion:nil];
    [self playRowEntranceWithDelay:0.05 meters:NO];
}

/// The rows on screen rise in, 0.05 s apart; file rows then grow their line.
- (void)playRowEntranceWithDelay:(NSTimeInterval)delay meters:(BOOL)meters
{
    if (WQMTheme.shouldReduceMotion || !self.view.window) return;
    [self.tableView layoutIfNeeded];
    NSArray<NSIndexPath *> *paths = [self.tableView.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger step = 0;
    for (NSIndexPath *path in paths) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
        if (!cell) continue;
        NSTimeInterval at = delay + step * 0.05;
        WQMMotionRiseIn(cell.contentView, 0.5, at);
        if (meters && [cell isKindOfClass:WQMAuditFileCell.class]) [(WQMAuditFileCell *)cell revealMeterAfter:at + 0.15];
        step++;
    }
}

- (void)loadAudit
{
    if (_loading) { [self.refreshControl endRefreshing]; return; }
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"AUDIT_SCANNING", @"正在扫描可访问的 App…")
        status:nil cancelHandler:^{ [cancellation cancel]; }]) {
        [self.refreshControl endRefreshing];
        return;
    }
    _cancellation = cancellation;
    _loading = YES;
    _cancelled = NO;
    NSUInteger generation = ++_generation;
    [self updateHeroAnimated:NO];
    [self.tableView reloadData];
    NSArray *apps = [_apps copy];
    __weak typeof(self) weakSelf = self;
    // The person is on this page waiting for the list. Utility QoS throttles
    // the disk reads this walk is made of (docs/SCAN_INDEX_PLAN.md §9.7).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(perfScan);
        // Several apps at a time (WQMScanWidth). Each app's files go to its own
        // slot, so the list is put together in the same order as one at a time.
        NSMutableArray *perApp = [NSMutableArray arrayWithCapacity:apps.count];
        for (NSUInteger index = 0; index < apps.count; index++) [perApp addObject:@[]];
        NSObject *gate = [NSObject new];
        WQMRunConcurrently(apps.count, WQMScanWidth(), QOS_CLASS_USER_INITIATED,
                           ^BOOL { return cancellation.cancelled; }, ^(NSUInteger index) {
            WQMAppModel *app = apps[index];
            dispatch_async(dispatch_get_main_queue(), ^{
                [WQMLongOperationBanner.shared updateStatus:[NSString stringWithFormat:
                    WQML(@"AUDIT_PROGRESS", @"正在扫描 %lu/%lu · %@"),
                    (unsigned long)(index + 1), (unsigned long)apps.count, app.displayName]];
            });
            if (!app.bundleIdentifier.length || !app.accessAvailable || !app.identityKnown) return;
            WQM_PERF_BEGIN(perfItem);
            // Shared with Find Files: an app unchanged since the last walk is not walked again.
            BOOL reused = NO;
            WQMFileCatalog *catalog = [WQMFileIndex.shared catalogForApp:app cancellation:cancellation reused:&reused];
            WQM_PERF_ITEM(perfItem, @"files.audit", app.bundleIdentifier, @"%lu files%@%@",
                          (unsigned long)catalog.files.count, reused ? @", reused" : @"",
                          catalog && !catalog.complete ? [@", incomplete: " stringByAppendingString:catalog.incompleteReason ?: @"?"] : @"");
            (void)reused;
            if (catalog) {
                NSArray *files = [WQMFileAudit filesFromCatalog:catalog appName:app.displayName
                                               bundleIdentifier:app.bundleIdentifier
                                                  containerPath:app.containerPath includeCaches:NO];
                @synchronized (gate) { perApp[index] = files; }
            }
        });
        NSMutableArray<WQMAuditFile *> *allFiles = [NSMutableArray new];
        for (NSArray *files in perApp) [allFiles addObjectsFromArray:files];
        WQM_PERF_FLUSH(perfScan, @"files.audit", @"%lu apps, %lu files%@, bulk fallback %lu/%lu", (unsigned long)apps.count,
                       (unsigned long)allFiles.count, cancellation.cancelled ? @", cancelled" : @"", WQBulkListFallbackCounts().used, WQBulkListFallbackCounts().succeeded);
        NSArray *large = [WQMFileAudit largeFiles:allFiles minimumBytes:WQMLargeFileMinimum limit:200];
        // Largest first, for the treemap and the list alike.
        large = [large sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(WQMAuditFile *a, WQMAuditFile *b) {
            return a.bytes == b.bytes ? NSOrderedSame : (a.bytes > b.bytes ? NSOrderedAscending : NSOrderedDescending);
        }];
        NSArray *duplicates = [WQMFileAudit duplicateSizeBuckets:allFiles minimumBytes:WQMDuplicateMinimum];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            [WQMLongOperationBanner.shared hide];
            [self.refreshControl endRefreshing];
            self->_loading = NO;
            self->_cancelled = cancellation.cancelled;
            self->_largeFiles = large;
            self->_duplicateGroups = duplicates;
            // The first full result plays the entrance; a rescan just settles in.
            BOOL entrance = !self->_entered && !self->_cancelled && self.view.window != nil;
            if (entrance) self->_entered = YES;
            [self updateHeroAnimated:entrance];
            [self.tableView reloadData];
            if (entrance) [self playRowEntranceWithDelay:0.3 meters:YES];
        });
    });
}

#pragma mark Treemap

/// A tapped block: show the large-file list, scroll its row to the middle and light it up.
- (void)focusFileAtIndex:(NSUInteger)index
{
    if (_loading || index >= _largeFiles.count) return;
    if (_duplicateMode) {
        _duplicateMode = NO;
        [_modes setSelectedIndex:0 animated:YES];
        [self.tableView reloadData];
        [self.tableView layoutIfNeeded];
    }
    NSIndexPath *path = [NSIndexPath indexPathForRow:(NSInteger)index + 1 inSection:0];
    if (path.row >= [self.tableView numberOfRowsInSection:0]) return;
    [self.tableView scrollToRowAtIndexPath:path atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
        if ([cell isKindOfClass:WQMAuditFileCell.class]) [(WQMAuditFileCell *)cell flash];
    });
}

#pragma mark Table

- (BOOL)showsEmpty
{
    if (_loading) return YES;
    return _duplicateMode ? _duplicateGroups.count == 0 : _largeFiles.count == 0;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if ([self showsEmpty]) return 1;
    // Heading, the rows, and under the piles a line of small print.
    return _duplicateMode ? (NSInteger)_duplicateGroups.count + 2 : (NSInteger)_largeFiles.count + 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ([self showsEmpty]) {
        WQMAuditEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_loading) {
            cell.accessibilityIdentifier = nil;
            [cell configureWithSymbol:@"hourglass" title:WQML(@"AUDIT_SCANNING", @"正在扫描可访问的 App…") detail:nil busy:YES];
        } else if (_cancelled) {
            cell.accessibilityIdentifier = _duplicateMode ? @"audit.duplicate.empty" : @"audit.large.empty";
            [cell configureWithSymbol:@"xmark.circle" title:WQML(@"AUDIT_CANCELLED", @"扫描已取消。")
                               detail:WQML(@"AUDIT_NO_LARGE_SUB", @"下拉重新扫描，或检查 App 是否仍可访问。") busy:NO];
        } else if (_duplicateMode) {
            cell.accessibilityIdentifier = @"audit.duplicate.empty";
            [cell configureWithSymbol:@"doc.on.doc" title:WQML(@"AUDIT_NO_DUPLICATES", @"没有同大小候选")
                               detail:WQML(@"AUDIT_NO_DUPLICATES_SUB", @"至少需要两个大于 1 MB、大小完全相同的文件。") busy:NO];
        } else {
            cell.accessibilityIdentifier = @"audit.large.empty";
            [cell configureWithSymbol:@"externaldrive" title:WQML(@"AUDIT_NO_LARGE_FILES", @"没有 50 MB 以上的文件")
                               detail:WQML(@"AUDIT_NO_LARGE_SUB", @"下拉重新扫描，或检查 App 是否仍可访问。") busy:NO];
        }
        return cell;
    }
    if (indexPath.row == 0) {
        WQMAuditHeadingCell *cell = [tableView dequeueReusableCellWithIdentifier:@"heading" forIndexPath:indexPath];
        if (_duplicateMode) {
            [cell configureWithTitle:WQML(@"AUDIT_DUP_HEADING", @"同大小候选") hint:WQML(@"AUDIT_DUP_HINT", @"进入后校验内容")];
        } else {
            [cell configureWithTitle:WQML(@"AUDIT_LIST_HEADING", @"从大到小") hint:WQML(@"AUDIT_LIST_HINT", @"点色块定位")];
        }
        return cell;
    }
    NSUInteger index = (NSUInteger)indexPath.row - 1;
    if (_duplicateMode) {
        if (index >= _duplicateGroups.count) {
            WQMAuditNoteCell *cell = [tableView dequeueReusableCellWithIdentifier:@"note" forIndexPath:indexPath];
            [cell configureWithText:WQML(@"AUDIT_DUPLICATE_FOOTER", @"只按文件大小列出候选。进入分组后会读取 SHA-256，内容一致才允许移入回收站。")];
            return cell;
        }
        WQMAuditPileCell *cell = [tableView dequeueReusableCellWithIdentifier:@"pile" forIndexPath:indexPath];
        cell.accessibilityIdentifier = [NSString stringWithFormat:@"audit.duplicate.%lu", (unsigned long)index];
        [cell configureWithGroup:_duplicateGroups[index]];
        return cell;
    }
    WQMAuditFileCell *cell = [tableView dequeueReusableCellWithIdentifier:@"file" forIndexPath:indexPath];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"audit.large.%lu", (unsigned long)index];
    unsigned long long largest = _largeFiles.firstObject.bytes;
    WQMAuditFile *file = _largeFiles[index];
    [cell configureWithFile:file fraction:largest ? (CGFloat)((double)file.bytes / (double)largest) : 0];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self showsEmpty] || indexPath.row == 0) return;
    NSUInteger index = (NSUInteger)indexPath.row - 1;
    if (_duplicateMode) {
        if (index >= _duplicateGroups.count) return;
        NSArray *group = _duplicateGroups[index];
        __weak typeof(self) weakSelf = self;
        WQMDuplicateGroupViewController *detail = [[WQMDuplicateGroupViewController alloc]
            initWithFiles:group apps:_apps completion:^{
                __strong typeof(weakSelf) self = weakSelf;
                self->_needsRescan = YES;
            }];
        [self.navigationController pushViewController:detail animated:YES];
        return;
    }
    if (index >= _largeFiles.count) return;
    [self presentActionsForFile:_largeFiles[index] indexPath:indexPath];
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ([self showsEmpty] || indexPath.row == 0) return NO;
    return !_duplicateMode || (NSUInteger)indexPath.row - 1 < _duplicateGroups.count;
}

- (void)presentActionsForFile:(WQMAuditFile *)file indexPath:(NSIndexPath *)indexPath
{
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:file.relativePath.lastPathComponent
                                                                  message:file.relativePath
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    WQMAppModel *app = _appsByBundle[file.bundleIdentifier];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"PREVIEW", @"预览") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        // The audit scan drops its grants, so re-open the container before the
        // preview reads the file directly.
        if (app) {
            int access = WQMOpenAppContainer(app);
            if (access < 0) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"FILE_CHANGED", @"变化")
                                                     message:WQML(@"FILE_SCAN_FAILED", @"目录已变化或访问受限，请刷新应用列表后重试。")];
                return;
            }
            close(access);
        }
        WQMFilePreviewViewController *preview = [[WQMFilePreviewViewController alloc]
            initWithFilePath:file.absolutePath name:file.relativePath.lastPathComponent];
        [self.navigationController pushViewController:preview animated:YES];
    }]];
    if (app) [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"FILE_OPEN_FOLDER", @"打开所在目录") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
            initWithApp:app relativePath:file.relativePath.stringByDeletingLastPathComponent];
        [self.navigationController pushViewController:lens animated:YES];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tableView;
    sheet.popoverPresentationController.sourceRect = [self.tableView rectForRowAtIndexPath:indexPath];
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
