#import <UIKit/UIKit.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// The actions on one backup: export, Wi‑Fi transfer, details, browse, the
/// restore center, compare, note, protection and delete. Shared by the backup
/// list and one app's backup page.
@interface WQMBackupActionsPresenter : NSObject
- (instancetype)initWithHost:(UIViewController *)host NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
/// `versions` are the other backups of the same app, for the restore center and compare.
- (void)presentActionsForBackup:(WQMBackupRecord *)backup
                       versions:(NSArray<WQMBackupRecord *> *)versions
                     sourceView:(UIView *)sourceView
                     sourceRect:(CGRect)sourceRect;
/// Called after a backup's note, protection or existence changed.
@property (nonatomic, copy, nullable) dispatch_block_t changeHandler;
/// A migration screen in its own navigation sheet.
+ (void)presentMigrationScreen:(UIViewController *)screen from:(UIViewController *)host;
@end

NS_ASSUME_NONNULL_END
