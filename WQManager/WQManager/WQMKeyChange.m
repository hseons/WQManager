#import "WQMKeyChange.h"
#import "WQMBackupRegistry.h"
#import "WQMBackupStore.h"
#import "WQMEncryptedBackup.h"
#import "WQMKeyStore.h"

@implementation WQMKeyChange

+ (BOOL)canResumeWithoutAsking
{
    return WQMKeyStore.hasPendingKeyChange && WQMKeyStore.state == WQMKeyStoreStateReady && !WQMKeyStore.verificationEnabled;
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
            NSString *folder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
            NSMutableArray<NSString *> *containers = [NSMutableArray new];
            for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
                NSString *path = [folder stringByAppendingPathComponent:name];
                if (![name hasPrefix:@"."] && [WQMEncryptedBackup isContainerAtPath:path]) [containers addObject:path];
            }
            NSUInteger done = 0, skipped = 0;
            for (NSString *path in containers) {
                @autoreleasepool {
                    if (![[WQMEncryptedBackup deviceKeyIDAtPath:path] isEqualToData:nextID]) {
                        NSString *before = [WQMBackupStore encryptedFingerprintAtPath:path];
                        WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:path];
                        BOOL registered = entry && before && [entry.fingerprint isEqualToString:before];
                        WQMEncryptedBackup *container = [WQMEncryptedBackup openAtPath:path deviceKey:current error:NULL];
                        NSDictionary *wrap = container ? [WQMEncryptedBackup wrapContentKey:container.contentKey backupID:container.backupID
                            kind:@"device" wrappingKey:next fields:@{@"KeyVersion": @(nextVersion), @"KeyID": nextID} error:NULL] : nil;
                        NSMutableArray *wraps = [NSMutableArray new];
                        if (wrap) [wraps addObject:wrap];
                        for (NSDictionary *other in container.keyWraps) {
                            if (![other[@"Kind"] isEqual:@"device"]) [wraps addObject:other];
                        }
                        if (wrap && [container replaceKeyWraps:wraps error:NULL]) {
                            // Still the same backup of this device: the registry follows its new header.
                            NSString *after = [WQMBackupStore encryptedFingerprintAtPath:path];
                            if (registered && after) {
                                entry.fingerprint = after;
                                [WQMBackupRegistry registerEntry:entry];
                            }
                        } else {
                            skipped++;   // the old key does not open it: nothing to hand over
                        }
                    }
                    done++;
                    if (progress) {
                        NSUInteger reached = done, total = containers.count;
                        dispatch_async(dispatch_get_main_queue(), ^{ progress(reached, total); });
                    }
                }
            }
            [current resetBytesInRange:NSMakeRange(0, current.length)];
            [next resetBytesInRange:NSMakeRange(0, next.length)];
            BOOL committed = [WQMKeyStore commitKeyChangeWithError:&error];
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

@end
