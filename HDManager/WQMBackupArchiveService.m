#import "WQMBackupArchiveService.h"
#import "WQMBackupStore.h"
#import "WQMKeyStore.h"
#import "WQMLanguageManager.h"
#import "WQMOperationStore.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"
#import "WQMMigrationArchive.h"
#import "WQMSealedPackage.h"
#import "WQMPasswordKey.h"
#import "WQMEncryptedBackup.h"
#import "WQManager-Swift.h"

#import <sys/stat.h>

static NSError *WQMArchiveError(NSInteger code, NSString *message)
{
    return [NSError errorWithDomain:@"WQMBackupArchiveService" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSString *WQMArchiveSafeName(NSString *name)
{
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/:\\?%*|\"<>"];
    NSString *safe = [[name componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"-"];
    safe = [safe stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return safe.length ? safe : @"WQManager Backup";
}

static BOOL WQMArchivePathInsideRoot(NSString *path, NSString *root)
{
    NSString *standardPath = path.stringByStandardizingPath;
    NSString *standardRoot = root.stringByStandardizingPath;
    return [standardPath hasPrefix:[standardRoot stringByAppendingString:@"/"]];
}

static BOOL WQMArchiveVerifyPayload(WQMBackupRecord *backup, NSProgress *progress, NSString **reason)
{
    for (NSString *part in backup.parts) {
        NSString *partPath = [backup.path stringByAppendingPathComponent:part];
        struct stat st = {0};
        if (lstat(partPath.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) {
            if (reason) *reason = [NSString stringWithFormat:
                                   WQML(@"ARCHIVE_ERROR_PART_NOT_DIRECTORY",
                                        @"备份中的 %@ 不是普通目录"), part];
            return NO;
        }
        BOOL exists = NO;
        NSString *hash = WQAppsSupportTreeContentSignatureCancellable(partPath, &exists, nil, progress, reason);
        if (!hash || !exists || ![hash isEqualToString:backup.partHashes[part]]) {
            if (reason && !*reason) *reason = [NSString stringWithFormat:
                                               WQML(@"ARCHIVE_ERROR_HASH_MISMATCH",
                                                    @"%@ 的内容哈希不匹配"), part];
            return NO;
        }
    }
    return YES;
}

@implementation WQMBackupArchiveService

+ (NSString *)backupContentTypeIdentifier
{
    return @"com.mumu.wqmanager.backup";
}

- (void)prepareExportForBackup:(WQMBackupRecord *)backup
                    completion:(void (^)(NSURL *_Nullable exportURL, NSError *_Nullable error))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(NSURL *, NSError *) = ^(NSURL *url, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(url, error); });
        };
        NSString *root = WQMBackupStore.backupRoot;
        if (!WQMArchivePathInsideRoot(backup.path, root)) {
            finish(nil, WQMArchiveError(1, WQML(@"ARCHIVE_ERROR_OUTSIDE_ROOT",
                                                @"备份不在 WQManager 备份目录内")));
            return;
        }
        NSString *reason = nil;
        WQMBackupRecord *verified = [WQMBackupRecord recordAtPath:backup.path error:&reason];
        if (!verified || !WQMArchiveVerifyPayload(verified, nil, &reason)) {
            finish(nil, WQMArchiveError(2, reason ?: WQML(@"BACKUP_ERROR_VALIDATION",
                                                          @"备份校验失败")));
            return;
        }

        NSDateFormatter *stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.dateFormat = @"yyyyMMdd-HHmmss";
        NSString *name = [NSString stringWithFormat:@"%@_%@.wqbackup",
                          WQMArchiveSafeName(verified.displayName), [stamp stringFromDate:verified.createdAt]];
        unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(NSTemporaryDirectory());
        if (freeBytes < WQM_MIN_FREE_SPACE) {
            finish(nil, WQMArchiveError(5, [NSString stringWithFormat:
                                            WQML(@"ARCHIVE_ERROR_NO_SPACE",
                                                 @"可用空间不足：至少需要 %@，当前 %@。"),
                                            WQMFormatBytes(WQM_MIN_FREE_SPACE),
                                            WQMFormatBytes(freeBytes)]));
            return;
        }
        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindExport
                                                                  appName:verified.displayName
                                                         bundleIdentifier:verified.bundleIdentifier];
        operation.backupPath = verified.path;
        operation.bytes = verified.totalBytes;
        [WQMOperationStore updateRecord:operation];

        NSURL *destination = [NSURL fileURLWithPath:
            [NSTemporaryDirectory() stringByAppendingPathComponent:
             [NSString stringWithFormat:@"WQMExport-%@/%@", NSUUID.UUID.UUIDString, name]]
                                           isDirectory:YES];
        NSError *error = nil;
        [NSFileManager.defaultManager createDirectoryAtURL:destination.URLByDeletingLastPathComponent
                               withIntermediateDirectories:YES
                                                attributes:nil
                                                     error:&error];
        if (!error) {
            [NSFileManager.defaultManager copyItemAtURL:[NSURL fileURLWithPath:verified.path]
                                                  toURL:destination
                                                  error:&error];
        }
        if (!error) {
            NSString *validationError = nil;
            WQMBackupRecord *copy = [WQMBackupRecord recordAtPath:destination.path error:&validationError];
            if (!copy || !WQMArchiveVerifyPayload(copy, nil, &reason)) {
                error = WQMArchiveError(3, validationError ?: reason
                                          ?: WQML(@"ARCHIVE_ERROR_EXPORT_VALIDATION",
                                                  @"导出的备份校验失败"));
            }
        }
        operation.status = error ? WQMOperationStatusFailure : WQMOperationStatusSuccess;
        operation.finishedAt = NSDate.date;
        operation.errorMessage = error.localizedDescription ?: @"";
        operation.message = error
            ? WQML(@"ARCHIVE_EXPORT_FAILED", @"导出失败")
            : WQML(@"ARCHIVE_EXPORTED", @"备份包已生成");
        [WQMOperationStore updateRecord:operation];
        if (error) {
            [NSFileManager.defaultManager removeItemAtURL:destination.URLByDeletingLastPathComponent error:nil];
            finish(nil, error);
            return;
        }
        finish(destination, nil);
    });
}

- (void)importBackupAtURL:(NSURL *)sourceURL
               completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    [self importBackupAtURL:sourceURL adoptStagedDirectory:NO completion:completion];
}

- (void)importStagedMigrationAtURL:(NSURL *)url
    completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    NSURL *folder = url.URLByDeletingLastPathComponent;
    if (!url.isFileURL || ![url.lastPathComponent isEqualToString:@"Backup.wqbackup"] ||
        ![folder.lastPathComponent hasPrefix:@"WQMImport-Migration-"] ||
        ![folder.URLByDeletingLastPathComponent.path.stringByStandardizingPath isEqualToString:NSTemporaryDirectory().stringByStandardizingPath]) {
        completion(nil, WQMArchiveError(4, WQML(@"ARCHIVE_ERROR_IMPORT_INVALID", @"导入的备份包无效")));
        return;
    }
    [self importBackupAtURL:url adoptStagedDirectory:YES completion:completion];
}

- (void)importBackupAtURL:(NSURL *)sourceURL adoptStagedDirectory:(BOOL)adopt
               completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *backup, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(backup, error); });
        };
        NSError *error = nil;
        NSURL *temporary = sourceURL;
        if (!adopt) {
            BOOL scoped = [sourceURL startAccessingSecurityScopedResource];
            unsigned long long packageBytes = WQMAppsSupportTreeSize(sourceURL.path);
            unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(NSTemporaryDirectory());
            unsigned long long requiredBytes = packageBytes > ULLONG_MAX - WQM_MIN_FREE_SPACE
                ? ULLONG_MAX : packageBytes + WQM_MIN_FREE_SPACE;
            if (freeBytes < requiredBytes) {
                if (scoped) [sourceURL stopAccessingSecurityScopedResource];
                finish(nil, WQMArchiveError(6, [NSString stringWithFormat:
                    WQML(@"ARCHIVE_ERROR_NO_SPACE", @"可用空间不足：至少需要 %@，当前 %@。"),
                    WQMFormatBytes(requiredBytes), WQMFormatBytes(freeBytes)]));
                return;
            }
            temporary = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"WQMImport-%@.wqbackup", NSUUID.UUID.UUIDString]]];
            [NSFileManager.defaultManager copyItemAtURL:sourceURL toURL:temporary error:&error];
            if (scoped) [sourceURL stopAccessingSecurityScopedResource];
            if (error) {
                [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
                finish(nil, error);
                return;
            }
        }

        NSString *reason = nil;
        WQMBackupRecord *imported = [WQMBackupRecord recordAtPath:temporary.path error:&reason];
        if (!imported || !WQMArchiveVerifyPayload(imported, nil, &reason)) {
            [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
            finish(nil, WQMArchiveError(4, reason ?: WQML(@"ARCHIVE_ERROR_IMPORT_INVALID",
                                                          @"导入的备份包无效")));
            return;
        }

        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindImport
                                                                  appName:imported.displayName
                                                         bundleIdentifier:imported.bundleIdentifier];
        operation.bytes = imported.totalBytes;
        [WQMOperationStore updateRecord:operation];

        NSString *bundleRoot = [[WQMBackupStore backupRoot]
                                stringByAppendingPathComponent:imported.bundleIdentifier];
        [NSFileManager.defaultManager createDirectoryAtPath:bundleRoot
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:&error];
        NSDateFormatter *stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.dateFormat = @"yyyyMMdd-HHmmss-SSS";
        NSString *base = [stamp stringFromDate:imported.createdAt];
        NSString *destination = [bundleRoot stringByAppendingPathComponent:base];
        NSUInteger sequence = 2;
        while ([NSFileManager.defaultManager fileExistsAtPath:destination]) {
            destination = [bundleRoot stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"%@-%lu", base, (unsigned long)sequence++]];
        }
        if (!error) {
            [NSFileManager.defaultManager moveItemAtURL:temporary
                                                  toURL:[NSURL fileURLWithPath:destination]
                                                  error:&error];
        }
        WQMBackupRecord *saved = nil;
        if (!error) {
            NSString *validationError = nil;
            saved = [WQMBackupRecord recordAtPath:destination error:&validationError];
            if (!saved) error = WQMArchiveError(7, validationError
                                                ?: WQML(@"ARCHIVE_ERROR_IMPORT_VALIDATION",
                                                        @"导入后的备份校验失败"));
            if (!saved) {
                [NSFileManager.defaultManager removeItemAtPath:destination error:nil];
            } else {
                // From another device: never a safety backup, whatever its manifest says (§9.3).
                [WQMBackupStore registerBackup:saved origin:WQMBackupOriginImported safetyFor:nil];
            }
        }
        operation.status = error ? WQMOperationStatusFailure : WQMOperationStatusSuccess;
        operation.finishedAt = NSDate.date;
        operation.backupPath = saved.path ?: @"";
        operation.errorMessage = error.localizedDescription ?: @"";
        operation.message = error
            ? WQML(@"ARCHIVE_IMPORT_FAILED", @"导入失败")
            : WQML(@"ARCHIVE_IMPORTED", @"备份已导入");
        [WQMOperationStore updateRecord:operation];
        if (!error) {
            [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        }
        if (error) {
            [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
            finish(nil, error);
            return;
        }
        finish(saved, nil);
    });
}

#pragma mark Sealed

static NSString *WQMArchiveExportName(WQMBackupRecord *backup, NSString *extension)
{
    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    stamp.dateFormat = @"yyyyMMdd-HHmmss";
    return [NSString stringWithFormat:@"%@_%@.%@", WQMArchiveSafeName(backup.displayName),
            [stamp stringFromDate:backup.createdAt ?: NSDate.date], extension];
}

- (void)prepareSealedExportForBackup:(WQMBackupRecord *)backup password:(NSString *)password deviceKey:(NSData *)deviceKey
                            progress:(void (^)(double))progress
                          completion:(void (^)(NSURL *, NSError *))completion
{
    NSData *key = [deviceKey copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(NSURL *, NSError *) = ^(NSURL *url, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(url, error); });
        };
        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindExport
                                                                  appName:backup.displayName
                                                         bundleIdentifier:backup.bundleIdentifier];
        operation.backupPath = backup.path;
        operation.bytes = backup.totalBytes;
        [WQMOperationStore updateRecord:operation];
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [@"WQMExport-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        NSString *destination = [folder stringByAppendingPathComponent:WQMArchiveExportName(backup, @"wqbackup")];
        NSError *error = nil;
        NSDictionary *parameters = [WQMPasswordKey newParametersWithError:&error];
        NSMutableData *passwordKey = parameters ? [WQMPasswordKey keyFromPassword:password parameters:parameters error:&error] : nil;
        BOOL ok = passwordKey && [WQMSealedPackage sealBackup:backup to:destination kind:@"password" wrappingKey:passwordKey
                                                      fields:parameters deviceKey:key markPlain:NO
                                                    progress:^BOOL(double fraction) {
            if (progress) progress(fraction);
            return YES;
        } error:&error];
        if (passwordKey) [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
        operation.status = ok ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
        operation.finishedAt = NSDate.date;
        operation.errorMessage = ok ? @"" : [WQMSealedPackage messageForError:error];
        operation.message = ok ? WQML(@"ARCHIVE_EXPORTED", @"备份包已生成") : WQML(@"ARCHIVE_EXPORT_FAILED", @"导出失败");
        [WQMOperationStore updateRecord:operation];
        if (!ok) {
            [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
            finish(nil, error ?: WQMArchiveError(3, WQML(@"ARCHIVE_ERROR_EXPORT_VALIDATION", @"导出的备份校验失败")));
            return;
        }
        finish([NSURL fileURLWithPath:destination isDirectory:YES], nil);
    });
}

+ (BOOL)isSealedPackageAtURL:(NSURL *)url
{
    BOOL scoped = [url startAccessingSecurityScopedResource];
    BOOL sealed = [WQMSealedPackage isSealedPackageAtPath:url.path];
    if (scoped) [url stopAccessingSecurityScopedResource];
    return sealed;
}

+ (NSError *)checkSealedPassword:(NSString *)password forURL:(NSURL *)url
{
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSDictionary *parameters = [WQMSealedPackage passwordParametersAtPath:url.path];
    NSError *error = parameters ? nil : [NSError errorWithDomain:WQMSealedPackageErrorDomain code:WQMSealedPackageErrorInvalid userInfo:nil];
    NSMutableData *passwordKey = parameters ? [WQMPasswordKey keyFromPassword:password parameters:parameters error:NULL] : nil;
    if (parameters && !passwordKey) error = [NSError errorWithDomain:WQMSealedPackageErrorDomain code:WQMSealedPackageErrorInvalid userInfo:nil];
    if (passwordKey && ![WQMSealedPackage openPackageAtPath:url.path kind:@"password" wrappingKey:passwordKey error:&error] && !error) {
        error = [NSError errorWithDomain:WQMSealedPackageErrorDomain code:WQMSealedPackageErrorWrongPassword userInfo:nil];
    }
    if (passwordKey) [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
    if (scoped) [url stopAccessingSecurityScopedResource];
    return error;
}

- (void)importSealedBackupAtURL:(NSURL *)sourceURL password:(NSString *)password deviceKey:(NSData *)deviceKey
                     keyVersion:(NSUInteger)keyVersion progress:(void (^)(double))progress
                     completion:(void (^)(WQMBackupRecord *, NSError *))completion
{
    NSData *key = [deviceKey copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *backup, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(backup, error); });
        };
        // The parameters first, from the source itself: a crafted file is refused before any
        // copy or key derivation.
        BOOL scoped = [sourceURL startAccessingSecurityScopedResource];
        NSDictionary *parameters = [WQMSealedPackage passwordParametersAtPath:sourceURL.path];
        unsigned long long packageBytes = parameters ? WQMAppsSupportTreeSize(sourceURL.path) : 0;
        if (!parameters) {
            if (scoped) [sourceURL stopAccessingSecurityScopedResource];
            finish(nil, [NSError errorWithDomain:WQMSealedPackageErrorDomain code:WQMSealedPackageErrorInvalid userInfo:nil]);
            return;
        }
        NSError *error = nil;
        NSMutableData *passwordKey = [WQMPasswordKey keyFromPassword:password parameters:parameters error:&error];
        WQMEncryptedBackup *probe = passwordKey ? [WQMSealedPackage openPackageAtPath:sourceURL.path kind:@"password"
                                                                           wrappingKey:passwordKey error:&error] : nil;
        if (!probe) {
            if (passwordKey) [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
            if (scoped) [sourceURL stopAccessingSecurityScopedResource];
            finish(nil, error);
            return;
        }
        unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(NSTemporaryDirectory());
        if (freeBytes < packageBytes + WQM_MIN_FREE_SPACE) {
            [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
            if (scoped) [sourceURL stopAccessingSecurityScopedResource];
            finish(nil, [NSError errorWithDomain:WQMSealedPackageErrorDomain code:WQMSealedPackageErrorSpace userInfo:nil]);
            return;
        }
        // A copy of our own (the source may be in another app's folder, or change), opened again.
        NSString *temporary = [NSTemporaryDirectory() stringByAppendingPathComponent:
                               [NSString stringWithFormat:@"WQMImport-%@.wqbackup", NSUUID.UUID.UUIDString]];
        BOOL copied = [NSFileManager.defaultManager copyItemAtPath:sourceURL.path toPath:temporary error:&error];
        if (scoped) [sourceURL stopAccessingSecurityScopedResource];
        WQMEncryptedBackup *package = copied ? [WQMSealedPackage openPackageAtPath:temporary kind:@"password"
                                                                       wrappingKey:passwordKey error:&error] : nil;
        [passwordKey resetBytesInRange:NSMakeRange(0, passwordKey.length)];
        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindImport
                                                                  appName:[probe.summary[@"DisplayName"] isKindOfClass:NSString.class] ? probe.summary[@"DisplayName"] : @""
                                                         bundleIdentifier:[probe.summary[@"BundleID"] isKindOfClass:NSString.class] ? probe.summary[@"BundleID"] : @""];
        WQMBackupRecord *saved = package ? [WQMSealedPackage adoptPackage:package deviceKey:key keyVersion:keyVersion
                                                                 progress:^BOOL(double fraction) {
            if (progress) progress(fraction);
            return YES;
        } error:&error] : nil;
        operation.status = saved ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
        operation.finishedAt = NSDate.date;
        operation.bytes = saved.totalBytes;
        operation.backupPath = saved.path ?: @"";
        operation.errorMessage = saved ? @"" : [WQMSealedPackage messageForError:error];
        operation.message = saved ? WQML(@"ARCHIVE_IMPORTED", @"备份已导入") : WQML(@"ARCHIVE_IMPORT_FAILED", @"导入失败");
        [WQMOperationStore updateRecord:operation];
        [NSFileManager.defaultManager removeItemAtPath:temporary error:nil];
        finish(saved, saved ? nil : error);
    });
}

- (NSProgress *)prepareSealedMigrationForBackup:(WQMBackupRecord *)backup deviceKey:(NSData *)deviceKey
    completion:(void (^)(NSURL *, NSString *, NSData *, NSError *))completion
{
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    NSData *key = [deviceKey copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
            [@"WQMExport-Migration-" stringByAppendingString:NSUUID.UUID.UUIDString]] isDirectory:YES];
        NSURL *file = [folder URLByAppendingPathComponent:
            [WQMArchiveSafeName(backup.displayName) stringByAppendingPathExtension:@"wqmtransfer"] isDirectory:NO];
        NSString *sealed = [folder.path stringByAppendingPathComponent:@"Sealed.wqbackup"];
        NSMutableData *transferKey = [[WQMCrypto randomBytes:32 error:&error] mutableCopy];
        NSString *digest = nil;
        BOOL ok = transferKey && [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:NO
                                                         attributes:@{NSFilePosixPermissions:@0700} error:&error];
        // The clear "Plain" says what the receiver will need (its key or not); the sealed
        // summary's mark decides what it does.
        ok = ok && [WQMSealedPackage sealBackup:backup to:sealed kind:@"transfer" wrappingKey:transferKey
                                         fields:backup.encrypted ? @{} : @{@"Plain": @YES} deviceKey:key
                                      markPlain:!backup.encrypted progress:^BOOL(double fraction) {
            return !progress.cancelled;
        } error:&error];
        if (ok && !progress.cancelled) {
            digest = [WQMMigrationArchive packDirectory:[NSURL fileURLWithPath:sealed isDirectory:YES]
                                                 toFile:file cancellation:progress error:&error];
        }
        [NSFileManager.defaultManager removeItemAtPath:sealed error:nil];
        if (!digest) {
            [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
            if (transferKey) [transferKey resetBytesInRange:NSMakeRange(0, transferKey.length)];
            transferKey = nil;
        }
        NSData *code = transferKey ? [transferKey copy] : nil;
        if (transferKey) [transferKey resetBytesInRange:NSMakeRange(0, transferKey.length)];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled) {
                [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
                completion(nil, nil, nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]);
                return;
            }
            progress.completedUnitCount = 1;
            completion(digest ? file : nil, digest, code, digest ? nil : error);
        });
    });
    return progress;
}

+ (BOOL)stagedMigrationNeedsDeviceKey:(NSURL *)url
{
    NSDictionary *header = [WQMEncryptedBackup headerAtPath:url.path];
    for (NSDictionary *wrap in header[@"KeyWraps"]) {
        if ([wrap isKindOfClass:NSDictionary.class] && [wrap[@"Kind"] isEqual:@"transfer"]) return ![wrap[@"Plain"] isEqual:@YES];
    }
    return NO;
}

- (void)importStagedSealedMigrationAtURL:(NSURL *)url transferKey:(NSData *)transferKey deviceKey:(NSData *)deviceKey
                              keyVersion:(NSUInteger)keyVersion
                              completion:(void (^)(WQMBackupRecord *, NSError *))completion
{
    NSURL *folder = url.URLByDeletingLastPathComponent;
    if (!url.isFileURL || ![url.lastPathComponent isEqualToString:@"Backup.wqbackup"] ||
        ![folder.lastPathComponent hasPrefix:@"WQMImport-Migration-"] ||
        ![folder.URLByDeletingLastPathComponent.path.stringByStandardizingPath isEqualToString:NSTemporaryDirectory().stringByStandardizingPath]) {
        completion(nil, WQMArchiveError(4, WQML(@"ARCHIVE_ERROR_IMPORT_INVALID", @"导入的备份包无效")));
        return;
    }
    NSData *tKey = [transferKey copy], *key = [deviceKey copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *backup, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(backup, error); });
        };
        NSError *error = nil;
        WQMEncryptedBackup *package = [WQMSealedPackage openPackageAtPath:url.path kind:@"transfer" wrappingKey:tKey error:&error];
        if (!package) {
            // There is no password in a migration: a key from the code that does not open what
            // was downloaded means the two do not belong together.
            if ([error.domain isEqualToString:WQMSealedPackageErrorDomain] && error.code == WQMSealedPackageErrorWrongPassword) {
                error = [NSError errorWithDomain:WQMSealedPackageErrorDomain code:WQMSealedPackageErrorInvalid userInfo:nil];
            }
            finish(nil, error);
            return;
        }
        if ([package.summary[WQMSealedPackage.plainMark] isEqual:@YES]) {
            // Sent plain: decrypted here, then imported as any plain backup (hashes checked).
            NSString *plain = [folder.path stringByAppendingPathComponent:@"Plain.wqbackup"];
            if (![WQMSealedPackage unsealPackage:package to:plain progress:nil error:&error]) {
                finish(nil, error);
                return;
            }
            [NSFileManager.defaultManager removeItemAtURL:url error:nil];
            if (![NSFileManager.defaultManager moveItemAtPath:plain toPath:url.path error:&error]) {
                finish(nil, error);
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self importStagedMigrationAtURL:url completion:completion];
            });
            return;
        }
        if (!key) {
            finish(nil, [NSError errorWithDomain:WQMKeyStoreErrorDomain code:WQMKeyStoreErrorNotCreated userInfo:nil]);
            return;
        }
        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindImport
                                                                  appName:[package.summary[@"DisplayName"] isKindOfClass:NSString.class] ? package.summary[@"DisplayName"] : @""
                                                         bundleIdentifier:[package.summary[@"BundleID"] isKindOfClass:NSString.class] ? package.summary[@"BundleID"] : @""];
        WQMBackupRecord *saved = [WQMSealedPackage adoptPackage:package deviceKey:key keyVersion:keyVersion progress:nil error:&error];
        operation.status = saved ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
        operation.finishedAt = NSDate.date;
        operation.bytes = saved.totalBytes;
        operation.backupPath = saved.path ?: @"";
        operation.errorMessage = saved ? @"" : [WQMSealedPackage messageForError:error];
        operation.message = saved ? WQML(@"ARCHIVE_IMPORTED", @"备份已导入") : WQML(@"ARCHIVE_IMPORT_FAILED", @"导入失败");
        [WQMOperationStore updateRecord:operation];
        finish(saved, saved ? nil : error);
    });
}

- (void)deleteBackup:(WQMBackupRecord *)backup
           completion:(void (^)(BOOL success, NSError *_Nullable error))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^finish)(BOOL, NSError *) = ^(BOOL success, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(success, error); });
        };
        NSString *root = WQMBackupStore.backupRoot;
        if (!WQMArchivePathInsideRoot(backup.path, root)) {
            finish(NO, WQMArchiveError(5, WQML(@"ARCHIVE_ERROR_DELETE_OUTSIDE_ROOT",
                                               @"备份路径不在 WQManager 备份目录内")));
            return;
        }
        NSString *reason = nil;
        // An encrypted backup is a container under _encrypted; it is deleted without its key.
        WQMBackupRecord *verified = backup.encrypted
            ? ([backup.path.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"_encrypted"]
               ? [WQMBackupRecord encryptedRecordAtPath:backup.path] : nil)
            : [WQMBackupRecord recordAtPath:backup.path error:&reason];
        if (!verified) {
            finish(NO, WQMArchiveError(6, reason ?: WQML(@"ARCHIVE_ERROR_RECORD_INVALID",
                                                         @"备份记录无效")));
            return;
        }
        // Protection keeps a backup from being deleted, except an encrypted one whose key is
        // lost: it can no longer be opened, nor can its protection be turned off. The key is
        // read here, not taken from the page.
        if (verified.protectedBackup && !(verified.encrypted && WQMKeyStore.state == WQMKeyStoreStateLost)) {
            finish(NO, WQMArchiveError(8, WQML(@"BACKUP_PROTECTED_DELETE", @"请先取消重要备份保护，再删除这份备份。")));
            return;
        }
        WQMOperationRecord *operation = [WQMOperationStore beginOperation:WQMOperationKindDeleteBackup
                                                                  appName:verified.displayName
                                                         bundleIdentifier:verified.bundleIdentifier];
        operation.backupPath = verified.path;
        operation.bytes = verified.totalBytes;
        [WQMOperationStore updateRecord:operation];
        NSError *error = nil;
        [WQMBackupStore removeBackupAtPath:verified.path error:&error];
        operation.status = error ? WQMOperationStatusFailure : WQMOperationStatusSuccess;
        operation.finishedAt = NSDate.date;
        operation.errorMessage = error.localizedDescription ?: @"";
        operation.message = error
            ? WQML(@"ARCHIVE_DELETE_FAILED", @"删除备份失败")
            : WQML(@"ARCHIVE_DELETED", @"备份已删除");
        [WQMOperationStore updateRecord:operation];
        if (!error) [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        finish(error == nil, error);
    });
}

@end

