#import "WQMBackupEncryptionViewController.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"
#import "WQMFlowKit.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeyResetViewController.h"
#import "WQMRecoveryPassword.h"
#import "WQMRecoveryPasswordSheet.h"
#import "WQMKeySetup.h"
#import "WQMKeyStore.h"
#import <LocalAuthentication/LocalAuthentication.h>

typedef NS_ENUM(NSInteger, WQMBackupEncryptionSection) {
    WQMBackupEncryptionSectionKey = 0,
    WQMBackupEncryptionSectionKeyAction,
};

typedef NS_ENUM(NSInteger, WQMEncryptionRow) {
    WQMEncryptionRowKey = 0,
    WQMEncryptionRowNoPasscode,
    WQMEncryptionRowVerify,
    WQMEncryptionRowPassword,
};

@interface WQMBackupEncryptionViewController ()
@property (nonatomic) NSUInteger generation;
// The encryption key as last looked up.
@property (nonatomic) WQMKeyStoreState keyState;
@property (nonatomic) BOOL keyHardware;
@property (nonatomic) BOOL keyVerification;
@property (nonatomic) BOOL keyChangePending;
@property (nonatomic) BOOL passcodeMissing;
@property (nonatomic) NSUInteger encryptedCount;
@property (nonatomic, copy) NSArray<NSNumber *> *encryptionRows;
// The recovery password (§5.7): set for the current key; any in the library (for a lost key);
// one of another key that backups still need, with the key here (it was replaced, or a recovery
// left some behind).
@property (nonatomic) BOOL recoverySet;
@property (nonatomic) BOOL recoveryFound;
@property (nonatomic) BOOL recoveryOfOtherKey;
@end

@implementation WQMBackupEncryptionViewController

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"BACKUP_ENCRYPTION_TITLE", @"备份加密");
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    // Both are posted from background queues too (a backup, a restore, a key reset finishing).
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshSoon)
                                               name:WQMBackupStoreDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshSoon)
                                               name:WQMKeyStoreDidChangeNotification object:nil];
    // A passcode set or removed in Settings, or the phone unlocked.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh)
                                               name:UIApplicationWillEnterForegroundNotification object:nil];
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

- (void)refreshKey
{
    self.keyState = WQMKeyStore.state;
    BOOL ready = self.keyState == WQMKeyStoreStateReady;
    self.keyHardware = ready && WQMKeyStore.enclaveProtected;
    self.keyVerification = ready && WQMKeyStore.verificationEnabled;
    self.keyChangePending = ready && WQMKeyStore.hasPendingKeyChange;
    self.passcodeMissing = WQMKeyAuthenticator.passcodeMissing;
#if DEBUG
    // UI checks: WQM_UI_KEY_STATE=ok|nopass|lost|none|pending.
    const char *debug = getenv("WQM_UI_KEY_STATE");
    if (debug) {
        NSString *state = @(debug);
        self.keyState = [state isEqual:@"lost"] ? WQMKeyStoreStateLost : [state isEqual:@"none"] ? WQMKeyStoreStateNone : WQMKeyStoreStateReady;
        self.keyHardware = self.keyState == WQMKeyStoreStateReady;
        self.passcodeMissing = [state isEqual:@"nopass"];
        self.keyVerification = [state isEqual:@"ok"] || [state isEqual:@"pending"];
        self.keyChangePending = [state isEqual:@"pending"];
        self.encryptedCount = [state isEqual:@"lost"] ? 3 : 5;
    }
#endif
    self.recoverySet = ready && WQMRecoveryPassword.isSet;
    self.recoveryFound = WQMRecoveryPassword.hasAnyFile;
    self.recoveryOfOtherKey = ready && self.recoveryFound && WQMRecoveryPassword.hasFileForOtherKey;
#if DEBUG
    if (debug) {
        self.recoverySet = [@(debug) isEqual:@"ok"];
        self.recoveryFound = [@(debug) isEqual:@"lost"];
        self.recoveryOfOtherKey = NO;
    }
#endif
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(WQMEncryptionRowKey)];
    if (self.passcodeMissing) [rows addObject:@(WQMEncryptionRowNoPasscode)];
    [rows addObjectsFromArray:@[@(WQMEncryptionRowVerify), @(WQMEncryptionRowPassword)]];
    self.encryptionRows = rows;
}

- (BOOL)showsKeyAction
{
    return self.keyState == WQMKeyStoreStateReady || self.keyState == WQMKeyStoreStateLost;
}

/// The key now; how many backups are encrypted when the library has been read.
- (void)refresh
{
    [self refreshKey];
    [self.tableView reloadData];
    self.generation += 1;
    NSUInteger generation = self.generation;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSUInteger encrypted = 0;
        for (WQMBackupRecord *backup in WQMBackupStore.allBackups) encrypted += backup.encrypted;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self.generation != generation) return;
#if DEBUG
            if (getenv("WQM_UI_KEY_STATE")) return;
#endif
            self.encryptedCount = encrypted;
            [self.tableView reloadData];
        });
    });
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch ((WQMBackupEncryptionSection)section) {
        case WQMBackupEncryptionSectionKey: return (NSInteger)self.encryptionRows.count;
        case WQMBackupEncryptionSectionKeyAction: return self.showsKeyAction ? (self.offersRecovery ? 2 : 1) : 0;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    // Under the last group there is.
    BOOL last = section == (self.showsKeyAction ? WQMBackupEncryptionSectionKeyAction : WQMBackupEncryptionSectionKey);
    return last ? WQML(@"BACKUP_STORAGE_KEY_FOOTER", @"密钥只在这台手机上，删除 WQManager 会连同备份一起删除。") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section == WQMBackupEncryptionSectionKeyAction) {
        return self.offersRecovery && indexPath.row == 0 ? [self recoverActionCell] : [self keyActionCell];
    }
    return [self encryptionCellForRow:(WQMEncryptionRow)self.encryptionRows[(NSUInteger)indexPath.row].integerValue];
}

#pragma mark - Encryption

/// A small rounded label on the key card.
- (UILabel *)pill:(NSString *)text tint:(UIColor *)tint
{
    UILabel *pill = [UILabel new];
    pill.text = [NSString stringWithFormat:@"  %@  ", text];
    pill.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    pill.textColor = tint;
    pill.backgroundColor = [tint colorWithAlphaComponent:0.14];
    pill.layer.cornerRadius = 9;
    pill.clipsToBounds = YES;
    [pill.heightAnchor constraintEqualToConstant:20].active = YES;
    [pill setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [pill setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return pill;
}

- (UITableViewCell *)keyCardCell
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    NSString *symbol = @"key.fill", *title, *detail;
    UIColor *tint = UIColor.systemGreenColor;
    NSMutableArray<UILabel *> *pills = [NSMutableArray new];
    switch (self.keyState) {
        case WQMKeyStoreStateLost:
            symbol = @"exclamationmark.triangle.fill";
            tint = UIColor.systemRedColor;
            title = WQML(@"KEY_CARD_LOST", @"加密密钥已丢失");
            detail = self.encryptedCount
                ? [NSString stringWithFormat:WQML(@"KEY_CARD_LOST_DETAIL", @"%lu 份加密备份打不开了。可能是重新安装了 App 或抹掉了手机。"),
                   (unsigned long)self.encryptedCount]
                : WQML(@"KEY_CARD_LOST_EMPTY", @"可能是重新安装了 App 或抹掉了手机。下次加密备份时会生成新的密钥。");
            if (self.encryptedCount) {
                [pills addObject:[self pill:[NSString stringWithFormat:WQML(@"KEY_CARD_UNOPENABLE", @"%lu 份打不开"),
                                             (unsigned long)self.encryptedCount] tint:UIColor.systemRedColor]];
            }
            cell.backgroundColor = [UIColor.systemRedColor colorWithAlphaComponent:0.10];
            break;
        case WQMKeyStoreStateNone:
            symbol = @"key";
            tint = UIColor.secondaryLabelColor;
            title = WQML(@"KEY_CARD_NONE", @"还没有加密密钥");
            detail = WQML(@"KEY_CARD_NONE_DETAIL", @"第一次做加密备份时生成，只保存在这台手机");
            break;
        case WQMKeyStoreStateUnavailable:
            symbol = @"lock.fill";
            tint = UIColor.secondaryLabelColor;
            title = WQML(@"KEY_CARD_UNAVAILABLE", @"暂时读不到加密密钥");
            detail = WQML(@"KEY_CARD_UNAVAILABLE_DETAIL", @"手机锁定时读不到。解锁后再打开这一页。");
            break;
        case WQMKeyStoreStateReady:
            title = WQML(@"KEY_CARD_TITLE", @"加密密钥");
            detail = self.keyChangePending ? WQML(@"KEY_CARD_PENDING", @"上次重置还没完成，完成后已有加密备份都用新密钥")
                                           : WQML(@"KEY_CARD_DETAIL", @"只保存在这台手机");
            if (self.keyHardware) [pills addObject:[self pill:WQML(@"KEY_CARD_HARDWARE", @"硬件保护") tint:UIColor.systemGreenColor]];
            if (self.keyVerification) {
                [pills addObject:[self pill:[NSString stringWithFormat:WQML(@"KEY_CARD_VERIFY_ON", @"%@验证已开启"), WQMKeyAuthenticator.proofName]
                                       tint:UIColor.systemGreenColor]];
            }
            if (self.passcodeMissing) [pills addObject:[self pill:WQML(@"KEY_CARD_NO_PASSCODE", @"没有锁屏密码") tint:UIColor.systemOrangeColor]];
            break;
    }
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightSemibold]]];
    icon.tintColor = tint;
    icon.contentMode = UIViewContentModeCenter;
    [icon.widthAnchor constraintEqualToConstant:34].active = YES;
    UILabel *titleLabel = WQMFlowLabel(title, 16, UIFontWeightSemibold, WQMTheme.textPrimaryColor);
    UILabel *detailLabel = WQMFlowLabel(detail, 13, UIFontWeightRegular, WQMTheme.textSecondaryColor);
    NSMutableArray<UIView *> *texts = [NSMutableArray arrayWithObjects:titleLabel, detailLabel, nil];
    if (pills.count) {
        NSMutableArray<UIView *> *items = [NSMutableArray arrayWithArray:pills];
        [items addObject:[UIView new]];   // pills keep their width, the rest is space
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:items];
        row.spacing = 6;
        [texts addObject:row];
    }
    UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:texts];
    column.axis = UILayoutConstraintAxisVertical;
    column.spacing = 3;
    [column setCustomSpacing:8 afterView:detailLabel];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, column]];
    stack.spacing = 12;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:stack];
    UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:14],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-14],
    ]];
    cell.accessibilityIdentifier = @"backupStorage.keyCard";
    return cell;
}

- (UITableViewCell *)encryptionCellForRow:(WQMEncryptionRow)row
{
    if (row == WQMEncryptionRowKey) return [self keyCardCell];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (row == WQMEncryptionRowNoPasscode) {
        UIView *chip = WQMFlowChip(UIColor.systemOrangeColor, @"!", WQML(@"NO_PASSCODE_TITLE", @"这台手机没有设置锁屏密码"),
                                   WQML(@"NO_PASSCODE_DETAIL", @"备份的保护会变弱。建议在 设置 › 面容 ID 与密码 中设置。"));
        chip.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:chip];
        UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [chip.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [chip.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [chip.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
            [chip.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        ]];
        return cell;
    }
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.color = WQMTheme.textPrimaryColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    if (row == WQMEncryptionRowVerify) {
        content.image = [UIImage systemImageNamed:@"checkmark.shield.fill"];
        content.imageProperties.tintColor = UIColor.systemIndigoColor;
        content.text = WQML(@"KEY_VERIFY_TITLE", @"打开加密备份前验证");
        NSString *why = nil;
        if (self.keyState == WQMKeyStoreStateNone) why = WQML(@"KEY_VERIFY_NONE", @"第一次做加密备份时设置");
        else if (self.keyState == WQMKeyStoreStateLost) why = WQML(@"KEY_VERIFY_LOST", @"先生成新的加密密钥");
        else if (self.keyState == WQMKeyStoreStateUnavailable) why = WQML(@"KEY_VERIFY_LOCKED", @"解锁后可以更改");
        else if (self.passcodeMissing && !self.keyVerification) why = WQML(@"KEY_VERIFY_NO_PASSCODE", @"这台手机没有设置锁屏密码，开不了验证");
        else if (!self.keyHardware) why = WQML(@"KEY_VERIFY_UNSUPPORTED", @"这台手机不支持");
        WQMDeviceProof proof = WQMKeyAuthenticator.deviceProof;
        content.secondaryText = why ?: (proof == WQMDeviceProofPasscode || proof == WQMDeviceProofNone
            ? WQML(@"KEY_VERIFY_DETAIL_PASSCODE", @"查看或恢复前验证锁屏密码")
            : [NSString stringWithFormat:WQML(@"KEY_VERIFY_DETAIL", @"查看或恢复前验证%@或锁屏密码"), WQMKeyAuthenticator.proofName]);
        UISwitch *toggle = [UISwitch new];
        toggle.on = self.keyVerification;
        toggle.enabled = why == nil;
        toggle.accessibilityIdentifier = @"backupStorage.verify";
        [toggle addTarget:self action:@selector(verifyToggled:) forControlEvents:UIControlEventValueChanged];
        if (why) content.textProperties.color = WQMTheme.textSecondaryColor;
        cell.accessoryView = toggle;
    } else {
        // The recovery password (§5.7): set, changed or removed with the key here; offered to
        // recover with when the key is lost and the library holds one.
        content.image = [UIImage systemImageNamed:@"key.horizontal"];
        content.imageProperties.tintColor = UIColor.systemOrangeColor;
        content.text = WQML(@"KEY_PASSWORD_TITLE", @"恢复密码");
        NSString *why = nil;
        if (self.keyState == WQMKeyStoreStateNone) why = WQML(@"KEY_PASSWORD_NONE", @"第一次做加密备份后可以设置");
        else if (self.keyState == WQMKeyStoreStateUnavailable) why = WQML(@"KEY_VERIFY_LOCKED", @"解锁后可以更改");
        else if (self.keyState == WQMKeyStoreStateLost && !self.recoveryFound) why = WQML(@"KEY_VERIFY_LOST", @"先生成新的加密密钥");
        if (why) {
            content.secondaryText = why;
            content.textProperties.color = WQMTheme.textSecondaryColor;
            content.imageProperties.tintColor = UIColor.systemGrayColor;
        } else if (self.keyState == WQMKeyStoreStateLost) {
            content.secondaryText = WQML(@"KEY_PASSWORD_FOUND", @"在备份库里找到恢复密码，可以用它找回");
        } else {
            content.secondaryText = WQML(@"KEY_PASSWORD_DETAIL", @"密钥丢失时用它打开加密备份");
        }
        UILabel *value = [self pill:self.recoverySet ? WQML(@"KEY_PASSWORD_SET", @"已设置") : WQML(@"KEY_PASSWORD_UNSET", @"未设置")
                               tint:self.recoverySet ? UIColor.systemGreenColor : UIColor.secondaryLabelColor];
        if (!why) {
            UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"
                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
            chevron.tintColor = UIColor.tertiaryLabelColor;
            UIStackView *accessory = [[UIStackView alloc] initWithArrangedSubviews:@[value, chevron]];
            accessory.spacing = 8;
            accessory.alignment = UIStackViewAlignmentCenter;
            accessory.frame = (CGRect){CGPointZero, [accessory systemLayoutSizeFittingSize:UILayoutFittingCompressedSize]};
            cell.accessoryView = accessory;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            value.frame = (CGRect){CGPointZero, [value systemLayoutSizeFittingSize:UILayoutFittingCompressedSize]};
            cell.accessoryView = value;
        }
        cell.accessibilityIdentifier = @"backupStorage.recovery";
    }
    cell.contentConfiguration = content;
    return cell;
}

/// The key is lost and the library holds a recovery password: recovering comes first.
- (BOOL)offersRecovery
{
    return self.keyState == WQMKeyStoreStateLost && self.recoveryFound;
}

- (UITableViewCell *)recoverActionCell
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.image = [UIImage systemImageNamed:@"key.horizontal.fill"];
    content.imageProperties.tintColor = UIColor.systemBlueColor;
    content.text = WQML(@"KEY_ACTION_RECOVER", @"用恢复密码找回");
    content.textProperties.color = UIColor.systemBlueColor;
    content.secondaryText = self.encryptedCount
        ? [NSString stringWithFormat:WQML(@"KEY_ACTION_RECOVER_DETAIL", @"%lu 份加密备份重新能打开"), (unsigned long)self.encryptedCount]
        : WQML(@"KEY_ACTION_RECOVER_NONE", @"已有的加密备份重新能打开");
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.contentConfiguration = content;
    cell.accessibilityIdentifier = @"backupStorage.recover";
    return cell;
}

- (UITableViewCell *)keyActionCell
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.color = UIColor.systemRedColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    content.imageProperties.tintColor = UIColor.systemRedColor;
    if (self.keyState == WQMKeyStoreStateLost) {
        content.image = [UIImage systemImageNamed:@"key.fill"];
        content.text = WQML(@"KEY_ACTION_NEW", @"生成新的加密密钥");
        content.secondaryText = self.encryptedCount
            ? [NSString stringWithFormat:WQML(@"KEY_ACTION_NEW_DETAIL", @"之后的加密备份用新密钥；打不开的 %lu 份可以删除"), (unsigned long)self.encryptedCount]
            : WQML(@"KEY_RESET_DONE_NONE", @"之后的加密备份用新密钥。");
    } else if (self.keyChangePending) {
        content.image = [UIImage systemImageNamed:@"arrow.triangle.2.circlepath"];
        content.text = WQML(@"KEY_ACTION_RESUME", @"继续重置加密密钥");
        content.secondaryText = WQML(@"KEY_ACTION_RESUME_DETAIL", @"上次重置没有完成");
    } else {
        content.image = [UIImage systemImageNamed:@"arrow.triangle.2.circlepath"];
        content.text = WQML(@"KEY_ACTION_RESET", @"重置加密密钥");
        content.secondaryText = WQML(@"KEY_ACTION_RESET_DETAIL", @"换一把新密钥，已有加密备份照常能打开");
    }
    cell.contentConfiguration = content;
    cell.accessibilityIdentifier = @"backupStorage.keyAction";
    return cell;
}

- (NSIndexPath *)tableView:(UITableView *)tableView willSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section == WQMBackupEncryptionSectionKeyAction) return indexPath;
    if (indexPath.section == WQMBackupEncryptionSectionKey &&
        self.encryptionRows[indexPath.row].integerValue == WQMEncryptionRowPassword &&
        (self.keyState == WQMKeyStoreStateReady || self.offersRecovery)) return indexPath;
    return nil;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    __weak typeof(self) weakSelf = self;
    if (indexPath.section == WQMBackupEncryptionSectionKey) {
        [self recoveryRowTapped];
        return;
    }
    if (indexPath.section != WQMBackupEncryptionSectionKeyAction) return;
    if (self.offersRecovery && indexPath.row == 0) {
        [WQMKeyRecoverSheet presentFrom:self finish:^{ [weakSelf refresh]; }];
        return;
    }
    WQMKeyResetViewController *sheet = [WQMKeyResetViewController new];
    sheet.finishHandler = ^{ [weakSelf refresh]; };
    [self presentViewController:sheet animated:YES completion:nil];
}

/// The recovery password row: with the key here, set it or change it; with it lost, recover. While
/// the library holds the recovery password of another key that backups still need (the key was
/// replaced, or a recovery left some behind), both are offered, whether or not the current key
/// has one of its own.
- (void)recoveryRowTapped
{
    __weak typeof(self) weakSelf = self;
    if (self.offersRecovery) {
        [WQMKeyRecoverSheet presentFrom:self finish:^{ [weakSelf refresh]; }];
        return;
    }
    if (!self.recoveryOfOtherKey) {
        [WQMRecoveryPasswordSheet presentFrom:self finish:^{ [weakSelf refresh]; }];
        return;
    }
    UIAlertController *choice = [UIAlertController alertControllerWithTitle:WQML(@"KEY_PASSWORD_TITLE", @"恢复密码")
        message:WQML(@"KEY_PASSWORD_OLD_FOUND", @"备份库里有一个旧密钥的恢复密码，可以用它找回旧的加密备份。")
        preferredStyle:UIAlertControllerStyleActionSheet];
    [choice addAction:[UIAlertAction actionWithTitle:WQML(@"KEY_ACTION_RECOVER", @"用恢复密码找回") style:UIAlertActionStyleDefault
                                             handler:^(__unused UIAlertAction *action) {
        [WQMKeyRecoverSheet presentFrom:weakSelf finish:^{ [weakSelf refresh]; }];
    }]];
    [choice addAction:[UIAlertAction actionWithTitle:self.recoverySet ? WQML(@"RECOVERY_MANAGE", @"修改或移除恢复密码")
                                                                      : WQML(@"RECOVERY_SET_NEW", @"设置新的恢复密码")
                                               style:UIAlertActionStyleDefault
                                             handler:^(__unused UIAlertAction *action) {
        [WQMRecoveryPasswordSheet presentFrom:weakSelf finish:^{ [weakSelf refresh]; }];
    }]];
    [choice addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    NSUInteger row = [self.encryptionRows indexOfObject:@(WQMEncryptionRowPassword)];
    UITableViewCell *cell = row == NSNotFound ? nil : [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:WQMBackupEncryptionSectionKey]];
    choice.popoverPresentationController.sourceView = cell ?: self.view;
    choice.popoverPresentationController.sourceRect = cell ? cell.bounds : self.view.bounds;
    [self presentViewController:choice animated:YES completion:nil];
}

/// On or off, the owner verifies first; off is confirmed once more (§5.4).
- (void)verifyToggled:(UISwitch *)toggle
{
    BOOL on = toggle.isOn;
    [toggle setOn:!on animated:YES];   // until it is done
    __weak typeof(self) weakSelf = self;
    void (^apply)(void) = ^{
        NSString *reason = on ? WQML(@"VERIFY_REASON_TURN_ON", @"开启加密备份的验证") : WQML(@"VERIFY_REASON_TURN_OFF", @"关闭加密备份的验证");
        [WQMKeyAuthenticator verifyWithReason:reason completion:^(LAContext *context, NSError *error) {
            if (!context) {
                if (error.code != LAErrorUserCancel) {
                    [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
                }
                return;
            }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *failure = nil;
                BOOL done = [WQMKeyStore setVerificationEnabled:on context:context error:&failure];
                [context invalidate];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (done) [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
                    else [WQMAlertPresenter presentAlertWithTitle:WQML(@"KEY_VERIFY_FAILED_TITLE", @"没有更改成功")
                                                          message:[WQMKeySetup messageForKeyError:failure]];
                    [weakSelf refresh];
                });
            });
        }];
    };
    if (on) { apply(); return; }
    NSString *proofName = WQMKeyAuthenticator.proofName;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:WQML(@"PROTECT_OFF_TITLE", @"不使用%@保护？"), proofName]
                         message:WQML(@"PROTECT_OFF_MESSAGE", @"别人拿到你解锁的手机时，可以直接打开加密的备份。")
                  preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil];
    [alert addAction:cancel];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"PROTECT_OFF_CONFIRM", @"不使用") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) { apply(); }]];
    alert.preferredAction = cancel;
    [self presentViewController:alert animated:YES completion:nil];
}

@end
