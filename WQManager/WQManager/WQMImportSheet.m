#import "WQMImportSheet.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupArchiveService.h"
#import "WQMKeySetup.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMPasswordFields.h"
#import "WQMSealedPackage.h"
#import "WQMTheme.h"
#import "WQAppsSupport.h"
#import <LocalAuthentication/LocalAuthentication.h>

@interface WQMImportSheet () <UIAdaptivePresentationControllerDelegate>
@end

@implementation WQMImportSheet {
    NSURL *_url;
    NSString *_subtitle;
    void (^_completion)(WQMBackupRecord *);
    WQMBackupRecord *_imported;
    WQMPasswordFields *_fields;
    UIButton *_import;
    NSUInteger _wrongTries;
    BOOL _working;
    WQMFlowBar *_bar;
    UILabel *_line;
    NSURL *_sourceURL;
    BOOL _ownsSource;
#if DEBUG
    NSString *_debugPage;
#endif
}

+ (void)importPackageAtURL:(NSURL *)url from:(UIViewController *)host completion:(void (^)(WQMBackupRecord *))completion
{
    WQMImportSheet *sheet = [[WQMImportSheet alloc] initWithNibName:nil bundle:nil];
    sheet->_url = url;
    sheet->_completion = [completion copy];
    sheet.presentationController.delegate = sheet;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    unsigned long long bytes = WQMAppsSupportTreeSize(url.path);
    if (scoped) [url stopAccessingSecurityScopedResource];
    sheet->_subtitle = bytes ? [NSString stringWithFormat:@"%@ · %@", url.lastPathComponent, WQMFormatBytes(bytes)] : url.lastPathComponent;
    [host presentViewController:sheet animated:YES completion:nil];
}

#if DEBUG
- (instancetype)initForDebugPage:(NSString *)page
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _debugPage = [page copy];
    _subtitle = [NSString stringWithFormat:@"示例App_20261209-215100.wqbackup · %@", WQMFormatBytes(812ULL * 1000 * 1000)];
    return self;
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];
#if DEBUG
    if ([_debugPage isEqualToString:@"running"]) { [self showRunning]; _bar.fraction = 0.58; return; }
#endif
    [self showEnter];
#if DEBUG
    if ([_debugPage isEqualToString:@"wrong"]) {
        [_fields rejectWithMessage:WQML(@"SEALED_ERROR_PASSWORD", @"密码不正确，没有导入任何内容。") waitSeconds:2];
    }
#endif
}

- (void)cleanupPreparedSource
{
    if (_ownsSource && _sourceURL) [NSFileManager.defaultManager removeItemAtURL:_sourceURL error:nil];
    _sourceURL = nil;
    _ownsSource = NO;
}

- (void)dealloc
{
    [self cleanupPreparedSource];
}

- (void)closeTapped
{
    if (_working) return;
    [_fields clear];
    void (^completion)(WQMBackupRecord *) = _completion;
    _completion = nil;
    WQMBackupRecord *imported = _imported;
    [self cleanupPreparedSource];
    [self dismissViewControllerAnimated:YES completion:^{ if (completion) completion(imported); }];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController
{
    void (^completion)(WQMBackupRecord *) = _completion;
    _completion = nil;
    [self cleanupPreparedSource];
    if (completion) completion(_imported);
}

- (void)showEnter
{
    UIView *header = [self headerWithTitle:WQML(@"IMPORT_SEALED_TITLE", @"导入加密备份") subtitle:_subtitle closable:YES];
    UILabel *about = WQMFlowLabel(WQML(@"IMPORT_SEALED_NOTE", @"输入导出时设置的密码。"), 13.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    _fields = [[WQMPasswordFields alloc] initForNewPassword:NO placeholder:WQML(@"EXPORT_PASSWORD", @"导出密码")];
    __weak typeof(self) weakSelf = self;
    _import = WQMFlowButton(WQML(@"IMPORT_ACTION", @"导入"), YES, ^{ [weakSelf check]; });
    _import.accessibilityIdentifier = @"import.go";
    _import.enabled = NO;
    __weak UIButton *weakButton = _import;
    _fields.changed = ^(BOOL acceptable) { weakButton.enabled = acceptable; };
    _fields.submitted = ^{ [weakSelf check]; };
    UIStackView *page = [self column:@[header, about, _fields, self.spacer, _import]];
    page.accessibilityIdentifier = @"import.password";
    [self showPage:page];
    [_fields focus];
}

- (void)setBusy:(BOOL)busy
{
    _working = busy;
    self.modalInPresentation = busy;
    UIButtonConfiguration *configuration = _import.configuration;
    configuration.showsActivityIndicator = busy;
    _import.configuration = configuration;
    _import.enabled = !busy && _fields.acceptable;
}

/// The password first: nothing is copied, and no key is made, for a wrong one.
- (void)check
{
    if (_working || !_fields.acceptable) return;
    [self setBusy:YES];
    __weak typeof(self) weakSelf = self;
    if (!_sourceURL) {
        [WQMBackupArchiveService prepareImportSourceAtURL:_url completion:^(NSURL *source, BOOL temporary, NSError *error) {
            typeof(self) self = weakSelf;
            if (!self) {
                if (temporary && source) [NSFileManager.defaultManager removeItemAtURL:source error:nil];
                return;
            }
            [self setBusy:NO];
            if (error || !source) {
                [self->_fields showError:[WQMSealedPackage messageForError:error]];
                return;
            }
            self->_sourceURL = source;
            self->_ownsSource = temporary;
            [self check];
        }];
        return;
    }
    NSString *password = _fields.password;
    NSURL *url = _sourceURL;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = [WQMBackupArchiveService checkSealedPassword:password forURL:url];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            [self setBusy:NO];
            if (!error) {
                [self takeKeyThenImport:password];
                return;
            }
            if (error.code == WQMSealedPackageErrorWrongPassword) {
                NSUInteger wait = (NSUInteger)1 << MIN(self->_wrongTries, (NSUInteger)8);
                self->_wrongTries++;
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeError];
                [self->_fields rejectWithMessage:[WQMSealedPackage messageForError:error] waitSeconds:wait];
                return;
            }
            [self->_fields showError:[WQMSealedPackage messageForError:error]];
        });
    });
}

- (void)takeKeyThenImport:(NSString *)password
{
    __weak typeof(self) weakSelf = self;
    [WQMKeySetup obtainKeyFrom:self reason:WQML(@"VERIFY_REASON_IMPORT", @"导入加密的备份")
                    completion:^(NSMutableData *key, NSUInteger version, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || !key) {
            if (key) [key resetBytesInRange:NSMakeRange(0, key.length)];
            if (self && error && error.code != LAErrorUserCancel) [self->_fields showError:[WQMKeySetup messageForKeyError:error]];
            return;
        }
        [self runWithPassword:password key:key version:version];
        [key resetBytesInRange:NSMakeRange(0, key.length)];
    }];
}

- (void)runWithPassword:(NSString *)password key:(NSData *)key version:(NSUInteger)version
{
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [_fields showError:WQML(@"OPERATION_BUSY_MESSAGE", @"请等待当前操作完成后再试。")];
        return;
    }
    _working = YES;
    self.modalInPresentation = YES;
    [_fields clear];
    [self showRunning];
    __weak typeof(self) weakSelf = self;
    __block CFAbsoluteTime shown = 0;
    [[WQMBackupArchiveService new] importSealedBackupAtURL:(_sourceURL ?: _url) password:password deviceKey:key keyVersion:version
                                                  progress:^(double fraction) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - shown < 0.1 && fraction < 1) return;
        shown = now;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            self->_bar.fraction = fraction;
            self->_line.text = [NSString stringWithFormat:WQML(@"IMPORT_CHECKING", @"校验全部内容 · %.0f%%"), fraction * 100];
        });
    } completion:^(WQMBackupRecord *backup, NSError *error) {
        [WQMLongOperationBanner.shared releaseQuietOperation];
        typeof(self) self = weakSelf;
        if (!self) return;
        self->_working = NO;
        self.modalInPresentation = NO;
        if (!backup) {
            NSString *message = [WQMSealedPackage messageForError:error];
            [self closeTapped];
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"IMPORT_FAILED_TITLE", @"导入失败") message:message];
            return;
        }
        [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
        self->_imported = backup;
        [self closeTapped];
    }];
}

- (void)showRunning
{
    UIView *header = [self headerWithTitle:WQML(@"IMPORT_PROGRESS_TITLE", @"正在导入") subtitle:_subtitle closable:NO];
    _bar = [WQMFlowBar new];
    _bar.fillColor = UIColor.systemBlueColor;
    _line = WQMFlowLabel(WQML(@"IMPORT_CHECKING_START", @"校验全部内容"), 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UILabel *note = WQMFlowLabel(WQML(@"IMPORT_SEALED_SAFE", @"全部校验通过才存入备份列表；中途失败不留下任何东西。"),
                                 12.5, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    UIStackView *page = [self column:@[header, _bar, _line, note]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"import.running";
    [self showPage:page];
}

@end
