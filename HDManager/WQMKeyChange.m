#import "WQMKeyChange.h"
#import "WQMBackupRegistry.h"
#import "WQMBackupStore.h"
#import "WQMEncryptedBackup.h"
#import "WQMKeyStore.h"
#import "WQMRecoveryPassword.h"
#import "WQMLanguageManager.h"

NSErrorDomain const WQMKeyChangeErrorDomain = @"WQMKeyChange";

@implementation WQMKeyChange

+ (BOOL)canResumeWithoutAsking
{
    return WQMKeyStore.hasPendingKeyChange && WQMKeyStore.state == WQMKeyStoreStateReady && !WQMKeyStore.verificationEnabled;
}

/// The registry follows a header that was rewritten: still the same backup of this device.
/// One that was not registered as it stood does not become so.
static void WQMKeyChangeRegistryFollows(NSString *path, NSString *before)
{
    WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:path];
    NSString *after = [WQMBackupStore encryptedFingerprintAtPath:path];
    if (!entry || !before || !after || ![entry.fingerprint isEqualToString:before]) return;
    entry.fingerprint = after;
    [WQMBackupRegistry registerEntry:entry];
}

/// The containers in the library, by path.
static NSArray<NSString *> *WQMKeyChangeContainers(void)
{
    NSString *folder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
    NSMutableArray<NSString *> *containers = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
        NSString *path = [folder stringByAppendingPathComponent:name];
        if (![name hasPrefix:@"."] && [WQMEncryptedBackup isContainerAtPath:path]) [containers addObject:path];
    }
    return containers;
}

/// Drops, from every container, the device wraps `superseded` names (never a backup's last).
static void WQMKeyChangeDropWraps(BOOL (^superseded)(NSDictionary *wrap))
{
    for (NSString *path in WQMKeyChangeContainers()) {
        @autoreleasepool {
            NSString *before = [WQMBackupStore encryptedFingerprintAtPath:path];
            BOOL changed = NO;
            if ([WQMEncryptedBackup removeDeviceWrapsAtPath:path where:superseded changed:&changed error:NULL] && changed) {
                WQMKeyChangeRegistryFollows(path, before);
            }
        }
    }
}

+ (void)changeKeyWithContext:(LAContext *)context
                    progress:(void (^)(NSUInteger, NSUInteger))progress
                  completion:(void (^)(BOOL, NSUInteger, NSError *))completion
{
    void (^finish)(BOOL, NSUInteger, NSError *) = ^(BOOL changed, NSUInteger skipped, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(changed, skipped, error); });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @synchronized (WQMBackupStore.class) {
            NSError *error = nil;
            NSMutableData *current = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:context error:&error];
            NSMutableData *next = current ? [WQMKeyStore nextDeviceKeyWithContext:context error:&error] : nil;
            if (!next) {
                [current resetBytesInRange:NSMakeRange(0, current.length)];
                finish(NO, 0, error);
                return;
            }
            NSData *nextID = [WQMKeyStore keyIDForDeviceKey:next];
            NSUInteger nextVersion = WQMKeyStore.pendingKeyVersion;
            NSArray<NSString *> *containers = WQMKeyChangeContainers();
            // First every backup gets K sealed with the new key *beside* the wrap of the key in
            // use: until the new key is the key, each still opens with the one in use, and
            // stopping here (or failing to write one header) costs nothing.
            NSUInteger done = 0, skipped = 0, failed = 0;
            NSError *firstFailure = nil;
            for (NSString *path in containers) {
                @autoreleasepool {
                    NSString *before = [WQMBackupStore encryptedFingerprintAtPath:path];
                    NSError *handoverError = nil;
                    switch ([WQMEncryptedBackup handOverContainerAtPath:path fromDeviceKey:current toDeviceKey:next
                                                             keyVersion:nextVersion error:&handoverError]) {
                        case WQMKeyHandoverAdded:
                            WQMKeyChangeRegistryFollows(path, before);
                            break;
                        case WQMKeyHandoverAlreadyThere:
                            break;
                        case WQMKeyHandoverNotOpened:
                            skipped++;   // the key in use never opened it: nothing to hand over
                            break;
                        case WQMKeyHandoverFailed:
                            failed++;    // it opens with the key in use, and must go on doing so
                            firstFailure = firstFailure ?: handoverError;
                            break;
                    }
                    done++;
                    if (progress) {
                        NSUInteger reached = done, total = containers.count;
                        dispatch_async(dispatch_get_main_queue(), ^{ progress(reached, total); });
                    }
                }
            }
            [current resetBytesInRange:NSMakeRange(0, current.length)];
            if (failed) {
                // Switching now would leave those backups without a key. Nothing is switched:
                // the key in use stays the key, the next one waits for another try.
                [next resetBytesInRange:NSMakeRange(0, next.length)];
                NSMutableDictionary *info = [@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                    WQML(@"KEY_RESET_HANDOVER_FAILED", @"有 %lu 份加密备份没能改用新密钥，所以没有更换密钥，所有备份仍照常能打开。请确认存储空间充足后再试一次。"),
                    (unsigned long)failed]} mutableCopy];
                if (firstFailure) info[NSUnderlyingErrorKey] = firstFailure;
                finish(NO, skipped, [NSError errorWithDomain:WQMKeyChangeErrorDomain code:WQMKeyChangeErrorHandover userInfo:info]);
                return;
            }
            BOOL committed = [WQMKeyStore commitKeyChangeWithError:&error];
            // Only now, with the new key the key, do the wraps of the old one go.
            if (committed) WQMKeyChangeDropWraps(^BOOL(NSDictionary *wrap) { return ![wrap[@"KeyID"] isEqual:nextID]; });
            // A recovery password opens the old key, which seals nothing any more (§5.6): it goes, and
            // the person is asked to set one again. (That of a key lost earlier, whose backups this
            // reset could not hand over, stays: it is the only way left into them.)
            if (committed) [WQMRecoveryPassword removeUnneededFilesExceptKeyID:nextID];
            [next resetBytesInRange:NSMakeRange(0, next.length)];
            // On the main queue and outside the lock: observers refresh the interface, and some
            // ask the store or the key store, which this lock or the key store's would block.
            if (committed) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
                });
            }
            finish(committed, skipped, error);
        }
    });
}

+ (void)removeSupersededWraps
{
    // By key version, so without the key (and without asking for it): once a reset is
    // committed, wraps of any other version open with a key that no longer exists.
    NSUInteger version = WQMKeyStore.keyVersion;
    if (!version || WQMKeyStore.hasPendingKeyChange) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized (WQMBackupStore.class) {
            if (WQMKeyStore.hasPendingKeyChange || WQMKeyStore.keyVersion != version) return;
            NSString *folder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
            for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
                NSString *path = [folder stringByAppendingPathComponent:name];
                if ([name hasPrefix:@"."]) continue;
                // Only a backup holding this version's wrap *and* another has anything to drop;
                // one with none of this version is left as it is.
                NSArray<NSNumber *> *versions = [WQMEncryptedBackup deviceKeyVersionsAtPath:path];
                if (versions.count < 2 || ![versions containsObject:@(version)]) continue;
                NSString *before = [WQMBackupStore encryptedFingerprintAtPath:path];
                BOOL changed = NO;
                if ([WQMEncryptedBackup removeDeviceWrapsAtPath:path where:^BOOL(NSDictionary *wrap) {
                        return ![wrap[@"KeyVersion"] isEqual:@(version)];
                    } changed:&changed error:NULL] && changed) {
                    WQMKeyChangeRegistryFollows(path, before);
                }
            }
        }
    });
}

@end
