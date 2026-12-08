//
//  WQMContainerBrowserViewController.m
//  WQManager
//

#import "WQMContainerBrowserViewController.h"
#import "WQMAppClosedPrompt.h"
#import "WQMFilePreviewViewController.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMOperationStore.h"
#import "WQMSafetyPolicy.h"
#import "WQMTheme.h"
#import "WQMTrashStore.h"
#import "WQMSafeTrashMover.h"
#import "WQAccess.h"

@interface WQMContainerBrowserViewController ()
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *entries;
@property (nonatomic, copy, nullable) NSString *loadError;
@property (nonatomic) BOOL exporting;
@property (nonatomic) BOOL loaded;
@property (nonatomic, copy, nullable) NSString *stagedRoot;
@end

@interface WQMContainerBrowserViewController ()
@property (nonatomic, strong) WQMConfirmationGate *gate;
@end

@implementation WQMContainerBrowserViewController

- (instancetype)initWithRootPath:(NSString *)path title:(NSString *)title
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _path = [path copy];
        _entries = @[];
        self.title = title.length ? title : path.lastPathComponent;
        // One grant per container is enough for every level below it; the kernel
        // token is process-wide, so browsing deeper does not need another.
        wq_grant(path);
    }
    return self;
}

- (void)dealloc
{
    wq_drop_grant(_path);
    [self removeStagedRoot];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.view.tintColor = WQMTheme.accentColor;
    self.tableView.accessibilityIdentifier = @"container.browser.table";
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    self.tableView.allowsMultipleSelectionDuringEditing = YES;
    _gate = [WQMConfirmationGate new];
    [self updateNavigationItems];
    [self load];
}

#pragma mark - Loading

- (void)load
{
    NSString *path = self.path;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = nil;
        NSArray<NSString *> *names = wq_list(path, &error);
        NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray array];
        for (NSString *name in names) {
            NSString *child = [path stringByAppendingPathComponent:name];
            struct stat st;
            if (!wq_stat(child, &st)) continue;
            [rows addObject:@{@"name": name, @"path": child,
                              @"dir": @(S_ISDIR(st.st_mode)),
                              @"bytes": @((unsigned long long)st.st_size)}];
        }
        [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            BOOL aDir = [a[@"dir"] boolValue], bDir = [b[@"dir"] boolValue];
            if (aDir != bDir) return aDir ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedStandardCompare:b[@"name"]];
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self.path isEqualToString:path]) return;
            self.entries = rows;
            self.loaded = YES;
            self.loadError = names ? nil : (error ?: WQML(@"BROWSER_UNREADABLE_DEFAULT", @"无法读取这个文件夹"));
            [self.tableView reloadData];
        });
    });
}

#pragma mark - Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return self.entries.count ?: 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    static NSString *identifier = @"browser";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
        cell.backgroundColor = WQMTheme.surfaceColor;
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    }
    if (!self.entries.count && !self.loaded) {
        cell.textLabel.text = WQML(@"BROWSER_LOADING", @"正在读取…");
        cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        cell.textLabel.textColor = WQMTheme.textSecondaryColor;
        cell.detailTextLabel.text = WQML(@"BROWSER_LOADING_DETAIL", @"大容器可能要等一会儿，读取在后台进行。");
        cell.detailTextLabel.numberOfLines = 0;
        cell.detailTextLabel.textColor = WQMTheme.textSecondaryColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessibilityIdentifier = @"container.browser.loading";
        return cell;
    }
    if (!self.entries.count) {
        cell.textLabel.text = self.loadError ? WQML(@"BROWSER_UNREADABLE", @"无法读取")
                                             : WQML(@"BROWSER_EMPTY", @"空目录");
        cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        cell.textLabel.textColor = WQMTheme.textSecondaryColor;
        cell.detailTextLabel.text = self.loadError.length ? self.loadError
            : WQML(@"BROWSER_EMPTY_DETAIL", @"这个容器里没有可见的项目。");
        cell.detailTextLabel.textColor = WQMTheme.textSecondaryColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessibilityIdentifier = @"container.browser.empty";
        return cell;
    }
    NSDictionary<NSString *, id> *row = self.entries[(NSUInteger)indexPath.row];
    BOOL isDirectory = [row[@"dir"] boolValue];
    cell.textLabel.text = row[@"name"];
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.textColor = WQMTheme.textPrimaryColor;
    cell.detailTextLabel.text = isDirectory
        ? WQML(@"BROWSER_FOLDER", @"文件夹")
        : WQMFormatBytes([row[@"bytes"] unsignedLongLongValue]);
    cell.detailTextLabel.textColor = WQMTheme.textSecondaryColor;
    // The loading and empty placeholders above turn selection off and let the
    // subtitle wrap; cells are reused, so a data row must put both back or the
    // first rows keep the placeholder look and never show the edit-mode check.
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.detailTextLabel.numberOfLines = 1;
    cell.accessoryType = isDirectory ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"container.browser.row.%ld", (long)indexPath.row];

    return cell;
}

- (NSDictionary<NSString *, id> * _Nullable)rowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= self.entries.count) return nil;
    return self.entries[(NSUInteger)indexPath.row];
}

/// Row actions live in a context menu so a long press never conflicts with the
/// selection mode used for exporting.
- (UIMenu *)menuForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSDictionary<NSString *, id> *row = [self rowAtIndexPath:indexPath];
    if (!row) return nil;
    BOOL isDirectory = [row[@"dir"] boolValue];
    NSString *path = row[@"path"];
    NSString *name = row[@"name"];
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    if (!isDirectory) {
        [actions addObject:[UIAction actionWithTitle:WQML(@"CONTAINERS_PREVIEW", @"预览")
                                               image:[UIImage systemImageNamed:@"eye"]
                                          identifier:nil handler:^(__unused UIAction *action) {
            [weakSelf previewFile:path name:name];
        }]];
    }
    // Long press is the fast path: deleting one item must not require entering
    // selection mode first. The same confirm-plus-recycle-bin flow runs as for a
    // batch, so there is exactly one code path for both entry points.
    if (self.cleanupAllowed) {
        UIAction *trash = [UIAction actionWithTitle:WQML(@"BROWSER_MOVE_TO_TRASH", @"移到回收站")
                                              image:[UIImage systemImageNamed:@"trash"]
                                         identifier:nil handler:^(__unused UIAction *action) {
            [weakSelf confirmMoveToTrashForRows:@[row]];
        }];
        trash.attributes = UIMenuElementAttributesDestructive;
        [actions addObject:trash];
    }
    [actions addObject:[UIAction actionWithTitle:isDirectory ? WQML(@"BROWSER_EXPORT_FOLDER", @"导出此文件夹")
                                                                      : WQML(@"BROWSER_EXPORT_ITEM", @"导出")
                                           image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                      identifier:nil handler:^(__unused UIAction *action) {
        [weakSelf exportPaths:@[path] names:@[name.length ? name : @"item"]];
    }]];
    [actions addObject:[UIAction actionWithTitle:WQML(@"CONTAINERS_COPY_PATH", @"复制路径")
                                           image:[UIImage systemImageNamed:@"doc.on.doc"]
                                      identifier:nil handler:^(__unused UIAction *action) {
        UIPasteboard.generalPasteboard.string = path;
    }]];
    return [UIMenu menuWithChildren:actions];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point
{
    if (tableView.isEditing || ![self rowAtIndexPath:indexPath]) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [self menuForRowAtIndexPath:indexPath];
    }];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (self.cleanupAllowed && self.foreignContainer) {
        [lines addObject:WQML(@"BROWSER_FOOTER_FOREIGN",
            @"这个容器属于别的 App：选中后同样能移到回收站，但对方 App 会立刻看不到这些文件。")];
    } else if (self.cleanupAllowed) {
        [lines addObject:WQML(@"BROWSER_FOOTER_CLEANUP",
            @"这个容器属于本 App：选中后可以移到回收站，随时能还原。回收站放在 WQManager 自己的 App Group 里。")];
    } else {
        [lines addObject:WQML(@"BROWSER_FOOTER_READONLY",
            @"只读浏览：不会写入、删除或恢复共享容器里的内容。")];
    }
    if (self.loadError.length) [lines addObject:self.loadError];
    NSString *hint = wq_permission_hint(self.path, NO);
    if (hint.length && self.loadError.length) [lines addObject:hint];
    return [lines componentsJoinedByString:@"\n"];
}

- (void)tableView:(UITableView *)tableView didDeselectRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (tableView.isEditing) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        cell.accessibilityValue = nil;
        cell.accessibilityTraits &= ~UIAccessibilityTraitSelected;
        [self updateNavigationItems];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (!self.entries.count) return;
    if (tableView.isEditing) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        cell.accessibilityValue = WQML(@"BROWSER_SELECTED", @"已选中");
        cell.accessibilityTraits |= UIAccessibilityTraitSelected;
        [self updateNavigationItems];
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary<NSString *, id> *row = [self rowAtIndexPath:indexPath];
    if (!row) return;
    if ([row[@"dir"] boolValue]) {
        WQMContainerBrowserViewController *child =
            [[WQMContainerBrowserViewController alloc] initWithRootPath:row[@"path"] title:row[@"name"]];
        // The capability belongs to the container, not to one level of it.
        child.cleanupAllowed = self.cleanupAllowed;
        child.foreignContainer = self.foreignContainer;
        child.trashContainer = self.trashContainer;
        [self.navigationController pushViewController:child animated:YES];
        return;
    }
    [self previewFile:row[@"path"] name:row[@"name"]];
}

- (void)previewFile:(NSString *)path name:(NSString *)name
{
    [self.navigationController pushViewController:
        [[WQMFilePreviewViewController alloc] initWithFilePath:path name:name] animated:YES];
}

#pragma mark - Selection and export

- (void)setEditing:(BOOL)editing animated:(BOOL)animated
{
    [super setEditing:editing animated:animated];
    self.tableView.editing = editing;
    if (!editing) {
        for (NSIndexPath *indexPath in self.tableView.indexPathsForSelectedRows) {
            [self.tableView deselectRowAtIndexPath:indexPath animated:NO];
        }
    }
    [self updateNavigationItems];
}

- (void)updateNavigationItems
{
    BOOL editing = self.tableView.isEditing;
    if (!editing) {
        UIBarButtonItem *select = [[UIBarButtonItem alloc]
            initWithTitle:WQML(@"BROWSER_SELECT", @"选择") style:UIBarButtonItemStylePlain
                   target:self action:@selector(beginSelecting)];
        select.accessibilityIdentifier = @"container.browser.select";
        self.navigationItem.rightBarButtonItem = select;
        self.navigationItem.leftBarButtonItem = nil;
        return;
    }
    NSUInteger count = self.tableView.indexPathsForSelectedRows.count;
    NSString *exportTitle = count
        ? [NSString stringWithFormat:WQML(@"BROWSER_EXPORT_COUNT", @"导出 %lu 项"), (unsigned long)count]
        : WQML(@"BROWSER_EXPORT", @"导出");
    if (self.cleanupAllowed) {
        // Two buttons: the destructive one stays on the right, exporting a copy
        // next to it. Cleanup needs a readable container and a verified write,
        // not ownership: the sandbox allows both and the owner is unprovable.
        UIBarButtonItem *trash = [self trashItemForCount:count];
        UIBarButtonItem *export = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"square.and.arrow.up"]
                    style:UIBarButtonItemStylePlain
                   target:self action:@selector(exportSelection)];
        export.enabled = count > 0 && !self.exporting;
        export.accessibilityLabel = exportTitle;
        export.accessibilityIdentifier = @"container.browser.export";
        self.navigationItem.rightBarButtonItems = @[trash, export];
    } else {
        UIBarButtonItem *export = [[UIBarButtonItem alloc]
            initWithTitle:exportTitle style:UIBarButtonItemStyleProminent
                   target:self action:@selector(exportSelection)];
        export.enabled = count > 0 && !self.exporting;
        export.accessibilityIdentifier = @"container.browser.export";
        self.navigationItem.rightBarButtonItem = export;
    }
    UIBarButtonItem *cancel = [[UIBarButtonItem alloc]
        initWithTitle:WQML(@"BROWSER_CANCEL", @"取消") style:UIBarButtonItemStylePlain
               target:self action:@selector(endSelecting)];
    self.navigationItem.leftBarButtonItem = cancel;
    self.navigationItem.leftItemsSupplementBackButton = YES;
}

- (void)beginSelecting
{
    if (!self.entries.count) return;
    [self setEditing:YES animated:YES];
}

- (void)endSelecting
{
    [self setEditing:NO animated:YES];
}

- (void)exportSelection
{
    NSArray<NSIndexPath *> *indexes = self.tableView.indexPathsForSelectedRows;
    if (!indexes.count) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSIndexPath *indexPath in [indexes sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary<NSString *, id> *row = self.entries[(NSUInteger)indexPath.row];
        [paths addObject:row[@"path"]];
        [names addObject:row[@"name"]];
    }
    [self exportPaths:paths names:names];
}

- (NSString *)stagingRootForNames:(NSArray<NSString *> *)names
{
    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *base = [NSString stringWithFormat:@"WQMDataExport-%@-%@", [stamp stringFromDate:NSDate.date],
                      names.count == 1 ? names.firstObject : @"selection"];
    base = [base stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:base];
    NSUInteger suffix = 2;
    while ([NSFileManager.defaultManager fileExistsAtPath:root]) {
        root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@-%lu", base, (unsigned long)suffix++]];
    }
    return root;
}

- (UIBarButtonItem *)trashItemForCount:(NSUInteger)count
{
    NSString *title = count
        ? [NSString stringWithFormat:WQML(@"BROWSER_TRASH_COUNT", @"移到回收站 %lu 项"), (unsigned long)count]
        : WQML(@"BROWSER_MOVE_TO_TRASH", @"移到回收站");
    // A symbol instead of a long title: two text items in an editing bar push
    // the destructive action into the overflow menu, where it is easy to miss.
    UIBarButtonItem *item = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"trash"]
                style:UIBarButtonItemStyleProminent
               target:self
               action:@selector(confirmMoveSelectionToTrash)];
    item.tintColor = WQMTheme.dangerColor;
    item.enabled = count > 0;
    item.accessibilityLabel = title;
    item.accessibilityIdentifier = @"container.browser.trash";
    return item;
}

- (NSArray<NSDictionary<NSString *, id> *> *)selectedRows
{
    NSArray<NSIndexPath *> *indexes = self.tableView.indexPathsForSelectedRows;
    NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray array];
    for (NSIndexPath *indexPath in [indexes sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary<NSString *, id> *row = [self rowAtIndexPath:indexPath];
        if (row) [rows addObject:row];
    }
    return rows;
}

- (void)confirmMoveSelectionToTrash
{
    if (!self.cleanupAllowed) return;
    NSArray<NSDictionary<NSString *, id> *> *rows = [self selectedRows];
    if (!rows.count) return;
    [self confirmMoveToTrashForRows:rows];
}

- (void)confirmMoveToTrashForRows:(NSArray<NSDictionary<NSString *, id> *> *)rows
{
    if (!self.cleanupAllowed || !rows.count) return;

    unsigned long long bytes = 0;
    BOOL folder = NO;
    for (NSDictionary<NSString *, id> *row in rows) {
        bytes += [row[@"bytes"] unsignedLongLongValue];
        folder = folder || [row[@"dir"] boolValue];
    }
    // Pin down exactly what is being confirmed: a later swap of any of these
    // paths makes that item fail instead of moving something else.
    NSArray<WQMSafeTrashItem *> *items = [self captureRowsForTrash:rows];
    NSString *operation = NSUUID.UUID.UUIDString;
    [self.gate beginForOperation:operation];

    NSString *title = [NSString stringWithFormat:WQML(@"BROWSER_TRASH_TITLE", @"将 %lu 项移到回收站？"),
                       (unsigned long)rows.count];
    NSString *body = self.foreignContainer
        ? [NSString stringWithFormat:
           WQML(@"BROWSER_TRASH_FOREIGN_MESSAGE",
                @"「%@」属于别的 App，不是本 App 的容器。移走约 %@ 之后，对方 App 会立即看不到这些文件；"
                @"内容会进 WQManager 的回收站，可以还原。"),
           self.title, WQMFormatBytes(bytes)]
        : [NSString stringWithFormat:
           WQML(@"BROWSER_TRASH_MESSAGE",
                @"从「%@」移出约 %@。这个容器可能被其他 App 共用，移走之后它们读同一目录也会立即看不到。"
                @"项目进入 WQManager 的回收站，可以还原。"),
           self.title, WQMFormatBytes(bytes)];
    // Which apps use a shared container is only partly known, so the running
    // check cannot cover all of them: say so before anything moves.
    body = [NSString stringWithFormat:@"%@\n\n%@", body,
            WQML(@"BROWSER_TRASH_CLOSE_APPS", @"移动前请先完全关闭所有使用这个容器的 App。WQManager 只能检查已知的使用者是否在运行。")];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:body
                                                           preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                             style:UIAlertActionStyleCancel
                                           handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        [self.gate cancel];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"UNDERSTOOD_CONTINUE", @"我已了解，继续")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self.gate acknowledgeScopeForOperation:operation]) return;
        // A single file is one alert away from the bin; batches and folders get the
        // typed word because they can take a whole shared directory with them.
        if (rows.count == 1 && !folder) {
            if (![self.gate authorizeExecutionForOperation:operation]) return;
            [self performMoveToTrash:items operation:operation];
            return;
        }
        [self showFinalTrashConfirmationForRows:rows items:items operation:operation];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showFinalTrashConfirmationForRows:(NSArray<NSDictionary<NSString *, id> *> *)rows
                                    items:(NSArray<WQMSafeTrashItem *> *)items
                                operation:(NSString *)operation
{
    NSString *word = WQML(@"BROWSER_TRASH_WORD", @"移动");
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"BROWSER_TRASH_FINAL_TITLE", @"最终确认")
                         message:[NSString stringWithFormat:
                                  WQML(@"BROWSER_TRASH_FINAL_MESSAGE",
                                       @"这是第二次确认。请输入「%@」以移动 %lu 项。"),
                                  word, (unsigned long)rows.count]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = word;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                             style:UIAlertActionStyleCancel
                                           handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        [self.gate cancel];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"BROWSER_MOVE_TO_TRASH", @"移到回收站")
                                             style:UIAlertActionStyleDestructive
                                           handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSString *typed = [alert.textFields.firstObject.text
                           stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (![typed isEqualToString:word]) {
            [self presentMessage:WQML(@"BROWSER_TRASH_MISMATCH_TITLE", @"确认文字不匹配")
                            body:WQML(@"BROWSER_TRASH_MISMATCH_MESSAGE", @"没有移动任何项目。")];
            return;
        }
        if (![self.gate authorizeExecutionForOperation:operation]) return;
        [self performMoveToTrash:items operation:operation];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSArray<WQMSafeTrashItem *> *)captureRowsForTrash:(NSArray<NSDictionary<NSString *, id> *> *)rows
{
    WQMSafeTrashContainer *container = self.trashContainer;
    if (!container) return @[];
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    NSMutableArray<NSNumber *> *bytes = [NSMutableArray new];
    for (NSDictionary<NSString *, id> *row in rows) {
        NSString *name = row[@"name"];
        if (!name.length) continue;
        [names addObject:name];
        [bytes addObject:row[@"bytes"] ?: @0];
    }
    NSArray<WQMSafeTrashItem *> *items = [WQMSafeTrashMover captureItemsNamed:names inLevel:self.path container:container];
    for (NSUInteger i = 0; i < items.count; i++) items[i].bytes = bytes[i].unsignedLongLongValue;
    return items;
}

- (void)performMoveToTrash:(NSArray<WQMSafeTrashItem *> *)items operation:(NSString *)operation
{
    WQMSafeTrashContainer *container = self.trashContainer;
    if (!container || !items.count) {
        [self moveToTrash:items operation:operation appsConfirmedClosed:NO];
        return;
    }
    // The apps that use this container must be closed. When the system will not
    // say, or nobody is known to use it, the user has to vouch for them first.
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary new];
    for (NSString *owner in container.runningBundleIdentifiers) {
        if (owner.length) names[owner] = wq_display_name(owner) ?: owner;
    }
    __weak typeof(self) weakSelf = self;
    [WQMAppClosedPrompt confirmClosedForContainerApps:names proceed:^(BOOL confirmedClosed) {
        [weakSelf moveToTrash:items operation:operation appsConfirmedClosed:confirmedClosed];
    } cancel:nil];
}

- (void)moveToTrash:(NSArray<WQMSafeTrashItem *> *)items operation:(NSString *)operation
appsConfirmedClosed:(BOOL)appsConfirmedClosed
{
    WQMSafeTrashContainer *container = self.trashContainer;
    if (!container) {
        [self presentMessage:WQML(@"BROWSER_TRASH_FAILED_TITLE", @"没有移动")
                        body:[WQMSafeTrashMover failureSummaryForOutcomes:@[@(WQMSafeTrashOutcomeContainerChanged)]]];
        return;
    }
    if (!items.count) return;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"TRASH_MOVING", @"正在移入回收站…")
                                                  status:nil cancelHandler:nil]) return;
    NSString *level = self.path;
    NSMutableArray<NSDictionary *> *planned = [NSMutableArray new];
    for (WQMSafeTrashItem *item in items) {
        if (item.captured) [planned addObject:[item manifestEntryForContainer:container]];
    }
    NSString *session = nil;
    if (planned.count) {
        session = [WQMTrashStore prepareSessionForLevel:self.title source:level items:planned];
        if (!session.length) {
            [WQMLongOperationBanner.shared hide];
            [self presentMessage:WQML(@"BROWSER_TRASH_FAILED_TITLE", @"没有移动")
                            body:WQML(@"TRASH_PREPARE_FAILED", @"无法保存还原信息，项目未移动。请检查可用空间。")];
            return;
        }
    }
    WQMOperationRecord *record = [WQMOperationStore beginOperation:WQMOperationKindDeleteFiles
                                                          appName:self.title
                                                 bundleIdentifier:@""];
    record.scope = self.title;
    record.safetyBackupPath = session ?: @"";
    [WQMOperationStore updateRecord:record];
    [self setEditing:NO animated:YES];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray<NSNumber *> *outcomes = [NSMutableArray new];
        if (session) {
            [outcomes addObjectsFromArray:[WQMSafeTrashMover moveItems:items fromContainer:container intoSession:session
                                                    appsConfirmedClosed:appsConfirmedClosed]];
        } else {
            for (NSUInteger i = 0; i < items.count; i++) [outcomes addObject:@(WQMSafeTrashOutcomeItemChanged)];
        }
        unsigned long long freed = 0;
        NSUInteger moved = 0;
        for (NSUInteger i = 0; i < items.count; i++) {
            if (outcomes[i].integerValue != WQMSafeTrashOutcomeMoved) continue;
            freed += items[i].bytes;
            moved += 1;
        }
        if (session && !moved) [WQMTrashStore discardEmptySessionAtPath:session];
        NSString *summary = [WQMSafeTrashMover failureSummaryForOutcomes:outcomes];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            if (!moved) record.safetyBackupPath = @"";
            record.bytes = freed;
            record.finishedAt = NSDate.date;
            record.status = moved == items.count ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
            record.message = [NSString stringWithFormat:WQML(@"BROWSER_TRASH_DONE", @"移到回收站 %lu 项"),
                              (unsigned long)moved];
            if (record.status == WQMOperationStatusFailure) {
                record.errorMessage = summary ?: [NSString stringWithFormat:
                                                  WQML(@"BROWSER_TRASH_PARTIAL", @"%lu 项没有移动"),
                                                  (unsigned long)(items.count - moved)];
            }
            [WQMOperationStore updateRecord:record];

            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            [self load];
            if (moved < items.count) {
                [self presentMessage:WQML(@"BROWSER_TRASH_FAILED_TITLE", @"没有移动")
                                body:record.errorMessage ?: WQML(@"BROWSER_TRASH_FAILED_MESSAGE",
                                                                 @"回收站目录无法创建，文件没有改动。")];
            }
        });
    });
}

- (void)presentMessage:(NSString *)title body:(NSString *)body
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:body
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好的")
                                             style:UIAlertActionStyleDefault
                                           handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)exportPaths:(NSArray<NSString *> *)paths names:(NSArray<NSString *> *)names
{
    if (!paths.count || self.exporting) return;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"BROWSER_EXPORTING", @"正在导出…")
                                                  status:names.firstObject
                                           cancelHandler:nil]) return;
    self.exporting = YES;
    NSString *root = [self stagingRootForNames:names];
    self.stagedRoot = root;
    [WQMLongOperationBanner.shared updateStatus:nil];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *manager = NSFileManager.defaultManager;
        NSError *createError = nil;
        [manager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&createError];
        BOOL ok = createError == nil;
        NSString *firstFailure = createError.localizedDescription;
        NSUInteger index = 0;
        for (NSString *source in paths) {
            if (!ok) break;
            NSString *name = names[index++];
            NSString *destination = [root stringByAppendingPathComponent:name];
            struct stat st;
            BOOL exists = wq_stat(source, &st);
            if (!exists) { ok = NO; firstFailure = WQML(@"BROWSER_EXPORT_MISSING", @"源文件已不存在"); break; }
            if (S_ISDIR(st.st_mode)) {
                NSError *dirError = nil;
                [manager createDirectoryAtPath:destination withIntermediateDirectories:YES attributes:nil error:&dirError];
                if (dirError) { ok = NO; firstFailure = dirError.localizedDescription; break; }
                NSString *copyError = nil;
                ok = wq_copy_contents(source, destination, &copyError);
                if (!ok) firstFailure = copyError;
            } else {
                NSString *copyError = nil;
                ok = wq_copy_to_local(source, destination, &copyError);
                if (!ok) firstFailure = copyError;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hide];
            self.exporting = NO;
            [self updateNavigationItems];
            if (!ok) {
                [self removeStagedRoot];
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:WQML(@"BROWSER_EXPORT_FAILED", @"导出失败")
                                     message:firstFailure ?: WQML(@"BROWSER_EXPORT_FAILED_DETAIL",
                                                                  @"复制没有完成，暂存内容已清理。")
                              preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                          style:UIAlertActionStyleDefault handler:nil]];
                [self presentViewController:alert animated:YES completion:nil];
                return;
            }
            [self presentShareForRoot:root];
        });
    });
}

- (void)presentShareForRoot:(NSString *)root
{
    NSURL *url = [NSURL fileURLWithPath:root isDirectory:YES];
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url]
                                                                       applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.navigationItem.rightBarButtonItem.customView ?: self.view;
    share.popoverPresentationController.sourceRect = self.view.bounds;
    share.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
        [self removeStagedRoot];
    };
    [self presentViewController:share animated:YES completion:nil];
}

- (void)removeStagedRoot
{
    NSString *root = self.stagedRoot;
    self.stagedRoot = nil;
    if (!root.length) return;
    if (![root.lastPathComponent hasPrefix:@"WQMDataExport-"]) return;
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
}

@end
