#import "WQMExportSheet.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupStore.h"
#import "WQMEncryptedBackupReader.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMPasswordFields.h"
#import "WQMPlainBackupRisk.h"
#import "WQMSealedPackage.h"
#import "WQMTheme.h"
#import <LocalAuthentication/LocalAuthentication.h>

/// The system share sheet for a prepared package; the package goes when sharing ends.
static void WQMShareExport(NSURL *url, UIViewController *host, UIView *sourceView)
{
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    UIView *anchor = sourceView ?: host.view;
    share.popoverPresentationController.sourceView = anchor;
    share.popoverPresentationController.sourceRect = anchor.bounds;
    share.completionWithItemsHandler = ^(UIActivityType __unused type, BOOL __unused completed,
                                         NSArray *__unused items, NSError *__unused activityError) {
        [NSFileManager.defaultManager removeItemAtURL:url.URLByDeletingLastPathComponent error:nil];
    };
    [WQMAlertPresenter presentViewController:share animated:YES completion:nil];
}

@implementation WQMExportSheet {
    WQMBackupRecord *_backup;
    __weak UIViewController *_host;
    __weak UIView *_sourceView;
    BOOL _encrypt;
    BOOL _running;
    WQMFlowOption *_sealedOption;
    WQMFlowOption *_plainOption;
    WQMPasswordFields *_fields;
    UIButton *_export;
    WQMFlowBar *_bar;
#if DEBUG
    NSString *_debugPage;
#endif
}

+ (void)exportBackup:(WQMBackupRecord *)backup from:(UIViewController *)host sourceView:(UIView *)sourceView
{
    if (!backup || !host) return;
    WQMExportSheet *sheet = [[WQMExportSheet alloc] initWithNibName:nil bundle:nil];
    sheet->_backup = backup;
    sheet->_host = host;
    sheet->_sourceView = sourceView;
    sheet->_encrypt = YES;
    [host presentViewController:sheet animated:YES completion:nil];
}

#if DEBUG
- (instancetype)initForDebugPage:(NSString *)page
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _debugPage = [page copy];
    _encrypt = YES;
    return self;
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];
#if DEBUG
    if (_debugPage) {
        if ([_debugPage isEqualToString:@"choice"]) [self showChoice];
        else if ([_debugPage isEqualToString:@"risk"]) [self showRisk];
        else if ([_debugPage isEqualToString:@"running"]) { [self showRunning]; _bar.fraction = 0.58; }
        else [self showPassword];
        return;
    }
#endif
    if (_backup.encrypted) [self showPassword];
    else [self showChoice];
}

- (void)closeTapped
{
    if (_running) return;
    [_fields clear];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)subtitle
{
#if DEBUG
    if (_debugPage) return [NSString stringWithFormat:@"%@ · %@", @"示例 App", WQMFormatBytes(812ULL * 1000 * 1000)];
#endif
    NSString *name = _backup.displayName.length ? _backup.displayName : _backup.bundleIdentifier;
    return _backup.totalBytes ? [NSString stringWithFormat:@"%@ · %@", name, WQMFormatBytes(_backup.totalBytes)] : name;
}

#pragma mark Pages

- (void)showChoice
{
    UIView *header = [self headerWithTitle:WQML(@"EXPORT_TITLE", @"导出这份备份")
                                  subtitle:[NSString stringWithFormat:WQML(@"EXPORT_PLAIN_SUBTITLE", @"%@ · 未加密"), self.subtitle]
                                  closable:YES];
    _sealedOption = [[WQMFlowOption alloc] initWithSymbol:@"lock.fill" title:WQML(@"EXPORT_SEALED", @"用密码加密导出")
                                                      tag:WQML(@"BACKUP_FLOW_RECOMMENDED", @"推荐")
                                                     line:WQML(@"EXPORT_SEALED_LINE", @"收到的人输入密码才能导入")
                                                     cost:WQML(@"EXPORT_SEALED_COST", @"要把内容重新写一遍，比不加密慢一些")];
    _plainOption = [[WQMFlowOption alloc] initWithSymbol:@"lock.open" title:WQML(@"EXPORT_PLAIN", @"不加密导出") tag:nil
                                                    line:WQML(@"EXPORT_PLAIN_LINE", @"谁拿到文件都能看到里面的内容")
                                                    cost:WQML(@"EXPORT_PLAIN_COST", @"最快")];
    _sealedOption.accessibilityIdentifier = @"export.sealed";
    _plainOption.accessibilityIdentifier = @"export.plain";
    [_sealedOption addTarget:self action:@selector(choseSealed) forControlEvents:UIControlEventTouchUpInside];
    [_plainOption addTarget:self action:@selector(chosePlain) forControlEvents:UIControlEventTouchUpInside];
    [self setEncrypt:_encrypt];
    __weak typeof(self) weakSelf = self;
    UIButton *next = WQMFlowButton(WQML(@"CONTINUE", @"继续"), YES, ^{
        typeof(self) self = weakSelf;
        if (!self) return;
        if (self->_encrypt) [self showPassword];
        else [self showRisk];
    });
    next.accessibilityIdentifier = @"export.continue";
    UIStackView *page = [self column:@[header, _sealedOption, _plainOption, self.spacer, next]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"export.choice";
    [self showPage:page];
}

- (void)setEncrypt:(BOOL)encrypt
{
    _encrypt = encrypt;
    _sealedOption.chosen = encrypt;
    _plainOption.chosen = !encrypt;
}

- (void)choseSealed { [WQMTheme impactHaptic:UIImpactFeedbackStyleLight]; [self setEncrypt:YES]; }
- (void)chosePlain { [WQMTheme impactHaptic:UIImpactFeedbackStyleLight]; [self setEncrypt:NO]; }

- (void)showRisk
{
    __weak typeof(self) weakSelf = self;
    UIView *page = [WQMPlainBackupRisk pageInSheet:self
        title:WQML(@"EXPORT_PLAIN", @"不加密导出")
        dataLine:WQML(@"EXPORT_RISK_DATA", @"导出的文件里是 App 的全部数据")
        risks:@[WQML(@"EXPORT_RISK_1", @"导出或发给别人的副本，谁拿到都能读"),
                WQML(@"EXPORT_RISK_2", @"存在网盘或电脑上时，拿到的人就能拷走"),
                WQML(@"BACKUP_FLOW_RISK_3", @"被改动后无法察觉")]
        holdTitle:WQML(@"EXPORT_HOLD", @"按住 3 秒，不加密导出")
        alertTitle:WQML(@"EXPORT_PLAIN_CONFIRM_TITLE", @"确认不加密导出？")
        alertMessage:WQML(@"EXPORT_PLAIN_CONFIRM_BODY", @"谁拿到导出的文件，都能看到里面的内容。")
        alertAction:WQML(@"EXPORT_PLAIN", @"不加密导出")
        backTitle:WQML(@"EXPORT_USE_SEALED", @"改为加密导出")
        confirmed:^{ [weakSelf exportPlain]; }
        useEncryption:^{
            typeof(self) self = weakSelf;
            [self setEncrypt:YES];
            [self showPassword];
        }];
    page.accessibilityIdentifier = @"export.risk";
    [self showPage:page];
}

- (void)showPassword
{
    UIView *header = [self headerWithTitle:WQML(@"EXPORT_PASSWORD_TITLE", @"设置导出密码") subtitle:self.subtitle closable:YES];
    _fields = [[WQMPasswordFields alloc] initForNewPassword:YES placeholder:WQML(@"EXPORT_PASSWORD", @"导出密码")];
    UILabel *about = WQMFlowLabel(WQML(@"EXPORT_PASSWORD_NOTE", @"收到文件的人要输入这个密码才能导入。忘记密码就无法导入，WQManager 也无法找回。"),
                                  12.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    __weak typeof(self) weakSelf = self;
    _export = WQMFlowButton(WQML(@"EXPORT_ACTION", @"导出"), YES, ^{ [weakSelf exportSealed]; });
    _export.accessibilityIdentifier = @"export.go";
    _export.enabled = NO;
    __weak UIButton *weakButton = _export;
    _fields.changed = ^(BOOL acceptable) { weakButton.enabled = acceptable; };
    _fields.submitted = ^{ [weakSelf exportSealed]; };
    UIStackView *page = [self column:@[header, _fields, about, self.spacer, _export]];
    page.accessibilityIdentifier = @"export.password";
    [self showPage:page];
    [_fields focus];
}

- (void)showRunning
{
    UIView *header = [self headerWithTitle:WQML(@"EXPORT_SHEET_RUNNING", @"正在导出") subtitle:self.subtitle closable:NO];
    _bar = [WQMFlowBar new];
    _bar.fillColor = UIColor.systemBlueColor;
    UILabel *line = WQMFlowLabel(_backup.encrypted
                                     ? WQML(@"EXPORT_RUNNING_SEALED", @"逐段校验，再换上导出密码")
                                     : WQML(@"EXPORT_RUNNING_PLAIN", @"加密写出导出文件"),
                                 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UIStackView *page = [self column:@[header, _bar, line]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"export.running";
    [self showPage:page];
}

#pragma mark Exporting

- (void)exportSealed
{
    if (_running || !_fields.acceptable) return;
    NSString *password = _fields.password;
    if (!_backup.encrypted) { [self runSealedWithPassword:password key:nil]; return; }
    // An encrypted backup is opened with this phone's key: verified once when verification is on.
    __weak typeof(self) weakSelf = self;
    // An operation already under way keeps its verification: only one begun here is ended here.
    BOOL alreadyActive = WQMKeyAuthenticator.operationActive;
    [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_EXPORT", @"导出加密的备份") completion:^(BOOL allowed, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self) { if (allowed && !alreadyActive) [WQMKeyAuthenticator endOperation]; return; }
        if (!allowed) {
            // Cancelled by the person: nothing to tell them.
            BOOL cancelled = [error.domain isEqualToString:LAErrorDomain] &&
                (error.code == LAErrorUserCancel || error.code == LAErrorSystemCancel || error.code == LAErrorAppCancel);
            if (!cancelled) [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
            return;
        }
        NSError *keyError = nil;
        NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&keyError];
        if (!alreadyActive) [WQMKeyAuthenticator endOperation];
        if (!key) {
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"EXPORT_FAILED_TITLE", @"导出失败") message:[WQMEncryptedBackupReader messageForError:keyError]];
            return;
        }
        [self runSealedWithPassword:password key:key];
        [key resetBytesInRange:NSMakeRange(0, key.length)];
    }];
}

- (void)runSealedWithPassword:(NSString *)password key:(NSData *)key
{
    // Not under a backup, restore or key reset.
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                         message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return;
    }
    _running = YES;
    self.modalInPresentation = YES;
    [_fields clear];
    [self showRunning];
    __weak typeof(self) weakSelf = self;
    __block CFAbsoluteTime shown = 0;
    [[WQMBackupArchiveService new] prepareSealedExportForBackup:_backup password:password deviceKey:key progress:^(double fraction) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - shown < 0.1 && fraction < 1) return;
        shown = now;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (self) self->_bar.fraction = fraction;
        });
    } completion:^(NSURL *url, NSError *error) {
        [WQMLongOperationBanner.shared releaseQuietOperation];
        [self finishWithURL:url error:error ? [WQMSealedPackage messageForError:error] : nil];
    }];
}

- (void)exportPlain
{
    if (_running) return;
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"OPERATION_BUSY_TITLE", @"有操作正在进行")
                                         message:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return;
    }
    _running = YES;
    self.modalInPresentation = YES;
    [self showRunning];
    [[WQMBackupArchiveService new] prepareExportForBackup:_backup completion:^(NSURL *url, NSError *error) {
        [WQMLongOperationBanner.shared releaseQuietOperation];
        [self finishWithURL:url error:error.localizedDescription];
    }];
}

- (void)finishWithURL:(NSURL *)url error:(NSString *)message
{
    _running = NO;
    self.modalInPresentation = NO;
    UIViewController *host = _host;
    UIView *sourceView = _sourceView;
    [self dismissViewControllerAnimated:YES completion:^{
        if (!url) {
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"EXPORT_FAILED_TITLE", @"导出失败")
                                             message:message ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败")];
            return;
        }
        if (!host.viewIfLoaded.window) {
            [NSFileManager.defaultManager removeItemAtURL:url.URLByDeletingLastPathComponent error:nil];
            return;
        }
        WQMShareExport(url, host, sourceView);
    }];
}

@end
