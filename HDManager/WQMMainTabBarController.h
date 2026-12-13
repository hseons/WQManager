#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMMainTabBarController : UITabBarController <UITabBarControllerDelegate>
- (void)openSharedBackupAtURL:(NSURL *)url;
- (void)openImportPicker;
/// 接收端 deep link：已校验的迁移码，进入备份页的接收流程。
- (void)openMigrationCode:(NSString *)code;
/// 设置 › 备份存储。
- (void)openBackupStorageSettings;
@end

NS_ASSUME_NONNULL_END

