//
//  WQMMoveCopyDestinationViewController.m
//  WQManager
//

#import "WQMMoveCopyDestinationViewController.h"
#import "WQMAppCache.h"
#import "WQMAppIconView.h"
#import "WQMAppModel.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

/// What every page of one pick shares.
@interface WQMMoveCopyPick : NSObject
@property (nonatomic) WQMMoveCopyMode mode;
@property (nonatomic, strong) WQMAppModel *sourceApp;
@property (nonatomic, copy) WQMMoveCopyDestinationCheck check;
@property (nonatomic, copy, nullable) WQMMoveCopyDestinationCompletion completion;
@end

@implementation WQMMoveCopyPick
@end

@interface WQMMoveCopyAppCell : UITableViewCell
@property (nonatomic, strong, readonly) WQMAppIconView *iconView;
@property (nonatomic, strong, readonly) UILabel *nameLabel;
@property (nonatomic, strong, readonly) UILabel *detailLabel;
@end

@implementation WQMMoveCopyAppCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = WQMTheme.surfaceColor;
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        _iconView = [[WQMAppIconView alloc] initWithSide:36];
        _iconView.cornerRatio = 0.225;
        _iconView.borderWidth = 0.5;
        _iconView.borderColor = UIColor.separatorColor;
        _nameLabel = [UILabel new];
        _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.textColor = WQMTheme.textPrimaryColor;
        _detailLabel = [UILabel new];
        _detailLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = WQMTheme.textSecondaryColor;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 2;
        texts.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:texts];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [texts.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
            [texts.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [texts.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [texts.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:56],
        ]];
    }
    return self;
}

@end

@implementation WQMMoveCopyDestinationViewController {
    WQMMoveCopyPick *_pick;
    // App page: _app is nil. Folder page: the app and the folder below its container.
    WQMAppModel *_app;
    WQMMoveCopyEndpoint *_endpoint;
    NSString *_relative;
    NSArray<WQMAppModel *> *_apps;
    NSArray<WQMAppModel *> *_visibleApps;
    NSArray<NSString *> *_folders;
    BOOL _loaded;
    BOOL _unreadable;
    UISearchController *_search;
    UIBarButtonItem *_hereItem;
    UIBarButtonItem *_newFolderItem;
    UILabel *_hintLabel;
}

+ (NSString *)reasonForProblem:(WQMMoveCopyDestinationProblem)problem mode:(WQMMoveCopyMode)mode
{
    BOOL move = mode == WQMMoveCopyModeMove;
    switch (problem) {
        case WQMMoveCopyDestinationProblemNone: return nil;
        case WQMMoveCopyDestinationProblemContainerRoot:
            return WQML(@"MOVE_DEST_ROOT", @"请打开 Documents、Library 或 tmp 里的文件夹。容器最外层只放系统自己的文件夹。");
        case WQMMoveCopyDestinationProblemSystemData:
            return WQML(@"MOVE_DEST_SYSTEMDATA", @"SystemData 由系统管理，不能放入。");
        case WQMMoveCopyDestinationProblemSameFolder:
            return move ? WQML(@"MOVE_DEST_SAME", @"项目已经在这个文件夹里了。")
                        : WQML(@"COPY_DEST_SAME", @"不能复制到原来的文件夹，请选择别的文件夹。");
        case WQMMoveCopyDestinationProblemIntoItself:
            return move ? WQML(@"MOVE_DEST_INTO_ITSELF", @"不能把文件夹移动到它自己里面。")
                        : WQML(@"COPY_DEST_INTO_ITSELF", @"不能把文件夹复制到它自己里面。");
        case WQMMoveCopyDestinationProblemInvalid:
            return WQML(@"MOVE_DEST_INVALID", @"这个位置无法使用。");
    }
    return nil;
}

- (instancetype)initWithMode:(WQMMoveCopyMode)mode
                   sourceApp:(WQMAppModel *)sourceApp
                       check:(WQMMoveCopyDestinationCheck)check
                  completion:(WQMMoveCopyDestinationCompletion)completion
{
    WQMMoveCopyPick *pick = [WQMMoveCopyPick new];
    pick.mode = mode;
    pick.sourceApp = sourceApp;
    pick.check = check;
    pick.completion = completion;
    return [self initWithPick:pick app:nil endpoint:nil relative:nil];
}

- (instancetype)initWithPick:(WQMMoveCopyPick *)pick
                         app:(WQMAppModel *)app
                    endpoint:(WQMMoveCopyEndpoint *)endpoint
                    relative:(NSString *)relative
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _pick = pick;
        _app = app;
        _endpoint = endpoint;
        _relative = [relative copy] ?: @"";
        _apps = @[];
        _visibleApps = @[];
        _folders = @[];
    }
    return self;
}

- (BOOL)isAppPage { return _app == nil; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    BOOL move = _pick.mode == WQMMoveCopyModeMove;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    [self.tableView registerClass:WQMMoveCopyAppCell.class forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"folder"];
    UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithTitle:WQML(@"COMMON_CANCEL", @"取消")
                                                               style:UIBarButtonItemStylePlain
                                                              target:self action:@selector(cancelTapped)];
    cancel.accessibilityIdentifier = @"movecopy.cancel";
    self.navigationItem.rightBarButtonItem = cancel;

    if ([self isAppPage]) {
        self.title = move ? WQML(@"MOVE_PICK_TITLE", @"移动到") : WQML(@"COPY_PICK_TITLE", @"复制到");
        self.tableView.accessibilityIdentifier = @"movecopy.apps";
        _search = [[UISearchController alloc] initWithSearchResultsController:nil];
        _search.obscuresBackgroundDuringPresentation = NO;
        _search.searchBar.placeholder = WQML(@"BACKUP_PICKER_SEARCH", @"搜索 App");
        _search.searchResultsUpdater = (id<UISearchResultsUpdating>)self;
        self.navigationItem.searchController = _search;
        self.navigationItem.hidesSearchBarWhenScrolling = NO;
        [self loadApps];
        return;
    }

    self.title = _relative.length ? _relative.lastPathComponent : _endpoint.displayName;
    self.tableView.accessibilityIdentifier = @"movecopy.folders";
    // Prominent where iOS 26 has it; HD Manager also runs on earlier systems.
    UIBarButtonItemStyle hereStyle = UIBarButtonItemStylePlain;
    if (@available(iOS 26.0, *)) hereStyle = UIBarButtonItemStyleProminent;
    _hereItem = [[UIBarButtonItem alloc] initWithTitle:move ? WQML(@"MOVE_HERE", @"移动到这里") : WQML(@"COPY_HERE", @"复制到这里")
                                                 style:hereStyle
                                                target:self action:@selector(chooseHere)];
    _hereItem.accessibilityIdentifier = @"movecopy.here";
    _newFolderItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"folder.badge.plus"]
                                                      style:UIBarButtonItemStylePlain
                                                     target:self action:@selector(newFolderTapped)];
    _newFolderItem.accessibilityLabel = WQML(@"MOVE_NEW_FOLDER", @"新建文件夹");
    _newFolderItem.accessibilityIdentifier = @"movecopy.newFolder";
    UIBarButtonItem *space = [UIBarButtonItem flexibleSpaceItem];
    self.toolbarItems = @[_newFolderItem, space, _hereItem];

    _hintLabel = [UILabel new];
    _hintLabel.numberOfLines = 0;
    _hintLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _hintLabel.adjustsFontForContentSizeCategory = YES;
    _hintLabel.textColor = WQMTheme.textSecondaryColor;
    _hintLabel.accessibilityIdentifier = @"movecopy.hint";
    [self updateHere];
    [self loadFolders];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self.navigationController setToolbarHidden:[self isAppPage] animated:animated];
}

#pragma mark Apps

- (void)loadApps
{
    WQMAppModel *source = _pick.sourceApp;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<WQMAppModel *> *others = [NSMutableArray new];
        for (WQMAppModel *app in [WQMAppCache load].apps ?: @[]) {
            if (!app.accessAvailable || !app.identityKnown || !app.containerPath.length) continue;
            if ([app.bundleIdentifier isEqualToString:source.bundleIdentifier]) continue;
            (void)app.searchInitials;
            [others addObject:app];
        }
        [others sortUsingComparator:^NSComparisonResult(WQMAppModel *a, WQMAppModel *b) {
            return [a.displayName localizedStandardCompare:b.displayName];
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_apps = others;
            self->_loaded = YES;
            [self filterApps];
        });
    });
}

- (void)filterApps
{
    NSString *query = [_search.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!query.length) {
        _visibleApps = _apps;
    } else {
        NSMutableArray<WQMAppModel *> *matches = [NSMutableArray new];
        for (WQMAppModel *app in _apps) {
            if ([app.displayName rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [app.bundleIdentifier rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [app.searchInitials rangeOfString:query.lowercaseString].location != NSNotFound) {
                [matches addObject:app];
            }
        }
        _visibleApps = matches;
    }
    [self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
    [self filterApps];
}

- (void)openApp:(WQMAppModel *)app
{
    WQMMoveCopyEndpoint *endpoint = [WQMMoveCopyEndpoint endpointForApp:app];
    if (!endpoint) {
        [self showMessage:WQML(@"MOVE_APP_UNAVAILABLE", @"无法确认这个 App 的容器。请回到应用页刷新后重试。")];
        return;
    }
    WQMMoveCopyDestinationViewController *page = [[WQMMoveCopyDestinationViewController alloc]
        initWithPick:_pick app:app endpoint:endpoint relative:@""];
    [self.navigationController pushViewController:page animated:YES];
}

#pragma mark Folders

- (void)loadFolders
{
    WQMMoveCopyEndpoint *endpoint = _endpoint;
    NSString *relative = _relative;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSString *> *folders = [WQMMoveCopyService foldersInEndpoint:endpoint relative:relative];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_loaded = YES;
            self->_unreadable = folders == nil;
            self->_folders = folders ?: @[];
            [self updateHere];
            [self.tableView reloadData];
        });
    });
}

- (void)updateHere
{
    WQMMoveCopyDestinationProblem problem = _pick.check(_endpoint, _relative);
    _hereItem.enabled = problem == WQMMoveCopyDestinationProblemNone && !_unreadable;
    // No new folder at the container's top or in SystemData.
    BOOL topOrSystem = problem == WQMMoveCopyDestinationProblemContainerRoot ||
        problem == WQMMoveCopyDestinationProblemSystemData;
    _newFolderItem.enabled = !topOrSystem && !_unreadable;
    NSString *place = _relative.length ? [NSString stringWithFormat:@"%@ / %@", _endpoint.displayName, _relative]
                                       : _endpoint.displayName;
    NSString *reason = _unreadable ? WQML(@"MOVE_FOLDER_UNAVAILABLE", @"无法打开这个文件夹。请返回刷新后重试。")
                                   : [WQMMoveCopyDestinationViewController reasonForProblem:problem mode:_pick.mode];
    _hintLabel.text = reason.length ? [NSString stringWithFormat:@"%@\n%@", place, reason] : place;
}

- (void)openFolder:(NSString *)name
{
    NSString *relative = _relative.length ? [_relative stringByAppendingPathComponent:name] : name;
    WQMMoveCopyDestinationViewController *page = [[WQMMoveCopyDestinationViewController alloc]
        initWithPick:_pick app:_app endpoint:_endpoint relative:relative];
    [self.navigationController pushViewController:page animated:YES];
}

- (void)newFolderTapped
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"MOVE_NEW_FOLDER", @"新建文件夹")
                                                                    message:nil
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = WQML(@"MOVE_NEW_FOLDER_PLACEHOLDER", @"文件夹名称");
        field.text = WQML(@"MOVE_NEW_FOLDER_DEFAULT", @"新建文件夹");
        field.clearButtonMode = UITextFieldViewModeAlways;
        field.accessibilityIdentifier = @"movecopy.newFolder.name";
    }];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"COMMON_CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"MOVE_NEW_FOLDER_CREATE", @"新建")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        NSString *name = [weakAlert.textFields.firstObject.text
                          stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [weakSelf createFolderNamed:name ?: @""];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)createFolderNamed:(NSString *)name
{
    WQMMoveCopyEndpoint *endpoint = _endpoint;
    NSString *relative = _relative;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = nil;
        BOOL made = [WQMMoveCopyService createFolderNamed:name inEndpoint:endpoint relative:relative error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (!made) {
                [self showMessage:error ?: WQML(@"MOVE_FOLDER_UNAVAILABLE", @"无法打开这个文件夹。请返回刷新后重试。")];
                return;
            }
            [self loadFolders];
            [self openFolder:name];
        });
    });
}

#pragma mark Finishing

- (void)chooseHere
{
    [self finishWithApp:_app relative:_relative];
}

- (void)cancelTapped
{
    [self finishWithApp:nil relative:nil];
}

- (void)finishWithApp:(WQMAppModel *)app relative:(NSString *)relative
{
    WQMMoveCopyDestinationCompletion completion = _pick.completion;
    _pick.completion = nil;
    [self.navigationController dismissViewControllerAnimated:YES completion:^{
        if (completion) completion(app, relative);
    }];
}

- (void)showMessage:(NSString *)message
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return [self isAppPage] ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if ([self isAppPage]) return section == 0 ? 1 : (NSInteger)_visibleApps.count;
    return (NSInteger)_folders.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if ([self isAppPage]) {
        return section == 0 ? WQML(@"MOVE_PICK_THIS_APP", @"当前 App") : WQML(@"MOVE_PICK_OTHER_APPS", @"其他 App");
    }
    return WQML(@"MOVE_PICK_FOLDERS", @"文件夹");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if ([self isAppPage]) {
        if (section == 1 && _loaded && !_visibleApps.count) return WQML(@"MOVE_PICK_NO_APPS", @"没有其他可以放入的 App。");
        return section == 1 ? WQML(@"MOVE_PICK_APPS_FOOTER", @"只列出 {APP} 能确认容器的 App。共享容器和扩展容器不能作为目标。") : nil;
    }
    if (!_loaded) return nil;
    if (!_unreadable && !_folders.count) return WQML(@"MOVE_PICK_NO_FOLDERS", @"这里没有子文件夹。");
    return nil;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section
{
    if ([self isAppPage]) return nil;
    NSString *empty = [self tableView:tableView titleForFooterInSection:section];
    UIView *footer = [UIView new];
    UILabel *emptyLabel = [UILabel new];
    emptyLabel.text = empty;
    emptyLabel.font = _hintLabel.font;
    emptyLabel.textColor = WQMTheme.textSecondaryColor;
    emptyLabel.numberOfLines = 0;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:empty.length ? @[emptyLabel, _hintLabel] : @[_hintLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:footer.layoutMarginsGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:footer.layoutMarginsGuide.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:footer.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor constant:-8],
    ]];
    return footer;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ([self isAppPage]) {
        WQMMoveCopyAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
        WQMAppModel *app = indexPath.section == 0 ? _pick.sourceApp : _visibleApps[(NSUInteger)indexPath.row];
        NSString *name = app.displayName.length ? app.displayName : app.bundleIdentifier;
        cell.nameLabel.text = name;
        cell.detailLabel.text = app.bundleIdentifier;
        [cell.iconView showBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
        cell.accessibilityIdentifier = [@"movecopy.app." stringByAppendingString:app.bundleIdentifier ?: @""];
        cell.accessibilityLabel = name;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"folder" forIndexPath:indexPath];
    NSString *name = _folders[(NSUInteger)indexPath.row];
    UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
    content.text = name;
    content.image = [UIImage systemImageNamed:@"folder"];
    cell.contentConfiguration = content;
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.accessibilityIdentifier = [@"movecopy.folder." stringByAppendingString:name];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self isAppPage]) {
        if (indexPath.section == 0) [self openApp:_pick.sourceApp];
        else if ((NSUInteger)indexPath.row < _visibleApps.count) [self openApp:_visibleApps[(NSUInteger)indexPath.row]];
        return;
    }
    if ((NSUInteger)indexPath.row < _folders.count) [self openFolder:_folders[(NSUInteger)indexPath.row]];
}

@end
