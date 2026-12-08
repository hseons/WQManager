#import "WQMNextSteps.h"

#import "WQMAlertPresenter.h"
#import "WQMBackupArchiveService.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"

@implementation WQMNextSteps

+ (UIAlertController *)alertWithTitle:(NSString *)title
                              message:(nullable NSString *)message
                         primaryTitle:(nullable NSString *)primaryTitle
                       primaryHandler:(nullable dispatch_block_t)primaryHandler
                       secondaryTitle:(nullable NSString *)secondaryTitle
                     secondaryHandler:(nullable dispatch_block_t)secondaryHandler
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    if (primaryTitle.length) {
        [alert addAction:[UIAlertAction actionWithTitle:primaryTitle
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            if (primaryHandler) primaryHandler();
        }]];
    }
    if (secondaryTitle.length) {
        [alert addAction:[UIAlertAction actionWithTitle:secondaryTitle
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            if (secondaryHandler) secondaryHandler();
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"DONE", @"完成")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    return alert;
}

+ (void)exportBackup:(WQMBackupRecord *)backup
                 from:(UIViewController *)presenter
           sourceView:(nullable UIView *)sourceView
{
    if (!backup || !presenter) return;
    if (![WQMLongOperationBanner startOperationWithTitle:WQML(@"EXPORT_PROGRESS_TITLE", @"正在准备导出")
                                                  status:WQML(@"EXPORT_PROGRESS_MESSAGE", @"校验并复制备份包…")
                                           cancelHandler:nil]) return;
    WQMBackupArchiveService *service = [WQMBackupArchiveService new];
    __weak typeof(presenter) weakPresenter = presenter;
    [service prepareExportForBackup:backup completion:^(NSURL *exportURL, NSError *error) {
        [WQMLongOperationBanner.shared hideWithCompletion:^{
            __strong typeof(weakPresenter) presenter = weakPresenter;
            if (!presenter) return;
            if (!exportURL) {
                [WQMAlertPresenter presentAlertWithTitle:WQML(@"EXPORT_FAILED_TITLE", @"导出失败")
                                                 message:error.localizedDescription];
                return;
            }
            UIActivityViewController *share = [[UIActivityViewController alloc]
                initWithActivityItems:@[exportURL] applicationActivities:nil];
            UIView *anchor = sourceView ?: presenter.view;
            share.popoverPresentationController.sourceView = anchor;
            share.popoverPresentationController.sourceRect = anchor.bounds;
            share.completionWithItemsHandler = ^(UIActivityType __unused type, BOOL __unused completed,
                                                 NSArray *__unused items, NSError *__unused activityError) {
                [NSFileManager.defaultManager removeItemAtURL:exportURL.URLByDeletingLastPathComponent
                                                        error:nil];
            };
            [WQMAlertPresenter presentViewController:share animated:YES completion:nil];
        }];
    }];
}

@end
