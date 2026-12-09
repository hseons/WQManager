#import "WQMBackupCapability.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"

NSString *WQMBackupCannotDoReason(WQMBackupRecord *backup, WQMBackupAction action)
{
    switch (action) {
        case WQMBackupActionRestore:
        case WQMBackupActionVerify:
            return nil;
        case WQMBackupActionDelete:
            // Protection is what keeps a backup from being deleted by mistake.
            return backup.protectedBackup ? WQML(@"BACKUP_DETAIL_DELETE_PROTECTED", @"先关闭「重要备份」才能删除") : nil;
        case WQMBackupActionBrowse:
        case WQMBackupActionFindFiles:
        case WQMBackupActionCompare:
        case WQMBackupActionEditNote:
        case WQMBackupActionProtect:
            // Encrypted backups can be restored, checked and deleted for now (S4b-3 adds the rest).
            return backup.encrypted ? WQML(@"BACKUP_DETAIL_ENCRYPTED_UNSUPPORTED", @"加密备份暂不支持") : nil;
        case WQMBackupActionExport:
        case WQMBackupActionMigrate:
            // Sending an encrypted backup elsewhere needs an export password (S6).
            return backup.encrypted ? WQML(@"BACKUP_DETAIL_NEEDS_EXPORT_PASSWORD", @"需要导出密码，之后的版本支持") : nil;
    }
    return nil;
}

BOOL WQMBackupCanDo(WQMBackupRecord *backup, WQMBackupAction action)
{
    return WQMBackupCannotDoReason(backup, action) == nil;
}
