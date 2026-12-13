#import "WQMGlobalFileSearchViewController.h"
#import "WQMFileIndex.h"
#import "WQMScanConcurrency.h"
#import "WQBulkListing.h"
#import "WQMPerf.h"
#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupListCells.h"
#import "WQMContainerAccess.h"
#import "WQMFileAudit.h"
#import "WQMFileCatalog.h"
#import "WQMFilePreviewViewController.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMNavigationTitle.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQAccess.h"
#import <stdatomic.h>

static const NSUInteger WQMGlobalSearchDisplayLimit = 300;

#pragma mark - Look

static UIColor *WQMSearchTrackColor(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return [UIColor colorWithRed:0.47 green:0.47 blue:0.5 alpha:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.28 : 0.16];
    }];
}

/// One colour per kind of file: the dot on its capsule and the tile in front of each result.
static UIColor *WQMSearchCategoryColor(WQMFileCategory category)
{
    switch (category) {
        case WQMFileCategoryImage: return [UIColor colorWithRed:0.24 green:0.55 blue:1.0 alpha:1];
        case WQMFileCategoryVideo: return [UIColor colorWithRed:1.0 green:0.35 blue:0.12 alpha:1];
        case WQMFileCategoryAudio: return [UIColor colorWithRed:0.69 green:0.29 blue:1.0 alpha:1];
        case WQMFileCategoryDocument: return UIColor.systemGreenColor;
        case WQMFileCategoryArchive: return UIColor.systemGrayColor;
        default: return UIColor.systemGray2Color;
    }
}

static NSArray<NSString *> *WQMSearchCategoryTitles(void)
{
    return @[
        WQML(@"EXPORT_CATEGORY_ALL", @"全部"),
        WQML(@"EXPORT_CATEGORY_IMAGE", @"图片"),
        WQML(@"EXPORT_CATEGORY_VIDEO", @"视频"),
        WQML(@"EXPORT_CATEGORY_AUDIO", @"音频"),
        WQML(@"EXPORT_CATEGORY_DOCUMENT", @"文档"),
        WQML(@"EXPORT_CATEGORY_ARCHIVE", @"压缩包"),
    ];
}

/// A small rounded square of the category's colour, for the capsule in front of its name.
static UIImage *WQMSearchDotImage(UIColor *color)
{
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(18, 18)];
    UIImage *image = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [color setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 18, 18) cornerRadius:6] fill];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

/// A spring down to `scale` while the finger is on a control, and back.
static void WQMSearchPress(UIView *view, BOOL pressed, CGFloat scale)
{
    if (WQMTheme.shouldReduceMotion) return;
    [UIView animateWithDuration:pressed ? 0.16 : 0.4 delay:0 usingSpringWithDamping:pressed ? 1 : 0.6
          initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ view.transform = pressed ? CGAffineTransformMakeScale(scale, scale) : CGAffineTransformIdentity; }
                     completion:nil];
}

#pragma mark - Cells

/// One match: a tile in the colour of its kind with the extension on it, the
/// name with the search words marked, the app and folder, and the size.
@interface WQMSearchResultCell : UITableViewCell
- (void)configureWithFile:(WQMAuditFile *)file query:(nullable NSString *)query;
@end

@implementation WQMSearchResultCell {
    UIView *_tile;
    UILabel *_tileLabel;
    UILabel *_nameLabel;
    WQMBackupIconDisc *_appIcon;
    UILabel *_metaLabel;
    UILabel *_sizeLabel;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        UIView *selected = [UIView new];
        selected.backgroundColor = WQMSoftFillColor();
        self.selectedBackgroundView = selected;

        _tile = [UIView new];
        _tile.layer.cornerRadius = 12;
        _tile.layer.cornerCurve = kCACornerCurveContinuous;
        _tile.translatesAutoresizingMaskIntoConstraints = NO;
        _tileLabel = [UILabel new];
        _tileLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
        _tileLabel.textColor = UIColor.whiteColor;
        _tileLabel.textAlignment = NSTextAlignmentCenter;
        _tileLabel.adjustsFontSizeToFitWidth = YES;
        _tileLabel.minimumScaleFactor = 0.7;
        _tileLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_tile addSubview:_tileLabel];

        _nameLabel = [UILabel new];
        _nameLabel.font = WQMScaledFont(15, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26);
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.numberOfLines = 2;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;

        _appIcon = [[WQMBackupIconDisc alloc] initWithDiameter:16 iconSide:16];
        _appIcon.backgroundColor = UIColor.clearColor;
        _metaLabel = [UILabel new];
        _metaLabel.font = WQMScaledFont(11.5, UIFontWeightRegular, UIFontTextStyleCaption1, 20);
        _metaLabel.textColor = UIColor.secondaryLabelColor;
        _metaLabel.numberOfLines = 1;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        UIStackView *meta = [[UIStackView alloc] initWithArrangedSubviews:@[_appIcon, _metaLabel]];
        meta.spacing = 5;
        meta.alignment = UIStackViewAlignmentCenter;

        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, meta]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 3;
        texts.alignment = UIStackViewAlignmentLeading;

        _sizeLabel = [UILabel new];
        _sizeLabel.font = WQMMotionTabularFont(WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22));
        _sizeLabel.textColor = UIColor.secondaryLabelColor;
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_tile, texts, _sizeLabel]];
        row.spacing = 12;
        row.alignment = UIStackViewAlignmentCenter;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:row];

        UIView *hairline = [UIView new];
        hairline.backgroundColor = WQMHairlineColor();
        hairline.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:hairline];

        [NSLayoutConstraint activateConstraints:@[
            [_tile.widthAnchor constraintEqualToConstant:46],
            [_tile.heightAnchor constraintEqualToConstant:46],
            [_tileLabel.leadingAnchor constraintEqualToAnchor:_tile.leadingAnchor constant:3],
            [_tileLabel.trailingAnchor constraintEqualToAnchor:_tile.trailingAnchor constant:-3],
            [_tileLabel.centerYAnchor constraintEqualToAnchor:_tile.centerYAnchor],
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
            [row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [hairline.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [hairline.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [hairline.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
            [hairline.heightAnchor constraintEqualToConstant:1],
        ]];
    }
    return self;
}

- (void)configureWithFile:(WQMAuditFile *)file query:(NSString *)query
{
    NSString *name = file.relativePath.lastPathComponent;
    NSString *extension = file.relativePath.pathExtension.uppercaseString;
    if (extension.length > 4) extension = [extension substringToIndex:4];
    _tileLabel.text = extension.length ? extension : @"FILE";
    _tile.backgroundColor = WQMSearchCategoryColor(file.category);

    // Every occurrence of the search words in the name, whatever the case.
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:name ?: @""];
    NSString *words = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (words.length && name.length) {
        UIColor *mark = [UIColor.systemOrangeColor colorWithAlphaComponent:0.35];
        NSRange search = NSMakeRange(0, name.length);
        while (search.length) {
            NSRange found = [name rangeOfString:words options:NSCaseInsensitiveSearch range:search];
            if (found.location == NSNotFound) break;
            [title addAttribute:NSBackgroundColorAttributeName value:mark range:found];
            NSUInteger next = NSMaxRange(found);
            search = NSMakeRange(next, name.length - next);
        }
    }
    _nameLabel.attributedText = title;

    [_appIcon setBundleIdentifier:file.bundleIdentifier displayName:file.appName];
    NSString *folder = file.relativePath.stringByDeletingLastPathComponent;
    _metaLabel.text = folder.length ? [NSString stringWithFormat:@"%@ · %@", file.appName, folder] : file.appName;
    _sizeLabel.text = WQMFormatBytes(file.bytes);
    self.accessibilityLabel = name;
    self.accessibilityValue = [NSString stringWithFormat:@"%@，%@，%@", _sizeLabel.text, file.appName, file.relativePath];
    self.accessibilityTraits = UIAccessibilityTraitButton;
}

@end

/// No search yet: a line on what can be searched and a few ready-made searches to tap.
@interface WQMSearchSuggestionCell : UITableViewCell
@property (nonatomic, copy, nullable) void (^pick)(NSInteger index);
@end

@implementation WQMSearchSuggestionCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        UILabel *hint = [UILabel new];
        hint.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        hint.textColor = UIColor.secondaryLabelColor;
        hint.numberOfLines = 0;
        hint.text = WQML(@"GLOBAL_SEARCH_HINT_SUB", @"可按文件名、路径或 App 名称搜索。");

        NSArray<NSString *> *titles = @[
            @".MOV",
            @"IMG",
            WQML(@"GLOBAL_SEARCH_SUGGEST_BIG_VIDEO", @"≥ 100 MB 的视频"),
            @".zip",
        ];
        NSMutableArray<UIButton *> *buttons = [NSMutableArray new];
        for (NSUInteger index = 0; index < titles.count; index++) {
            UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
            config.title = titles[index];
            config.baseForegroundColor = UIColor.labelColor;
            config.background.backgroundColor = WQMSoftFillColor();
            config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            config.contentInsets = NSDirectionalEdgeInsetsMake(8, 13, 8, 13);
            config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
                NSMutableDictionary *attributes = [incoming mutableCopy];
                attributes[NSFontAttributeName] = WQMScaledFont(13.5, UIFontWeightRegular, UIFontTextStyleSubheadline, 24);
                return attributes;
            };
            UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
            button.tag = (NSInteger)index;
            button.accessibilityIdentifier = [NSString stringWithFormat:@"global-search.suggestion.%lu", (unsigned long)index];
            [button addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
            [button addTarget:self action:@selector(down:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
            [button addTarget:self action:@selector(up:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
            [buttons addObject:button];
        }
        // Two short rows: three quick words, then the one longer search.
        UIStackView *first = [[UIStackView alloc] initWithArrangedSubviews:@[buttons[0], buttons[1], buttons[3]]];
        first.spacing = 8;
        UIStackView *second = [[UIStackView alloc] initWithArrangedSubviews:@[buttons[2]]];
        UIStackView *rows = [[UIStackView alloc] initWithArrangedSubviews:@[first, second]];
        rows.axis = UILayoutConstraintAxisVertical;
        rows.spacing = 8;
        rows.alignment = UIStackViewAlignmentLeading;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[hint, rows]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 12;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:2],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-16],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor constant:-20],
        ]];
        self.accessibilityIdentifier = @"global-search.empty";
    }
    return self;
}

- (void)down:(UIButton *)button { WQMSearchPress(button, YES, 0.94); }
- (void)up:(UIButton *)button { WQMSearchPress(button, NO, 0.94); }
- (void)tapped:(UIButton *)button { if (self.pick) self.pick(button.tag); }

@end

/// Nothing to list while scanning, or nothing matched.
@interface WQMSearchEmptyCell : UITableViewCell
- (void)configureWithTitle:(NSString *)title detail:(NSString *)detail;
@end

@implementation WQMSearchEmptyCell {
    UILabel *_title;
    UILabel *_detail;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        UIImageView *symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"doc.text.magnifyingglass"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:30 weight:UIImageSymbolWeightRegular]]];
        symbol.tintColor = UIColor.tertiaryLabelColor;
        _title = [UILabel new];
        _title.font = WQMScaledFont(16, UIFontWeightSemibold, UIFontTextStyleHeadline, 28);
        _title.textColor = UIColor.labelColor;
        _title.numberOfLines = 0;
        _title.textAlignment = NSTextAlignmentCenter;
        _detail = [UILabel new];
        _detail.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
        _detail.textColor = UIColor.secondaryLabelColor;
        _detail.numberOfLines = 0;
        _detail.textAlignment = NSTextAlignmentCenter;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[symbol, _title, _detail]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 6;
        [stack setCustomSpacing:12 afterView:symbol];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:36],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-24],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:32],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-32],
        ]];
        self.accessibilityIdentifier = @"global-search.empty";
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title detail:(NSString *)detail
{
    _title.text = title;
    _detail.text = detail;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, detail];
}

@end

#pragma mark - Controller

@interface WQMGlobalFileSearchViewController () <UITextFieldDelegate>
@end

@implementation WQMGlobalFileSearchViewController {
    NSArray<WQMAppModel *> *_apps;
    NSDictionary<NSString *, WQMAppModel *> *_appsByBundle;
    NSMutableArray<WQMAuditFile *> *_allFiles;
    NSArray<WQMAuditFile *> *_visibleFiles;
    WQMFileCatalogCancellation *_cancellation;
    UIStackView *_header;
    CGSize _headerSize;
    UISearchTextField *_searchField;
    UIView *_scanTrack;
    UIView *_scanFill;
    NSLayoutConstraint *_scanFillWidth;
    UILabel *_scanLabel;
    UILabel *_matchLabel;
    NSMutableArray<UIButton *> *_categoryChips;
    UIButton *_sizeButton;
    UIButton *_sortButton;
    UILabel *_summaryLabel;
    UILabel *_summaryDetailLabel;
    NSString *_query;
    WQMFileCategory _category;
    unsigned long long _minimumBytes;
    WQMFileSortOrder _sortOrder;
    NSUInteger _matchedTotal;
    unsigned long long _matchedBytes;
    NSUInteger _generation;
    NSUInteger _scannedApps;
    NSUInteger _totalApps;
    BOOL _scanning;
    BOOL _cancelled;
    BOOL _refreshScheduled;
    // Matching and sorting every file runs here, never on the main thread.
    dispatch_queue_t _filterQueue;
    // Bumped by every request; a job whose number is no longer current is stale.
    atomic_uint_fast64_t _filterGeneration;
    NSUInteger _filtersInFlight;
    BOOL _refreshPending;
    /// Paths whose row has already slid in, so a refresh does not replay it.
    NSMutableSet<NSString *> *_arrivedPaths;
    CFTimeInterval _lastArrival;
}

- (instancetype)initWithApps:(NSArray<WQMAppModel *> *)apps
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _apps = [apps copy];
        NSMutableDictionary *byBundle = [NSMutableDictionary new];
        for (WQMAppModel *app in apps) if (app.bundleIdentifier.length) byBundle[app.bundleIdentifier] = app;
        _appsByBundle = byBundle;
        _allFiles = [NSMutableArray new];
        _visibleFiles = @[];
        _filterQueue = dispatch_queue_create("mumu.wqmanager.search.filter",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        _arrivedPaths = [NSMutableSet new];
        _totalApps = apps.count;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"GLOBAL_SEARCH_PAGE_TITLE", @"搜文件");
    WQMInstallLeadingTitle(self);
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 68;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 82, 0);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.accessibilityIdentifier = @"global-search.table";
    [self.tableView registerClass:WQMSearchResultCell.class forCellReuseIdentifier:@"global-search"];
    [self.tableView registerClass:WQMSearchSuggestionCell.class forCellReuseIdentifier:@"global-search.suggest"];
    [self.tableView registerClass:WQMSearchEmptyCell.class forCellReuseIdentifier:@"global-search.blank"];
    [self buildHeader];
#if DEBUG
    // Screenshots of the results need a query without typing one.
    NSString *fixtureQuery = NSProcessInfo.processInfo.environment[@"WQM_UI_SEARCH_QUERY"];
    if (fixtureQuery.length) {
        _searchField.text = fixtureQuery;
        _query = [fixtureQuery copy];
    }
#endif
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(refreshPulled) forControlEvents:UIControlEventValueChanged];
    [self loadFiles];
}

- (void)dealloc
{
    [_cancellation cancel];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) {
        [_cancellation cancel];
        [WQMLongOperationBanner.shared hide];
    }
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    // The header only changes height with the text size, so the field keeps the keyboard while typing.
    CGFloat width = self.tableView.bounds.size.width;
    if (!_header || width <= 0) return;
    CGSize size = [_header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                         withHorizontalFittingPriority:UILayoutPriorityRequired
                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    size.height = ceil(size.height);
    if (CGSizeEqualToSize(size, _headerSize) && _header.frame.size.width == width) return;
    _headerSize = size;
    _header.frame = CGRectMake(0, 0, width, size.height);
    self.tableView.tableHeaderView = _header;
}

#pragma mark Header

- (void)buildHeader
{
    // The big search field in the middle of the page.
    _searchField = [UISearchTextField new];
    _searchField.placeholder = WQML(@"GLOBAL_SEARCH_PLACEHOLDER", @"搜索文件名、路径或 App");
    _searchField.accessibilityIdentifier = @"global-search.field";
    _searchField.font = WQMScaledFont(17, UIFontWeightRegular, UIFontTextStyleBody, 26);
    _searchField.adjustsFontForContentSizeCategory = YES;
    _searchField.borderStyle = UITextBorderStyleNone;
    _searchField.backgroundColor = WQMSoftFillColor();
    _searchField.layer.cornerRadius = 26;
    _searchField.layer.cornerCurve = kCACornerCurveContinuous;
    _searchField.layer.borderColor = UIColor.labelColor.CGColor;
    _searchField.clipsToBounds = YES;
    _searchField.returnKeyType = UIReturnKeySearch;
    _searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    _searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _searchField.delegate = self;
    [_searchField addTarget:self action:@selector(queryChanged) forControlEvents:UIControlEventEditingChanged];
    [_searchField addTarget:self action:@selector(fieldFocused) forControlEvents:UIControlEventEditingDidBegin];
    [_searchField addTarget:self action:@selector(fieldBlurred) forControlEvents:UIControlEventEditingDidEnd];
    [_searchField.heightAnchor constraintEqualToConstant:52].active = YES;
    UIStackView *fieldWrap = [[UIStackView alloc] initWithArrangedSubviews:@[_searchField]];
    fieldWrap.layoutMarginsRelativeArrangement = YES;
    fieldWrap.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(2, 16, 0, 16);

    // A thin line that fills as apps are scanned, and what it has found so far.
    _scanTrack = [UIView new];
    _scanTrack.backgroundColor = WQMSearchTrackColor();
    _scanTrack.layer.cornerRadius = 1.5;
    _scanTrack.clipsToBounds = YES;
    _scanTrack.translatesAutoresizingMaskIntoConstraints = NO;
    [_scanTrack.heightAnchor constraintEqualToConstant:3].active = YES;
    _scanFill = [UIView new];
    _scanFill.backgroundColor = WQMTheme.accentColor;
    _scanFill.layer.cornerRadius = 1.5;
    _scanFill.translatesAutoresizingMaskIntoConstraints = NO;
    [_scanTrack addSubview:_scanFill];
    _scanFillWidth = [_scanFill.widthAnchor constraintEqualToAnchor:_scanTrack.widthAnchor multiplier:0.0001];
    [NSLayoutConstraint activateConstraints:@[
        [_scanFill.leadingAnchor constraintEqualToAnchor:_scanTrack.leadingAnchor],
        [_scanFill.topAnchor constraintEqualToAnchor:_scanTrack.topAnchor],
        [_scanFill.bottomAnchor constraintEqualToAnchor:_scanTrack.bottomAnchor],
        _scanFillWidth,
    ]];
    _scanLabel = [UILabel new];
    _scanLabel.font = WQMMotionTabularFont(WQMScaledFont(12, UIFontWeightRegular, UIFontTextStyleCaption1, 20));
    _scanLabel.textColor = UIColor.secondaryLabelColor;
    _scanLabel.accessibilityIdentifier = @"global-search.progress";
    _matchLabel = [UILabel new];
    _matchLabel.font = _scanLabel.font;
    _matchLabel.textColor = UIColor.secondaryLabelColor;
    _matchLabel.textAlignment = NSTextAlignmentRight;
    [_matchLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_matchLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *meta = [[UIStackView alloc] initWithArrangedSubviews:@[_scanLabel, _matchLabel]];
    meta.spacing = 8;
    UIStackView *progress = [[UIStackView alloc] initWithArrangedSubviews:@[_scanTrack, meta]];
    progress.axis = UILayoutConstraintAxisVertical;
    progress.spacing = 6;
    progress.layoutMarginsRelativeArrangement = YES;
    progress.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 22, 0, 22);

    // The kinds of file, one capsule each, in a row that scrolls sideways.
    _categoryChips = [NSMutableArray new];
    NSArray<NSString *> *titles = WQMSearchCategoryTitles();
    for (NSUInteger index = 0; index < titles.count; index++) {
        UIButton *chip = [self chipWithTitle:titles[index] category:(WQMFileCategory)index];
        [_categoryChips addObject:chip];
    }
    UIStackView *chipRow = [[UIStackView alloc] initWithArrangedSubviews:_categoryChips];
    chipRow.spacing = 8;
    chipRow.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *chips = [UIScrollView new];
    chips.showsHorizontalScrollIndicator = NO;
    chips.alwaysBounceHorizontal = YES;
    chips.clipsToBounds = NO;
    chips.accessibilityIdentifier = @"global-search.category";
    [chips addSubview:chipRow];
    [NSLayoutConstraint activateConstraints:@[
        [chipRow.leadingAnchor constraintEqualToAnchor:chips.contentLayoutGuide.leadingAnchor constant:16],
        [chipRow.trailingAnchor constraintEqualToAnchor:chips.contentLayoutGuide.trailingAnchor constant:-16],
        [chipRow.topAnchor constraintEqualToAnchor:chips.contentLayoutGuide.topAnchor],
        [chipRow.bottomAnchor constraintEqualToAnchor:chips.contentLayoutGuide.bottomAnchor],
        [chipRow.heightAnchor constraintEqualToAnchor:chips.frameLayoutGuide.heightAnchor],
        [chips.heightAnchor constraintEqualToAnchor:chipRow.heightAnchor],
    ]];

    // Size and order as two quiet words with a menu behind each.
    _sizeButton = [self textMenuButtonWithIdentifier:@"global-search.size"];
    _sortButton = [self textMenuButtonWithIdentifier:@"global-search.sort"];
    UIStackView *options = [[UIStackView alloc] initWithArrangedSubviews:@[_sizeButton, _sortButton, [UIView new]]];
    options.spacing = 16;
    options.layoutMarginsRelativeArrangement = YES;
    options.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 20, 0, 20);

    // The heading of the results: "6 个文件" on the left, "共 857 MB" on the right.
    _summaryLabel = [UILabel new];
    _summaryLabel.font = WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 32);
    _summaryLabel.textColor = UIColor.labelColor;
    _summaryLabel.numberOfLines = 1;
    _summaryLabel.adjustsFontSizeToFitWidth = YES;
    _summaryLabel.minimumScaleFactor = 0.7;
    _summaryLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    _summaryLabel.accessibilityIdentifier = @"global-search.summary";
    _summaryDetailLabel = [UILabel new];
    _summaryDetailLabel.font = WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22);
    _summaryDetailLabel.textColor = UIColor.secondaryLabelColor;
    _summaryDetailLabel.textAlignment = NSTextAlignmentRight;
    [_summaryDetailLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_summaryDetailLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:@[_summaryLabel, _summaryDetailLabel]];
    summary.alignment = UIStackViewAlignmentLastBaseline;
    summary.spacing = 8;
    summary.layoutMarginsRelativeArrangement = YES;
    summary.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 20, 0, 20);

    _header = [[UIStackView alloc] initWithArrangedSubviews:@[fieldWrap, progress, chips, options, summary]];
    _header.axis = UILayoutConstraintAxisVertical;
    _header.spacing = 10;
    [_header setCustomSpacing:14 afterView:progress];
    [_header setCustomSpacing:4 afterView:chips];
    [_header setCustomSpacing:14 afterView:options];
    _header.layoutMarginsRelativeArrangement = YES;
    _header.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 0, 8, 0);
    _header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 260);
    self.tableView.tableHeaderView = _header;

    [self refreshFilterMenus];
    [self updateScanProgressAnimated:NO];
    [self updateSummary];
}

- (UIButton *)chipWithTitle:(NSString *)title category:(WQMFileCategory)category
{
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.title = title;
    if (category != WQMFileCategoryAll) config.image = WQMSearchDotImage(WQMSearchCategoryColor(category));
    config.imagePadding = 6;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.contentInsets = NSDirectionalEdgeInsetsMake(8, category == WQMFileCategoryAll ? 14 : 10, 8, 13);
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 24);
        return attributes;
    };
    UIButton *chip = [UIButton buttonWithConfiguration:config primaryAction:nil];
    chip.tag = (NSInteger)category;
    chip.accessibilityIdentifier = [NSString stringWithFormat:@"global-search.category.%ld", (long)category];
    [chip.heightAnchor constraintGreaterThanOrEqualToConstant:36].active = YES;
    [chip addTarget:self action:@selector(chipTapped:) forControlEvents:UIControlEventTouchUpInside];
    [chip addTarget:self action:@selector(chipDown:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [chip addTarget:self action:@selector(chipUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    return chip;
}

- (UIButton *)textMenuButtonWithIdentifier:(NSString *)identifier
{
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.contentInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 0);
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    button.showsMenuAsPrimaryAction = YES;
    button.accessibilityIdentifier = identifier;
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

/// "大小 不限 ▾": the name quiet, the value in bold.
- (void)setLabel:(NSString *)label value:(NSString *)value forMenuButton:(UIButton *)button
{
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
        initWithString:[label stringByAppendingString:@" "]
            attributes:@{NSFontAttributeName: WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 22),
                         NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:value attributes:@{
        NSFontAttributeName: WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 22),
        NSForegroundColorAttributeName: UIColor.labelColor}]];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:@" ▾" attributes:@{
        NSFontAttributeName: WQMScaledFont(10, UIFontWeightRegular, UIFontTextStyleCaption2, 18),
        NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    UIButtonConfiguration *config = button.configuration;
    config.attributedTitle = text;
    button.configuration = config;
    button.accessibilityLabel = label;
    button.accessibilityValue = value;
}

- (void)updateChipsAnimated:(BOOL)animated
{
    for (UIButton *chip in _categoryChips) {
        BOOL on = (WQMFileCategory)chip.tag == _category;
        UIButtonConfiguration *config = chip.configuration;
        UIColor *background = on ? UIColor.labelColor : WQMSoftFillColor();
        UIColor *foreground = on ? UIColor.systemBackgroundColor : UIColor.labelColor;
        if ([config.background.backgroundColor isEqual:background] && [config.baseForegroundColor isEqual:foreground]) continue;
        config.background.backgroundColor = background;
        config.baseForegroundColor = foreground;
        void (^apply)(void) = ^{ chip.configuration = config; };
        if (animated && !WQMTheme.shouldReduceMotion && chip.window) {
            [UIView transitionWithView:chip duration:0.25 options:UIViewAnimationOptionTransitionCrossDissolve
                            animations:apply completion:nil];
        } else {
            apply();
        }
        chip.accessibilityTraits = on ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
    }
}

- (void)chipDown:(UIButton *)chip { WQMSearchPress(chip, YES, 0.94); }
- (void)chipUp:(UIButton *)chip { WQMSearchPress(chip, NO, 0.94); }

- (void)chipTapped:(UIButton *)chip
{
    WQMFileCategory category = (WQMFileCategory)chip.tag;
    if (category == _category) return;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    _category = category;
    [self refreshFilterMenus];
    [self reapplyFilter];
}

#pragma mark Search field

- (void)queryChanged
{
    _query = [_searchField.text copy];
    [self reapplyFilter];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [textField resignFirstResponder];
    return YES;
}

- (void)fieldFocused { [self setFieldFocused:YES]; }
- (void)fieldBlurred { [self setFieldFocused:NO]; }

/// Focused, the field turns white with a dark ring; idle, it is a soft grey capsule.
- (void)setFieldFocused:(BOOL)focused
{
    CALayer *layer = _searchField.layer;
    CGFloat width = focused ? 2 : 0;
    layer.borderColor = [UIColor.labelColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    UIColor *fill = focused ? UIColor.systemBackgroundColor : WQMSoftFillColor();
    if (WQMTheme.shouldReduceMotion || !_searchField.window) {
        layer.borderWidth = width;
        _searchField.backgroundColor = fill;
        return;
    }
    CABasicAnimation *ring = [CABasicAnimation animationWithKeyPath:@"borderWidth"];
    ring.fromValue = @(layer.presentationLayer ? layer.presentationLayer.borderWidth : layer.borderWidth);
    ring.toValue = @(width);
    ring.duration = 0.3;
    ring.timingFunction = WQMMotionEaseOutFunction();
    layer.borderWidth = width;
    [layer addAnimation:ring forKey:@"wqm.ring"];
    [UIView animateWithDuration:0.3 animations:^{ self->_searchField.backgroundColor = fill; }];
}

/// A ready-made search from the suggestions.
- (void)applySuggestion:(NSInteger)index
{
    switch (index) {
        case 0: _searchField.text = @".MOV"; break;
        case 1: _searchField.text = @"IMG"; break;
        case 2:
            _category = WQMFileCategoryVideo;
            _minimumBytes = 100ULL * 1024ULL * 1024ULL;
            break;
        case 3: _searchField.text = @".zip"; break;
        default: return;
    }
    _query = [_searchField.text copy];
    [self refreshFilterMenus];
    [self reapplyFilter];
}

#pragma mark Filters

- (void)refreshFilterMenus
{
    _sizeButton.menu = [self sizeMenu];
    _sortButton.menu = [self sortMenu];
    [self setLabel:WQML(@"GLOBAL_SEARCH_FILTER_SIZE", @"大小")
             value:(_minimumBytes ? [self sizeTitleForBytes:_minimumBytes] : WQML(@"GLOBAL_SEARCH_SIZE_ANY", @"不限"))
     forMenuButton:_sizeButton];
    NSArray<NSString *> *sortTitles = @[
        WQML(@"GLOBAL_SEARCH_SORT_PATH", @"路径"),
        WQML(@"LENS_SORT_SIZE", @"大小"),
        WQML(@"GLOBAL_SEARCH_SORT_NEWEST", @"最新"),
    ];
    [self setLabel:WQML(@"GLOBAL_SEARCH_FILTER_SORT", @"排序") value:sortTitles[(NSUInteger)_sortOrder]
     forMenuButton:_sortButton];
    [self updateChipsAnimated:YES];
}

- (NSString *)sizeTitleForBytes:(unsigned long long)bytes
{
    return [NSString stringWithFormat:@"≥ %@", WQMFormatBytes(bytes)];
}

- (UIMenu *)sizeMenu
{
    __weak typeof(self) weakSelf = self;
    NSArray<NSNumber *> *values = @[@0, @(1ULL * 1024ULL * 1024ULL), @(10ULL * 1024ULL * 1024ULL),
                                    @(100ULL * 1024ULL * 1024ULL)];
    NSMutableArray<UIAction *> *actions = [NSMutableArray new];
    for (NSNumber *value in values) {
        unsigned long long bytes = value.unsignedLongLongValue;
        NSString *title = bytes ? [self sizeTitleForBytes:bytes] : WQML(@"GLOBAL_SEARCH_SIZE_ANY", @"不限");
        UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(__unused UIAction *selected) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_minimumBytes = bytes;
            [self refreshFilterMenus];
            [self reapplyFilter];
        }];
        action.state = _minimumBytes == bytes ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    return [UIMenu menuWithTitle:WQML(@"GLOBAL_SEARCH_FILTER_SIZE", @"大小") children:actions];
}

- (UIMenu *)sortMenu
{
    __weak typeof(self) weakSelf = self;
    NSArray<NSString *> *titles = @[
        WQML(@"GLOBAL_SEARCH_SORT_PATH", @"路径"),
        WQML(@"LENS_SORT_SIZE", @"大小"),
        WQML(@"GLOBAL_SEARCH_SORT_NEWEST", @"最新"),
    ];
    NSMutableArray<UIAction *> *actions = [NSMutableArray new];
    for (NSUInteger index = 0; index < titles.count; index++) {
        WQMFileSortOrder order = (WQMFileSortOrder)index;
        UIAction *action = [UIAction actionWithTitle:titles[index] image:nil identifier:nil handler:^(__unused UIAction *selected) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_sortOrder = order;
            [self refreshFilterMenus];
            [self reapplyFilter];
        }];
        action.state = _sortOrder == order ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    return [UIMenu menuWithTitle:WQML(@"GLOBAL_SEARCH_FILTER_SORT", @"排序") children:actions];
}

- (BOOL)hasActiveQuery
{
    NSString *trimmed = [_query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return trimmed.length > 0 || _category != WQMFileCategoryAll || _minimumBytes > 0;
}

#pragma mark Scanning

- (void)refreshPulled
{
    [self loadFiles];
}

- (void)loadFiles
{
    if (_scanning) {
        [self.refreshControl endRefreshing];
        return;
    }
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"GLOBAL_SEARCH_SCANNING", @"正在扫描可访问的 App…")
        status:nil cancelHandler:^{ [cancellation cancel]; }]) {
        [self.refreshControl endRefreshing];
        _summaryLabel.text = WQML(@"GLOBAL_SEARCH_BUSY", @"另一个操作正在进行，请稍后再试。");
        _summaryDetailLabel.text = nil;
        [self.tableView reloadData];
        return;
    }
    _cancellation = cancellation;
    _scanning = YES;
    _cancelled = NO;
    _generation += 1;
    NSUInteger generation = _generation;
    [_allFiles removeAllObjects];
    [_arrivedPaths removeAllObjects];
    // Matches still being worked out belong to the previous scan.
    atomic_fetch_add(&_filterGeneration, 1);
    _visibleFiles = @[];
    _matchedTotal = 0;
    _matchedBytes = 0;
    _scannedApps = 0;
    _totalApps = _apps.count;
    [self updateScanProgressAnimated:NO];
    [self updateSummary];
    [self.tableView reloadData];
    NSArray<WQMAppModel *> *apps = [_apps copy];
    __weak typeof(self) weakSelf = self;
    // The person is on this page waiting for the list. Utility QoS throttles
    // the disk reads this walk is made of (docs/SCAN_INDEX_PLAN.md §9.7).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(perfScan);
        // Several apps at a time (WQMScanWidth); each app's files are shown as it finishes.
        NSObject *gate = [NSObject new];
        __block NSUInteger finished = 0;
        WQMRunConcurrently(apps.count, WQMScanWidth(), QOS_CLASS_USER_INITIATED,
                           ^BOOL { return cancellation.cancelled; }, ^(NSUInteger index) {
            WQMAppModel *app = apps[index];
            dispatch_async(dispatch_get_main_queue(), ^{
                [WQMLongOperationBanner.shared updateStatus:[NSString stringWithFormat:
                    WQML(@"GLOBAL_SEARCH_PROGRESS", @"正在扫描 %lu/%lu · %@"),
                    (unsigned long)(index + 1), (unsigned long)apps.count, app.displayName]];
            });
            if (app.bundleIdentifier.length && app.accessAvailable && app.identityKnown) {
                WQM_PERF_BEGIN(perfItem);
                // Shared with Large Files: an app unchanged since the last walk is not walked again.
                BOOL reused = NO;
                WQMFileCatalog *catalog = [WQMFileIndex.shared catalogForApp:app cancellation:cancellation reused:&reused];
                WQM_PERF_ITEM(perfItem, @"files.search", app.bundleIdentifier, @"%lu files%@%@",
                              (unsigned long)catalog.files.count, reused ? @", reused" : @"",
                              catalog && !catalog.complete ? [@", incomplete: " stringByAppendingString:catalog.incompleteReason ?: @"?"] : @"");
                (void)reused;
                NSArray<WQMAuditFile *> *files = nil;
                if (catalog) {
                    files = [WQMFileAudit filesFromCatalog:catalog appName:app.displayName
                                         bundleIdentifier:app.bundleIdentifier
                                            containerPath:app.containerPath includeCaches:NO];
                }
                if (files.count) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) self = weakSelf;
                        if (!self || generation != self->_generation) return;
                        [self->_allFiles addObjectsFromArray:files];
                        [self scheduleRefresh];
                    });
                }
            }
            // The line under the field moves on once this app is done, readable or not.
            NSUInteger done;
            @synchronized (gate) { done = ++finished; }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || generation != self->_generation) return;
                self->_scannedApps = MAX(self->_scannedApps, done);
                [self updateScanProgressAnimated:YES];
            });
        });
        WQM_PERF_FLUSH(perfScan, @"files.search", @"%lu apps%@, bulk fallback %lu/%lu", (unsigned long)apps.count,
                       cancellation.cancelled ? @", cancelled" : @"", WQBulkListFallbackCounts().used, WQBulkListFallbackCounts().succeeded);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self->_generation) return;
            [WQMLongOperationBanner.shared hide];
            [self.refreshControl endRefreshing];
            self->_scanning = NO;
            self->_cancelled = cancellation.cancelled;
            self->_cancellation = nil;
            [self updateScanProgressAnimated:YES];
            [self reapplyFilter];
        });
    });
}

/// The line under the field and the words under it: how far the scan is, and how many match.
- (void)updateScanProgressAnimated:(BOOL)animated
{
    double fraction = _totalApps ? MIN(1.0, (double)_scannedApps / (double)_totalApps) : (_scanning ? 0 : 1);
    if (!_scanning && !_cancelled) fraction = 1;
    _scanFillWidth.active = NO;
    _scanFillWidth = [_scanFill.widthAnchor constraintEqualToAnchor:_scanTrack.widthAnchor multiplier:MAX(fraction, 0.0001)];
    _scanFillWidth.active = YES;
    if (animated && !WQMTheme.shouldReduceMotion && _scanTrack.window) {
        [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:^{ [self->_scanTrack layoutIfNeeded]; } completion:nil];
    }

    if (_scanning) {
        _scanLabel.text = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_SCAN_STEP", @"正在扫描 %lu/%lu 个 App"),
                           (unsigned long)_scannedApps, (unsigned long)_totalApps];
    } else if (_cancelled) {
        _scanLabel.text = WQML(@"GLOBAL_SEARCH_CANCELLED", @"扫描已取消。");
    } else {
        NSNumberFormatter *formatter = [NSNumberFormatter new];
        formatter.numberStyle = NSNumberFormatterDecimalStyle;
        _scanLabel.text = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_SCAN_DONE", @"已扫描 %lu 个 App · %@ 个文件"),
                           (unsigned long)_totalApps, [formatter stringFromNumber:@(_allFiles.count)]];
    }
    _matchLabel.text = [self hasActiveQuery]
        ? [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_MATCH_COUNT", @"%lu 个匹配"), (unsigned long)_matchedTotal]
        : nil;
}

- (void)scheduleRefresh
{
    if (_refreshScheduled) return;
    _refreshScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_refreshScheduled = NO;
        // New files arrive faster than a large list can be matched. Starting
        // over on every batch would never let a result through: wait for the
        // one being worked out, then match once more with everything found since.
        if (self->_filtersInFlight) self->_refreshPending = YES;
        else [self reapplyFilter];
    });
}

/// Matches the files against the query, the type and the size, off the main
/// thread. The newest request wins: an older one is dropped, started or not.
- (void)reapplyFilter
{
    uint_fast64_t generation = atomic_fetch_add(&_filterGeneration, 1) + 1;
    if (![self hasActiveQuery]) {
        // Nothing is asked for, so there is nothing to match or sort.
        // A new search plays its rows in again.
        [_arrivedPaths removeAllObjects];
        [self showMatches:@[] total:0 bytes:0];
        return;
    }
    NSArray<WQMAuditFile *> *files = [_allFiles copy];
    NSString *query = [_query copy];
    WQMFileCategory category = _category;
    unsigned long long minimumBytes = _minimumBytes;
    WQMFileSortOrder sortOrder = _sortOrder;
    _filtersInFlight += 1;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_filterQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSArray<WQMAuditFile *> *visible = nil;
        NSUInteger total = 0;
        unsigned long long bytes = 0;
        // A newer request is already waiting: skip the work, not only the result.
        BOOL current = atomic_load(&self->_filterGeneration) == generation;
        if (current) {
            NSArray<WQMAuditFile *> *matched = [WQMFileAudit searchFiles:files query:query category:category
                minimumBytes:minimumBytes sort:sortOrder limit:0];
            total = matched.count;
            for (WQMAuditFile *file in matched) bytes += file.bytes;
            visible = matched.count > WQMGlobalSearchDisplayLimit
                ? [matched subarrayWithRange:NSMakeRange(0, WQMGlobalSearchDisplayLimit)] : matched;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_filtersInFlight -= 1;
            if (current && atomic_load(&self->_filterGeneration) == generation) {
                [self showMatches:visible total:total bytes:bytes];
            }
            if (!self->_filtersInFlight && self->_refreshPending) {
                self->_refreshPending = NO;
                [self reapplyFilter];
            }
        });
    });
}

- (void)showMatches:(NSArray<WQMAuditFile *> *)visible total:(NSUInteger)total bytes:(unsigned long long)bytes
{
    _matchedTotal = total;
    _matchedBytes = bytes;
    _visibleFiles = visible;
    [self updateScanProgressAnimated:NO];
    [self updateSummary];
    [self.tableView reloadData];
}

/// The heading above the results, in the words of the search's state.
- (void)updateSummary
{
    NSString *title;
    NSString *detail = nil;
    if (![self hasActiveQuery]) {
        title = WQML(@"GLOBAL_SEARCH_TRY", @"试试");
    } else if (_cancelled && !_matchedTotal) {
        title = WQML(@"GLOBAL_SEARCH_CANCELLED", @"扫描已取消。");
    } else if (!_matchedTotal) {
        title = _scanning ? WQML(@"GLOBAL_SEARCH_SCANNING", @"正在扫描可访问的 App…")
                          : WQML(@"GLOBAL_SEARCH_EMPTY", @"没有匹配的文件。");
    } else if (_matchedTotal > _visibleFiles.count) {
        title = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_LIMIT", @"显示前 %lu 个 · 共 %lu 个匹配"),
                 (unsigned long)_visibleFiles.count, (unsigned long)_matchedTotal];
        detail = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_TOTAL_BYTES", @"共 %@"), WQMFormatBytes(_matchedBytes)];
    } else {
        title = [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_FILE_COUNT", @"%lu 个文件"), (unsigned long)_matchedTotal];
        detail = _scanning ? WQML(@"GLOBAL_SEARCH_STILL_SCANNING", @"正在扫描…")
                           : [NSString stringWithFormat:WQML(@"GLOBAL_SEARCH_TOTAL_BYTES", @"共 %@"), WQMFormatBytes(_matchedBytes)];
    }
    if (![_summaryLabel.text isEqualToString:title]) {
        BOOL animated = _summaryLabel.window && _summaryLabel.text.length && !WQMTheme.shouldReduceMotion;
        UILabel *label = _summaryLabel;
        if (animated) WQMMotionSwapText(label, ^{ label.text = title; });
        else label.text = title;
    }
    _summaryDetailLabel.text = detail;
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX(1, (NSInteger)_visibleFiles.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!_visibleFiles.count) {
        if (![self hasActiveQuery]) {
            WQMSearchSuggestionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"global-search.suggest" forIndexPath:indexPath];
            __weak typeof(self) weakSelf = self;
            cell.pick = ^(NSInteger index) { [weakSelf applySuggestion:index]; };
            return cell;
        }
        WQMSearchEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"global-search.blank" forIndexPath:indexPath];
        if (_scanning) {
            [cell configureWithTitle:WQML(@"GLOBAL_SEARCH_SCANNING", @"正在扫描可访问的 App…")
                              detail:WQML(@"GLOBAL_SEARCH_SCANNING_SUB", @"匹配的文件会随着扫描实时出现。")];
        } else {
            [cell configureWithTitle:WQML(@"GLOBAL_SEARCH_EMPTY", @"没有匹配的文件。")
                              detail:WQML(@"GLOBAL_SEARCH_EMPTY_SUB", @"试试更短的关键字，或放宽类型与大小筛选。")];
        }
        return cell;
    }
    WQMSearchResultCell *cell = [tableView dequeueReusableCellWithIdentifier:@"global-search" forIndexPath:indexPath];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"global-search.file.%ld", (long)indexPath.row];
    [cell configureWithFile:_visibleFiles[(NSUInteger)indexPath.row] query:_query];
    return cell;
}

/// A match seen for the first time slides in from the right; rows already shown stay put.
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (![cell isKindOfClass:WQMSearchResultCell.class] || (NSUInteger)indexPath.row >= _visibleFiles.count) return;
    NSString *path = _visibleFiles[(NSUInteger)indexPath.row].absolutePath;
    if (!path.length || [_arrivedPaths containsObject:path]) return;
    [_arrivedPaths addObject:path];
    if (WQMTheme.shouldReduceMotion) return;
    // Rows that arrive together come in one after another.
    CFTimeInterval now = CACurrentMediaTime();
    NSTimeInterval delay = MAX(0, MIN(_lastArrival + 0.05 - now, 0.4));
    _lastArrival = now + delay;
    cell.contentView.alpha = 0;
    cell.contentView.transform = CGAffineTransformMakeTranslation(18, 0);
    UIView *content = cell.contentView;
    WQMMotionAnimate(0.45, delay, ^{
        content.alpha = 1;
        content.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!_visibleFiles.count) return;
    [self presentActionsForFile:_visibleFiles[(NSUInteger)indexPath.row] indexPath:indexPath];
}

- (void)presentActionsForFile:(WQMAuditFile *)file indexPath:(NSIndexPath *)indexPath
{
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:file.relativePath.lastPathComponent
                                                                  message:file.relativePath
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    WQMAppModel *app = _appsByBundle[file.bundleIdentifier];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"PREVIEW", @"预览") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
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
    if (app) {
        [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"FILE_OPEN_FOLDER", @"打开所在目录") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            WQMSpaceLensViewController *lens = [[WQMSpaceLensViewController alloc]
                initWithApp:app relativePath:file.relativePath.stringByDeletingLastPathComponent];
            [self.navigationController pushViewController:lens animated:YES];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tableView;
    sheet.popoverPresentationController.sourceRect = [self.tableView rectForRowAtIndexPath:indexPath];
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
