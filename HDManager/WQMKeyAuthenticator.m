#import "WQMKeyAuthenticator.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import <UIKit/UIKit.h>

static LAContext *gWQMOperation;

@implementation WQMKeyAuthenticator

+ (void)initialize
{
    if (self != WQMKeyAuthenticator.class) return;
    // Leaving the foreground ends any operation's verification (§5.4).
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        [WQMKeyAuthenticator endOperation];
    }];
}

+ (WQMDeviceProof)deviceProof
{
    LAContext *context = [LAContext new];
    NSError *error = nil;
    if (![context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error]) return WQMDeviceProofNone;
    // Biometrics present but not set up (or locked out): the system asks for the passcode.
    if (![context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:NULL]) return WQMDeviceProofPasscode;
    switch (context.biometryType) {
        case LABiometryTypeFaceID: return WQMDeviceProofFaceID;
        case LABiometryTypeTouchID: return WQMDeviceProofTouchID;
        case LABiometryTypeOpticID: return WQMDeviceProofOpticID;
        default: return WQMDeviceProofPasscode;
    }
}

+ (NSString *)proofName
{
    switch (self.deviceProof) {
        case WQMDeviceProofFaceID: return WQML(@"PROOF_FACE_ID", @"面容 ID");
        case WQMDeviceProofTouchID: return WQML(@"PROOF_TOUCH_ID", @"触控 ID");
        case WQMDeviceProofOpticID: return @"Optic ID";
        default: return WQML(@"PROOF_PASSCODE", @"锁屏密码");
    }
}

+ (BOOL)passcodeMissing
{
#if DEBUG
    if (getenv("WQM_DEBUG_NO_PASSCODE")) return YES;   // UI checks: the simulator counts as having one
#endif
    NSError *error = nil;
    if ([[LAContext new] canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error]) return NO;
    return error.code == LAErrorPasscodeNotSet;
}

+ (void)verifyWithReason:(NSString *)reason completion:(void (^)(LAContext *, NSError *))completion
{
    LAContext *context = [LAContext new];
    context.localizedCancelTitle = WQML(@"CANCEL", @"取消");
    [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:reason reply:^(BOOL success, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(success ? context : nil, success ? nil : error); });
    }];
}

+ (void)beginOperationWithReason:(NSString *)reason completion:(void (^)(BOOL, NSError *))completion
{
    if (!WQMKeyStore.verificationEnabled || gWQMOperation) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, nil); });
        return;
    }
    [self verifyWithReason:reason completion:^(LAContext *context, NSError *error) {
        if (context) {
            gWQMOperation = context;
            [WQMKeyStore setOperationContext:context];
        }
        completion(context != nil, error);
    }];
}

+ (BOOL)operationActive
{
    return gWQMOperation != nil;
}

+ (void)adoptOperationContext:(LAContext *)context
{
    [gWQMOperation invalidate];
    gWQMOperation = context;
    [WQMKeyStore setOperationContext:context];
}

+ (void)endOperation
{
    [gWQMOperation invalidate];
    gWQMOperation = nil;
    [WQMKeyStore setOperationContext:nil];
}

+ (NSString *)messageForError:(NSError *)error
{
    switch ((LAError)error.code) {
        case LAErrorUserCancel:
        case LAErrorAppCancel:
        case LAErrorSystemCancel:
            return WQML(@"VERIFY_CANCELLED", @"没有验证，未打开加密备份。");
        case LAErrorPasscodeNotSet:
            return WQML(@"VERIFY_NO_PASSCODE", @"这台手机没有设置锁屏密码。");
        default:
            return WQML(@"VERIFY_FAILED", @"验证没有通过。");
    }
}

@end
