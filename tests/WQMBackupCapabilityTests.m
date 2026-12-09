#import <Foundation/Foundation.h>
#import "WQMBackupCapability.h"
#import "WQMBackupStore.h"
static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }
int main(void) { @autoreleasepool {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"Documents"] withIntermediateDirectories:YES attributes:nil error:nil];
    [@{@"Format":@2, @"Complete":@YES, @"BundleID":@"com.example.app", @"DisplayName":@"示例 App", @"ScopeCode":@"quick", @"Created":NSDate.date,
       @"Parts":@[@"Documents"], @"PartHashes":@{@"Documents":@"hash"}} writeToFile:[root stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
    WQMBackupRecord *backup = [WQMBackupRecord recordAtPath:root error:nil];
    Check(backup != nil, @"fixture backup reads");
    WQMBackupAction all[] = {WQMBackupActionRestore, WQMBackupActionVerify, WQMBackupActionBrowse, WQMBackupActionFindFiles, WQMBackupActionCompare,
                             WQMBackupActionExport, WQMBackupActionMigrate, WQMBackupActionEditNote, WQMBackupActionProtect, WQMBackupActionDelete};
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        Check(WQMBackupCanDo(backup, all[i]) && !WQMBackupCannotDoReason(backup, all[i]), @"a plain, unprotected backup can do everything");
    }

    backup.encrypted = YES;
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        BOOL allowed = all[i] == WQMBackupActionRestore || all[i] == WQMBackupActionVerify || all[i] == WQMBackupActionDelete;
        Check(WQMBackupCanDo(backup, all[i]) == allowed, @"an encrypted backup can only be restored, checked and deleted");
        Check(allowed || WQMBackupCannotDoReason(backup, all[i]).length > 0, @"every greyed action says why");
    }
    Check(![WQMBackupCannotDoReason(backup, WQMBackupActionBrowse) isEqualToString:WQMBackupCannotDoReason(backup, WQMBackupActionExport)],
          @"sending an encrypted backup elsewhere gives its own reason");

    backup.encrypted = NO;
    backup.protectedBackup = YES;
    Check(!WQMBackupCanDo(backup, WQMBackupActionDelete) && WQMBackupCannotDoReason(backup, WQMBackupActionDelete).length > 0,
          @"a protected backup cannot be deleted and says to lift the protection");
    Check(WQMBackupCanDo(backup, WQMBackupActionProtect), @"the protection itself can still be turned off");
    backup.encrypted = YES;
    Check(!WQMBackupCanDo(backup, WQMBackupActionDelete), @"protection also blocks deleting an encrypted backup");

    // The key is lost: an encrypted backup can only be deleted, whatever else it is; a plain one is untouched.
    backup.protectedBackup = NO;
    WQMBackupCapabilitySetKeyLostForTesting(YES);
    Check(WQMBackupEncryptionKeyLost(), @"the key state reads back");
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        BOOL allowed = all[i] == WQMBackupActionDelete;
        Check(WQMBackupCanDo(backup, all[i]) == allowed, @"without the key an encrypted backup can only be deleted");
    }
    Check([WQMBackupCannotDoReason(backup, WQMBackupActionRestore) isEqualToString:WQMBackupCannotDoReason(backup, WQMBackupActionVerify)],
          @"every greyed action gives the lost key as the reason");
    backup.encrypted = NO;
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        Check(WQMBackupCanDo(backup, all[i]), @"a lost key does not touch a backup that is not encrypted");
    }
    // Protected and encrypted, key lost: neither protection nor anything else can be changed, so it may go.
    backup.encrypted = YES;
    backup.protectedBackup = YES;
    Check(WQMBackupCanDo(backup, WQMBackupActionDelete), @"a protected encrypted backup whose key is lost can be deleted");
    Check(!WQMBackupCanDo(backup, WQMBackupActionProtect), @"its protection still cannot be turned off");
    backup.encrypted = NO;
    Check(!WQMBackupCanDo(backup, WQMBackupActionDelete), @"a lost key does not lift protection from a backup that is not encrypted");
    WQMBackupCapabilitySetKeyLostForTesting(NO);
    backup.encrypted = YES;
    Check(!WQMBackupCanDo(backup, WQMBackupActionDelete), @"with the key, protection still blocks deleting an encrypted backup");
    [fm removeItemAtPath:root error:nil];
} printf("WQM backup capability tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
