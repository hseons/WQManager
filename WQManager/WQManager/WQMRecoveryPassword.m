#import "WQMRecoveryPassword.h"
#import "WQMPasswordKey.h"
#import "WQMPasswordStrength.h"
#import "WQMBackupRegistry.h"
#import "WQMBackupStore.h"
#import "WQMEncryptedBackup.h"
#import "WQMEncryptedBackupReader.h"
#import "WQMKeyStore.h"
#import "WQManager-Swift.h"

NSErrorDomain const WQMRecoveryPasswordErrorDomain = @"WQMRecoveryPassword";

static NSError *WQMRecoveryError(WQMRecoveryPasswordError code, NSError *underlying)
{
    return [NSError errorWithDomain:WQMRecoveryPasswordErrorDomain code:code
                           userInfo:underlying ? @{NSUnderlyingErrorKey: underlying} : nil];
}

static NSString *WQMHex(NSData *data)
{
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

/// What the seal authenticates besides M: this format and the KeyID the file claims, so a file
/// renamed or edited to name another key does not open.
static NSData *WQMRecoveryContext(NSData *keyID)
{
    return [[@"WQManager recovery key r1|" stringByAppendingString:WQMHex(keyID)] dataUsingEncoding:NSUTF8StringEncoding];
}

@implementation WQMRecoveryResult
@end

@implementation WQMRecoveryPassword

+ (NSString *)folderPath
{
    return [WQMBackupStore.backupRoot stringByAppendingPathComponent:@"_keys"];
}

/// Every recovery file that reads as one, by path.
+ (NSDictionary<NSString *, NSDictionary *> *)files
{
    NSMutableDictionary *files = [NSMutableDictionary new];
    NSString *folder = self.folderPath;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
        if ([name hasPrefix:@"."] || ![name.pathExtension isEqualToString:@"plist"]) continue;
        NSString *path = [folder stringByAppendingPathComponent:name];
        NSDictionary *file = [NSDictionary dictionaryWithContentsOfFile:path];
        NSData *keyID = file[@"KeyID"], *wrapped = file[@"Wrapped"];
        if (![file isKindOfClass:NSDictionary.class] || ![file[@"Format"] isEqual:@1] ||
            ![keyID isKindOfClass:NSData.class] || keyID.length != 16 || ![wrapped isKindOfClass:NSData.class]) continue;
        files[path] = file;
    }
    return files;
}

+ (NSDictionary *)currentFile
{
    NSData *marker = WQMKeyStore.currentKeyMarker;
    if (!marker) return nil;
    for (NSDictionary *file in self.files.allValues) {
        if ([file[@"Marker"] isEqual:marker]) return file;
    }
    return nil;
}

+ (BOOL)isSet { return self.currentFile != nil; }

+ (NSDate *)setDate
{
    NSDate *date = self.currentFile[@"Created"];
    return [date isKindOfClass:NSDate.class] ? date : nil;
}

+ (BOOL)hasAnyFile { return self.files.count > 0; }

/// Writes the recovery file for `deviceKey`, sealed with `password`, and checks it opens.
+ (BOOL)writePassword:(NSString *)password deviceKey:(NSData *)deviceKey keyVersion:(NSUInteger)keyVersion
              created:(NSDate *)created error:(NSError **)error
{
    NSError *failure = nil;
    NSDictionary *parameters = [WQMPasswordKey newParametersWithError:&failure];
    NSMutableData *passwordKey = parameters ? [WQMPasswordKey keyFromPassword:password parameters:parameters error:&failure] : nil;
    NSData *keyID = [WQMKeyStore keyIDForDeviceKey:deviceKey];
    NSData *wrapped = passwordKey ? [WQMCrypto seal:deviceKey key:passwordKey authenticating:WQMRecoveryContext(keyID) error:&failure] : nil;
    if (!wrapped) {
        if (passwordKey) [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
        if (error) *error = WQMRecoveryError(WQMRecoveryPasswordErrorWriteFailed, failure);
        return NO;
    }
    NSMutableDictionary *file = [parameters mutableCopy];
    file[@"Format"] = @1;
    file[@"KeyID"] = keyID;
    file[@"KeyVersion"] = @(keyVersion);
    // Names the key without opening it, for "is a recovery password set" (deviceKey is the
    // current key whenever this is written).
    NSData *marker = WQMKeyStore.currentKeyMarker;
    if (marker) file[@"Marker"] = marker;
    file[@"Wrapped"] = wrapped;
    file[@"Created"] = created ?: NSDate.date;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:file format:NSPropertyListBinaryFormat_v1_0 options:0 error:&failure];
    NSString *folder = self.folderPath;
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path = [folder stringByAppendingPathComponent:[WQMHex(keyID) stringByAppendingPathExtension:@"plist"]];
    BOOL written = data && [data writeToFile:path options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication
                                       error:&failure];
    // Read back: the file must open with the password before it is relied on.
    NSDictionary *back = written ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    NSData *opened = back ? [WQMCrypto open:back[@"Wrapped"] key:passwordKey authenticating:WQMRecoveryContext(keyID) error:&failure] : nil;
    [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
    BOOL ok = [opened isEqualToData:deviceKey];
    if (!ok) {
        if (written) [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
        if (error) *error = WQMRecoveryError(WQMRecoveryPasswordErrorWriteFailed, failure);
        return NO;
    }
    int directory = open(folder.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (directory >= 0) { (void)fsync(directory); close(directory); }
    return YES;
}

+ (BOOL)setPassword:(NSString *)password deviceKey:(NSData *)deviceKey keyVersion:(NSUInteger)keyVersion error:(NSError **)error
{
    if (![WQMPasswordStrength isAcceptable:password]) {
        if (error) *error = WQMRecoveryError(WQMRecoveryPasswordErrorTooShort, nil);
        return NO;
    }
    @synchronized (self) {
        if (![self writePassword:password deviceKey:deviceKey keyVersion:keyVersion created:NSDate.date error:error]) return NO;
        [self removeFilesExceptKeyID:[WQMKeyStore keyIDForDeviceKey:deviceKey]];
        return YES;
    }
}

+ (BOOL)removeWithError:(NSError **)error
{
    @synchronized (self) {
        BOOL ok = YES;
        NSError *failure = nil;
        for (NSString *path in self.files.allKeys) {
            if (![NSFileManager.defaultManager removeItemAtPath:path error:&failure]) ok = NO;
        }
        if (!ok && error) *error = WQMRecoveryError(WQMRecoveryPasswordErrorWriteFailed, failure);
        return ok;
    }
}

+ (void)removeFilesExceptKeyID:(NSData *)keyID
{
    @synchronized (self) {
        [self.files enumerateKeysAndObjectsUsingBlock:^(NSString *path, NSDictionary *file, BOOL *stop) {
            if (![file[@"KeyID"] isEqual:keyID]) [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
        }];
    }
}

/// Old keys the password opens, by KeyID. A file that does not open (another password, edited,
/// parameters this app would never write) is skipped.
+ (NSMutableDictionary<NSData *, NSMutableData *> *)keysOpenedByPassword:(NSString *)password
                                                                  files:(NSDictionary<NSString *, NSDictionary *> *)files
{
    NSMutableDictionary<NSData *, NSMutableData *> *keys = [NSMutableDictionary new];
    for (NSDictionary *file in files.allValues) {
        @autoreleasepool {
            NSMutableData *passwordKey = [WQMPasswordKey keyFromPassword:password parameters:file error:NULL];
            if (!passwordKey) continue;
            NSData *opened = [WQMCrypto open:file[@"Wrapped"] key:passwordKey authenticating:WQMRecoveryContext(file[@"KeyID"]) error:NULL];
            [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
            if (opened.length == 32 && [[WQMKeyStore keyIDForDeviceKey:opened] isEqual:file[@"KeyID"]]) {
                keys[file[@"KeyID"]] = [opened mutableCopy];
            }
        }
    }
    return keys;
}

+ (BOOL)passwordOpensAnyFile:(NSString *)password
{
    NSMutableDictionary<NSData *, NSMutableData *> *keys = [self keysOpenedByPassword:password files:self.files];
    for (NSMutableData *key in keys.allValues) [key resetBytesInRange:NSMakeRange(0, key.length)];
    return keys.count > 0;
}

+ (WQMRecoveryResult *)recoverWithPassword:(NSString *)password deviceKey:(NSData *)deviceKey keyVersion:(NSUInteger)keyVersion
                                  progress:(void (^)(NSUInteger, NSUInteger))progress error:(NSError **)error
{
    NSDictionary<NSString *, NSDictionary *> *files = self.files;
    if (!files.count) {
        if (error) *error = WQMRecoveryError(WQMRecoveryPasswordErrorNone, nil);
        return nil;
    }
    NSMutableDictionary<NSData *, NSMutableData *> *oldKeys = [self keysOpenedByPassword:password files:files];
    if (!oldKeys.count) {
        if (error) *error = WQMRecoveryError(WQMRecoveryPasswordErrorWrongPassword, nil);
        return nil;
    }

    WQMRecoveryResult *result = [WQMRecoveryResult new];
    NSData *currentID = [WQMKeyStore keyIDForDeviceKey:deviceKey];
    @synchronized (WQMBackupStore.class) {
        NSString *folder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
        NSMutableArray<NSString *> *containers = [NSMutableArray new];
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
            NSString *path = [folder stringByAppendingPathComponent:name];
            if (![name hasPrefix:@"."] && [WQMEncryptedBackup isContainerAtPath:path]) [containers addObject:path];
        }
        NSUInteger done = 0;
        for (NSString *path in containers) {
            @autoreleasepool {
                NSArray<NSData *> *ids = [WQMEncryptedBackup deviceKeyIDsAtPath:path];
                NSData *oldKey = nil;
                for (NSData *keyID in ids) if (oldKeys[keyID]) { oldKey = oldKeys[keyID]; break; }
                if ([ids containsObject:currentID]) {
                    result.alreadyThere++;
                } else if (!oldKey) {
                    result.otherKey++;
                } else {
                    WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:path];
                    NSString *before = [WQMBackupStore encryptedFingerprintAtPath:path];
                    BOOL registered = entry && before && [entry.fingerprint isEqualToString:before];
                    WQMKeyHandover handover = [WQMEncryptedBackup handOverContainerAtPath:path fromDeviceKey:oldKey toDeviceKey:deviceKey
                                                                               keyVersion:keyVersion error:NULL];
                    if (handover == WQMKeyHandoverAdded || handover == WQMKeyHandoverAlreadyThere) {
                        // The old key is gone from this device: its wraps go too.
                        [WQMEncryptedBackup removeDeviceWrapsAtPath:path where:^BOOL(NSDictionary *wrap) {
                            return ![wrap[@"KeyID"] isEqual:currentID];
                        } changed:NULL error:NULL];
                        NSString *after = [WQMBackupStore encryptedFingerprintAtPath:path];
                        if (registered && after) {
                            entry.fingerprint = after;
                            [WQMBackupRegistry registerEntry:entry];
                        }
                        result.recovered++;
                    } else if (handover == WQMKeyHandoverNotOpened) {
                        result.otherKey++;
                    } else {
                        result.failed++;
                    }
                }
                done++;
                if (progress) progress(done, containers.count);
            }
        }
        // Those the registry did not know (or lost) are listed again with their app.
        [WQMEncryptedBackupReader adoptUnregisteredBackupsWithDeviceKey:deviceKey];
    }
    // The recovery password stays, now for the current key; the files of the old keys go
    // once nothing still needs them (a backup that could not be rewritten keeps its old one).
    NSError *writeError = nil;
    @synchronized (self) {
        NSDate *created = nil;
        for (NSDictionary *file in files.allValues) if (oldKeys[file[@"KeyID"]] && [file[@"Created"] isKindOfClass:NSDate.class]) created = file[@"Created"];
        BOOL kept = [self writePassword:password deviceKey:deviceKey keyVersion:keyVersion created:created error:&writeError];
        if (kept && !result.failed) [self removeFilesExceptKeyID:currentID];
    }
    for (NSMutableData *key in oldKeys.allValues) [key resetBytesInRange:NSMakeRange(0, key.length)];
    if (result.recovered) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        });
    }
    return result;
}

@end
