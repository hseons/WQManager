//
//  WQMAppPickerViewController.m
//  WQManager
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

#import "WQMAppPickerViewController.h"
#import "WQMAppCache.h"
#import "WQMAppIconService.h"
#import "WQMAppModel.h"
#import "WQMAppScanner.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import "WQAccess.h"

@interface WQMAppPickerViewController () <UISearchBarDelegate>

@property (nonatomic, copy, nullable) void (^completion)(WQMAppModel *app);
@property (nonatomic, copy) NSArray<WQMAppModel *> *apps;
@property (nonatomic, copy) NSArray<WQMAppModel *> *visibleApps;
@property (nonatomic, copy) NSString *query;
@property (nonatomic, copy) NSString *scanStatus;
@property (nonatomic) BOOL loaded;
@property (nonatomic) BOOL scanning;
@property (nonatomic, strong, nullable) WQScanCancellation *scanCancellation;
@property (nonatomic, strong) UISearchBar *searchBar;

@end

@implementation WQMAppPickerViewController

- (instancetype)initWithCompletion:(void (^)(WQMAppModel * _Nullable))completion
{
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _completion = [completion copy];
        _apps = @[];
        _visibleApps = @[];
        _query = @"";
        _scanStatus = @"";
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    self.title = WQML(@"BACKUP_PICKER_TITLE", @"新建备份");
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.accessibilityIdentifier = @"backups.picker.table";
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:WQML(@"COMMON_CANCEL", @"取消")
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(cancelTapped)];

    UISearchBar *searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 56)];
    searchBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    searchBar.searchBarStyle = UISearchBarStyleMinimal;
    searchBar.placeholder = WQML(@"BACKUP_PICKER_SEARCH", @"搜索 App");
    searchBar.delegate = self;
    [searchBar sizeToFit];
    self.searchBar = searchBar;
    self.tableView.tableHeaderView = searchBar;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(iconDidResolve:)
                                                 name:WQMAppIconDidResolveNotification
                                               object:nil];

    [self loadCachedApps];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    // 用户下滑关闭 sheet 时不会走取消按钮，这里兜底停掉扫描，避免扫描器继续跑。
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) [self cancelScanning];
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_scanCancellation cancel];
}

#pragma mark - Data

- (void)loadCachedApps
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQMAppCacheSnapshot *snapshot = [WQMAppCache load];
        NSArray<WQMAppModel *> *apps = [WQMAppModel apps:snapshot.apps ?: @[]
                                             sortedByOrder:WQMAppSortOrderSizeDescending];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self.loaded = YES;
            self.apps = apps;
            [self rebuildVisibleApps];
            // 缓存为空才扫：扫描很重，已有索引时没必要再跑一遍。
            if (apps.count == 0) [self startScanningIfNeeded];
        });
    });
}

- (void)startScanningIfNeeded
{
    if (self.scanning) return;
    self.scanning = YES;
    self.scanStatus = WQML(@"BACKUP_PICKER_SCANNING_DETAIL", @"首次打开需要扫描设备上的 App，请稍候。");
    [self rebuildVisibleApps];

    WQScanCancellation *cancellation = [WQScanCancellation new];
    self.scanCancellation = cancellation;
    __weak typeof(self) weakSelf = self;
    WQMAppScanner *scanner = [WQMAppScanner new];
    [scanner scanWithCancellation:cancellation
                         progress:^(NSString *status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self.scanCancellation != cancellation) return;
            self.scanStatus = status ?: @"";
            [self rebuildVisibleApps];
        });
    } completion:^(WQMAppScanResult *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self.scanCancellation != cancellation) return;
            self.scanCancellation = nil;
            self.scanning = NO;
            if (!result.cancelled) {
                self.apps = [WQMAppModel apps:result.apps ?: @[] sortedByOrder:WQMAppSortOrderSizeDescending];
                [self rebuildVisibleApps];
            } else {
                [self rebuildVisibleApps];
            }
        });
        if (!result.cancelled && result.apps.count) {
            // 索引写盘放到后台：这里只关心下次打开能立刻出列表。
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                [WQMAppCache saveResult:result recordHistory:NO];
            });
        }
    }];
}

- (void)cancelScanning
{
    [self.scanCancellation cancel];
    self.scanCancellation = nil;
    self.scanning = NO;
}

- (void)rebuildVisibleApps
{
    NSString *query = [self.query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (query.length == 0) {
        self.visibleApps = self.apps;
    } else {
        NSMutableArray<WQMAppModel *> *matches = [NSMutableArray new];
        for (WQMAppModel *app in self.apps) {
            if ([app.displayName rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [app.bundleIdentifier rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [app.searchInitials rangeOfString:query.lowercaseString].location != NSNotFound) {
                [matches addObject:app];
            }
        }
        self.visibleApps = matches;
    }
    [self.tableView reloadData];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX(self.visibleApps.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row >= (NSInteger)self.visibleApps.count) return [self statusCellForTableView:tableView];

    static NSString *const identifier = @"WQMAppPickerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
        cell.backgroundColor = WQMTheme.surfaceColor;
        cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        cell.textLabel.textColor = WQMTheme.textPrimaryColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = WQMTheme.textSecondaryColor;
        cell.detailTextLabel.numberOfLines = 2;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }

    WQMAppModel *app = self.visibleApps[indexPath.row];
    cell.textLabel.text = app.displayName.length ? app.displayName : app.bundleIdentifier;
    NSString *size = app.sizeKnown ? app.formattedSize : WQML(@"APP_SIZE_UNKNOWN", @"大小未知");
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", size, app.bundleIdentifier ?: @""];
    cell.imageView.image = [WQMAppIconService iconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    cell.imageView.layer.cornerRadius = 9;
    cell.imageView.layer.cornerCurve = kCACornerCurveContinuous;
    cell.imageView.clipsToBounds = YES;
    cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"backups.picker.%ld", (long)indexPath.row];
    [WQMAppIconService requestIconForBundleIdentifier:app.bundleIdentifier displayName:app.displayName];
    return cell;
}

- (UITableViewCell *)statusCellForTableView:(UITableView *)tableView
{
    static NSString *const identifier = @"WQMAppPickerStatusCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = WQMTheme.surfaceColor;
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        cell.textLabel.textColor = WQMTheme.textPrimaryColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = WQMTheme.textSecondaryColor;
        cell.detailTextLabel.numberOfLines = 0;
    }
    cell.accessoryView = nil;
    cell.accessibilityIdentifier = @"backups.picker.status";

    if (self.scanning) {
        cell.textLabel.text = WQML(@"BACKUP_PICKER_SCANNING_TITLE", @"正在扫描 App…");
        cell.detailTextLabel.text = self.scanStatus.length ? self.scanStatus
            : WQML(@"BACKUP_PICKER_SCANNING_DETAIL", @"首次打开需要扫描设备上的 App，请稍候。");
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else if (self.query.length > 0 && self.apps.count > 0) {
        cell.textLabel.text = WQML(@"BACKUP_PICKER_NO_MATCH", @"没有符合搜索的 App");
        cell.detailTextLabel.text = WQML(@"BACKUP_PICKER_NO_MATCH_DETAIL", @"换个名称或 Bundle ID 试试。");
    } else {
        cell.textLabel.text = WQML(@"BACKUP_PICKER_EMPTY", @"没有找到可备份的 App");
        cell.detailTextLabel.text = WQML(@"BACKUP_PICKER_EMPTY_DETAIL", @"请确认设备已配对，并允许读取 App 数据。");
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)self.visibleApps.count) return;
    [self.searchBar resignFirstResponder];
    WQMAppModel *app = self.visibleApps[indexPath.row];
    [self finishWithApp:app];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return WQML(@"BACKUP_PICKER_HEADER", @"按占用从大到小排列");
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView
{
    [self.searchBar resignFirstResponder];
}

#pragma mark - Search

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText
{
    self.query = searchText ?: @"";
    [self rebuildVisibleApps];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar
{
    [searchBar resignFirstResponder];
}

#pragma mark - Actions

- (void)cancelTapped
{
    [self finishWithApp:nil];
}

- (void)finishWithApp:(WQMAppModel *)app
{
    [self cancelScanning];
    void (^completion)(WQMAppModel *) = self.completion;
    self.completion = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (completion) completion(app);
    }];
}

- (void)iconDidResolve:(NSNotification *)notification
{
    NSString *bundleIdentifier = notification.userInfo[WQMAppIconBundleIdentifierKey];
    if (bundleIdentifier.length == 0) return;
    [self.visibleApps enumerateObjectsUsingBlock:^(WQMAppModel *app, NSUInteger index, BOOL *stop) {
        if (![app.bundleIdentifier isEqualToString:bundleIdentifier]) return;
        NSIndexPath *indexPath = [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
        if (indexPath.row < [self.tableView numberOfRowsInSection:0]) {
            [self.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        }
        *stop = YES;
    }];
}

@end
