#import "WQMBackupStorageViewController.h"
#import "WQMBackupStorage.h"
#import "WQMStorageMigration.h"
#import "WQMStorageService.h"
#import "WQMRestoreService.h"
#import "WQMLongOperationBanner.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

typedef NS_ENUM(NSInteger, WQMBackupStorageRow) {
    WQMBackupStorageRowShowInFiles = 0,
    WQMBackupStorageRowSystemBackup,
};

/// The sections: the two switches, then the library. Encryption is on its own page.
typedef NS_ENUM(NSInteger, WQMBackupStorageSection) {
    WQMBackupStorageSectionSwitches = 0,
    WQMBackupStorageSectionLibrary,
};

@interface WQMBackupStorageViewController ()
@property (nonatomic, copy, nullable) NSString *blockedReason;
@property (nonatomic, copy, nullable) NSString *librarySummary;
@property (nonatomic) NSUInteger generation;
@end

@implementation WQMBackupStorageViewController

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"BACKUP_STORAGE_TITLE", @"备份存储");
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    // Both are posted from background queues too (a backup or a restore finishing).
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshSoon)
                                               name:WQMBackupStorageDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshSoon)
                                               name:WQMBackupStoreDidChangeNotification object:nil];
}

/// Notifications may come from any thread: the interface is refreshed on the main one.
- (void)refreshSoon
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; });
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self refresh];
}

/// Why the library cannot move now, or nil. A move under a running backup,
/// restore or export, or under a restore journal that names backups by path,
/// would pull the ground from under them.
+ (nullable NSString *)blockedReason
{
    if ([WQMRestoreService activeRecoverySummary]) {
        return WQML(@"BACKUP_STORAGE_BLOCKED_RECOVERY", @"有未完成的恢复，完成后才能切换。");
    }
    if (WQMLongOperationBanner.shared.isBusy || WQMStorageMigration.isRunning) {
        return WQML(@"BACKUP_STORAGE_BLOCKED_BUSY", @"有正在进行的操作，完成后才能切换。");
    }
    return nil;
}

- (void)refresh
{
    self.blockedReason = [self.class blockedReason];
    [self updateHeader];
    [self.tableView reloadData];
    self.generation += 1;
    NSUInteger generation = self.generation;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        WQMStorageBreakdown *breakdown = [WQMStorageService breakdown];
        NSString *summary = [NSString stringWithFormat:WQML(@"BACKUP_STORAGE_LIBRARY_SUMMARY", @"%lu 份 · %@"),
                             (unsigned long)breakdown.backupCount, WQMFormatBytes(breakdown.backupBytes)];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self.generation != generation) return;
            self.librarySummary = summary;
            [self.tableView reloadData];
        });
    });
}

- (void)updateHeader
{
    if (!self.blockedReason) {
        self.tableView.tableHeaderView = nil;
        return;
    }
    CGFloat width = CGRectGetWidth(self.tableView.bounds) ?: 375;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 64)];
    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.numberOfLines = 0;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = WQMTheme.textPrimaryColor;
    label.text = self.blockedReason;
    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor.systemOrangeColor colorWithAlphaComponent:0.14];
    card.layer.cornerRadius = 16;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    [card addSubview:label];
    [header addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:header.layoutMarginsGuide.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:header.layoutMarginsGuide.trailingAnchor],
        [card.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-4],
        [label.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14],
        [label.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14],
        [label.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [label.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];
    CGSize size = [header systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    header.frame = CGRectMake(0, 0, width, size.height);
    self.tableView.tableHeaderView = header;
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch ((WQMBackupStorageSection)section) {
        case WQMBackupStorageSectionSwitches: return 2;
        case WQMBackupStorageSectionLibrary: return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (section == WQMBackupStorageSectionLibrary) return WQML(@"BACKUP_STORAGE_SECTION_LOCATION", @"位置");
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.color = WQMTheme.textPrimaryColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == WQMBackupStorageSectionLibrary) {
        content = [UIListContentConfiguration valueCellConfiguration];
        content.prefersSideBySideTextAndSecondaryText = NO;
        content.textProperties.color = WQMTheme.textPrimaryColor;
        content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
        content.text = WQML(@"BACKUP_STORAGE_LIBRARY", @"备份库");
        content.secondaryText = WQMBackupStorage.showsInFiles
            ? WQML(@"BACKUP_STORAGE_PATH_VISIBLE", @"文件 › 我的 iPhone › WQManager › WQManager Backups")
            : WQML(@"BACKUP_STORAGE_PATH_HIDDEN", @"App 内部 › Backups");
        UILabel *summary = [UILabel new];
        summary.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        summary.textColor = WQMTheme.textSecondaryColor;
        summary.text = self.librarySummary ?: WQML(@"STORAGE_COMPUTING", @"正在计算…");
        [summary sizeToFit];
        cell.accessoryView = summary;
        cell.contentConfiguration = content;
        return cell;
    }

    UISwitch *toggle = [UISwitch new];
    toggle.tag = indexPath.row;
    toggle.enabled = self.blockedReason == nil;
    [toggle addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
    if (indexPath.row == WQMBackupStorageRowShowInFiles) {
        content.text = WQML(@"BACKUP_STORAGE_SHOW_IN_FILES", @"在“文件”App 中显示备份");
        content.secondaryText = WQML(@"BACKUP_STORAGE_SHOW_IN_FILES_SUB", @"“文件”App 与电脑可见");
        toggle.on = WQMBackupStorage.showsInFiles;
        toggle.accessibilityIdentifier = @"backupStorage.showInFiles";
    } else {
        content.text = WQML(@"BACKUP_STORAGE_SYSTEM_BACKUP", @"包含在 iCloud 与电脑备份中");
        content.secondaryText = WQML(@"BACKUP_STORAGE_SYSTEM_BACKUP_SUB", @"抹掉或换手机后，能跟着系统备份一起恢复；会占用 iCloud 空间");
        toggle.on = WQMBackupStorage.includedInSystemBackup;
        toggle.accessibilityIdentifier = @"backupStorage.systemBackup";
    }
    if (!toggle.enabled) content.textProperties.color = WQMTheme.textSecondaryColor;
    cell.contentConfiguration = content;
    cell.accessoryView = toggle;
    return cell;
}

#pragma mark - Switches

- (void)toggled:(UISwitch *)toggle
{
    WQMBackupStorageRow row = toggle.tag;
    BOOL on = toggle.isOn;
    NSString *blocked = [self.class blockedReason];
    if (blocked) {
        [toggle setOn:!on animated:YES];
        [self refresh];
        return;
    }
    if (!on) {
        // Hiding again, or leaving system backups, only takes exposure away.
        [self apply:row on:NO toggle:toggle];
        return;
    }
    BOOL show = row == WQMBackupStorageRowShowInFiles;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:show ? WQML(@"BACKUP_STORAGE_SHOW_CONFIRM_TITLE", @"在“文件”App 中显示备份？")
                                      : WQML(@"BACKUP_STORAGE_SYSTEM_CONFIRM_TITLE", @"把备份包含在系统备份中？")
                         message:show ? WQML(@"BACKUP_STORAGE_SHOW_CONFIRM_MESSAGE", @"未加密的备份可被“文件”App 和电脑直接读取。")
                                      : WQML(@"BACKUP_STORAGE_SYSTEM_CONFIRM_MESSAGE", @"备份会随 iCloud 或电脑备份保存，并占用相应空间。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        [toggle setOn:NO animated:YES];
    }]];
    UIAlertAction *confirm = [UIAlertAction
        actionWithTitle:show ? WQML(@"BACKUP_STORAGE_SHOW_CONFIRM", @"显示") : WQML(@"BACKUP_STORAGE_SYSTEM_CONFIRM", @"包含")
                  style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [self apply:row on:YES toggle:toggle];
    }];
    [alert addAction:confirm];
    alert.preferredAction = confirm;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)apply:(WQMBackupStorageRow)row on:(BOOL)on toggle:(UISwitch *)toggle
{
    // Checked again: something may have started while the alert was up.
    if ([self.class blockedReason]) {
        [toggle setOn:!on animated:YES];
        [self refresh];
        return;
    }
    NSError *error = nil;
    BOOL done = row == WQMBackupStorageRowShowInFiles
        ? [WQMBackupStorage setShowsInFiles:on error:&error]
        : [WQMBackupStorage setIncludedInSystemBackup:on error:&error];
    if (!done) {
        [toggle setOn:!on animated:YES];
        NSString *message = error.code == WQMBackupStorageErrorVisibleFolderExists
            ? WQML(@"BACKUP_STORAGE_ERROR_EXISTS", @"“文件”App 的 WQManager 中已有名为 WQManager Backups 的文件夹，请先移走或改名。")
            : [NSString stringWithFormat:WQML(@"BACKUP_STORAGE_ERROR_FAILED", @"没有切换成功：%@"),
               [error.userInfo[NSUnderlyingErrorKey] localizedDescription] ?: @""];
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"BACKUP_STORAGE_ERROR_TITLE", @"无法切换") message:message];
        return;
    }
    [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    // The library's records now carry the new path.
    [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
    [self refresh];
}

@end
