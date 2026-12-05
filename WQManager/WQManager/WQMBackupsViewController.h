#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupsViewController : UITableViewController <UIDocumentPickerDelegate, UISearchBarDelegate>
@property (nonatomic, copy, nullable) UIViewController *(^migrationPreviewProvider)(WQMBackupRecord *backup);
- (void)importBackupAtURL:(NSURL *)url;
- (void)presentImportPicker;
/// 用外部传入的迁移码（系统相机扫到的 deep link）直接打开接收页。
- (void)receiveMigrationWithCode:(NSString *)code;
/// 从应用详情跳到这个 App 的备份：设置搜索词并回到列表顶部。
/// `bundleIdentifier` 传 nil 等同于清空搜索、显示全部备份。
- (void)showBackupsForBundleIdentifier:(nullable NSString *)bundleIdentifier;
@end

NS_ASSUME_NONNULL_END

