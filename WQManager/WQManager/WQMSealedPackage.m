#import "WQMSealedPackage.h"
#import "WQMBackupRegistry.h"
#import "WQMBackupStore.h"
#import "WQMEncryptedBackup.h"
#import "WQMEncryptedBackupReader.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQMPasswordKey.h"
#import "WQAppsSupport.h"

NSErrorDomain const WQMSealedPackageErrorDomain = @"WQMSealedPackage";

static NSError *WQMSealedError(WQMSealedPackageError code, NSError *underlying)
{
    return [NSError errorWithDomain:WQMSealedPackageErrorDomain code:code
                           userInfo:underlying ? @{NSUnderlyingErrorKey: underlying} : nil];
}

@implementation WQMSealedPackage

+ (NSString *)plainMark { return @"WQMTransferPlain"; }

+ (BOOL)isSealedPackageAtPath:(NSString *)path
{
    return [WQMEncryptedBackup isContainerAtPath:path];
}

/// The plain backup's parts still hash to what its manifest records.
static BOOL WQMSealedPlainIntact(WQMBackupRecord *backup, BOOL (^progress)(double), unsigned long long total)
{
    __block unsigned long long read = 0;
    __block BOOL stop = NO;
    for (NSString *part in backup.parts) {
        BOOL exists = NO;
        NSString *hash = WQAppsSupportTreeContentSignaturePaced([backup.path stringByAppendingPathComponent:part], &exists,
            ^(unsigned long long bytes) {
                read += bytes;
                if (progress && !progress(0.4 * MIN(1.0, (double)read / total))) stop = YES;
            }, NULL);
        if (stop || !hash || !exists || ![hash isEqualToString:backup.partHashes[part]]) return NO;
    }
    return YES;
}

+ (BOOL)sealBackup:(WQMBackupRecord *)backup to:(NSString *)destination kind:(NSString *)kind
       wrappingKey:(NSData *)wrappingKey fields:(NSDictionary *)fields deviceKey:(NSData *)deviceKey
         markPlain:(BOOL)markPlain progress:(BOOL (^)(double))progress error:(NSError **)error
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *library = WQMBackupStore.backupRoot.stringByStandardizingPath;
    if (![backup.path.stringByStandardizingPath hasPrefix:[library stringByAppendingString:@"/"]]) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorChanged, nil);
        return NO;
    }
    unsigned long long total = MAX(backup.totalBytes, 1ULL);
    NSString *folder = destination.stringByDeletingLastPathComponent;
    [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    if (WQMAppsSupportVolumeAvailableBytes(folder) < backup.totalBytes + WQM_MIN_FREE_SPACE) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorSpace, nil);
        return NO;
    }

    if (backup.encrypted) {
        // Unchanged since listed, and this device's key opens it.
        NSString *fingerprint = [WQMBackupStore encryptedFingerprintAtPath:backup.path];
        if (!deviceKey || !fingerprint || ![fingerprint isEqualToString:backup.manifestFingerprint]) {
            if (error) *error = WQMSealedError(WQMSealedPackageErrorChanged, nil);
            return NO;
        }
        NSError *failure = nil;
        WQMEncryptedBackup *source = [WQMEncryptedBackup openAtPath:backup.path deviceKey:deviceKey error:&failure];
        if (!source) {
            if (error) *error = failure;
            return NO;
        }
        // A copy (a clone on APFS: no time, no space until written), checked block by block, then
        // only its header changes: K wrapped for the password or transfer key alone.
        if (![fm copyItemAtPath:backup.path toPath:destination error:&failure]) {
            if (error) *error = WQMSealedError(WQMSealedPackageErrorIO, failure);
            return NO;
        }
        __block unsigned long long checked = 0;
        WQMEncryptedBackup *copy = [WQMEncryptedBackup openAtPath:destination contentKey:source.contentKey error:&failure];
        BOOL ok = copy && [copy verifyWithProgress:^BOOL(int64_t bytes) {
            checked += (unsigned long long)bytes;
            return progress ? progress(0.95 * MIN(1.0, (double)checked / total)) : YES;
        } error:&failure];
        NSDictionary *wrap = ok ? [WQMEncryptedBackup wrapContentKey:copy.contentKey backupID:copy.backupID kind:kind
                                                         wrappingKey:wrappingKey fields:fields error:&failure] : nil;
        ok = wrap && [copy replaceKeyWraps:@[wrap] error:&failure];
        if (!ok) {
            [fm removeItemAtPath:destination error:NULL];
            if (error) *error = [failure.domain isEqualToString:WQMEncryptedBackupErrorDomain] && failure.code == WQMEncryptedBackupErrorCancelled
                ? failure : WQMSealedError(WQMSealedPackageErrorChanged, failure);
            return NO;
        }
        if (progress) progress(1);
        return YES;
    }

    // A plain backup: unchanged since listed and intact, then encrypted on the way out.
    NSString *reason = nil;
    WQMBackupRecord *current = [WQMBackupRecord recordAtPath:backup.path error:&reason];
    if (!current || ![current.manifestFingerprint isEqualToString:backup.manifestFingerprint] ||
        !WQMSealedPlainIntact(current, progress, total)) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorChanged, nil);
        return NO;
    }
    NSMutableDictionary *summary = [[NSDictionary dictionaryWithContentsOfFile:
                                     [backup.path stringByAppendingPathComponent:@"manifest.plist"]] mutableCopy];
    if (!summary) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorChanged, nil);
        return NO;
    }
    if (markPlain) summary[self.plainMark] = @YES;
    __block unsigned long long sealed = 0;
    NSError *failure = nil;
    NSString *written = [WQMEncryptedBackup writeFromDirectory:current.path parts:current.parts summary:summary
                                                      wrapKind:kind wrappingKey:wrappingKey wrapFields:fields
                                                   destination:^NSString *(NSString *backupID) { return destination; }
                                                       staging:folder stats:nil progress:^BOOL(int64_t bytes) {
        sealed += (unsigned long long)bytes;   // written, then read back
        return progress ? progress(0.4 + 0.6 * MIN(1.0, (double)sealed / (2.0 * total))) : YES;
    } error:&failure];
    if (!written) {
        if (error) *error = failure ?: WQMSealedError(WQMSealedPackageErrorIO, nil);
        return NO;
    }
    if (progress) progress(1);
    return YES;
}

+ (NSDictionary *)passwordParametersAtPath:(NSString *)path
{
    NSDictionary *header = [WQMEncryptedBackup headerAtPath:path];
    NSArray *wraps = header[@"KeyWraps"];
    if (![wraps isKindOfClass:NSArray.class] || wraps.count != 1) return nil;
    NSDictionary *wrap = wraps.firstObject;
    if (![wrap isKindOfClass:NSDictionary.class] || ![wrap[@"Kind"] isEqual:@"password"]) return nil;
    return [WQMPasswordKey acceptsParameters:wrap] ? wrap : nil;
}

+ (WQMEncryptedBackup *)openPackageAtPath:(NSString *)path kind:(NSString *)kind wrappingKey:(NSData *)key error:(NSError **)error
{
    NSDictionary *header = [WQMEncryptedBackup headerAtPath:path];
    NSDictionary *wrap = nil;
    for (NSDictionary *candidate in header[@"KeyWraps"]) {
        if ([candidate isKindOfClass:NSDictionary.class] && [candidate[@"Kind"] isEqual:kind]) wrap = candidate;
    }
    if (!wrap) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorInvalid, nil);
        return nil;
    }
    NSMutableData *contentKey = [[WQMEncryptedBackup unwrapContentKey:wrap backupID:header[@"BackupID"] wrappingKey:key error:NULL] mutableCopy];
    if (!contentKey) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorWrongPassword, nil);
        return nil;
    }
    NSError *failure = nil;
    WQMEncryptedBackup *package = [WQMEncryptedBackup openAtPath:path contentKey:contentKey error:&failure];
    [contentKey resetBytesInRange:NSMakeRange(0, contentKey.length)];
    if (!package && error) *error = WQMSealedError(WQMSealedPackageErrorInvalid, failure);
    return package;
}

+ (WQMBackupRecord *)adoptPackage:(WQMEncryptedBackup *)package deviceKey:(NSData *)deviceKey keyVersion:(NSUInteger)keyVersion
                         progress:(BOOL (^)(double))progress error:(NSError **)error
{
    // What it says it is, before any work.
    NSMutableDictionary *summary = [package.summary mutableCopy];
    [summary removeObjectForKey:self.plainMark];
    NSString *reason = nil;
    WQMBackupRecord *described = [WQMBackupRecord recordFromManifest:summary path:package.path checkPayload:NO error:&reason];
    if (!described) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorInvalid, nil);
        return nil;
    }
    // The whole folder moves into the library: nothing may come with it that is not the
    // container's own, and nothing in it may be a link.
    NSError *failure = nil;
    if (![package holdsOnlyItsOwnFilesWithError:&failure]) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorInvalid, failure);
        return nil;
    }
    // Every block, before it is kept.
    unsigned long long total = MAX(described.totalBytes, 1ULL);
    __block unsigned long long checked = 0;
    if (![package verifyWithProgress:^BOOL(int64_t bytes) {
            checked += (unsigned long long)bytes;
            return progress ? progress(0.95 * MIN(1.0, (double)checked / total)) : YES;
        } error:&failure]) {
        if (error) *error = [failure.domain isEqualToString:WQMEncryptedBackupErrorDomain] && failure.code == WQMEncryptedBackupErrorCancelled
            ? failure : WQMSealedError(WQMSealedPackageErrorInvalid, failure);
        return nil;
    }
    if (![summary isEqualToDictionary:package.summary] && ![package replaceSummary:summary error:&failure]) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorIO, failure);
        return nil;
    }
    NSDictionary *wrap = [WQMEncryptedBackup wrapContentKey:package.contentKey backupID:package.backupID kind:@"device"
                                                wrappingKey:deviceKey
                                                     fields:@{@"KeyVersion": @(keyVersion), @"KeyID": [WQMKeyStore keyIDForDeviceKey:deviceKey]}
                                                      error:&failure];
    if (!wrap || ![package replaceKeyWraps:@[wrap] error:&failure]) {
        if (error) *error = WQMSealedError(WQMSealedPackageErrorIO, failure);
        return nil;
    }
    NSString *folder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
    NSString *final = [folder stringByAppendingPathComponent:package.backupID];
    WQMBackupRecord *record = nil;
    @synchronized (WQMBackupStore.class) {
        NSFileManager *fm = NSFileManager.defaultManager;
        if ([fm fileExistsAtPath:final]) {
            if (error) *error = WQMSealedError(WQMSealedPackageErrorAlreadyThere, nil);
            return nil;
        }
        [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        if (rename(package.path.fileSystemRepresentation, final.fileSystemRepresentation) != 0) {
            // Another volume (a temporary folder elsewhere): copied, then the package goes.
            if (![fm copyItemAtPath:package.path toPath:final error:&failure]) {
                [fm removeItemAtPath:final error:NULL];
                if (error) *error = WQMSealedError(WQMSealedPackageErrorIO, failure);
                return nil;
            }
            [fm removeItemAtPath:package.path error:NULL];
        }
        int directory = open(folder.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (directory >= 0) { (void)fsync(directory); close(directory); }
        record = [WQMBackupRecord recordFromManifest:summary path:final checkPayload:NO error:NULL];
        record.encrypted = YES;
        record.manifestFingerprint = [WQMBackupStore encryptedFingerprintAtPath:final];
        // From another device (or back from an export): never a safety backup (§9.3).
        [WQMBackupStore registerBackup:record origin:WQMBackupOriginImported safetyFor:nil];
        [WQMBackupStore recordContentVerifiedForPath:final error:NULL];
    }
    if (progress) progress(1);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
    });
    return record;
}

+ (BOOL)unsealPackage:(WQMEncryptedBackup *)package to:(NSString *)destination progress:(BOOL (^)(double))progress error:(NSError **)error
{
    NSMutableDictionary *summary = [package.summary mutableCopy];
    [summary removeObjectForKey:self.plainMark];
    unsigned long long total = MAX([summary[@"TotalBytes"] isKindOfClass:NSNumber.class] ? [summary[@"TotalBytes"] unsignedLongLongValue] : 0, 1ULL);
    __block unsigned long long written = 0;
    NSError *failure = nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL ok = [fm createDirectoryAtPath:destination withIntermediateDirectories:NO attributes:nil error:&failure] &&
        [package restoreToDirectory:destination progress:^BOOL(int64_t bytes) {
            written += (unsigned long long)bytes;
            return progress ? progress(MIN(1.0, (double)written / total)) : YES;
        } error:&failure] &&
        [summary writeToFile:[destination stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
    if (!ok) {
        [fm removeItemAtPath:destination error:NULL];
        if (error) *error = WQMSealedError(WQMSealedPackageErrorInvalid, failure);
    }
    return ok;
}

+ (NSString *)messageForError:(NSError *)error
{
    if ([error.domain isEqualToString:WQMSealedPackageErrorDomain]) {
        switch ((WQMSealedPackageError)error.code) {
            case WQMSealedPackageErrorWrongPassword:
                return WQML(@"SEALED_ERROR_PASSWORD", @"密码不正确，没有导入任何内容。");
            case WQMSealedPackageErrorInvalid:
                return WQML(@"SEALED_ERROR_INVALID", @"这个文件无法导入：它不是有效的 .wqbackup 备份，或已损坏、被改动。");
            case WQMSealedPackageErrorAlreadyThere:
                return WQML(@"SEALED_ERROR_ALREADY", @"这份备份已经在备份列表里了。");
            case WQMSealedPackageErrorChanged:
                return WQML(@"SEALED_ERROR_CHANGED", @"备份内容与记录不一致，没有导出。请先校验这份备份。");
            case WQMSealedPackageErrorSpace:
                return WQML(@"SEALED_ERROR_SPACE", @"可用空间不足，请清理后再试。");
            case WQMSealedPackageErrorIO:
                break;
        }
    }
    if ([error.domain isEqualToString:WQMEncryptedBackupErrorDomain] || [error.domain isEqualToString:WQMKeyStoreErrorDomain]) {
        return [WQMEncryptedBackupReader messageForError:error];
    }
    return [NSString stringWithFormat:WQML(@"SEALED_ERROR_IO", @"写入失败：%@"),
            error.localizedDescription ?: WQML(@"UNKNOWN_ERROR", @"未知错误")];
}

@end
