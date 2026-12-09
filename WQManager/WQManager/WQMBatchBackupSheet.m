#import "WQMBatchBackupSheet.h"
#import "WQMAlertPresenter.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeySetup.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQMPlainBackupRisk.h"
#import "WQMTheme.h"

static NSString *const kWQMBatchEncryptDefaultKey = @"WQMBatchBackupEncrypt";

@implementation WQMBatchBackupSheet {
    NSString *_title;
    NSString *_subtitle;
    NSArray<NSString *> *_names;
    unsigned long long _bytes;
    NSString *_actionTitle;
    NSNumber *_fixed;
    BOOL _encrypt;
    WQMFlowOption *_encryptOption;
    WQMFlowOption *_plainOption;
}

+ (BOOL)defaultEncrypt
{
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:kWQMBatchEncryptDefaultKey];
    return [stored isKindOfClass:NSNumber.class] ? [stored boolValue] : YES;
}

- (instancetype)initWithTitle:(NSString *)title subtitle:(NSString *)subtitle names:(NSArray<NSString *> *)names
                        bytes:(unsigned long long)bytes actionTitle:(NSString *)actionTitle fixedEncrypt:(NSNumber *)fixedEncrypt
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _title = [title copy];
    _subtitle = [subtitle copy];
    _names = [names copy];
    _bytes = bytes;
    _actionTitle = [actionTitle copy];
    _fixed = fixedEncrypt;
    _encrypt = fixedEncrypt ? fixedEncrypt.boolValue : WQMBatchBackupSheet.defaultEncrypt;
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [self showChoice];
}

- (void)closeTapped
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark Choice

/// "示例 App、另一个 App、第三个 App 等 6 个"
- (NSString *)namesLine
{
    NSUInteger shown = MIN(_names.count, (NSUInteger)3);
    NSString *list = [[_names subarrayWithRange:NSMakeRange(0, shown)] componentsJoinedByString:WQML(@"LIST_SEPARATOR", @"、")];
    return _names.count > shown
        ? [NSString stringWithFormat:WQML(@"BATCH_SHEET_NAMES_MORE", @"%@ 等 %lu 个"), list, (unsigned long)_names.count]
        : list;
}

- (void)showChoice
{
    UIView *header = [self headerWithTitle:_title subtitle:_subtitle closable:YES];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    if (WQMKeyAuthenticator.passcodeMissing && (!_fixed || _fixed.boolValue)) {
        [views addObject:WQMFlowChip(UIColor.systemOrangeColor, @"!", WQML(@"NO_PASSCODE_TITLE", @"这台手机没有设置锁屏密码"),
                                     WQML(@"NO_PASSCODE_DETAIL", @"备份的保护会变弱。建议在 设置 › 面容 ID 与密码 中设置。"))];
    }
    if (_fixed) {
        // Resuming or retrying: the batch keeps what it was started with.
        [views addObject:_fixed.boolValue
            ? WQMFlowChip(UIColor.systemGreenColor, @"✓", WQML(@"BATCH_SHEET_FIXED_ENCRYPT", @"这一批是加密备份"),
                          WQML(@"BACKUP_FLOW_ENCRYPT_LINE", @"只有这台手机能打开"))
            : WQMFlowChip(UIColor.systemOrangeColor, @"!", WQML(@"BATCH_SHEET_FIXED_PLAIN", @"这一批是不加密的备份"),
                          WQML(@"BACKUP_FLOW_PLAIN_LINE", @"拿到备份文件就能读"))];
    } else {
        NSString *size = WQMFormatBytes(_bytes);
        _encryptOption = [[WQMFlowOption alloc] initWithSymbol:@"lock.fill" title:WQML(@"BATCH_SHEET_ENCRYPT", @"全部加密")
                                                           tag:WQML(@"BACKUP_FLOW_RECOMMENDED", @"推荐")
                                                          line:WQML(@"BACKUP_FLOW_ENCRYPT_LINE", @"只有这台手机能打开")
                                                          cost:[NSString stringWithFormat:WQML(@"BATCH_SHEET_ENCRYPT_COST", @"另需约 %@ 空间 · 稍慢一些"), size]];
        _plainOption = [[WQMFlowOption alloc] initWithSymbol:@"lock.open" title:WQML(@"BATCH_SHEET_PLAIN", @"全部不加密") tag:nil
                                                        line:WQML(@"BACKUP_FLOW_PLAIN_LINE", @"拿到备份文件就能读")
                                                        cost:WQML(@"BACKUP_FLOW_PLAIN_COST", @"几乎不占空间 · 最快")];
        _encryptOption.accessibilityIdentifier = @"batchSheet.encrypt";
        _plainOption.accessibilityIdentifier = @"batchSheet.plain";
        [_encryptOption addTarget:self action:@selector(choseEncrypt) forControlEvents:UIControlEventTouchUpInside];
        [_plainOption addTarget:self action:@selector(chosePlain) forControlEvents:UIControlEventTouchUpInside];
        [self setEncrypt:_encrypt];
        [views addObjectsFromArray:@[_encryptOption, _plainOption]];
    }
    UILabel *names = [self note:self.namesLine];
    names.numberOfLines = 2;
    [views addObject:names];
    [views addObject:[self note:WQML(@"BATCH_SHEET_STAY", @"请先关闭所选 App，并让 WQManager 留在前台；切到后台会暂停，回来后继续。")]];
    if (!_fixed) [views addObject:[self note:WQML(@"BATCH_SHEET_REMEMBER", @"下次批量备份默认用这次的选择")]];
    __weak typeof(self) weakSelf = self;
    UIButton *start = WQMFlowButton(_actionTitle, YES, ^{ [weakSelf startTapped]; });
    start.accessibilityIdentifier = @"batchSheet.start";
    [views addObjectsFromArray:@[self.spacer, start]];
    UIStackView *page = [self column:views];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"batchSheet.choice";
    [self showPage:page];
}

- (void)setEncrypt:(BOOL)encrypt
{
    _encrypt = encrypt;
    _encryptOption.chosen = encrypt;
    _plainOption.chosen = !encrypt;
}

- (void)choseEncrypt { [WQMTheme impactHaptic:UIImpactFeedbackStyleLight]; [self setEncrypt:YES]; }
- (void)chosePlain { [WQMTheme impactHaptic:UIImpactFeedbackStyleLight]; [self setEncrypt:NO]; }

#pragma mark Starting

#if DEBUG
- (void)debugShowRisk
{
    [self loadViewIfNeeded];
    _encrypt = NO;
    [self startTapped];
}
#endif

- (void)startTapped
{
    if (_encrypt) { [self prepareKey]; return; }
    if (_fixed) { [self go]; return; }   // confirmed when the batch was started
    __weak typeof(self) weakSelf = self;
    [self showPage:[WQMPlainBackupRisk pageInSheet:self
        title:[NSString stringWithFormat:WQML(@"BATCH_SHEET_RISK_TITLE", @"不加密这 %lu 个 App 的备份？"), (unsigned long)_names.count]
        dataLine:WQML(@"BATCH_SHEET_RISK_DATA", @"备份里是这些 App 的原始数据")
        alertMessage:WQML(@"BATCH_SHEET_PLAIN_CONFIRM_MESSAGE", @"这些备份以明文保存，能访问备份文件的人都能读取它们的数据。")
        confirmed:^{ [weakSelf go]; }
        useEncryption:^{
            typeof(self) self = weakSelf;
            if (!self) return;
            self->_encrypt = YES;
            [self showChoice];
        }]];
}

/// The key, as for a single encrypted backup: made after the protection question the first
/// time, else verified once for the whole batch when verification is on.
- (void)prepareKey
{
    if (WQMKeySetup.keyLostWithBackups) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"KEY_CREATE_FAILED_TITLE", @"没能创建加密密钥")
                                         message:[WQMKeySetup messageForKeyError:[NSError errorWithDomain:WQMKeyStoreErrorDomain
                                                                                                    code:WQMKeyStoreErrorLost userInfo:nil]]];
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^make)(BOOL) = ^(BOOL verification) {
        [WQMKeySetup makeKeyWithVerification:verification replacingLost:NO completion:^(BOOL made, NSError *error) {
            if (made) [weakSelf go];
            else if (error) [WQMAlertPresenter presentAlertWithTitle:WQML(@"KEY_CREATE_FAILED_TITLE", @"没能创建加密密钥")
                                                             message:[WQMKeySetup messageForKeyError:error]];
        }];
    };
    if (WQMKeySetup.needsKey) {
        if (WQMKeyAuthenticator.deviceProof == WQMDeviceProofNone) { make(NO); return; }
        [self showPage:[WQMKeySetup protectionPageInSheet:self proof:WQMKeyAuthenticator.deviceProof name:WQMKeyAuthenticator.proofName
                                                   choice:^(BOOL verification) { make(verification); }]];
        return;
    }
    [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_BATCH", @"创建加密的批量备份")
                                       completion:^(BOOL allowed, NSError *error) {
        if (allowed) [weakSelf go];
        else [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
    }];
}

- (void)go
{
    BOOL encrypt = _encrypt;
    if (!_fixed) [NSUserDefaults.standardUserDefaults setBool:encrypt forKey:kWQMBatchEncryptDefaultKey];
    void (^start)(BOOL) = self.startHandler;
    self.startHandler = nil;
    [self dismissViewControllerAnimated:YES completion:^{ if (start) start(encrypt); }];
}

@end
