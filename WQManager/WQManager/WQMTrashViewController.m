//
//  WQMTrashViewController.m
//  WQManager
//

#import "WQMTrashViewController.h"
#import "WQMAppClosedPrompt.h"
#import "WQMTrashStore.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMOperationStore.h"
#import "WQMDataRefresh.h"
#import "WQMTheme.h"
#import "WQMLanguageManager.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQMLongOperationBanner.h"

// 历史页按「还原文件 · App 名」展示，回收站只存了 Bundle ID，
// 所以这里用索引缓存把显示名补回来；缓存里没有就退回 Bundle ID。
static NSString *WQMTrashAppName(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return @"";
    for (WQMAppModel *app in [WQMAppCache load].apps) {
        if ([app.bundleIdentifier isEqualToString:bundleIdentifier] && app.displayName.length) {
            return app.displayName;
        }
    }
    return bundleIdentifier;
}

#import <sys/stat.h>
#import <unistd.h>

static NSString *WQMTrashBytes(unsigned long long bytes)
{
    // The same sizes as everywhere else, in the app's language.
    return WQMFormatBytes(bytes);
}

@interface WQMTrashViewController ()

@property (nonatomic, copy) NSArray<WQMTrashSession *> *sessions;
@property (nonatomic, copy) NSSet<NSString *> *highlightedSessionNames;
@property (nonatomic) BOOL didScrollToHighlighted;
@property (nonatomic, strong) UIView *emptyView;

@end

@implementation WQMTrashViewController

- (instancetype)init
{
    return [self initWithHighlightedSessionPaths:nil];
}

- (instancetype)initWithHighlightedSessionPaths:(nullable NSArray<NSString *> *)sessionPaths
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        NSMutableSet<NSString *> *names = [NSMutableSet new];
        for (NSString *path in sessionPaths ?: @[]) {
            if (path.lastPathComponent.length) [names addObject:path.lastPathComponent];
        }
        _highlightedSessionNames = [names copy];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"LENS_TRASH_TITLE", @"空间透镜回收站");
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.separatorColor = WQMTheme.separatorColor;
    self.tableView.rowHeight = 64;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:WQML(@"LENS_TRASH_CLEAR", @"清空")
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(clearTapped)];
    [self buildEmptyView];
    // 别的页面（空间透镜删除、记录页还原）也会改回收站，跟着通知刷新，
    // 不要等用户切走再切回来才看到新内容。
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(operationStoreDidChange:)
                                               name:WQMOperationStoreDidChangeNotification
                                             object:nil];
    [self reloadTrash];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)operationStoreDidChange:(NSNotification *)notification
{
    if (!self.viewIfLoaded.window) return;
    id record = notification.userInfo[WQMOperationStoreRecordKey];
    WQMDataRefreshPlan *plan = [record isKindOfClass:WQMOperationRecord.class]
        ? [WQMDataRefreshPlan planForRecord:record]
        : [WQMDataRefreshPlan planForRecord:nil];
    if (!(plan.scope & WQMDataRefreshScopeTrash)) return;
    [self reloadTrash];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reloadTrash];
}

- (void)buildEmptyView
{
    UILabel *label = [UILabel new];
    label.text = WQML(@"LENS_TRASH_EMPTY_SUB", @"从空间透镜删除的文件会先放在这里，可以随时还原。");
    label.textColor = WQMTheme.textSecondaryColor;
    label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *icon = [UIImageView new];
    icon.image = [UIImage systemImageNamed:@"trash"
                         withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:34
                                                                                          weight:UIImageSymbolWeightRegular]];
    icon.tintColor = WQMTheme.textSecondaryColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [UIStackView new];
    [stack addArrangedSubview:icon];
    [stack addArrangedSubview:label];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    // A UITableViewController's view *is* the table, so the empty state has to
    // live in backgroundView — hiding the table would hide it too.
    UIView *container = [[UIView alloc] initWithFrame:self.tableView.bounds];
    container.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:container.centerYAnchor constant:-40],
        [label.widthAnchor constraintLessThanOrEqualToConstant:280],
    ]];
    self.emptyView = container;
    self.tableView.backgroundView = container;
}

- (void)reloadTrash
{
    self.sessions = [WQMTrashStore sessions];
    BOOL empty = self.sessions.count == 0;
    self.emptyView.hidden = !empty;
    self.navigationItem.rightBarButtonItem.enabled = !empty;
    [self.tableView reloadData];
    if (!self.didScrollToHighlighted && self.highlightedSessionNames.count && self.viewIfLoaded.window) {
        for (NSUInteger section = 0; section < self.sessions.count; section++) {
            if ([self.highlightedSessionNames containsObject:self.sessions[section].name]) {
                self.didScrollToHighlighted = YES;
                NSIndexPath *target = [NSIndexPath indexPathForRow:0 inSection:(NSInteger)section];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (target.section < [self.tableView numberOfSections] &&
                        [self.tableView numberOfRowsInSection:target.section] > 0) {
                        [self.tableView scrollToRowAtIndexPath:target atScrollPosition:UITableViewScrollPositionTop animated:YES];
                    }
                });
                break;
            }
        }
    }
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return (NSInteger)self.sessions.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)self.sessions[(NSUInteger)section].items.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    WQMTrashSession *session = self.sessions[(NSUInteger)section];
    NSString *when = session.createdAt
        ? [[WQMLanguageManager sharedManager] formattedDate:session.createdAt template:nil
                                                    format:WQML(@"LENS_TRASH_DATE_FORMAT", @"M月d日 HH:mm")]
        : @"";
    NSString *base = !session.sourcePath.length
        ? [NSString stringWithFormat:@"%@ · %@", when, WQML(@"LENS_TRASH_UNKNOWN_SOURCE", @"原位置未知")]
        : [NSString stringWithFormat:@"%@ · %@ %@", when,
           WQML(@"LENS_TRASH_SOURCE", @"来自"), session.sourcePath.lastPathComponent];
    if ([self.highlightedSessionNames containsObject:session.name]) {
        return [NSString stringWithFormat:@"%@ · %@", base, WQML(@"LENS_TRASH_FROM_THIS_OP", @"本次操作")];
    }
    return base;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    WQMTrashSession *session = self.sessions[(NSUInteger)section];
    return [NSString stringWithFormat:WQML(@"LENS_TRASH_ITEM_COUNT", @"%lu 项 · %@"),
            (unsigned long)session.items.count, WQMTrashBytes(session.totalBytes)];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    static NSString *identifier = @"trash";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
        cell.backgroundColor = WQMTheme.surfaceColor;
        cell.textLabel.textColor = WQMTheme.textPrimaryColor;
        cell.detailTextLabel.textColor = WQMTheme.textSecondaryColor;
    }
    WQMTrashItem *item = self.sessions[(NSUInteger)indexPath.section].items[(NSUInteger)indexPath.row];
    cell.textLabel.text = item.name;
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    NSString *size = WQMTrashBytes(item.bytes);
    cell.detailTextLabel.text = item.directory
        ? [NSString stringWithFormat:@"%@%@", size, WQML(@"LENS_FOLDER", @" · 文件夹")]
        : size;
    cell.imageView.image = [UIImage systemImageNamed:item.directory ? @"folder.fill" : @"doc.fill"];
    cell.imageView.tintColor = item.directory
        ? [UIColor colorWithRed:0.16 green:0.62 blue:1.0 alpha:1.0]
        : WQMTheme.textSecondaryColor;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"trash.item.%ld.%ld",
                                     (long)indexPath.section, (long)indexPath.row];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    WQMTrashItem *item = self.sessions[(NSUInteger)indexPath.section].items[(NSUInteger)indexPath.row];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:item.name
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    BOOL canRestore = item.originalPath.length > 0;
    UIAlertAction *restore = [UIAlertAction actionWithTitle:WQML(@"LENS_TRASH_RESTORE", @"还原")
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(__unused UIAlertAction *action) {
        [self restoreItem:item];
    }];
    restore.accessibilityIdentifier = @"trash.restore";
    [sheet addAction:restore];
    if (!canRestore) {
        sheet.actions.firstObject.enabled = NO;
    }
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"LENS_TRASH_DELETE", @"从回收站删除")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        BOOL removed = [WQMTrashStore removeItem:item];
        [self reloadTrash];
        if (!removed) {
            [self presentMessage:WQML(@"LENS_TRASH_DELETE", @"从回收站删除")
                            body:WQML(@"LENS_TRASH_DELETE_FAILED", @"无法删除，这个项目仍在回收站里。")];
        }
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    sheet.popoverPresentationController.sourceView = [tableView cellForRowAtIndexPath:indexPath];
    sheet.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)restoreItem:(WQMTrashItem *)item
{
    if (item.containerPath.length) {
        [self performRestoreOfItem:item];
        return;
    }
    // Older records (and items whose container was never recorded) cannot prove
    // the destination is still the same app's folder. Say so and let the user decide.
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"LENS_TRASH_LEGACY_TITLE", @"无法核对原位置")
                         message:[NSString stringWithFormat:WQML(@"LENS_TRASH_LEGACY_MESSAGE",
                                  @"这条记录没有保存原容器的身份信息，{APP} 无法确认原位置仍属于同一个 App。"
                                  @"仍要还原到「%@」吗？"),
                                  item.originalPath ?: @""]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"LENS_TRASH_LEGACY_CONFIRM", @"仍要还原")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf performRestoreOfItem:item];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

/// Apps that must be closed before the item goes back.
- (NSArray<NSString *> *)runningCheckIdentifiersForItem:(WQMTrashItem *)item
{
    if (item.owners) return item.owners;
    // Records without an owner list come from one app's container (duplicate
    // cleanup), whose bundle id is the container identifier.
    return item.bundleIdentifier.length ? @[item.bundleIdentifier] : @[];
}

- (void)performRestoreOfItem:(WQMTrashItem *)item
{
    // An app seen running stops the restore. One that could not be checked, or
    // a shared container nobody is known to use, needs the user's word that the
    // apps are closed: "could not tell" is not "closed".
    NSArray<NSString *> *owners = [self runningCheckIdentifiersForItem:item];
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary new];
    for (NSString *bundleIdentifier in owners) {
        if (!bundleIdentifier.length) continue;
        if (wq_app_run_state(bundleIdentifier) == WQAppRunStateRunning) {
            [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败")
                            body:WQML(@"LENS_TRASH_RESTORE_RUNNING", @"相关 App 正在运行。请先在多任务界面完全关闭它，再还原。")];
            return;
        }
        names[bundleIdentifier] = wq_display_name(bundleIdentifier) ?: bundleIdentifier;
    }
    // Items from before owner lists were recorded have none: nothing to ask about.
    if (!item.owners && !names.count) {
        [self restoreItemNow:item];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [WQMAppClosedPrompt confirmClosedForContainerApps:names proceed:^(__unused BOOL confirmedClosed) {
        [weakSelf restoreItemNow:item];
    } cancel:nil];
}

- (void)restoreItemNow:(WQMTrashItem *)item
{
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"LENS_TRASH_RESTORING", @"正在还原…")
                                                  status:nil cancelHandler:nil]) return;
    if (item.containerPath.length) {
        wq_grant(item.containerPath);
        if (item.bundleIdentifier.length &&
            ![wq_container_label(item.containerPath) isEqual:item.bundleIdentifier]) {
            wq_drop_grant(item.containerPath);
            [WQMLongOperationBanner.shared hide];
            [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败")
                            body:WQML(@"LENS_TRASH_RESTORE_CHANGED", @"原来的容器已被替换或无法访问，没有还原。")];
            return;
        }
    }
    NSError *error = nil;
    // 还原就是把文件写回容器，和「删除文件」一样要留一条历史记录：
    // 用户能在记录页看到自己还原了什么，应用页的体积也会因此重扫。
    WQMOperationRecord *operation = [WQMOperationStore
        beginOperation:WQMOperationKindRestoreFiles
               appName:WQMTrashAppName(item.bundleIdentifier)
      bundleIdentifier:(item.bundleIdentifier ?: @"")];
    operation.scope = (item.originalPath.length ? item.originalPath : item.path);
    operation.bytes = item.bytes;
    BOOL ok = [WQMTrashStore restoreItem:item error:&error];
    if (item.containerPath.length) wq_drop_grant(item.containerPath);
    [WQMLongOperationBanner.shared hide];
    [self reloadTrash];
    if (ok) {
        operation.status = WQMOperationStatusSuccess;
        operation.message = WQML(@"LENS_TRASH_RESTORED", @"已还原");
        operation.finishedAt = NSDate.date;
        [WQMOperationStore updateRecord:operation];
        [self presentMessage:WQML(@"LENS_TRASH_RESTORED", @"已还原") body:item.name];
        return;
    }
    NSString *reason;
    switch ((WQMTrashRestoreError)error.code) {
        case WQMTrashRestoreErrorDestinationExists:
            reason = WQML(@"LENS_TRASH_RESTORE_CONFLICT", @"原位置已有同名文件，未覆盖。");
            break;
        case WQMTrashRestoreErrorContainerChanged:
            reason = WQML(@"LENS_TRASH_RESTORE_CHANGED", @"原来的容器已被替换或无法访问，没有还原。");
            break;
        case WQMTrashRestoreErrorDestinationFolderUnavailable:
            reason = WQML(@"LENS_TRASH_RESTORE_NO_FOLDER",
                          @"原来的文件夹已不存在，或途经的文件夹是链接。{APP} 不会自动重建已删除的文件夹，没有还原。");
            break;
        default:
            reason = WQML(@"LENS_TRASH_RESTORE_FAILED", @"无法还原这个项目。");
            break;
    }
    operation.status = WQMOperationStatusFailure;
    operation.errorMessage = reason;
    operation.finishedAt = NSDate.date;
    [WQMOperationStore updateRecord:operation];
    [self presentMessage:WQML(@"LENS_TRASH_FAILED", @"还原失败") body:reason];
}

- (void)clearTapped
{
    unsigned long long bytes = [WQMTrashStore totalBytes];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"LENS_TRASH_CLEAR_TITLE", @"清空回收站？")
                         message:[NSString stringWithFormat:
                                  WQML(@"LENS_TRASH_CLEAR_MESSAGE", @"将永久删除 %@，此操作无法撤销。"),
                                  WQMTrashBytes(bytes)]
                  preferredStyle:UIAlertControllerStyleActionSheet];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"LENS_TRASH_CLEAR", @"清空")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        BOOL emptied = [WQMTrashStore emptyAll];
        [self reloadTrash];
        if (!emptied) {
            [self presentMessage:WQML(@"LENS_TRASH_CLEAR", @"清空")
                            body:WQML(@"LENS_TRASH_CLEAR_FAILED", @"部分项目无法删除，仍在回收站里。")];
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    alert.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentMessage:(NSString *)title body:(NSString *)body
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:body
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
