#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The first launch after upgrading from 0.7.0: moves the old storage with
/// progress (docs/BACKUP_ENCRYPTION_PLAN.md §4.4), then says once what changed.
/// Cannot be dismissed while moving.
@interface WQMStorageMigrationViewController : UIViewController

/// Shows only the notice, for a move that finished in an earlier launch.
@property (nonatomic) BOOL summaryOnly;
/// Called after the sheet is dismissed. `openSettings`: the user asked for
/// Settings › Backup Storage.
@property (nonatomic, copy, nullable) void (^finishHandler)(BOOL openSettings);

@end

NS_ASSUME_NONNULL_END
