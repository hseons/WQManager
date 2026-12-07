#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupsViewController : UITableViewController <UIDocumentPickerDelegate>
@property (nonatomic, copy, nullable) UIViewController *(^migrationPreviewProvider)(WQMBackupRecord *backup);
- (void)importBackupAtURL:(NSURL *)url;
- (void)presentImportPicker;
/// 用外部传入的迁移码（系统相机扫到的 deep link）直接打开接收页。
- (void)receiveMigrationWithCode:(NSString *)code;
@end

NS_ASSUME_NONNULL_END

