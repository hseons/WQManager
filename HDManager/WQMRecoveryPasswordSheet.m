#import "WQMRecoveryPasswordSheet.h"
#import "WQMAlertPresenter.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeySetup.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMPasswordFields.h"
#import "WQMRecoveryPassword.h"
#import "WQMTheme.h"
#import <LocalAuthentication/LocalAuthentication.h>

static NSString *const kWQMRecoveryOfferedKey = @"WQMRecoveryPasswordOffered";

static UILabel *WQMCentered(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color)
{
    UILabel *label = WQMFlowLabel(text, size, weight, color);
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

static UIView *WQMMark(NSString *symbol, UIColor *tint)
{
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:60 weight:UIImageSymbolWeightRegular]]];
    mark.tintColor = tint;
    mark.contentMode = UIViewContentModeCenter;
    [mark.heightAnchor constraintEqualToConstant:76].active = YES;
    if (!WQMTheme.shouldReduceMotion) {
        mark.transform = CGAffineTransformMakeScale(0.3, 0.3);
        [UIView animateWithDuration:0.45 delay:0.05 usingSpringWithDamping:0.55 initialSpringVelocity:0.6 options:0
                         animations:^{ mark.transform = CGAffineTransformIdentity; } completion:nil];
    }
    return mark;
}

static UIView *WQMSteps(NSArray<NSString *> *lines)
{
    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    [lines enumerateObjectsUsingBlock:^(NSString *line, NSUInteger index, BOOL *stop) {
        UILabel *badge = WQMFlowLabel([NSString stringWithFormat:@"%lu", (unsigned long)index + 1], 12, UIFontWeightBold, UIColor.systemBlueColor);
        badge.textAlignment = NSTextAlignmentCenter;
        badge.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.14];
        badge.layer.cornerRadius = 11;
        badge.clipsToBounds = YES;
        [badge.widthAnchor constraintEqualToConstant:22].active = YES;
        [badge.heightAnchor constraintEqualToConstant:22].active = YES;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[badge, WQMFlowLabel(line, 14.5, UIFontWeightRegular, UIColor.labelColor)]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentCenter;
        [rows addObject:row];
    }];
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

/// This phone's key for an operation already under way (the backup that just finished) or one
/// verified now when verification is on. Completion on the main queue; the caller wipes the key.
static void WQMKeyForOffer(void (^completion)(NSMutableData *key, NSUInteger version, NSError *error))
{
    void (^fetch)(BOOL) = ^(BOOL ending) {
        NSError *error = nil;
        NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&error];
        NSUInteger version = WQMKeyStore.keyVersion;
        if (ending) [WQMKeyAuthenticator endOperation];
        completion(key, version, key ? nil : error);
    };
    if (WQMKeyAuthenticator.operationActive) { fetch(NO); return; }
    [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_RECOVERY", @"设置恢复密码")
                                       completion:^(BOOL allowed, NSError *error) {
        if (allowed) fetch(YES);
        else completion(nil, 0, error);
    }];
}

#pragma mark - Setting, changing, removing

@implementation WQMRecoveryPasswordSheet {
    NSMutableData *_key;
    NSUInteger _version;
    BOOL _offer;
    BOOL _changed;
    BOOL _saving;
    WQMPasswordFields *_fields;
    UIButton *_save;
    void (^_finish)(void);
#if DEBUG
    NSString *_debugPage;
#endif
}

- (instancetype)initWithKey:(NSData *)key version:(NSUInteger)version offer:(BOOL)offer
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _key = [key mutableCopy];
    _version = version;
    _offer = offer;
    return self;
}

#if DEBUG
- (instancetype)initForDebugPage:(NSString *)page
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _debugPage = [page copy];
    _offer = [page isEqualToString:@"offer"];
    return self;
}
#endif

- (void)dealloc
{
    [self forgetKey];
}

- (void)forgetKey
{
    if (_key) [_key resetBytesInRange:NSMakeRange(0, _key.length)];
    _key = nil;
}

+ (void)presentFrom:(UIViewController *)host finish:(void (^)(void))finish
{
    __weak UIViewController *weakHost = host;
    [WQMKeyAuthenticator verifyWithReason:WQML(@"VERIFY_REASON_RECOVERY", @"设置恢复密码") completion:^(LAContext *context, NSError *error) {
        UIViewController *host = weakHost;
        if (!context) {
            if (error.code != LAErrorUserCancel && error.code != LAErrorSystemCancel) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
            }
            return;
        }
        NSError *keyError = nil;
        NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:context error:&keyError];
        [context invalidate];
        if (!key || !host) {
            if (!key) [WQMAlertPresenter presentAlertWithTitle:WQML(@"RECOVERY_TITLE", @"恢复密码") message:[WQMKeySetup messageForKeyError:keyError]];
            return;
        }
        WQMRecoveryPasswordSheet *sheet = [[WQMRecoveryPasswordSheet alloc] initWithKey:key version:WQMKeyStore.keyVersion offer:NO];
        [key resetBytesInRange:NSMakeRange(0, key.length)];
        sheet->_finish = [finish copy];
        [host presentViewController:sheet animated:YES completion:nil];
    }];
}

+ (void)offerAfterFirstEncryptionFrom:(UIViewController *)host
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:kWQMRecoveryOfferedKey] || !host.viewIfLoaded.window ||
        WQMKeyStore.state != WQMKeyStoreStateReady || WQMRecoveryPassword.isSet) return;
    [defaults setBool:YES forKey:kWQMRecoveryOfferedKey];
    WQMRecoveryPasswordSheet *sheet = [[WQMRecoveryPasswordSheet alloc] initWithKey:nil version:0 offer:YES];
    [host presentViewController:sheet animated:YES completion:nil];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
#if DEBUG
    if ([_debugPage isEqualToString:@"manage"]) { [self showManage]; return; }
    if ([_debugPage isEqualToString:@"set"]) { [self showSet]; return; }
    if ([_debugPage isEqualToString:@"done"]) { [self showDone]; return; }
#endif
    if (_offer) [self showOffer];
    else if (WQMRecoveryPassword.isSet) [self showManage];
    else [self showSet];
}

- (void)closeTapped
{
    if (_saving) return;
    [self forgetKey];
    void (^finish)(void) = _finish;
    _finish = nil;
    [self dismissViewControllerAnimated:YES completion:finish];
}

#pragma mark Pages

- (void)showOffer
{
    UIView *header = [self headerWithTitle:WQML(@"RECOVERY_OFFER_TITLE", @"设置一个恢复密码？")
                                  subtitle:WQML(@"RECOVERY_OFFER_SUBTITLE", @"第一份加密备份已完成") closable:YES];
    UIView *steps = WQMSteps(@[WQML(@"RECOVERY_OFFER_1", @"换签名证书重装后，用它打开以前的加密备份"),
                               WQML(@"RECOVERY_OFFER_2", @"钥匙串被清空，或用整机备份换到新手机时也一样"),
                               WQML(@"RECOVERY_OFFER_3", @"以后在「设置 › 备份存储」里随时可以改")]);
    __weak typeof(self) weakSelf = self;
    UIButton *set = WQMFlowButton(WQML(@"RECOVERY_SET", @"设置恢复密码"), YES, ^{ [weakSelf takeKeyThenSet]; });
    set.accessibilityIdentifier = @"recovery.offer.set";
    UIButton *later = WQMFlowButton(WQML(@"RECOVERY_NOT_NOW", @"暂不设置"), NO, ^{ [weakSelf confirmSkip]; });
    later.accessibilityIdentifier = @"recovery.offer.later";
    UIStackView *page = [self column:@[header, steps, self.spacer, set, later]];
    page.accessibilityIdentifier = @"recovery.offer";
    [self showPage:page];
}

- (void)confirmSkip
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"RECOVERY_SKIP_TITLE", @"不设置恢复密码？")
        message:WQML(@"RECOVERY_SKIP_BODY", @"换签名证书重装、钥匙串被清空或换手机后，加密备份将无法打开。")
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_SET", @"设置恢复密码") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [weakSelf takeKeyThenSet]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_SKIP", @"不设置") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { [weakSelf closeTapped]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)takeKeyThenSet
{
    __weak typeof(self) weakSelf = self;
    WQMKeyForOffer(^(NSMutableData *key, NSUInteger version, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self) { [key resetBytesInRange:NSMakeRange(0, key.length)]; return; }
        if (!key) {
            if (error && error.code != LAErrorUserCancel && error.code != LAErrorSystemCancel) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"RECOVERY_TITLE", @"恢复密码") message:[WQMKeySetup messageForKeyError:error]];
            }
            return;
        }
        self->_key = key;
        self->_version = version;
        [self showSet];
    });
}

- (void)showSet
{
    UIView *header = [self headerWithTitle:WQML(@"RECOVERY_SET", @"设置恢复密码") subtitle:nil closable:YES];
    UILabel *about = WQMFlowLabel(WQML(@"RECOVERY_ABOUT", @"密钥丢失时，用它重新打开这台手机上的加密备份。它和备份一起保存：备份被拷走后，这个密码是唯一的防线。"),
                                  13.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    _fields = [[WQMPasswordFields alloc] initForNewPassword:YES placeholder:WQML(@"RECOVERY_PLACEHOLDER", @"恢复密码")];
    UILabel *warning = WQMFlowLabel(WQML(@"RECOVERY_WARNING", @"忘记这个密码，WQManager 也无法找回。删除 WQManager 时备份会一起被删除，恢复密码也就用不上了；换手机请用 Wi‑Fi 迁移或带密码导出。"),
                                    12.5, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    __weak typeof(self) weakSelf = self;
    _save = WQMFlowButton(WQML(@"SAVE", @"保存"), YES, ^{ [weakSelf save]; });
    _save.accessibilityIdentifier = @"recovery.save";
    _save.enabled = NO;
    __weak UIButton *weakSave = _save;
    _fields.changed = ^(BOOL acceptable) { weakSave.enabled = acceptable; };
    _fields.submitted = ^{ [weakSelf save]; };
    UIStackView *page = [self column:@[header, about, _fields, warning, self.spacer, _save]];
    page.accessibilityIdentifier = @"recovery.set";
    [self showPage:page];
    [_fields focus];
}

- (void)save
{
    if (_saving || !_fields.acceptable || !_key) return;
    _saving = YES;
    self.modalInPresentation = YES;
    _save.enabled = NO;
    UIButtonConfiguration *configuration = _save.configuration;
    configuration.showsActivityIndicator = YES;
    _save.configuration = configuration;
    NSString *password = _fields.password;
    NSData *key = [_key copy];
    NSUInteger version = _version;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL saved = [WQMRecoveryPassword setPassword:password deviceKey:key keyVersion:version error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            self->_saving = NO;
            self.modalInPresentation = NO;
            UIButtonConfiguration *configuration = self->_save.configuration;
            configuration.showsActivityIndicator = NO;
            self->_save.configuration = configuration;
            if (!saved) {
                self->_save.enabled = self->_fields.acceptable;
                [self->_fields showError:WQML(@"RECOVERY_SAVE_FAILED", @"没能保存，请确认存储空间充足后再试。")];
                return;
            }
            self->_changed = YES;
            [self->_fields clear];
            [self forgetKey];
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            [self showDone];
        });
    });
}

- (void)showDone
{
    __weak typeof(self) weakSelf = self;
    UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeTapped]; });
    done.accessibilityIdentifier = @"recovery.done";
    UIStackView *page = [self column:@[
        WQMMark(@"checkmark.circle.fill", UIColor.systemGreenColor),
        WQMCentered(WQML(@"RECOVERY_DONE_TITLE", @"已设置恢复密码"), 20, UIFontWeightBold, UIColor.labelColor),
        WQMCentered(WQML(@"RECOVERY_DONE_LINE", @"密钥丢失时，在「设置 › 备份存储」里用它找回加密备份。"), 14.5, UIFontWeightRegular, UIColor.secondaryLabelColor),
        self.spacer, done]];
    page.accessibilityIdentifier = @"recovery.finished";
    [self showPage:page];
}

- (void)showManage
{
    NSDate *date = WQMRecoveryPassword.setDate;
#if DEBUG
    if (_debugPage) date = NSDate.date;
#endif
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = WQMLanguageManager.sharedManager.locale;
    [formatter setLocalizedDateFormatFromTemplate:@"MMMd"];
    NSString *line = date
        ? [NSString stringWithFormat:WQML(@"RECOVERY_SET_ON", @"%@设置 · 对当前的加密密钥有效"), [formatter stringFromDate:date]]
        : WQML(@"RECOVERY_SET_VALID", @"对当前的加密密钥有效");
    __weak typeof(self) weakSelf = self;
    UIButton *change = WQMFlowButton(WQML(@"RECOVERY_CHANGE", @"修改恢复密码"), YES, ^{ [weakSelf showSet]; });
    change.accessibilityIdentifier = @"recovery.change";
    UIButton *remove = WQMFlowButton(WQML(@"RECOVERY_REMOVE", @"移除恢复密码"), NO, ^{ [weakSelf confirmRemove]; });
    UIButtonConfiguration *red = remove.configuration;
    red.baseForegroundColor = UIColor.systemRedColor;
    remove.configuration = red;
    remove.accessibilityIdentifier = @"recovery.remove";
    UIStackView *page = [self column:@[
        [self headerWithTitle:WQML(@"RECOVERY_TITLE", @"恢复密码") subtitle:nil closable:YES],
        WQMMark(@"key.horizontal.fill", UIColor.systemOrangeColor),
        WQMCentered(WQML(@"RECOVERY_IS_SET", @"已设置恢复密码"), 20, UIFontWeightBold, UIColor.labelColor),
        WQMCentered(line, 14, UIFontWeightRegular, UIColor.secondaryLabelColor),
        [self note:WQML(@"RECOVERY_MANAGE_NOTE", @"修改不需要旧密码，修改后旧密码立即失效。重置加密密钥后需要重新设置。")],
        self.spacer, change, remove]];
    page.accessibilityIdentifier = @"recovery.manage";
    [self showPage:page];
}

- (void)confirmRemove
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:WQML(@"RECOVERY_REMOVE_TITLE", @"移除恢复密码？")
        message:WQML(@"RECOVERY_REMOVE_BODY", @"移除后，加密密钥一旦丢失，所有加密备份都将无法打开。")
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"RECOVERY_REMOVE_ACTION", @"移除") style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        typeof(self) self = weakSelf;
        if (!self) return;
        if (![WQMRecoveryPassword removeWithError:NULL]) {
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"RECOVERY_TITLE", @"恢复密码")
                                             message:WQML(@"RECOVERY_REMOVE_FAILED", @"没能移除，请稍后再试。")];
            return;
        }
        self->_changed = YES;
        [self closeTapped];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - Recovering with it

@implementation WQMKeyRecoverSheet {
    void (^_finish)(void);
    WQMPasswordFields *_fields;
    UIButton *_recover;
    NSUInteger _wrongTries;
    BOOL _working;
    NSString *_password;
    WQMFlowBar *_bar;
    UILabel *_line;
#if DEBUG
    NSString *_debugPage;
#endif
}

+ (void)presentFrom:(UIViewController *)host finish:(void (^)(void))finish
{
    WQMKeyRecoverSheet *sheet = [[WQMKeyRecoverSheet alloc] initWithNibName:nil bundle:nil];
    sheet->_finish = [finish copy];
    [host presentViewController:sheet animated:YES completion:nil];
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
    if ([_debugPage isEqualToString:@"running"]) { [self showRunning]; [self progress:7 of:12]; return; }
    if ([_debugPage isEqualToString:@"done"]) {
        WQMRecoveryResult *result = [WQMRecoveryResult new];
        result.recovered = 11;
        result.otherKey = 1;
        result.passwordKept = YES;
        [self showResult:result];
        return;
    }
#endif
    [self showEnter];
#if DEBUG
    if ([_debugPage isEqualToString:@"wrong"]) {
        [_fields rejectWithMessage:WQML(@"RECOVER_WRONG", @"密码不正确，没有改动任何备份。") waitSeconds:12];
    }
#endif
}

- (void)closeTapped
{
    if (_working) return;
    _password = nil;
    void (^finish)(void) = _finish;
    _finish = nil;
    [self dismissViewControllerAnimated:YES completion:finish];
}

- (void)showEnter
{
    UIView *header = [self headerWithTitle:WQML(@"RECOVER_TITLE", @"用恢复密码找回") subtitle:nil closable:YES];
    UILabel *about = WQMFlowLabel(WQML(@"RECOVER_ABOUT", @"输入设置过的恢复密码。找回后，这些备份改用这台手机现在的密钥，以后打开不再需要恢复密码。"),
                                  13.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    _fields = [[WQMPasswordFields alloc] initForNewPassword:NO placeholder:WQML(@"RECOVERY_PLACEHOLDER", @"恢复密码")];
    __weak typeof(self) weakSelf = self;
    _recover = WQMFlowButton(WQML(@"RECOVER_ACTION", @"找回"), YES, ^{ [weakSelf check]; });
    _recover.accessibilityIdentifier = @"recover.go";
    _recover.enabled = NO;
    __weak UIButton *weakButton = _recover;
    _fields.changed = ^(BOOL acceptable) { weakButton.enabled = acceptable; };
    _fields.submitted = ^{ [weakSelf check]; };
    UILabel *wait = WQMFlowLabel(WQML(@"RECOVER_WAIT_NOTE", @"连续输错时，每次要等的时间会加倍。"), 12.5, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    UIStackView *page = [self column:@[header, about, _fields, wait, self.spacer, _recover]];
    page.accessibilityIdentifier = @"recover.enter";
    [self showPage:page];
    [_fields focus];
}

/// The password first, before anything changes: a lost key is replaced only for a right one.
- (void)check
{
    if (_working || !_fields.acceptable) return;
    _working = YES;
    self.modalInPresentation = YES;
    _recover.enabled = NO;
    UIButtonConfiguration *configuration = _recover.configuration;
    configuration.showsActivityIndicator = YES;
    _recover.configuration = configuration;
    NSString *password = _fields.password;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL opens = [WQMRecoveryPassword passwordOpensAnyFile:password];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            self->_working = NO;
            self.modalInPresentation = NO;
            UIButtonConfiguration *configuration = self->_recover.configuration;
            configuration.showsActivityIndicator = NO;
            self->_recover.configuration = configuration;
            if (!opens) {
                NSUInteger wait = (NSUInteger)1 << MIN(self->_wrongTries, (NSUInteger)8);
                self->_wrongTries++;
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeError];
                [self->_fields rejectWithMessage:WQML(@"RECOVER_WRONG", @"密码不正确，没有改动任何备份。") waitSeconds:wait];
                return;
            }
            self->_password = password;
            [self->_fields clear];
            [self takeKey];
        });
    });
}

/// This phone's key: the one there is (verified once when verification is on), or a new one
/// after the first-time question when the old one is lost.
- (void)takeKey
{
    __weak typeof(self) weakSelf = self;
    void (^go)(void) = ^{
        NSError *error = nil;
        NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&error];
        NSUInteger version = WQMKeyStore.keyVersion;
        if (!key) {
            [WQMKeyAuthenticator endOperation];
            [weakSelf showFailure:[WQMKeySetup messageForKeyError:error]];
            return;
        }
        [weakSelf runWithKey:key version:version];
        [key resetBytesInRange:NSMakeRange(0, key.length)];
    };
    WQMKeyStoreState state = WQMKeyStore.state;
    if (state == WQMKeyStoreStateReady) {
        [WQMKeyAuthenticator beginOperationWithReason:WQML(@"VERIFY_REASON_RECOVER", @"找回加密备份")
                                           completion:^(BOOL allowed, NSError *error) {
            if (allowed) go();
            else if (error.code != LAErrorUserCancel) [weakSelf showFailure:[WQMKeyAuthenticator messageForError:error]];
        }];
        return;
    }
    void (^make)(BOOL) = ^(BOOL verification) {
        [WQMKeySetup makeKeyWithVerification:verification replacingLost:state == WQMKeyStoreStateLost completion:^(BOOL made, NSError *error) {
            if (made) go();
            else if (error) [weakSelf showFailure:[WQMKeySetup messageForKeyError:error]];
            else [weakSelf showEnter];
        }];
    };
    if (WQMKeyAuthenticator.deviceProof == WQMDeviceProofNone) { make(NO); return; }
    [self showPage:[WQMKeySetup protectionPageInSheet:self proof:WQMKeyAuthenticator.deviceProof name:WQMKeyAuthenticator.proofName
                                               choice:^(BOOL verification) { make(verification); }]];
}

- (void)runWithKey:(NSData *)key version:(NSUInteger)version
{
    // Not under a backup, restore or key reset: they read the key and the containers.
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMKeyAuthenticator endOperation];
        [self showFailure:WQML(@"BACKUP_STORAGE_BLOCKED_BUSY", @"有正在进行的操作，完成后才能切换。")];
        return;
    }
    _working = YES;
    self.modalInPresentation = YES;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    [self showRunning];
    NSString *password = _password;
    NSData *copy = [key copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        WQMRecoveryResult *result = [WQMRecoveryPassword recoverWithPassword:password deviceKey:copy keyVersion:version
                                                                    progress:^(NSUInteger done, NSUInteger total) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf progress:done of:total]; });
        } error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMKeyAuthenticator endOperation];
            [WQMLongOperationBanner.shared releaseQuietOperation];
            [UIApplication sharedApplication].idleTimerDisabled = NO;
            typeof(self) self = weakSelf;
            if (!self) return;
            self->_working = NO;
            self->_password = nil;
            self.modalInPresentation = NO;
            if (result) {
                [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
                [self showResult:result];
            } else {
                [self showFailure:WQML(@"RECOVER_FAILED", @"没能找回，备份没有改动。请稍后再试。")];
            }
        });
    });
}

- (void)showRunning
{
    UIView *header = [self headerWithTitle:WQML(@"RECOVER_RUNNING", @"正在找回加密备份") subtitle:nil closable:NO];
    _bar = [WQMFlowBar new];
    _bar.fillColor = UIColor.systemBlueColor;
    _line = WQMFlowLabel(WQML(@"PREPARING", @"准备中…"), 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UILabel *stay = WQMFlowLabel(WQML(@"RECOVER_STAY", @"只改每份备份开头的一小段，几秒内完成。中途被打断，已改好的仍能打开，可以再找回一次。"),
                                 12.5, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    UIStackView *page = [self column:@[header, _bar, _line, stay]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"recover.running";
    [self showPage:page];
}

- (void)progress:(NSUInteger)done of:(NSUInteger)total
{
    _bar.fraction = total ? (double)done / total : 1;
    _line.text = [NSString stringWithFormat:WQML(@"RECOVER_PROGRESS", @"逐份改用新密钥 %lu / %lu"), (unsigned long)done, (unsigned long)total];
}

- (void)showResult:(WQMRecoveryResult *)result
{
    NSUInteger back = result.recovered + result.alreadyThere;
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:
        WQMMark(back ? @"checkmark.circle.fill" : @"exclamationmark.circle.fill", back ? UIColor.systemGreenColor : UIColor.systemOrangeColor),
        WQMCentered(back ? [NSString stringWithFormat:WQML(@"RECOVER_DONE_TITLE", @"已找回 %lu 份加密备份"), (unsigned long)back]
                         : WQML(@"RECOVER_NONE_TITLE", @"没有可以找回的备份"),
                    20, UIFontWeightBold, UIColor.labelColor),
        nil];
    // Only when it is so: the current key may have a recovery password of its own, left as it was.
    if (result.passwordKept) {
        [views addObject:WQMCentered(WQML(@"RECOVER_DONE_LINE", @"恢复密码继续有效，已改为保护这台手机现在的密钥。"), 14.5, UIFontWeightRegular, UIColor.secondaryLabelColor)];
    }
    if (result.otherKey) {
        [views addObject:WQMFlowChip(UIColor.systemOrangeColor, @"!",
            [NSString stringWithFormat:WQML(@"RECOVER_OTHER", @"%lu 份仍然打不开"), (unsigned long)result.otherKey],
            WQML(@"RECOVER_OTHER_DETAIL", @"它们不是用这个恢复密码对应的密钥加密的，可能来自更早的密钥，或已损坏。"))];
    }
    if (result.failed) {
        [views addObject:WQMFlowChip(UIColor.systemOrangeColor, @"!",
            [NSString stringWithFormat:WQML(@"RECOVER_FAILED_SOME", @"%lu 份这次没改成"), (unsigned long)result.failed],
            WQML(@"RECOVER_FAILED_SOME_DETAIL", @"请确认存储空间充足后再找回一次，恢复密码仍可用。"))];
    }
    __weak typeof(self) weakSelf = self;
    UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeTapped]; });
    done.accessibilityIdentifier = @"recover.done";
    [views addObjectsFromArray:@[self.spacer, done]];
    UIStackView *page = [self column:views];
    page.accessibilityIdentifier = @"recover.finished";
    [self showPage:page];
}

- (void)showFailure:(NSString *)message
{
    __weak typeof(self) weakSelf = self;
    UIButton *close = WQMFlowButton(WQML(@"CLOSE", @"关闭"), YES, ^{ [weakSelf closeTapped]; });
    UIStackView *page = [self column:@[
        WQMMark(@"exclamationmark.circle.fill", UIColor.systemOrangeColor),
        WQMCentered(WQML(@"RECOVER_FAILED_TITLE", @"没有找回"), 20, UIFontWeightBold, UIColor.labelColor),
        WQMCentered(message, 14.5, UIFontWeightRegular, UIColor.secondaryLabelColor),
        self.spacer, close]];
    page.accessibilityIdentifier = @"recover.failed";
    [self showPage:page];
}

@end
