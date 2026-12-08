#import "WQMRestoreConfirmationPresenter.h"

#import "WQMAppClosedPrompt.h"
#import <UIKit/UIKit.h>

#import "WQMAccessViewController.h"
#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMNextSteps.h"
#import "WQMSpaceLensViewController.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMPreferences.h"
#import "WQMRestoreService.h"
#import "WQMSafetyPolicy.h"

NSString *WQMLoadProfileConfirmationLine(void)
{
    NSString *name;
    switch (WQMLoadProfileCurrent()) {
        case WQMLoadProfileStandard: name = WQML(@"LOAD_PROFILE_STANDARD", @"标准"); break;
        case WQMLoadProfileLowLoad: name = WQML(@"LOAD_PROFILE_LOWLOAD", @"低负载"); break;
        case WQMLoadProfileAutomatic:
        default: name = WQML(@"LOAD_PROFILE_AUTOMATIC", @"自动"); break;
    }
    return [NSString stringWithFormat:@"\n\n%@",
            [NSString stringWithFormat:WQML(@"LOAD_PROFILE_CONFIRM", @"负载模式：%@"), name]];
}

@implementation WQMRestoreConfirmationPresenter
{
    WQMConfirmationGate *_gate;
    __weak UINavigationController *_navigationController;
    void (^_completion)(BOOL restored);
    WQMAppModel *_pendingApp;
}

- (instancetype)initWithNavigationController:(UINavigationController *)navigationController
{
    self = [super init];
    if (self) _navigationController = navigationController;
    return self;
}

#pragma mark - 流程

- (void)beginForBackup:(WQMBackupRecord *)backup
                   app:(WQMAppModel *)app
            completion:(void (^)(BOOL))completion
{
    if (!backup || !app) return;
    _completion = [completion copy];
    _pendingApp = app;

    _gate = [WQMConfirmationGate new];
    NSString *operation = [@"restore:" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (![_gate beginForOperation:operation]) return;

    NSString *separator = WQML(@"LIST_SEPARATOR", @"、");
    NSString *message = [NSString stringWithFormat:
        WQML(@"WORKBENCH_CONFIRM_SCOPE", @"目标 App：%@（%@）\n\n写回范围：%@\n\n执行前会先备份当前数据。请保持目标 App 关闭。"),
        app.displayName, app.bundleIdentifier, [backup.requestedParts componentsJoinedByString:separator]];
    NSMutableArray<NSString *> *cleared = [backup.requestedParts mutableCopy];
    [cleared removeObjectsInArray:backup.parts];
    if (cleared.count) {
        message = [message stringByAppendingFormat:@"\n\n%@",
            [NSString stringWithFormat:WQML(@"WORKBENCH_CONFIRM_CLEAR", @"备份中没有这些目录，它们的现有内容会被清空：%@"),
             [cleared componentsJoinedByString:separator]]];
    }
    message = [message stringByAppendingString:WQMLoadProfileConfirmationLine()];

    UIAlertController *scope = [UIAlertController
        alertControllerWithTitle:WQML(@"RESTORE_SCOPE_TITLE", @"恢复范围确认")
                         message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self->_gate cancel];
    }]];
    [scope addAction:[UIAlertAction actionWithTitle:WQML(@"UNDERSTOOD_CONTINUE", @"我已了解，继续")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || ![self->_gate acknowledgeScopeForOperation:operation]) return;
        [self showFinalForBackup:backup app:app operation:operation];
    }]];
    [WQMAlertPresenter presentViewController:scope animated:YES completion:nil];
}

- (void)showFinalForBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app operation:(NSString *)operation
{
    NSString *message = [NSString stringWithFormat:
                         WQML(@"WORKBENCH_CONFIRM_FINAL",
                              @"选定范围内的当前数据将被替换或清空。\n\n"
                               "请输入 App 名称“%@”以确认执行。"), app.displayName];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:WQML(@"RESTORE_FINAL_TITLE", @"最终确认：替换 App 数据")
                         message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = app.displayName;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self->_gate cancel];
    }]];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"RESTORE_REPLACE_ACTION", @"替换数据")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSString *typed = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:
                           NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (![typed isEqualToString:app.displayName]) {
            UIAlertController *error = [UIAlertController
                alertControllerWithTitle:WQML(@"RESTORE_NAME_MISMATCH_TITLE", @"名称不匹配")
                                 message:WQML(@"RESTORE_NAME_MISMATCH_MESSAGE", @"没有执行任何操作，请重新确认。")
                          preferredStyle:UIAlertControllerStyleAlert];
            [error addAction:[UIAlertAction actionWithTitle:WQML(@"REENTER", @"重新输入")
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(__unused UIAlertAction *a) {
                [self showFinalForBackup:backup app:app operation:operation];
            }]];
            [WQMAlertPresenter presentViewController:error animated:YES completion:nil];
            return;
        }
        if (![self->_gate authorizeExecutionForOperation:operation]) return;
        [self confirmTargetClosedThenRestore:backup app:app];
    }]];
    [WQMAlertPresenter presentViewController:alert animated:YES completion:nil];
}

/// When the system will not say whether the target runs, the user has to vouch
/// that it is closed before the restore starts. A target seen running is refused
/// by WQMRestoreService itself, whatever the user says.
- (void)confirmTargetClosedThenRestore:(WQMBackupRecord *)backup app:(WQMAppModel *)app
{
    __weak typeof(self) weakSelf = self;
    [WQMAppClosedPrompt confirmClosedForApps:@{app.bundleIdentifier ?: @"": app.displayName ?: @""}
                                     proceed:^(NSSet<NSString *> *confirmedClosed) {
        [weakSelf executeBackup:backup app:app targetConfirmedClosed:confirmedClosed.count > 0];
    } cancel:^{
        // The user backed out: the restore never ran, so nothing is reported.
        __strong typeof(weakSelf) self = weakSelf;
        if (self) self->_completion = nil;
    }];
}

- (void)executeBackup:(WQMBackupRecord *)backup app:(WQMAppModel *)app targetConfirmedClosed:(BOOL)targetConfirmedClosed
{
    WQMLongOperationBanner *banner = WQMLongOperationBanner.shared;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"RESTORE_PROGRESS_TITLE", @"正在恢复")
                                                  status:WQML(@"PREPARING", @"准备中…")
                                           cancelHandler:nil]) return;
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    WQMRestoreService *service = [WQMRestoreService new];
    [service restoreBackup:backup toApp:app targetConfirmedClosed:targetConfirmedClosed progress:^(NSString *status) {
        [banner updateStatus:status];
    } completion:^(BOOL success, NSString *message, NSError *error) {
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [banner hideWithCompletion:^{
            __weak typeof(self) weakSelf = self;
            void (^finish)(void) = ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self) return;
                void (^done)(BOOL) = self->_completion;
                self->_completion = nil;
                if (done) done(success);
            };
            UIAlertController *result = nil;
            if (success) {
                // 恢复成功后按顺序接住下一步：先看这次改了什么，再回到 App。
                result = [WQMNextSteps
                    alertWithTitle:WQML(@"RESTORE_COMPLETE_TITLE", @"恢复完成")
                          message:message
                     primaryTitle:WQML(@"VIEW_HISTORY", @"查看记录")
                   primaryHandler:^{
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    UITabBarController *tabs = strongSelf ? strongSelf->_navigationController.tabBarController : nil;
                    finish();
                    if (tabs) tabs.selectedIndex = 3;
                }
                   secondaryTitle:WQML(@"VIEW_THIS_APP", @"查看这个 App")
                 secondaryHandler:^{
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    UINavigationController *navigation = strongSelf ? strongSelf->_navigationController : nil;
                    finish();
                    if (!navigation) return;
                    [navigation pushViewController:[[WQMSpaceLensViewController alloc] initWithApp:app] animated:YES];
                }];
            } else {
                result = [UIAlertController
                    alertControllerWithTitle:WQML(@"RESTORE_INCOMPLETE_TITLE", @"恢复未完成")
                                     message:message ?: error.localizedDescription
                              preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"确定")
                                                          style:UIAlertActionStyleDefault
                                                        handler:^(__unused UIAlertAction *a) { finish(); }]];
                [result addAction:[UIAlertAction actionWithTitle:WQML(@"ACCESS_TITLE", @"访问能力")
                                                          style:UIAlertActionStyleDefault
                                                        handler:^(__unused UIAlertAction *action) {
                    __strong typeof(weakSelf) self = weakSelf;
                    finish();
                    UINavigationController *navigation = self ? self->_navigationController : nil;
                    if (!navigation) return;
                    [navigation pushViewController:[[WQMAccessViewController alloc] initWithApp:app] animated:YES];
                }]];
            }
            [WQMAlertPresenter presentViewController:result animated:YES completion:nil];
        }];
    }];
}

@end
