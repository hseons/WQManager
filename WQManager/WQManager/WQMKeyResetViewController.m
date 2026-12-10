#import "WQMKeyResetViewController.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupStore.h"
#import "WQMKeyAuthenticator.h"
#import "WQMKeyChange.h"
#import "WQMKeySetup.h"
#import "WQMKeyStore.h"
#import "WQMRecoveryPassword.h"
#import "WQMRecoveryPasswordSheet.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMTheme.h"
#import "WQAppsSupport.h"
#import <LocalAuthentication/LocalAuthentication.h>

@implementation WQMKeyResetViewController {
    BOOL _lost;
    BOOL _running;
    BOOL _changed;
    BOOL _hadRecovery;
    NSUInteger _count;
    NSUInteger _apps;
    unsigned long long _bytes;
    NSString *_firstApp;
    WQMFlowBar *_bar;
    UILabel *_progressLine;
#if DEBUG
    NSString *_debugPage;
#endif
}

- (instancetype)init
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _lost = WQMKeyStore.state == WQMKeyStoreStateLost;
    _hadRecovery = !_lost && WQMRecoveryPassword.isSet;
    NSMutableSet<NSString *> *apps = [NSMutableSet new];
    for (WQMBackupRecord *backup in WQMBackupStore.allBackups) {
        if (!backup.encrypted) continue;
        _count++;
        _bytes += backup.totalBytes;
        NSString *name = backup.bundleIdentifier.length ? backup.displayName : nil;
        if (name.length) {
            if (!_firstApp) _firstApp = name;
            [apps addObject:backup.bundleIdentifier];
        }
    }
    _apps = apps.count;
    return self;
}

#if DEBUG
- (instancetype)initForDebugPage:(NSString *)page
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _debugPage = [page copy];
    _lost = [page hasPrefix:@"lost"];
    _hadRecovery = !_lost;
    _count = _lost ? 3 : 5;
    _apps = 2;
    _bytes = 412ULL * 1000 * 1000;
    _firstApp = @"示例 App";
    return self;
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];
#if DEBUG
    if ([_debugPage isEqualToString:@"running"]) { [self showRunning]; [self progress:3 of:5]; return; }
    if ([_debugPage isEqualToString:@"done"]) { [self showDoneWithSkipped:0]; return; }
    if ([_debugPage isEqualToString:@"lost-done"]) { [self showLostDone]; return; }
#endif
    if (_lost) [self showLostConfirm];
    else [self showResetConfirm];
}

- (void)closeTapped
{
    if (_running) return;
    void (^finish)(void) = _changed ? self.finishHandler : nil;
    self.finishHandler = nil;
    [self dismissViewControllerAnimated:YES completion:finish];
}

#pragma mark Pieces

- (UIView *)card:(NSArray<UIView *> *)rows
{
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

/// "1  Make a new key": a numbered step.
- (UIView *)step:(NSUInteger)number text:(NSAttributedString *)text
{
    UILabel *badge = WQMFlowLabel([NSString stringWithFormat:@"%lu", (unsigned long)number], 12, UIFontWeightBold, UIColor.systemBlueColor);
    badge.textAlignment = NSTextAlignmentCenter;
    UIView *circle = [UIView new];
    circle.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.14];
    circle.layer.cornerRadius = 11;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [circle addSubview:badge];
    [NSLayoutConstraint activateConstraints:@[
        [circle.widthAnchor constraintEqualToConstant:22], [circle.heightAnchor constraintEqualToConstant:22],
        [badge.centerXAnchor constraintEqualToAnchor:circle.centerXAnchor], [badge.centerYAnchor constraintEqualToAnchor:circle.centerYAnchor],
    ]];
    UILabel *label = WQMFlowLabel(@"", 14.5, UIFontWeightRegular, UIColor.labelColor);
    label.attributedText = text;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[circle, label]];
    row.spacing = 10;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

- (NSAttributedString *)plain:(NSString *)text
{
    return [[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:14.5]}];
}

- (UIView *)markWithSymbol:(NSString *)symbol tint:(UIColor *)tint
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

- (UILabel *)centered:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color
{
    UILabel *label = WQMFlowLabel(text, size, weight, color);
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

#pragma mark Reset (the key is there)

- (void)showResetConfirm
{
    UIView *header = [self headerWithTitle:WQML(@"KEY_RESET_TITLE", @"重置加密密钥？")
                                  subtitle:WQML(@"KEY_RESET_SUBTITLE", @"怀疑密钥被别人拿到时使用") closable:YES];
    NSAttributedString *second;
    if (_count) {
        NSString *count = [NSString stringWithFormat:WQML(@"KEY_RESET_COUNT", @"%lu 份"), (unsigned long)_count];
        NSString *line = [NSString stringWithFormat:WQML(@"KEY_RESET_STEP_2", @"已有的 %@加密备份改用新密钥"), count];
        NSMutableAttributedString *text = [[self plain:line] mutableCopy];
        NSRange range = [line rangeOfString:count];
        if (range.location != NSNotFound) [text addAttribute:NSFontAttributeName value:[UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold] range:range];
        second = text;
    } else {
        second = [self plain:WQML(@"KEY_RESET_STEP_2_NONE", @"之后的加密备份用新密钥")];
    }
    UIView *steps = [self card:@[[self step:1 text:[self plain:WQML(@"KEY_RESET_STEP_1", @"生成一把新的加密密钥")]],
                                 [self step:2 text:second],
                                 [self step:3 text:[self plain:WQML(@"KEY_RESET_STEP_3", @"删除旧密钥")]]]];
    UIView *still = WQMFlowChip(UIColor.systemGreenColor, @"✓", WQML(@"KEY_RESET_STILL_OPENS", @"备份照常能打开"), @"");
    NSString *title = WQMKeyStore.verificationEnabled
        ? [NSString stringWithFormat:WQML(@"KEY_RESET_VERIFY_AND_RESET", @"验证%@并重置"), WQMKeyAuthenticator.proofName]
        : WQML(@"KEY_RESET_ACTION", @"重置");
    __weak typeof(self) weakSelf = self;
    UIButton *reset = WQMFlowButton(title, YES, ^{ [weakSelf startReset]; });
    reset.accessibilityIdentifier = @"keyReset.reset";
    UIButton *cancel = WQMFlowButton(WQML(@"CANCEL", @"取消"), NO, ^{ [weakSelf closeTapped]; });
    UIStackView *page = [self column:@[header, steps, still, self.spacer, reset, cancel]];
    page.accessibilityIdentifier = @"keyReset.confirm";
    [self showPage:page];
}

- (void)startReset
{
    if (!WQMKeyStore.verificationEnabled) { [self resetWithContext:nil]; return; }
    __weak typeof(self) weakSelf = self;
    [WQMKeyAuthenticator verifyWithReason:WQML(@"VERIFY_REASON_RESET", @"重置加密密钥") completion:^(LAContext *context, NSError *error) {
        if (context) [weakSelf resetWithContext:context];
        else if (error.code != LAErrorUserCancel) {
            [WQMAlertPresenter presentAlertWithTitle:WQML(@"VERIFY_TITLE", @"没有通过验证") message:[WQMKeyAuthenticator messageForError:error]];
        }
    }];
}

- (void)resetWithContext:(LAContext *)context
{
    // Not under a backup, restore or other long operation: they read the key and the containers.
    if (![WQMLongOperationBanner tryClaimQuietOperation]) {
        [WQMAlertPresenter presentAlertWithTitle:WQML(@"KEY_RESET_BUSY_TITLE", @"现在不能重置")
                                         message:WQML(@"BACKUP_STORAGE_BLOCKED_BUSY", @"有正在进行的操作，完成后才能切换。")];
        return;
    }
    _running = YES;
    self.modalInPresentation = YES;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    [self showRunning];
    __weak typeof(self) weakSelf = self;
    [WQMKeyChange changeKeyWithContext:context progress:^(NSUInteger done, NSUInteger total) {
        [weakSelf progress:done of:total];
    } completion:^(BOOL changed, NSUInteger skipped, NSError *error) {
        [context invalidate];
        [WQMLongOperationBanner.shared releaseQuietOperation];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        typeof(self) self = weakSelf;
        if (!self) return;
        self->_running = NO;
        self.modalInPresentation = NO;
        if (changed) {
            self->_changed = YES;
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            [self showDoneWithSkipped:skipped];
        } else {
            [self showFailure:[WQMKeySetup messageForKeyError:error]];
        }
    }];
}

- (void)showRunning
{
    UIView *header = [self headerWithTitle:WQML(@"KEY_RESET_RUNNING_TITLE", @"正在重置加密密钥") subtitle:nil closable:NO];
    _bar = [WQMFlowBar new];
    _bar.fillColor = UIColor.systemBlueColor;
    _progressLine = WQMFlowLabel(WQML(@"PREPARING", @"准备中…"), 14, UIFontWeightRegular, UIColor.secondaryLabelColor);
    UILabel *stay = WQMFlowLabel(WQML(@"KEY_RESET_STAY", @"请留在这个页面，几秒就好；中途被打断，下次会接着完成。"),
                                 12.5, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    UIStackView *page = [self column:@[header, _bar, _progressLine, stay]];
    [page setCustomSpacing:18 afterView:header];
    page.accessibilityIdentifier = @"keyReset.running";
    [self showPage:page];
}

- (void)progress:(NSUInteger)done of:(NSUInteger)total
{
    _bar.fraction = total ? (double)done / total : 1;
    _progressLine.text = [NSString stringWithFormat:WQML(@"KEY_RESET_PROGRESS", @"已改用新密钥 %lu / %lu 份"),
                          (unsigned long)done, (unsigned long)total];
}

- (void)showDoneWithSkipped:(NSUInteger)skipped
{
    NSUInteger moved = _count >= skipped ? _count - skipped : 0;
    NSString *line = _count
        ? [NSString stringWithFormat:WQML(@"KEY_RESET_DONE_LINE", @"%lu 份加密备份已改用新密钥，照常能打开。"), (unsigned long)moved]
        : WQML(@"KEY_RESET_DONE_NONE", @"之后的加密备份用新密钥。");
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObjects:
        [self markWithSymbol:@"checkmark.circle.fill" tint:UIColor.systemGreenColor],
        [self centered:WQML(@"KEY_RESET_DONE_TITLE", @"已重置加密密钥") size:20 weight:UIFontWeightBold color:UIColor.labelColor],
        [self centered:line size:14.5 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor], nil];
    if (skipped) {
        [views addObject:WQMFlowChip(UIColor.systemOrangeColor, @"!",
            [NSString stringWithFormat:WQML(@"KEY_RESET_SKIPPED", @"%lu 份没有改用新密钥"), (unsigned long)skipped],
            WQML(@"KEY_RESET_SKIPPED_DETAIL", @"它们原本就打不开（已损坏或不是这把密钥加密的），可以在备份列表里删除。"))];
    }
    __weak typeof(self) weakSelf = self;
    if (_hadRecovery) {
        // The old recovery password opened the old key and went with it (§5.6).
        [views addObject:WQMFlowChip(UIColor.systemOrangeColor, @"!", WQML(@"KEY_RESET_RECOVERY_GONE", @"旧的恢复密码已作废，请重新设置。"), @"")];
        UIButton *set = WQMFlowButton(WQML(@"RECOVERY_SET", @"设置恢复密码"), YES, ^{ [weakSelf setRecoveryPassword]; });
        set.accessibilityIdentifier = @"keyReset.setRecovery";
        UIButton *later = WQMFlowButton(WQML(@"LATER", @"以后再说"), NO, ^{ [weakSelf closeTapped]; });
        later.accessibilityIdentifier = @"keyReset.done";
        [views addObjectsFromArray:@[self.spacer, set, later]];
    } else {
        UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeTapped]; });
        done.accessibilityIdentifier = @"keyReset.done";
        [views addObjectsFromArray:@[self.spacer, done]];
    }
    UIStackView *page = [self column:views];
    page.accessibilityIdentifier = @"keyReset.finished";
    [self showPage:page];
}

- (void)setRecoveryPassword
{
    UIViewController *host = self.presentingViewController;
    void (^finish)(void) = self.finishHandler;
    self.finishHandler = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (host) [WQMRecoveryPasswordSheet presentFrom:host finish:finish];
        else if (finish) finish();
    }];
}

- (void)showFailure:(NSString *)message
{
    __weak typeof(self) weakSelf = self;
    UIButton *close = WQMFlowButton(WQML(@"CLOSE", @"关闭"), YES, ^{ [weakSelf closeTapped]; });
    UIStackView *page = [self column:@[
        [self markWithSymbol:@"exclamationmark.circle.fill" tint:UIColor.systemOrangeColor],
        [self centered:WQML(@"KEY_RESET_FAILED_TITLE", @"没有完成重置") size:20 weight:UIFontWeightBold color:UIColor.labelColor],
        [self centered:message size:14.5 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor],
        [self centered:WQML(@"KEY_RESET_FAILED_NOTE", @"备份没有受影响，照常能打开。") size:13 weight:UIFontWeightRegular color:UIColor.tertiaryLabelColor],
        self.spacer, close]];
    page.accessibilityIdentifier = @"keyReset.failed";
    [self showPage:page];
}

#pragma mark A new key (the old one is lost)

- (void)showLostConfirm
{
    UIView *header = [self headerWithTitle:WQML(@"KEY_NEW_TITLE", @"生成新的加密密钥？")
                                  subtitle:WQML(@"KEY_NEW_SUBTITLE", @"原来的密钥已经找不回来了") closable:YES];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:header];
    if (_count) {
        NSString *size = WQMFormatBytes(_bytes);
        NSString *which = _apps > 1 && _firstApp
            ? [NSString stringWithFormat:WQML(@"KEY_NEW_APPS_MANY", @"%@ 等 %lu 个 App · 共 %@。它们只能删除。"), _firstApp, (unsigned long)_apps, size]
            : _firstApp ? [NSString stringWithFormat:WQML(@"KEY_NEW_APPS_ONE", @"%@ · 共 %@。它们只能删除。"), _firstApp, size]
                        : [NSString stringWithFormat:WQML(@"KEY_NEW_APPS_UNKNOWN", @"共 %@。它们只能删除。"), size];
        [views addObject:WQMFlowChip(UIColor.systemRedColor, @"!",
            [NSString stringWithFormat:WQML(@"KEY_NEW_LOST_COUNT", @"%lu 份加密备份将永久打不开"), (unsigned long)_count], which)];
    }
    UIImageView *lock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill"]];
    lock.tintColor = UIColor.systemGreenColor;
    lock.contentMode = UIViewContentModeCenter;
    [lock.widthAnchor constraintEqualToConstant:26].active = YES;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMFlowLabel(WQML(@"KEY_NEW_AFTER", @"之后的加密备份用新密钥"), 14.5, UIFontWeightSemibold, UIColor.labelColor),
        WQMFlowLabel(WQML(@"KEY_NEW_PLAIN_SAFE", @"未加密的备份不受影响"), 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[lock, texts]];
    row.spacing = 11;
    row.alignment = UIStackViewAlignmentCenter;
    [views addObject:[self card:@[row]]];
    WQMFlowHoldButton *hold = [[WQMFlowHoldButton alloc] initWithTitle:WQML(@"KEY_NEW_HOLD", @"按住 2 秒，生成新密钥")
                                                                  tint:UIColor.systemRedColor duration:2];
    hold.accessibilityIdentifier = @"keyReset.hold";
    __weak typeof(self) weakSelf = self;
    hold.completed = ^{ [weakSelf chooseProtectionForNewKey]; };
    UIButton *cancel = WQMFlowButton(WQML(@"CANCEL", @"取消"), NO, ^{ [weakSelf closeTapped]; });
    [views addObjectsFromArray:@[self.spacer, hold, cancel]];
    UIStackView *page = [self column:views];
    page.accessibilityIdentifier = @"keyReset.lost";
    [self showPage:page];
}

/// A new key is a first key again: whether opening needs verification is asked as the first
/// time (nothing to ask without a passcode).
- (void)chooseProtectionForNewKey
{
    if (WQMKeyAuthenticator.deviceProof == WQMDeviceProofNone) { [self makeNewKeyWithVerification:NO]; return; }
    __weak typeof(self) weakSelf = self;
    [self showPage:[WQMKeySetup protectionPageInSheet:self proof:WQMKeyAuthenticator.deviceProof name:WQMKeyAuthenticator.proofName
                                               choice:^(BOOL verification) { [weakSelf makeNewKeyWithVerification:verification]; }]];
}

- (void)makeNewKeyWithVerification:(BOOL)verification
{
    __weak typeof(self) weakSelf = self;
    [WQMKeySetup makeKeyWithVerification:verification replacingLost:YES completion:^(BOOL made, NSError *error) {
        // Only the key was wanted: no operation goes on with this verification.
        [WQMKeyAuthenticator endOperation];
        typeof(self) self = weakSelf;
        if (!self) return;
        if (made) {
            self->_changed = YES;
            [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
            [self showLostDone];
        } else if (error) {
            [self showFailure:[WQMKeySetup messageForKeyError:error]];
        }
    }];
}

- (void)showLostDone
{
    NSString *line = _count
        ? [NSString stringWithFormat:WQML(@"KEY_NEW_DONE_LINE", @"之后的加密备份用新密钥。打不开的 %lu 份可以在备份列表里删除。"), (unsigned long)_count]
        : WQML(@"KEY_RESET_DONE_NONE", @"之后的加密备份用新密钥。");
    __weak typeof(self) weakSelf = self;
    UIButton *done = WQMFlowButton(WQML(@"DONE", @"完成"), YES, ^{ [weakSelf closeTapped]; });
    done.accessibilityIdentifier = @"keyReset.done";
    UIStackView *page = [self column:@[
        [self markWithSymbol:@"checkmark.circle.fill" tint:UIColor.systemGreenColor],
        [self centered:WQML(@"KEY_NEW_DONE_TITLE", @"已生成新的加密密钥") size:20 weight:UIFontWeightBold color:UIColor.labelColor],
        [self centered:line size:14.5 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor],
        self.spacer, done]];
    page.accessibilityIdentifier = @"keyReset.finished";
    [self showPage:page];
}

@end
