#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Settings › Backup Encryption: the encryption key, verifying before encrypted
/// backups open, the recovery password, and recovering, creating or resetting the
/// key (docs/BACKUP_ENCRYPTION_PLAN.md §4.2). Where backups are kept is on
/// Settings › Backup Storage.
@interface WQMBackupEncryptionViewController : UITableViewController
@end

NS_ASSUME_NONNULL_END
