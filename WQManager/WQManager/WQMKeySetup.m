#import "WQMKeySetup.h"
#import "WQMBackupStore.h"
#import "WQMFlowKit.h"
#import "WQMKeyProtectionArtView.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import <LocalAuthentication/LocalAuthentication.h>

static UIView *WQMProtectionRow(NSString *symbol, UIColor *tint, NSString *title, NSString *detail)
{
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]]];
    icon.tintColor = tint;
    icon.contentMode = UIViewContentModeCenter;
    [icon.widthAnchor constraintEqualToConstant:26].active = YES;
    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[WQMFlowLabel(title, 14.5, UIFontWeightSemibold, UIColor.labelColor),
                                                                         WQMFlowLabel(detail, 12.5, UIFontWeightRegular, UIColor.secondaryLabelColor)]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 1;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.spacing = 11;
    row.alignment = UIStackViewAlignmentCenter;
    return row;
}

/// The protection question on its own, telling its owner when it is closed without an answer.
@interface WQMKeyQuestionSheet : WQMFlowSheetViewController
@property (nonatomic, copy, nullable) void (^closed)(void);
@end

@implementation WQMKeyQuestionSheet
- (void)closeTapped
{
    void (^closed)(void) = self.closed;
    self.closed = nil;
    [super closeTapped];
    if (closed) closed();
}
@end

@implementation WQMKeySetup

+ (BOOL)hasEncryptedBackups
{
    for (WQMBackupRecord *backup in WQMBackupStore.allBackups) {
        if (backup.encrypted) return YES;
    }
    return NO;
}

+ (BOOL)needsKey
{
    WQMKeyStoreState state = WQMKeyStore.state;
    return state == WQMKeyStoreStateNone || (state == WQMKeyStoreStateLost && !self.hasEncryptedBackups);
}

+ (BOOL)keyLostWithBackups
{
    return WQMKeyStore.state == WQMKeyStoreStateLost && self.hasEncryptedBackups;
}

+ (UIView *)protectionPageInSheet:(WQMFlowSheetViewController *)sheet proof:(WQMDeviceProof)proof name:(NSString *)proofName
                           choice:(void (^)(BOOL))choice
{
    NSString *symbol = proof == WQMDeviceProofFaceID ? @"faceid" : proof == WQMDeviceProofTouchID ? @"touchid"
                     : proof == WQMDeviceProofOpticID ? @"opticid" : @"lock.rectangle";
    UIView *header = [sheet headerWithTitle:WQML(@"PROTECT_TITLE", @"保护加密的备份")
                                   subtitle:WQML(@"PROTECT_SUBTITLE", @"第一次加密前，选一下要不要多一道验证") closable:YES];
    WQMKeyProtectionArtView *art = [[WQMKeyProtectionArtView alloc] initWithProof:proof];
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:@[
        WQMProtectionRow(symbol, UIColor.systemIndigoColor,
                         [NSString stringWithFormat:WQML(@"PROTECT_ROW_1", @"查看或恢复前，先验证%@"), proofName],
                         proof == WQMDeviceProofPasscode ? WQML(@"PROTECT_ROW_1_PASSCODE", @"每次操作验证一次")
                                                         : WQML(@"PROTECT_ROW_1_DETAIL", @"也可以用锁屏密码")),
        WQMProtectionRow(@"checkmark.shield.fill", UIColor.systemGreenColor, WQML(@"PROTECT_ROW_2", @"别人拿到你解锁的手机，也打不开"),
                         WQML(@"PROTECT_ROW_2_DETAIL", @"只有你本人能打开加密的备份")),
        WQMProtectionRow(@"list.bullet", UIColor.secondaryLabelColor, WQML(@"PROTECT_ROW_3", @"平时看列表不用验证"),
                         WQML(@"PROTECT_ROW_3_DETAIL", @"随时可以在设置里更改"))]];
    card.axis = UILayoutConstraintAxisVertical;
    card.spacing = 11;
    card.layoutMargins = UIEdgeInsetsMake(12, 14, 12, 14);
    card.layoutMarginsRelativeArrangement = YES;
    card.backgroundColor = UIColor.tertiarySystemFillColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    void (^chosen)(BOOL) = [choice copy];
    UIButton *on = WQMFlowButton(WQML(@"PROTECT_ON", @"开启（推荐）"), YES, ^{ chosen(YES); });
    on.accessibilityIdentifier = @"keySetup.protect.on";
    __weak WQMFlowSheetViewController *weakSheet = sheet;
    UIButton *off = WQMFlowButton(WQML(@"PROTECT_LATER", @"暂不使用"), NO, ^{
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:[NSString stringWithFormat:WQML(@"PROTECT_OFF_TITLE", @"不使用%@保护？"), proofName]
                             message:WQML(@"PROTECT_OFF_MESSAGE", @"别人拿到你解锁的手机时，可以直接打开加密的备份。")
                      preferredStyle:UIAlertControllerStyleAlert];
        UIAlertAction *cancel = [UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel handler:nil];
        [alert addAction:cancel];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"PROTECT_OFF_CONFIRM", @"不使用") style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *action) { chosen(NO); }]];
        alert.preferredAction = cancel;
        [weakSheet presentViewController:alert animated:YES completion:nil];
    });
    off.accessibilityIdentifier = @"keySetup.protect.off";
    UIStackView *page = [sheet column:@[header, art, card, sheet.spacer, on, off]];
    page.accessibilityIdentifier = @"keySetup.protect";
    [art startAnimating];
    return page;
}

+ (void)makeKeyWithVerification:(BOOL)verification replacingLost:(BOOL)replacingLost
                     completion:(void (^)(BOOL, NSError *))completion
{
    void (^make)(LAContext *) = ^(LAContext *context) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            NSMutableData *key = replacingLost
                ? [WQMKeyStore replaceLostDeviceKeyWithVerification:verification context:context error:&error]
                : [WQMKeyStore createDeviceKeyWithVerification:verification context:context error:&error];
            BOOL made = key != nil;
            [key resetBytesInRange:NSMakeRange(0, key.length)];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (made && context) [WQMKeyAuthenticator adoptOperationContext:context];
                completion(made, made ? nil : (error ?: [NSError errorWithDomain:WQMKeyStoreErrorDomain code:WQMKeyStoreErrorNotCreated userInfo:nil]));
            });
        });
    };
    if (!verification) { make(nil); return; }
    [WQMKeyAuthenticator verifyWithReason:WQML(@"VERIFY_REASON_TURN_ON", @"开启加密备份的验证")
                               completion:^(LAContext *context, NSError *error) {
        if (context) { make(context); return; }
        BOOL cancelled = error.code == LAErrorUserCancel || error.code == LAErrorAppCancel || error.code == LAErrorSystemCancel;
        completion(NO, cancelled ? nil : error);
    }];
}

+ (void)obtainKeyFrom:(UIViewController *)host reason:(NSString *)reason
           completion:(void (^)(NSMutableData *, NSUInteger, NSError *))completion
{
    // An operation already under way (a backup, a restore) keeps its verification: only one
    // begun here, or with the key made here, is ended here.
    BOOL alreadyActive = WQMKeyAuthenticator.operationActive;
    void (^fetch)(void) = ^{
        NSError *error = nil;
        NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&error];
        NSUInteger version = WQMKeyStore.keyVersion;
        if (!alreadyActive) [WQMKeyAuthenticator endOperation];
        completion(key, version, key ? nil : error);
    };
    if (self.keyLostWithBackups) {
        completion(nil, 0, [NSError errorWithDomain:WQMKeyStoreErrorDomain code:WQMKeyStoreErrorLost userInfo:nil]);
        return;
    }
    if (self.needsKey) {
        void (^make)(BOOL) = ^(BOOL verification) {
            [self makeKeyWithVerification:verification replacingLost:NO completion:^(BOOL made, NSError *error) {
                if (made) fetch();
                else completion(nil, 0, error);
            }];
        };
        if (WQMKeyAuthenticator.deviceProof == WQMDeviceProofNone) { make(NO); return; }
        WQMKeyQuestionSheet *sheet = [WQMKeyQuestionSheet new];
        __weak WQMKeyQuestionSheet *weakSheet = sheet;
        sheet.closed = ^{ completion(nil, 0, nil); };
        [sheet showPage:[self protectionPageInSheet:sheet proof:WQMKeyAuthenticator.deviceProof name:WQMKeyAuthenticator.proofName
                                             choice:^(BOOL verification) {
            weakSheet.closed = nil;
            [weakSheet.presentingViewController dismissViewControllerAnimated:YES completion:^{ make(verification); }];
        }]];
        [host presentViewController:sheet animated:YES completion:nil];
        return;
    }
    [WQMKeyAuthenticator beginOperationWithReason:reason completion:^(BOOL allowed, NSError *error) {
        if (allowed) fetch();
        else completion(nil, 0, error);
    }];
}

+ (NSString *)messageForKeyError:(NSError *)error
{
    if ([error.domain isEqualToString:LAErrorDomain]) return [WQMKeyAuthenticator messageForError:error];
    if (![error.domain isEqualToString:WQMKeyStoreErrorDomain]) {
        return error.localizedDescription ?: WQML(@"UNKNOWN_ERROR", @"未知错误");
    }
    switch ((WQMKeyStoreError)error.code) {
        case WQMKeyStoreErrorLost:
            return WQML(@"KEY_ERROR_LOST", @"加密密钥已丢失。可以在 设置 › 备份存储 里生成新的加密密钥。");
        case WQMKeyStoreErrorUnavailable:
            return WQML(@"KEY_ERROR_LOCKED", @"手机已锁定，解锁后再试。");
        default:
            return WQML(@"KEY_ERROR_FAILED", @"没能完成，请再试一次。");
    }
}

@end
