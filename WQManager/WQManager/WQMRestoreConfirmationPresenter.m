#import "WQMRestoreConfirmationPresenter.h"

#import <UIKit/UIKit.h>

#import "WQMAppModel.h"
#import "WQMAlertPresenter.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMPreferences.h"
#import "WQMRestoreService.h"
#import "WQMRestoreFlowViewController.h"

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

/// The restore sheet (WQMRestoreFlowViewController) takes it from here: what changes,
/// hold to start, the app closed or vouched for, progress and the result.
- (void)beginForBackup:(WQMBackupRecord *)backup
                   app:(WQMAppModel *)app
            completion:(void (^)(BOOL))completion
{
    if (!backup || !app) return;
    _completion = [completion copy];
    _pendingApp = app;
    WQMRestoreFlowViewController *flow = [[WQMRestoreFlowViewController alloc] initWithBackup:backup app:app];
    __weak typeof(self) weakSelf = self;
    flow.finishHandler = ^(BOOL restored) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        void (^done)(BOOL) = self->_completion;
        self->_completion = nil;
        self->_pendingApp = nil;
        if (done) done(restored);
    };
    [WQMAlertPresenter presentViewController:flow animated:YES completion:nil];
}

@end
