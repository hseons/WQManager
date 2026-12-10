#import "WQMBackupCapability.h"
#import <stdatomic.h>
#import "WQMBackupStore.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"

static atomic_bool gWQMKeyLost;

void WQMBackupCapabilityRefreshKeyState(void)
{
    atomic_store(&gWQMKeyLost, WQMKeyStore.state == WQMKeyStoreStateLost);
}

BOOL WQMBackupEncryptionKeyLost(void)
{
    return atomic_load(&gWQMKeyLost);
}

void WQMBackupCapabilitySetKeyLostForTesting(BOOL lost)
{
    atomic_store(&gWQMKeyLost, lost);
}

NSString *WQMBackupCannotDoReason(WQMBackupRecord *backup, WQMBackupAction action)
{
    // Without the key nothing in an encrypted backup can be read or rewritten; it can only go.
    if (backup.encrypted && WQMBackupEncryptionKeyLost() && action != WQMBackupActionDelete) {
        return WQML(@"BACKUP_DETAIL_KEY_LOST", @"这台手机的加密密钥已丢失，打不开这份备份");
    }
    switch (action) {
        case WQMBackupActionRestore:
        case WQMBackupActionVerify:
            return nil;
        case WQMBackupActionDelete:
            // Protection is what keeps a backup from being deleted by mistake. An encrypted one
            // whose key is lost can no longer be opened, nor its protection turned off: it may go.
            if (backup.encrypted && WQMBackupEncryptionKeyLost()) return nil;
            return backup.protectedBackup ? WQML(@"BACKUP_DETAIL_DELETE_PROTECTED", @"先关闭「重要备份」才能删除") : nil;
        case WQMBackupActionBrowse:
        case WQMBackupActionFindFiles:
        case WQMBackupActionCompare:
        case WQMBackupActionEditNote:
        case WQMBackupActionProtect:
            // Encrypted ones too (S4b-3): read through their file table, one file decrypted at a time.
            return nil;
        case WQMBackupActionMigrate:
            // Sealed with a transfer key (S7); an encrypted backup is opened with this phone's key first.
            return nil;
        case WQMBackupActionExport:
            // Sending an encrypted backup elsewhere needs an export password (S6).
            return backup.encrypted ? WQML(@"BACKUP_DETAIL_NEEDS_EXPORT_PASSWORD", @"需要导出密码，之后的版本支持") : nil;
    }
    return nil;
}

BOOL WQMBackupCanDo(WQMBackupRecord *backup, WQMBackupAction action)
{
    return WQMBackupCannotDoReason(backup, action) == nil;
}
