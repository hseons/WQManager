#import <Foundation/Foundation.h>

@class WQMAppModel;
@class WQMBackupRecord;
@class UINavigationController;

NS_ASSUME_NONNULL_BEGIN

/// 恢复前统一的确认文案：「负载模式：…」这一行两句确认都要带。
FOUNDATION_EXPORT NSString *WQMLoadProfileConfirmationLine(void);

/// 恢复的确认与执行：弹出恢复面板（WQMRestoreFlowViewController）——会变的目录、按住开始、
/// 目标 App 关闭检查、分步进度和结果都在面板里。
///
/// 应用页、备份页、记录详情、空间透镜都用它，保证各入口的文案、顺序、失败兜底完全一致。
@interface WQMRestoreConfirmationPresenter : NSObject

/// 失败时如果需要跳「访问能力」页，就用这个导航控制器。
- (instancetype)initWithNavigationController:(nullable UINavigationController *)navigationController NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// 开始确认流程。completion 只在真正执行过恢复后回调，参数表示是否成功；
/// 用户取消不回调。
- (void)beginForBackup:(WQMBackupRecord *)backup
                   app:(WQMAppModel *)app
            completion:(nullable void (^)(BOOL restored))completion;

@end

NS_ASSUME_NONNULL_END
