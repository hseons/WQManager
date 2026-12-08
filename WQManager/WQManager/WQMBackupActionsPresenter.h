#import <UIKit/UIKit.h>

@class WQMBackupRecord;
@class WQMAppModel;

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

/// Opens the restore workbench for these versions of one app. The backup only
/// knows a bundle identifier, so the app is looked up on the device first:
/// found, the workbench can restore into it; not found, it stays read-only and
/// says why.
- (void)openWorkbenchForBackups:(NSArray<WQMBackupRecord *> *)versions;
/// Recomputes every file's hash against the manifest and records the result.
- (void)verifyContentForBackup:(WQMBackupRecord *)backup;
/// A new backup from the Backups tab: pick an app, then scope → confirm → back up.
- (void)presentNewBackupPicker;
/// Backs up the current data of an app that has backups; the app is looked up first.
- (void)backupCurrentDataForBundleIdentifier:(NSString *)bundleIdentifier displayName:(nullable NSString *)displayName;
/// After an import: open it in the workbench, or export it again.
- (void)presentImportNextStepsForBackup:(WQMBackupRecord *)backup;

@end

/// The content check of each backup, by path: @[verifiedAt or NSNull, failedAt or NSNull].
/// Reads the sidecar files, so call it off the main thread.
FOUNDATION_EXPORT NSDictionary<NSString *, NSArray *> *WQMBackupVerificationStates(NSArray<WQMBackupRecord *> *backups);

NS_ASSUME_NONNULL_END
