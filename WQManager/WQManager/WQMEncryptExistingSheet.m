#import "WQMEncryptExistingSheet.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupService.h"
#import "WQMBackupStore.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeySetup.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMTheme.h"

@implementation WQMEncryptExistingSheet {
    WQMBackupRecord *_backup;
    WQMBackupRecord *_encrypted;
    BOOL _running;
    NSArray<UIView *> *_steps;
    WQMFlowBar *_bar;
    NSInteger _shownStep;
#if DEBUG
    NSString *_debugPage;
#endif
}

+ (BOOL)canOfferForBackup:(WQMBackupRecord *)backup
{
    return !backup.encrypted && !WQMKeySetup.keyLostWithBackups;
}

- (instancetype)initWithBackup:(WQMBackupRecord *)backup
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) _backup = backup;
    return self;
}

#if DEBUG
- (instancetype)initForDebugPage:(NSString *)page
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _debugPage = [page copy];
    return self;
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];
#if DEBUG
    if (_debugPage) {
        if ([_debugPage isEqualToString:@"running"]) { [self showRunning]; [self progress:0.58]; }
        else if ([_debugPage isEqualToString:@"done"]) [self showDone];
        else [self showConfirm];
        return;
    }
#endif
    [self showConfirm];
}

- (void)closeTapped
{
    if (_running) return;
    void (^finish)(WQMBackupRecord *) = self.finishHandler;
    self.finishHandler = nil;
    WQMBackupRecord *encrypted = _encrypted;
    [self dismissViewControllerAnimated:YES completion:^{ if (finish) finish(encrypted); }];
}

#pragma mark Pages

- (NSString *)subtitle
{
#if DEBUG
    if (_debugPage) return @"示例 App 2 · 完整备份 · 1.2 GB";
#endif
    return [NSString stringWithFormat:@"%@ · %@ · %@", _backup.displayName ?: @"", _backup.scopeName ?: @"", WQMFormatBytes(_backup.totalBytes)];
}

- (NSString *)sizeText
{
#if DEBUG
    if (_debugPage) return @"1.2 GB";
#endif
    return WQMFormatBytes(_backup.totalBytes);
}

/// The three steps, numbered; `current` is the one going on (-1 none, 3 all done).
- (UIView *)stepsAt:(NSInteger)current
{
    NSArray<NSString *> *texts = @[WQML(@"ENCRYPT_EXISTING_STEP_1", @"先核对内容和清单一致"),
                                   WQML(@"ENCRYPT_EXISTING_STEP_2", @"加密，再读回核对一遍"),
                                   WQML(@"ENCRYPT_EXISTING_STEP_3", @"删除原来未加密的这份")];
    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    [texts enumerateObjectsUsingBlock:^(NSString *text, NSUInteger index, __unused BOOL *stop) {
        [rows addObject:[self stepRow:index text:text state:current < 0 ? 0 : (NSInteger)index < current ? 2 : (NSInteger)index == current ? 1 : 3]];
    }];
    _steps = rows;
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:rows];
    card.axis = UILayoutConstraintAxisVertical;
    card.spacing = 10;
    card.layoutMargins = UIEdgeInsetsMake(13, 14, 13, 14);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = UIColor.tertiarySystemFillColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    return card;
}

/// state: 0 plain, 1 going on, 2 done, 3 waiting.
- (UIView *)stepRow:(NSUInteger)index text:(NSString *)text state:(NSInteger)state
{
    UILabel *badge = WQMFlowLabel(state == 2 ? @"✓" : [NSString stringWithFormat:@"%lu", (unsigned long)index + 1], 12, UIFontWeightBold,
                                  state == 1 || state == 2 ? UIColor.whiteColor : UIColor.systemBlueColor);
    badge.textAlignment = NSTextAlignmentCenter;
    UIView *circle = [UIView new];
    circle.backgroundColor = state == 2 ? UIColor.systemGreenColor : state == 1 ? UIColor.systemBlueColor
                                        : [UIColor.systemBlueColor colorWithAlphaComponent:0.14];
    circle.layer.cornerRadius = 11;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [circle addSubview:badge];
    [NSLayoutConstraint activateConstraints:@[
        [circle.widthAnchor constraintEqualToConstant:22], [circle.heightAnchor constraintEqualToConstant:22],
        [badge.centerXAnchor constraintEqualToAnchor:circle.centerXAnchor], [badge.centerYAnchor constraintEqualToAnchor:circle.centerYAnchor],
    ]];
    UILabel *label = WQMFlowLabel(text, 14.5, state == 1 ? UIFontWeightSemibold : UIFontWeightRegular,
                                  state == 3 ? UIColor.tertiaryLabelColor : UIColor.labelColor);
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[circle, label]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

- (void)showConfirm
{
    UIView *header = [self headerWithTitle:WQML(@"ENCRYPT_EXISTING_TITLE", @"改为加密？") subtitle:self.subtitle closable:YES];
    UIView *lock = WQMFlowChip(UIColor.systemGreenColor, @"✓", WQML(@"ENCRYPT_EXISTING_AFTER", @"之后只有这台手机能打开"),
                               WQML(@"ENCRYPT_EXISTING_KEEPS", @"备注、重要标记照旧"));
    UIView *space = WQMFlowChip(UIColor.systemBlueColor, @"i",
        [NSString stringWithFormat:WQML(@"ENCRYPT_EXISTING_SPACE", @"需要约 %@ 空闲空间"), self.sizeText],
        WQML(@"ENCRYPT_EXISTING_SPACE_DETAIL", @"完成后释放原来那份"));
    __weak typeof(self) weakSelf = self;
    UIButton *go = WQMFlowButton(WQML(@"ENCRYPT_EXISTING_ACTION", @"改为加密"), YES, ^{ [weakSelf prepareKey]; });
    go.accessibilityIdentifier = @"encryptExisting.go";
    UIButton *cancel = WQMFlowButton(WQML(@"CANCEL", @"取消"), NO, ^{ [weakSelf closeTapped]; });
    UIStackView *page = [self column:@[header, [self stepsAt:-1], lock, space, self.spacer, go, cancel]];
    page.accessibilityIdentifier = @"encryptExisting.confirm";
    [self showPage:page];
}

- (void)showRunning
{
    UIView *header = [self headerWithTitle:WQML(@"ENCRYPT_EXISTING_RUNNING", @"正在改为加密")
                                  subtitle:WQML(@"ENCRYPT_EXISTING_STAY", @"请留在这个页面") closable:NO];
    _bar = [WQMFlowBar new];
    _bar.fillColor = UIColor.systemBlueColor;
    UILabel *note = [self note:WQML(@"ENCRYPT_EXISTING_SAFE", @"中途被打断不会丢数据：原来那份要等加密完成、核对通过后才删除。")];
    _shownStep = 0;
    UIStackView *page = [self column:@[header, [self stepsAt:0], _bar, note]];
    page.accessibilityIdentifier = @"encryptExisting.running";
    [self showPage:page];
}

/// The service reports 0–0.3 for the check, up to 0.95 while encrypting, then the clean-up.
- (void)progress:(double)fraction
{
    NSInteger step = fraction < 0.3 ? 0 : fraction < 0.95 ? 1 : 2;
    UIStackView *card = (UIStackView *)_steps.firstObject.superview;
    // The rows change only when the step does; between, only the bar moves.
    if (card && step != _shownStep && [card isKindOfClass:UIStackView.class]) {
        _shownStep = step;
        NSArray<NSString *> *texts = @[WQML(@"ENCRYPT_EXISTING_STEP_1", @"先核对内容和清单一致"),
                                       WQML(@"ENCRYPT_EXISTING_STEP_2", @"加密，再读回核对一遍"),
                                       WQML(@"ENCRYPT_EXISTING_STEP_3", @"删除原来未加密的这份")];
        for (UIView *row in card.arrangedSubviews.copy) [row removeFromSuperview];
        for (NSUInteger index = 0; index < 3; index++) {
            [card addArrangedSubview:[self stepRow:index text:texts[index] state:(NSInteger)index < step ? 2 : (NSInteger)index == step ? 1 : 3]];
        }
    }
    _bar.fraction = fraction;
}

- (UIView *)mark:(NSString *)symbol tint:(UIColor *)tint
{
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:60 weight:UIImageSymbolWeightRegular]]];
    mark.tintColor = tint;
    mark.contentMode = UIViewContentModeCenter;
    [mark.heightAnchor constraintEqualToConstant:76].active = YES;
    return mark;
}

- (UILabel *)centered:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color
{
    UILabel *label = WQMFlowLabel(text, size, weight, color);
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

- (void)showDone
{
    __weak typeof(self) weakSelf = self;
    UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeTapped]; });
    done.accessibilityIdentifier = @"encryptExisting.done";
    UIStackView *page = [self column:@[
        [self mark:@"checkmark.circle.fill" tint:UIColor.systemGreenColor],
        [self centered:WQML(@"ENCRYPT_EXISTING_DONE", @"已改为加密") size:20 weight:UIFontWeightBold color:UIColor.labelColor],
        [self centered:[NSString stringWithFormat:WQML(@"ENCRYPT_EXISTING_DONE_LINE", @"只有这台手机能打开。原来未加密的那份已删除，释放了 %@。"), self.sizeText]
                  size:14.5 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor],
        self.spacer, done]];
    page.accessibilityIdentifier = @"encryptExisting.finished";
    if (!WQMTheme.shouldReduceMotion) [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    [self showPage:page];
}

- (void)showFailure:(NSString *)message
{
    __weak typeof(self) weakSelf = self;
    UIButton *close = WQMFlowButton(WQML(@"CLOSE", @"关闭"), YES, ^{ [weakSelf closeTapped]; });
    UIStackView *page = [self column:@[
        [self mark:@"exclamationmark.circle.fill" tint:UIColor.systemOrangeColor],
        [self centered:WQML(@"ENCRYPT_EXISTING_FAILED", @"没有改为加密") size:20 weight:UIFontWeightBold color:UIColor.labelColor],
        [self centered:message size:14.5 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor],
        self.spacer, close]];
    page.accessibilityIdentifier = @"encryptExisting.failed";
    [self showPage:page];
}

#pragma mark Doing it

/// The key as for any first encryption: the protection question when there is none yet, else
/// one verification when it is on.
- (void)prepareKey
{
    if (WQMKeySetup.keyLostWithBackups) {
        [self showFailure:[WQMKeySetup messageForKeyError:[NSError errorWithDomain:WQMKeyStoreErrorDomain code:WQMKeyStoreErrorLost userInfo:nil]]];
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^make)(BOOL) = ^(BOOL verification) {
        [WQMKeySetup makeKeyWithVerification:verification replacingLost:NO completion:^(BOOL made, NSError *error) {
            if (made) [weakSelf run];
            else if (error) [weakSelf showFailure:[WQMKeySetup messageForKeyError:error]];
        }];
    };
    if (WQMKeySetup.needsKey) {
        if (WQMKeyAuthenticator.deviceProof == WQMDeviceProofNone) { make(NO); return; }
        [self showPage:[WQMKeySetup protectionPageInSheet:self proof:WQMKeyAuthenticator.deviceProof name:WQMKeyAuthenticator.proofName
                                                   choice:^(BOOL verification) { make(verification); }]];
        return;
    }
    [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_ENCRYPT_EXISTING", @"把备份改为加密")
                                       completion:^(BOOL allowed, NSError *error) {
        if (allowed) [weakSelf run];
        else [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
    }];
}

- (void)run
{
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMKeyAuthenticator endOperation];
        [self showFailure:WQML(@"BACKUP_STORAGE_BLOCKED_BUSY", @"有正在进行的操作，完成后才能切换。")];
        return;
    }
    _running = YES;
    self.modalInPresentation = YES;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    [self showRunning];
    __weak typeof(self) weakSelf = self;
    [WQMBackupService encryptExistingBackup:_backup progress:^(double fraction) {
        [weakSelf progress:fraction];
    } completion:^(WQMBackupRecord *encrypted, NSError *error) {
        [WQMKeyAuthenticator endOperation];
        [WQMLongOperationBanner.shared releaseQuietOperation];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        typeof(self) self = weakSelf;
        if (!self) return;
        self->_running = NO;
        self.modalInPresentation = NO;
        self->_encrypted = encrypted;
        if (encrypted && !error) [self showDone];
        else if (encrypted) {
            // Encrypted, but the plaintext could not be removed: say so plainly.
            [self showFailure:error.localizedDescription ?: WQML(@"UNKNOWN_ERROR", @"未知错误")];
        } else {
            [self showFailure:[NSString stringWithFormat:WQML(@"ENCRYPT_EXISTING_KEPT", @"%@ 原来的备份没有动。"),
                               error.localizedDescription ?: WQML(@"UNKNOWN_ERROR", @"未知错误")]];
        }
    }];
}

@end
