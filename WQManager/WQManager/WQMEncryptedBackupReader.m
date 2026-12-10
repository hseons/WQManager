#import "WQMEncryptedBackupReader.h"
#import "WQMBackupRegistry.h"
#import "WQMBackupStore.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQAccess.h"

static NSString *gWQMReaderTemporaryRoot;
static NSErrorDomain const WQMEncryptedBackupReaderErrorDomain = @"WQMEncryptedBackupReader";

static NSError *WQMReaderError(NSInteger code, NSString *message, NSError *underlying)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey];
    if (underlying) info[NSUnderlyingErrorKey] = underlying;
    return [NSError errorWithDomain:WQMEncryptedBackupReaderErrorDomain code:code userInfo:info];
}

@implementation WQMEncryptedBackupReader {
    WQMBackupRecord *_backup;
    NSString *_temporaryFolder;
    NSArray<WQMEncryptedEntry *> *_entries;
}

+ (void)setTemporaryRootForTesting:(NSString *)root
{
    gWQMReaderTemporaryRoot = [root copy];
}

+ (NSString *)messageForError:(NSError *)error
{
    // Wrapped by this class: the cause is underneath.
    NSError *cause = [error.domain isEqualToString:WQMEncryptedBackupReaderErrorDomain] && error.userInfo[NSUnderlyingErrorKey]
        ? error.userInfo[NSUnderlyingErrorKey] : error;
    if ([cause.domain isEqualToString:WQMKeyStoreErrorDomain]) {
        switch ((WQMKeyStoreError)cause.code) {
            case WQMKeyStoreErrorUnavailable:
                return WQML(@"KEY_ERROR_LOCKED", @"手机已锁定，暂时无法使用加密密钥，请解锁后再试。");
            case WQMKeyStoreErrorLost:
            case WQMKeyStoreErrorNotCreated:
                return WQML(@"RESTORE_ERROR_KEY_LOST", @"这台手机的加密密钥已丢失，无法打开加密备份。");
            default:
                return [NSString stringWithFormat:WQML(@"RESTORE_ERROR_KEY_FAILED", @"无法取得加密密钥：%@"),
                        cause.localizedDescription ?: @""];
        }
    }
    if ([cause.domain isEqualToString:WQMEncryptedBackupErrorDomain]) {
        switch ((WQMEncryptedBackupError)cause.code) {
            case WQMEncryptedBackupErrorOtherKey:
                return WQML(@"RESTORE_ERROR_OTHER_KEY", @"这份备份是用另一台手机或另一个密钥加密的，无法在这里打开。");
            case WQMEncryptedBackupErrorDamaged:
            case WQMEncryptedBackupErrorUnsafePath:
            case WQMEncryptedBackupErrorFormat:
                return WQML(@"READER_ERROR_DAMAGED", @"加密备份已损坏或被改动。");
            default:
                break;
        }
    }
    if ([error.domain isEqualToString:WQMEncryptedBackupReaderErrorDomain]) return error.localizedDescription;
    return [NSString stringWithFormat:WQML(@"RESTORE_ERROR_DECRYPT", @"无法读取加密备份：%@"),
            cause.localizedDescription ?: WQML(@"UNKNOWN_ERROR", @"未知错误")];
}

+ (instancetype)readerForBackup:(WQMBackupRecord *)backup error:(NSError **)error
{
    NSString *library = [WQMBackupStore backupRoot].stringByStandardizingPath;
    NSString *path = backup.path.stringByStandardizingPath;
    if (!backup.encrypted || ![path hasPrefix:[library stringByAppendingString:@"/"]] || ![WQMEncryptedBackup isContainerAtPath:path]) {
        if (error) *error = WQMReaderError(1, WQML(@"RESTORE_ERROR_BACKUP_OUTSIDE_ROOT", @"备份不在 WQManager 的备份目录内"), nil);
        return nil;
    }
    NSString *fingerprint = [WQMBackupStore encryptedFingerprintAtPath:path];
    if (!fingerprint || ![fingerprint isEqualToString:backup.manifestFingerprint]) {
        if (error) *error = WQMReaderError(2, WQML(@"RESTORE_ERROR_BACKUP_CHANGED", @"备份清单已变化或无效"), nil);
        return nil;
    }
    NSError *keyError = nil;
    NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&keyError];
    if (!key) {
        if (error) *error = WQMReaderError(3, [self messageForError:keyError], keyError);
        return nil;
    }
    NSError *openError = nil;
    WQMEncryptedBackup *container = [WQMEncryptedBackup openAtPath:path deviceKey:key error:&openError];
    // Opened while listed as an unknown encrypted backup (verification on, so the list could not
    // read it): register those this key opens, with the key already in hand.
    if (container && backup.origin == WQMBackupOriginUnverified) [self adoptUnregisteredBackupsWithDeviceKey:key];
    [key resetBytesInRange:NSMakeRange(0, key.length)];
    if (!container) {
        if (error) *error = WQMReaderError(4, [self messageForError:openError], openError);
        return nil;
    }
    WQMEncryptedBackupReader *reader = [self new];
    reader->_backup = backup;
    reader->_container = container;
    return reader;
}

+ (NSUInteger)adoptUnregisteredBackupsWithDeviceKey:(NSData *)givenKey
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *folder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
    NSUInteger adopted = 0;
    NSMutableData *ownKey = nil;
    // Under the store lock, as a key reset or a summary edit holds it while the registry follows
    // a rewritten header: a backup in between is not mistaken for an unregistered one.
    @synchronized (WQMBackupStore.class) {
        NSMutableArray<NSString *> *candidates = [NSMutableArray new];
        for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
            if ([name hasPrefix:@"."]) continue;
            NSString *path = [folder stringByAppendingPathComponent:name];
            if (![WQMEncryptedBackup isContainerAtPath:path]) continue;
            NSString *fingerprint = [WQMBackupStore encryptedFingerprintAtPath:path];
            WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:path];
            if (!fingerprint || (entry && [entry.fingerprint isEqualToString:fingerprint])) continue;
            [candidates addObject:path];
        }
        if (!candidates.count) return 0;
        NSData *key = givenKey;
        if (!key) {
            if (WQMKeyStore.state != WQMKeyStoreStateReady || WQMKeyStore.verificationEnabled) return 0;
            ownKey = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL];
            key = ownKey;
        }
        if (!key) return 0;
        NSData *keyID = [WQMKeyStore keyIDForDeviceKey:key];
        for (NSString *path in candidates) {
            // A header may hold two device wraps during a key change: any of them may be ours.
            if (![[WQMEncryptedBackup deviceKeyIDsAtPath:path] containsObject:keyID]) continue;
            WQMEncryptedBackup *container = [WQMEncryptedBackup openAtPath:path deviceKey:key error:NULL];
            NSString *fingerprint = [WQMBackupStore encryptedFingerprintAtPath:path];
            WQMBackupRecord *record = container && fingerprint
                ? [WQMBackupRecord recordFromManifest:container.summary path:path checkPayload:NO error:NULL] : nil;
            if (!record) continue;
            record.encrypted = YES;
            record.manifestFingerprint = fingerprint;
            if ([WQMBackupStore registerBackup:record origin:WQMBackupOriginImported safetyFor:nil]) adopted++;
        }
        if (ownKey) [ownKey resetBytesInRange:NSMakeRange(0, ownKey.length)];
    }
    if (adopted) {
        wq_log(@"backup library: %lu encrypted backup(s) were not registered and are now listed as imported", (unsigned long)adopted);
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        });
    }
    return adopted;
}

- (void)dealloc
{
    [self discardTemporaryCopies];
}

- (NSDictionary *)summary
{
    return _container.summary;
}

- (NSArray<WQMEncryptedEntry *> *)entriesWithError:(NSError **)error
{
    if (!_entries) {
        NSError *listError = nil;
        _entries = [_container entriesWithError:&listError];
        if (!_entries && error) *error = WQMReaderError(5, [WQMEncryptedBackupReader messageForError:listError], listError);
    }
    return _entries;
}

- (WQMEncryptedEntry *)entryAtPath:(NSString *)relativePath error:(NSError **)error
{
    NSArray<WQMEncryptedEntry *> *entries = [self entriesWithError:error];
    if (!entries) return nil;
    for (WQMEncryptedEntry *entry in entries) {
        if ([entry.path isEqualToString:relativePath]) return entry;
    }
    if (error) *error = WQMReaderError(6, WQML(@"READER_ERROR_NO_FILE", @"备份里没有这个文件。"), nil);
    return nil;
}

/// A private folder per reader, owner only, readable while unlocked; the "WQMInspect-"
/// prefix is what launch housekeeping sweeps after a crash.
- (NSString *)temporaryFolder
{
    if (_temporaryFolder) return _temporaryFolder;
    NSString *root = gWQMReaderTemporaryRoot.length ? gWQMReaderTemporaryRoot : NSTemporaryDirectory();
    NSString *folder = [root stringByAppendingPathComponent:[@"WQMInspect-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSDictionary *attributes = @{NSFilePosixPermissions: @0700, NSFileProtectionKey: NSFileProtectionComplete};
    if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:attributes error:NULL]) return nil;
    [[NSURL fileURLWithPath:folder isDirectory:YES] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    _temporaryFolder = folder;
    return folder;
}

- (NSURL *)temporaryCopyOfEntry:(WQMEncryptedEntry *)entry error:(NSError **)error
{
    NSString *folder = [self temporaryFolder];
    if (!folder) {
        if (error) *error = WQMReaderError(7, WQML(@"READER_ERROR_TEMPORARY", @"无法准备临时位置。"), nil);
        return nil;
    }
    // Each copy in a folder of its own, so it keeps its name (previews and sharing show it).
    NSString *holder = [folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:holder withIntermediateDirectories:NO
                                             attributes:@{NSFilePosixPermissions: @0700} error:NULL];
    NSString *name = entry.path.lastPathComponent.length ? entry.path.lastPathComponent : @"file";
    NSString *destination = [holder stringByAppendingPathComponent:name];
    NSError *extractError = nil;
    if (![_container extractEntry:entry toPath:destination error:&extractError]) {
        [NSFileManager.defaultManager removeItemAtPath:holder error:NULL];
        if (error) *error = WQMReaderError(8, [WQMEncryptedBackupReader messageForError:extractError], extractError);
        return nil;
    }
    [NSFileManager.defaultManager setAttributes:@{NSFileProtectionKey: NSFileProtectionComplete} ofItemAtPath:destination error:NULL];
    return [NSURL fileURLWithPath:destination];
}

- (void)discardTemporaryCopies
{
    if (_temporaryFolder) [NSFileManager.defaultManager removeItemAtPath:_temporaryFolder error:NULL];
    _temporaryFolder = nil;
}

- (NSDictionary<NSString *, NSData *> *)fileHashesWithError:(NSError **)error
{
    NSArray<WQMEncryptedEntry *> *entries = [self entriesWithError:error];
    if (!entries) return nil;
    NSMutableDictionary<NSString *, NSData *> *hashes = [NSMutableDictionary new];
    for (WQMEncryptedEntry *entry in entries) {
        if (entry.type == WQMEncryptedEntryTypeFile && entry.sha256) hashes[entry.path] = entry.sha256;
    }
    return hashes;
}

- (BOOL)verifyWithProgress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    NSError *verifyError = nil;
    BOOL ok = [_container verifyWithProgress:progress error:&verifyError];
    BOOL cancelled = [verifyError.domain isEqualToString:WQMEncryptedBackupErrorDomain] && verifyError.code == WQMEncryptedBackupErrorCancelled;
    if (!cancelled) {
        if (ok) [WQMBackupStore recordContentVerifiedForPath:_backup.path error:NULL];
        else [WQMBackupStore recordContentVerificationFailedForPath:_backup.path error:NULL];
    }
    if (!ok && error) *error = WQMReaderError(9, [WQMEncryptedBackupReader messageForError:verifyError], verifyError);
    return ok;
}

+ (BOOL)updateBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup error:(NSError **)error
{
    if (note.length > 300) {
        if (error) *error = WQMReaderError(10, WQML(@"BACKUP_METADATA_CHANGED", @"备份已变化或备注超过 300 字，请刷新后重试。"), nil);
        return NO;
    }
    @synchronized (WQMBackupStore.class) {
        WQMEncryptedBackupReader *reader = [self readerForBackup:backup error:error];
        if (!reader) return NO;
        // Registered before (the fingerprint the list showed matches the registry)?
        WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:backup.path];
        BOOL registered = entry && [entry.fingerprint isEqualToString:backup.manifestFingerprint ?: @""];
        NSMutableDictionary *summary = [reader.summary mutableCopy];
        summary[@"Note"] = note ?: @"";
        summary[@"Protected"] = @(protectedBackup);
        NSError *writeError = nil;
        if (![reader.container replaceSummary:summary error:&writeError]) {
            if (error) *error = WQMReaderError(11, WQML(@"BACKUP_METADATA_WRITE_FAILED", @"备份信息写入失败，请刷新后核对。"), writeError);
            return NO;
        }
        NSString *fingerprint = [WQMBackupStore encryptedFingerprintAtPath:backup.path];
        // The registry follows: still the same backup of this device, with its new summary.
        // One that was not registered does not become so by being edited.
        if (registered && fingerprint) {
            entry.fingerprint = fingerprint;
            entry.note = note ?: @"";
            entry.protectedBackup = protectedBackup;
            [WQMBackupRegistry registerEntry:entry];
        }
        backup.manifestFingerprint = fingerprint;
        backup.note = note ?: @"";
        backup.protectedBackup = protectedBackup;
    }
    [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
    return YES;
}

@end
