#import <Foundation/Foundation.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// What can be done with one backup, as the backup detail page lists it.
typedef NS_ENUM(NSInteger, WQMBackupAction) {
    WQMBackupActionRestore,
    WQMBackupActionVerify,
    WQMBackupActionBrowse,
    WQMBackupActionFindFiles,
    WQMBackupActionCompare,
    WQMBackupActionExport,
    WQMBackupActionMigrate,
    WQMBackupActionEditNote,
    WQMBackupActionProtect,
    WQMBackupActionDelete,
};

/// Why `action` cannot be done with `backup` now, in a line for the row under it;
/// nil when it can. The one place that decides it: a later version that lets
/// encrypted backups do more changes only this.
FOUNDATION_EXPORT NSString *_Nullable WQMBackupCannotDoReason(WQMBackupRecord *backup, WQMBackupAction action);

/// Whether `action` can be done with `backup` now (no reason against it).
FOUNDATION_EXPORT BOOL WQMBackupCanDo(WQMBackupRecord *backup, WQMBackupAction action);

/// Reads again whether this phone's encryption key is lost: an encrypted backup then cannot be
/// opened, only deleted. Reads the keychain, so call it off the main thread; pages call it as
/// they load their backups and when WQMKeyStoreDidChangeNotification arrives.
FOUNDATION_EXPORT void WQMBackupCapabilityRefreshKeyState(void);
/// The last answer of WQMBackupCapabilityRefreshKeyState (NO before the first one).
FOUNDATION_EXPORT BOOL WQMBackupEncryptionKeyLost(void);
/// Tests set the key state without a keychain.
FOUNDATION_EXPORT void WQMBackupCapabilitySetKeyLostForTesting(BOOL lost);

NS_ASSUME_NONNULL_END
