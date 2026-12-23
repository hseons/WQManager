#import "WQMBackupFileRecoveryViewController.h"
#import "WQMBackupFileRecovery.h"
#import "WQMBackupStore.h"
#import "WQMFilePreviewViewController.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMOperationStore.h"
#import "WQMTheme.h"
#import "WQMWiFiShareViewController.h"

typedef NS_ENUM(NSInteger, WQMRecoveryFileAction) {
    WQMRecoveryFileActionPreview,
    WQMRecoveryFileActionExport,
    WQMRecoveryFileActionWiFi,
};

@interface WQMBackupFileRecoveryViewController () <UISearchResultsUpdating, UIDocumentPickerDelegate>
@end

@implementation WQMBackupFileRecoveryViewController {
    NSArray<WQMBackupFileVersion *> *_versions;
    NSArray<NSArray<WQMBackupFileVersion *> *> *_groups;
    WQMBackupFileRecovery *_index;
    WQMFileCatalogCancellation *_indexCancellation;
    WQMFileCatalogCancellation *_copyCancellation;
    UISearchController *_search;
    WQMFileCategory _category;
    NSUInteger _queryGeneration;
    dispatch_queue_t _worker;
    NSDateFormatter *_dateFormatter;
    BOOL _hasMore;
    NSURL *_previewFile;
    WQMBackupFileVersion *_previewVersion;
    NSURL *_exportFile;
    WQMBackupFileVersion *_exportVersion;
    NSString *_initialQuery;
    WQMBackupRecord *_onlyBackup;
    /// This page asked for the verification encrypted backups need: it ends it when leaving.
    BOOL _ownsVerification;
}

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (instancetype)initWithQuery:(NSString *)query
{
    self = [self init];
    if (self) _initialQuery = [query copy];
    return self;
}

- (instancetype)initWithBackup:(WQMBackupRecord *)backup
{
    self = [self init];
    if (self) _onlyBackup = backup;
    return self;
}

- (instancetype)initWithVersions:(NSArray<WQMBackupFileVersion *> *)versions
{
    self = [self init];
    if (self) _versions = versions;
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = _versions ? _versions.firstObject.entry.relativePath.lastPathComponent
                           : WQML(@"BACKUP_RECOVERY_TITLE", @"找回文件");
    self.navigationItem.largeTitleDisplayMode = _versions ? UINavigationItemLargeTitleDisplayModeNever
                                                         : UINavigationItemLargeTitleDisplayModeAlways;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.accessibilityIdentifier = _versions ? @"backup.recovery.versions" : @"backup.recovery.files";
    _worker = dispatch_queue_create("mumu.wqmanager.backup.file-recovery", DISPATCH_QUEUE_SERIAL);
    if (_versions) {
        _dateFormatter = [NSDateFormatter new];
        _dateFormatter.locale = [WQMLanguageManager sharedManager].locale;
        _dateFormatter.dateStyle = NSDateFormatterMediumStyle;
        _dateFormatter.timeStyle = NSDateFormatterShortStyle;
        return;
    }
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.searchResultsUpdater = self;
    _search.searchBar.placeholder = WQML(@"BACKUP_RECOVERY_SEARCH", @"搜索文件名、路径或 App");
    _search.searchBar.searchTextField.accessibilityIdentifier = @"backup.recovery.search";
    _search.searchBar.text = _initialQuery;
    self.navigationItem.searchController = _search;
    self.navigationItem.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementStacked;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    [self updateFilterMenu];
    [self loadIndex];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if (self.isMovingFromParentViewController && _ownsVerification) {
        _ownsVerification = NO;
        [WQMKeyAuthenticator endOperation];
    }
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [WQMBackupFileRecovery removeStagedFile:_previewFile];
    _previewFile = nil;
    _previewVersion = nil;
}

- (void)dealloc
{
    [_indexCancellation cancel];
    [_copyCancellation cancel];
    [WQMBackupFileRecovery removeStagedFile:_previewFile];
    if (_exportFile != _previewFile) [WQMBackupFileRecovery removeStagedFile:_exportFile];
}

- (void)loadIndex
{
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    _indexCancellation = cancellation;
    WQMBackupRecord *onlyBackup = _onlyBackup;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_worker, ^{
        NSArray<WQMBackupRecord *> *backups = onlyBackup ? @[onlyBackup] : [WQMBackupStore allBackups];
        BOOL encrypted = NO;
        for (WQMBackupRecord *backup in backups) encrypted = encrypted || backup.encrypted;
        if (encrypted && WQMKeyStore.verificationEnabled) {
            // Encrypted backups are read with the key: the owner verifies once for this page.
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || cancellation.cancelled) return;
                if (WQMKeyAuthenticator.operationActive) { [self indexBackups:backups includeEncrypted:YES cancellation:cancellation]; return; }
                [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_BROWSE", @"查看加密的备份")
                                                   completion:^(BOOL allowed, __unused NSError *error) {
                    __strong typeof(weakSelf) self = weakSelf;
                    if (!self) { if (allowed) [WQMKeyAuthenticator endOperation]; return; }
                    self->_ownsVerification = allowed;
                    [self indexBackups:backups includeEncrypted:allowed cancellation:cancellation];
                }];
            });
            return;
        }
        WQMBackupFileRecovery *index = [WQMBackupFileRecovery indexBackups:backups cancellation:cancellation];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || cancellation.cancelled) return;
            self->_index = index;
            [self applyQuery];
        });
    });
}

/// Without the verification, encrypted backups are left out of the index.
- (void)indexBackups:(NSArray<WQMBackupRecord *> *)backups includeEncrypted:(BOOL)includeEncrypted
        cancellation:(WQMFileCatalogCancellation *)cancellation
{
    NSArray<WQMBackupRecord *> *chosen = includeEncrypted ? backups
        : [backups filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"encrypted == NO"]];
    __weak typeof(self) weakSelf = self;
    dispatch_async(_worker, ^{
        WQMBackupFileRecovery *index = [WQMBackupFileRecovery indexBackups:chosen cancellation:cancellation];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || cancellation.cancelled) return;
            self->_index = index;
            [self applyQuery];
        });
    });
}

- (void)updateFilterMenu
{
    NSArray *titles = @[WQML(@"EXPORT_CATEGORY_ALL", @"全部"), WQML(@"EXPORT_CATEGORY_IMAGE", @"图片"),
        WQML(@"EXPORT_CATEGORY_VIDEO", @"视频"), WQML(@"EXPORT_CATEGORY_AUDIO", @"音频"),
        WQML(@"EXPORT_CATEGORY_DOCUMENT", @"文档"), WQML(@"EXPORT_CATEGORY_ARCHIVE", @"压缩包"),
        WQML(@"BACKUP_RECOVERY_OTHER", @"其他")];
    NSMutableArray<UIAction *> *actions = [NSMutableArray new];
    __weak typeof(self) weakSelf = self;
    [titles enumerateObjectsUsingBlock:^(NSString *title, NSUInteger index, BOOL *stop) {
        UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(__unused UIAction *item) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_category = (WQMFileCategory)index;
            [self updateFilterMenu];
            [self applyQuery];
        }];
        action.state = index == (NSUInteger)self->_category ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }];
    NSString *symbol = _category == WQMFileCategoryAll ? @"line.3.horizontal.decrease.circle" : @"line.3.horizontal.decrease.circle.fill";
    UIBarButtonItem *filter = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:symbol]
                                                               menu:[UIMenu menuWithChildren:actions]];
    filter.accessibilityLabel = WQML(@"FILE_FILTER", @"筛选");
    filter.accessibilityValue = titles[(NSUInteger)_category];
    filter.accessibilityIdentifier = @"backup.recovery.filter";
    self.navigationItem.rightBarButtonItem = filter;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController
{
    [self applyQuery];
}

- (void)applyQuery
{
    WQMBackupFileRecovery *index = _index;
    if (!index) return;
    NSUInteger generation = ++_queryGeneration;
    NSString *query = [_search.searchBar.text copy] ?: @"";
    WQMFileCategory category = _category;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || generation != self->_queryGeneration) return;
        dispatch_async(self->_worker, ^{
            BOOL hasMore = NO;
            NSArray *groups = [index groupsMatchingQuery:query category:category limit:300 hasMore:&hasMore];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self || generation != self->_queryGeneration) return;
                self->_groups = groups;
                self->_hasMore = hasMore;
                [self.tableView reloadData];
            });
        });
    });
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (_versions) return WQML(@"BACKUP_RECOVERY_VERSIONS", @"备份版本");
    if (!_groups.count) return nil;
    if (_hasMore) return WQML(@"BACKUP_RECOVERY_RESULTS_CAPPED", @"文件 · 300+");
    return [NSString localizedStringWithFormat:WQML(@"BACKUP_RECOVERY_RESULTS", @"找到 %lu 个文件"),
            (unsigned long)_groups.count];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (_versions) {
        WQMBackupFileVersion *latest = _versions.firstObject;
        return [NSString stringWithFormat:@"%@\n%@", latest.backup.displayName, latest.entry.relativePath];
    }
    if (_index.partial && _hasMore) {
        return [NSString stringWithFormat:@"%@\n%@", WQML(@"BACKUP_RECOVERY_PARTIAL", @"部分备份无法读取或超出索引上限。"),
                WQML(@"BACKUP_RECOVERY_MORE", @"只显示前 300 个结果，可用搜索或筛选缩小范围。")];
    }
    if (_index.partial) return WQML(@"BACKUP_RECOVERY_PARTIAL", @"部分备份无法读取或超出索引上限。");
    if (_hasMore) return WQML(@"BACKUP_RECOVERY_MORE", @"只显示前 300 个结果，可用搜索或筛选缩小范围。");
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return _versions ? _versions.count : MAX((NSUInteger)1, _groups.count);
}

static NSString *WQMRecoverySymbol(NSString *path)
{
    switch ([WQMFileAudit categoryForPath:path]) {
        case WQMFileCategoryImage: return @"photo";
        case WQMFileCategoryVideo: return @"film";
        case WQMFileCategoryAudio: return @"waveform";
        case WQMFileCategoryArchive: return @"archivebox";
        default: return @"doc";
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"file"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"file"];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.color = WQMTheme.textPrimaryColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.imageProperties.tintColor = WQMTheme.highlightColor;
    content.imageProperties.reservedLayoutSize = CGSizeMake(26, 26);
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (_versions) {
        WQMBackupFileVersion *version = _versions[indexPath.row];
        content.image = [UIImage systemImageNamed:@"clock"];
        content.text = [_dateFormatter stringFromDate:version.backup.createdAt];
        content.secondaryText = [NSString stringWithFormat:@"%@ · %@", version.backup.scopeName, WQMFormatBytes(version.entry.bytes)];
        cell.accessibilityIdentifier = [NSString stringWithFormat:@"backup.recovery.version.%ld", (long)indexPath.row];
    } else if (_groups.count) {
        NSArray<WQMBackupFileVersion *> *group = _groups[indexPath.row];
        WQMBackupFileVersion *latest = group.firstObject;
        NSString *path = latest.entry.relativePath;
        content.image = [UIImage systemImageNamed:WQMRecoverySymbol(path)];
        content.text = path.lastPathComponent;
        NSString *count = [NSString localizedStringWithFormat:WQML(@"BACKUP_RECOVERY_VERSION_COUNT", @"%lu 份备份"),
                           (unsigned long)group.count];
        content.secondaryText = [NSString stringWithFormat:@"%@ · %@\n%@", latest.backup.displayName, count, path.stringByDeletingLastPathComponent];
        cell.accessibilityIdentifier = [NSString stringWithFormat:@"backup.recovery.file.%ld", (long)indexPath.row];
    } else {
        cell.accessibilityIdentifier = @"backup.recovery.status";
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        content.image = [UIImage systemImageNamed:_groups ? @"magnifyingglass" : @"clock"];
        if (!_groups) content.text = WQML(@"BACKUP_RECOVERY_LOADING", @"正在读取备份文件列表…");
        else if (!_index.backupCount) content.text = WQML(@"BACKUP_RECOVERY_NO_BACKUPS", @"还没有可以搜索的备份");
        else content.text = WQML(@"BACKUP_RECOVERY_NO_RESULTS", @"没有匹配的文件");
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_versions) {
        [self showActionsForVersion:_versions[indexPath.row] fromCell:[tableView cellForRowAtIndexPath:indexPath]];
    } else if (indexPath.row < (NSInteger)_groups.count) {
        WQMBackupFileRecoveryViewController *detail =
            [[WQMBackupFileRecoveryViewController alloc] initWithVersions:_groups[indexPath.row]];
        [self.navigationController pushViewController:detail animated:YES];
    }
}

- (void)showActionsForVersion:(WQMBackupFileVersion *)version fromCell:(UITableViewCell *)cell
{
    if (_copyCancellation || _exportFile) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:version.entry.relativePath.lastPathComponent
        message:[_dateFormatter stringFromDate:version.backup.createdAt]
        preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"PREVIEW", @"预览") style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) { [self prepareVersion:version action:WQMRecoveryFileActionPreview]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"BACKUP_RECOVERY_SAVE", @"存到文件") style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) { [self prepareVersion:version action:WQMRecoveryFileActionExport]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"WIFI_SHARE", @"Wi‑Fi 分享") style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) { [self prepareVersion:version action:WQMRecoveryFileActionWiFi]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell ?: self.view;
    sheet.popoverPresentationController.sourceRect = sheet.popoverPresentationController.sourceView.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)prepareVersion:(WQMBackupFileVersion *)version action:(WQMRecoveryFileAction)action
{
    if (_copyCancellation || _exportFile) return;
    WQMFileCatalogCancellation *cancellation = [WQMFileCatalogCancellation new];
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BACKUP_RECOVERY_PREPARING", @"正在准备文件…")
        status:nil cancelHandler:^{ [cancellation cancel]; }]) return;
    _copyCancellation = cancellation;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_worker, ^{
        NSURL *file = [WQMBackupFileRecovery stageVersion:version cancellation:cancellation];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || cancellation.cancelled || self.navigationController.topViewController != self ||
                !self.viewIfLoaded.window) {
                if (self) self->_copyCancellation = nil;
                [WQMBackupFileRecovery removeStagedFile:file];
                return;
            }
            self->_copyCancellation = nil;
            if (!file) {
                [self showMessage:WQML(@"BACKUP_RECOVERY_UNAVAILABLE", @"文件已变化、无法读取或可用空间不足。")];
                return;
            }
            if (action == WQMRecoveryFileActionExport) {
                [self presentExportForFile:file version:version from:self];
            } else if (action == WQMRecoveryFileActionWiFi) {
                if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
                    [WQMBackupFileRecovery removeStagedFile:file];
                    return;
                }
                [self.navigationController pushViewController:[[WQMWiFiShareViewController alloc] initWithStagedFile:file] animated:YES];
            } else {
                self->_previewFile = file;
                self->_previewVersion = version;
                WQMFilePreviewViewController *preview = [[WQMFilePreviewViewController alloc] initWithFilePath:file.path name:file.lastPathComponent];
                [preview loadViewIfNeeded];
                UIBarButtonItem *save = [[UIBarButtonItem alloc] initWithTitle:WQML(@"BACKUP_RECOVERY_SAVE", @"存到文件")
                    style:UIBarButtonItemStylePlain target:self action:@selector(savePreview)];
                save.accessibilityIdentifier = @"backup.recovery.save-preview";
                preview.navigationItem.rightBarButtonItem = save;
                [self.navigationController pushViewController:preview animated:YES];
            }
        });
    });
}

- (void)savePreview
{
    UIViewController *preview = self.navigationController.topViewController;
    if (!_previewFile || !_previewVersion || !preview || preview == self || _exportFile) return;
    [self presentExportForFile:_previewFile version:_previewVersion from:preview];
}

- (void)presentExportForFile:(NSURL *)file version:(WQMBackupFileVersion *)version from:(UIViewController *)presenter
{
    _exportFile = file;
    _exportVersion = version;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[file] asCopy:YES];
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (documents.length && [NSFileManager.defaultManager createDirectoryAtPath:documents
                                                    withIntermediateDirectories:YES
                                                                     attributes:nil
                                                                          error:NULL]) {
        picker.directoryURL = [NSURL fileURLWithPath:documents isDirectory:YES];
    }
    picker.delegate = self;
    [presenter presentViewController:picker animated:YES completion:nil];
}

- (void)clearExport
{
    if (_exportFile != _previewFile) [WQMBackupFileRecovery removeStagedFile:_exportFile];
    _exportFile = nil;
    _exportVersion = nil;
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    WQMBackupFileVersion *version = _exportVersion;
    if (urls.count && version) {
        WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindExport
            appName:version.backup.displayName bundleIdentifier:version.backup.bundleIdentifier];
        record.scope = WQML(@"BACKUP_RECOVERY_TITLE", @"找回文件");
        record.status = WQMOperationStatusSuccess;
        record.bytes = version.entry.bytes;
        record.finishedAt = NSDate.date;
        [WQMOperationStore updateRecord:record];
    }
    [self clearExport];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller
{
    [self clearExport];
}

- (void)showMessage:(NSString *)message
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:self.title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end
