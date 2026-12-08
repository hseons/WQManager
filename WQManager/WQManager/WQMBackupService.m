#import "WQMBackupService.h"
#import "WQMAppModel.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMLoadController.h"
#import "WQMOperationStore.h"
#import "WQAccess.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"

#import <errno.h>
#import <math.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const kWQMBackupManifestName = @"manifest.plist";
static NSString *const kWQMBackupStagingPrefix = @".incomplete-";

/// What lstat says about one entry, in the fields the tree signatures use.
static NSDictionary<NSString *, id> *WQMBackupEntryFacts(NSString *path)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return nil;
    NSMutableDictionary *facts = [@{
        @"type": @((uint64_t)(st.st_mode & S_IFMT)),
        @"mode": @((uint64_t)(st.st_mode & 07777)),
        @"inode": @((uint64_t)st.st_ino),
        @"size": @((uint64_t)st.st_size),
        @"mtime": @((double)st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9),
        @"ctime": @((double)st.st_ctimespec.tv_sec + st.st_ctimespec.tv_nsec / 1e9),
    } mutableCopy];
    if (S_ISLNK(st.st_mode)) {
        char target[PATH_MAX];
        ssize_t length = readlink(path.fileSystemRepresentation, target, sizeof(target) - 1);
        if (length >= 0) facts[@"link"] = [[NSString alloc] initWithBytes:target length:(NSUInteger)length
                                                                 encoding:NSUTF8StringEncoding] ?: @"?";
    }
    return facts;
}

/// Says why a part failed the after-copy check: which entries of the source
/// were removed, added or changed since the check began, and the first entry
/// where the copy differs from the source in a field the shape signature
/// covers. Runs only after the check has already failed.
///
/// When only the source changed, the copy still has the shape the source had
/// before, so it serves as the "before" picture: an entry in the copy but not
/// in the source was removed, one only in the source was added, and one whose
/// size, mtime or mode now differs from its copy (or whose ctime is not older
/// than the check) was changed. A removal leaves no timestamp to find, which is
/// why the comparison with the copy is needed at all.
static NSString *WQMBackupDescribeMismatch(NSString *part, NSString *source, NSString *destination,
                                          NSTimeInterval checkStarted, BOOL sourceChanged, BOOL copyDiffers)
{
    NSString *sourceError = nil, *destinationError = nil;
    NSArray<NSString *> *sourcePaths = WQAppsSupportCompleteTreePaths(source, nil, &sourceError) ?: @[];
    NSArray<NSString *> *destinationPaths = WQAppsSupportCompleteTreePaths(destination, nil, &destinationError) ?: @[];
    NSMutableArray<NSString *> *notes = [NSMutableArray new];
    if (sourceError) [notes addObject:[NSString stringWithFormat:@"source unreadable: %@", sourceError]];
    if (destinationError) [notes addObject:[NSString stringWithFormat:@"copy unreadable: %@", destinationError]];

    if (sourceChanged) {
        NSSet *inCopy = [NSSet setWithArray:destinationPaths];
        NSSet *inSource = [NSSet setWithArray:sourcePaths];
        NSMutableArray<NSString *> *removed = [NSMutableArray new], *added = [NSMutableArray new], *changed = [NSMutableArray new];
        for (NSString *relative in destinationPaths) {
            if (![inSource containsObject:relative]) [removed addObject:relative];
        }
        for (NSString *relative in sourcePaths) {
            if (![inCopy containsObject:relative]) { [added addObject:relative]; continue; }
            NSDictionary *now = WQMBackupEntryFacts([source stringByAppendingPathComponent:relative]);
            NSDictionary *copied = WQMBackupEntryFacts([destination stringByAppendingPathComponent:relative]);
            if (!now) { [removed addObject:relative]; continue; }
            BOOL regular = [now[@"type"] unsignedLongLongValue] == S_IFREG;
            BOOL differs = !copied || ![now[@"type"] isEqual:copied[@"type"]] || ![now[@"mode"] isEqual:copied[@"mode"]] ||
                (regular && (![now[@"size"] isEqual:copied[@"size"]] ||
                             fabs([now[@"mtime"] doubleValue] - [copied[@"mtime"] doubleValue]) > 0.001));
            if (differs || [now[@"ctime"] doubleValue] >= checkStarted) [changed addObject:relative];
        }
        NSUInteger total = removed.count + added.count + changed.count;
        NSMutableArray<NSString *> *examples = [NSMutableArray new];
        NSArray *groups = @[@[WQML(@"BACKUP_DIAG_REMOVED", @"删除"), removed],
                            @[WQML(@"BACKUP_DIAG_ADDED", @"新增"), added],
                            @[WQML(@"BACKUP_DIAG_MODIFIED", @"修改"), changed]];
        for (NSArray *group in groups) {
            NSArray<NSString *> *paths = group[1];
            for (NSUInteger i = 0; i < paths.count && i < 2; i++) {
                [examples addObject:[NSString stringWithFormat:@"%@ %@/%@", group[0], part, paths[i]]];
            }
        }
        [notes addObject:total
            ? [NSString stringWithFormat:WQML(@"BACKUP_DIAG_SOURCE_CHANGED", @"拷贝期间有 %lu 项被改动，如 %@"),
               (unsigned long)total, [examples componentsJoinedByString:@"、"]]
            : WQML(@"BACKUP_DIAG_SOURCE_CHANGED_UNKNOWN", @"拷贝前后源目录不一致，但找不到拷贝期间改动的项（可能有项被删除）")];
        // The full picture, for a console attached to the device.
        for (NSArray *group in groups) {
            NSArray<NSString *> *paths = group[1];
            for (NSUInteger i = 0; i < paths.count && i < 20; i++) wq_log(@"backup check %@: %@ %@", part, group[0], paths[i]);
        }
    }
    if (copyDiffers) {
        NSSet *inCopy = [NSSet setWithArray:destinationPaths];
        NSSet *inSource = [NSSet setWithArray:sourcePaths];
        NSString *difference = nil;
        for (NSString *relative in sourcePaths) {
            if (![inCopy containsObject:relative]) { difference = [NSString stringWithFormat:@"%@/%@ missing in copy", part, relative]; break; }
            NSDictionary *a = WQMBackupEntryFacts([source stringByAppendingPathComponent:relative]);
            NSDictionary *b = WQMBackupEntryFacts([destination stringByAppendingPathComponent:relative]);
            if (!a || !b) { difference = [NSString stringWithFormat:@"%@/%@ cannot be inspected", part, relative]; break; }
            NSMutableArray<NSString *> *fields = [NSMutableArray new];
            if (![a[@"type"] isEqual:b[@"type"]]) [fields addObject:[NSString stringWithFormat:@"type %llo→%llo", [a[@"type"] unsignedLongLongValue], [b[@"type"] unsignedLongLongValue]]];
            if (![a[@"mode"] isEqual:b[@"mode"]]) [fields addObject:[NSString stringWithFormat:@"mode %04llo→%04llo", [a[@"mode"] unsignedLongLongValue], [b[@"mode"] unsignedLongLongValue]]];
            if ([a[@"type"] unsignedLongLongValue] == S_IFREG && ![a[@"size"] isEqual:b[@"size"]])
                [fields addObject:[NSString stringWithFormat:@"size %@→%@", a[@"size"], b[@"size"]]];
            if (a[@"link"] && ![a[@"link"] isEqual:b[@"link"]]) [fields addObject:@"link target"];
            if (fields.count) { difference = [NSString stringWithFormat:@"%@/%@ %@", part, relative, [fields componentsJoinedByString:@", "]]; break; }
        }
        if (!difference) {
            for (NSString *relative in destinationPaths) {
                if (![inSource containsObject:relative]) { difference = [NSString stringWithFormat:@"%@/%@ only in copy", part, relative]; break; }
            }
        }
        [notes addObject:[NSString stringWithFormat:WQML(@"BACKUP_DIAG_COPY_DIFFERS", @"副本与原件不一致：%@"),
                          difference ?: WQML(@"BACKUP_DIAG_COPY_DIFFERS_NOW_SAME", @"现在再比已经一致")]];
    }
    NSString *summary = [notes componentsJoinedByString:@"；"];
    wq_log(@"backup check %@: source %lu entries, copy %lu entries, source changed %d, copy differs %d: %@",
           part, (unsigned long)sourcePaths.count, (unsigned long)destinationPaths.count, sourceChanged, copyDiffers, summary);
    return summary;
}

static BOOL WQMSyncFile(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    BOOL ok = (fsync(fd) == 0);
    close(fd);
    return ok;
}

static BOOL WQMSyncDirectory(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    BOOL ok = (fsync(fd) == 0);
    close(fd);
    return ok;
}

@implementation WQMBackupService

- (void)backupApp:(WQMAppModel *)app
            scope:(NSInteger)scope
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion
{
    WQMBackupScopeDescriptor *selection = [WQMBackupScopeDescriptor descriptorForScope:(WQMBackupScope)scope];
    [self backupApp:app selection:selection reason:reason progress:progress completion:completion];
}

- (void)backupApp:(WQMAppModel *)app
        selection:(WQMBackupScopeDescriptor *)descriptor
           reason:(NSString *)reason
         progress:(void (^)(NSString *))progress
       completion:(void (^)(WQMBackupRecord *, NSError *))completion
{
    WQMLoadController *load = [WQMLoadController controllerForCurrentPreferences];
    dispatch_async(dispatch_get_global_queue(load.plan.qos, 0), ^{
        __block WQMOperationRecord *operation = nil;
        void (^report)(NSString *) = ^(NSString *status) {
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
        };
        void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *backup, NSError *error) {
            if (operation) {
                operation.status = backup ? WQMOperationStatusSuccess : WQMOperationStatusFailure;
                operation.finishedAt = NSDate.date;
                operation.backupPath = backup.path ?: operation.backupPath;
                operation.bytes = backup.totalBytes;
                operation.errorMessage = error.localizedDescription ?: @"";
                [WQMOperationStore updateRecord:operation];
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion(backup, error); });
        };

        if (!descriptor || descriptor.relativePaths.count == 0) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:1
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_INVALID_SCOPE", @"备份范围无效")}]);
            return;
        }
        operation = [WQMOperationStore beginOperation:
                     reason.length ? WQMOperationKindSafetyBackup : WQMOperationKindBackup
                                               appName:app.displayName
                                      bundleIdentifier:app.bundleIdentifier];
        operation.scope = descriptor.title;
        operation.reason = reason ?: @"";
        [WQMOperationStore updateRecord:operation];
        if (!WQAppsSupportBundleIDValid(app.bundleIdentifier) ||
            !app.accessAvailable || !app.identityKnown) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:2
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_NO_ACCESS",
                                                            @"当前 App 缺少有效访问或容器身份")}]);
            return;
        }

        struct stat containerStat = {0};
        if (!wq_stat(app.containerPath, &containerStat) || !S_ISDIR(containerStat.st_mode) ||
            containerStat.st_dev != app.containerDevice || containerStat.st_ino != app.containerInode) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:3
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_CONTAINER_CHANGED",
                                                            @"App 容器在扫描后发生变化，请刷新后重试")}]);
            return;
        }
        NSString *label = wq_container_label(app.containerPath);
        if (![label isEqualToString:app.bundleIdentifier]) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:4
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_ID_MISMATCH",
                                                            @"App 容器标识不再匹配")}]);
            return;
        }
        // A running app can be mid-write: its database and journal files would
        // be copied at different moments and not match each other.
        if (wq_app_run_state(app.bundleIdentifier) == WQAppRunStateRunning) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:7
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_APP_RUNNING",
                                                            @"App 正在运行。请在多任务界面关闭它后再备份。")}]);
            return;
        }
        if (!wq_grant(app.containerPath)) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:5
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_GRANT_FAILED",
                                                            @"无法取得 App 容器访问权限")}]);
            return;
        }

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [[WQMBackupStore backupRoot]
                          stringByAppendingPathComponent:app.bundleIdentifier];
        NSError *fileError = nil;
        if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fileError]) {
            finish(nil, fileError);
            return;
        }

        unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(root);
        if (freeBytes < WQM_MIN_FREE_SPACE) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:6
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       [NSString stringWithFormat:
                                                        WQML(@"BACKUP_ERROR_NO_SPACE",
                                                             @"可用空间不足：至少需要 %@，当前 %@。"),
                                                        WQMFormatBytes(WQM_MIN_FREE_SPACE),
                                                        WQMFormatBytes(freeBytes)]}]);
            return;
        }

        NSDate *created = NSDate.date;
        NSDateFormatter *stamp = [NSDateFormatter new];
        stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        stamp.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        stamp.dateFormat = @"yyyyMMdd-HHmmss-SSS";
        NSString *baseName = [stamp stringFromDate:created];
        NSString *staging = [root stringByAppendingPathComponent:
                             [kWQMBackupStagingPrefix stringByAppendingString:NSUUID.UUID.UUIDString]];
        if (![fm createDirectoryAtPath:staging withIntermediateDirectories:NO attributes:nil error:&fileError]) {
            finish(nil, fileError);
            return;
        }

        NSMutableArray<NSString *> *parts = [NSMutableArray new];
        NSMutableDictionary<NSString *, NSString *> *hashes = [NSMutableDictionary new];
        NSMutableDictionary<NSString *, NSString *> *sourceStates = [NSMutableDictionary new];
        unsigned long long totalBytes = 0;
        NSString *failure = nil;

        for (NSString *part in descriptor.relativePaths) {
            @autoreleasepool {
                report([NSString stringWithFormat:WQML(@"BACKUP_PROGRESS_PART", @"正在备份 %@…"), part]);
                NSString *source = [app.containerPath stringByAppendingPathComponent:part];
                int sourceFD = WQOpenDirectoryNoLinks(source);
                if (sourceFD < 0 && errno != ENOENT) {
                    failure = WQML(@"BACKUP_SELECTION_UNAVAILABLE", @"所选目录含链接、已变化或不可访问，请刷新后重试。");
                    break;
                }
                if (sourceFD >= 0) close(sourceFD);
                struct stat sourceStat = {0};
                if (!wq_stat(source, &sourceStat)) {
                    if (errno == ENOENT) { sourceStates[part] = @"missing"; continue; }
                    failure = [NSString stringWithFormat:
                               WQML(@"BACKUP_ERROR_READ_PART", @"无法读取 %@"), part];
                    break;
                }
                if (!S_ISDIR(sourceStat.st_mode)) {
                    failure = [NSString stringWithFormat:
                               WQML(@"BACKUP_ERROR_PART_NOT_DIRECTORY", @"%@ 不是目录"), part];
                    break;
                }

                BOOL sourceExists = NO;
                NSString *sourceState = nil;
                NSString *sourceShape = nil;
                // Before the first walk: a change made while the source is still
                // being read already makes the check fail, so it must count too.
                NSTimeInterval checkStarted = NSDate.date.timeIntervalSince1970 - 1;
                if (!WQAppsSupportTreeDigests(source, &sourceExists, &sourceState, &sourceShape, NULL, &failure) ||
                    !sourceExists) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_VERIFY_PART", @"无法验证 %@"), part];
                    break;
                }
                sourceStates[part] = sourceState;

                NSString *destination = [staging stringByAppendingPathComponent:part];
                if (!wq_copy_contents_paced(source, destination, ^{ [load consumeEntry]; }, &failure)) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_COPY_PART", @"复制 %@ 失败"), part];
                    break;
                }

                // The identity comparison below proves the source did not change
                // while it was copied, so the pre-copy shape remains the shape to
                // compare against the destination. Doing the shape and byte count
                // in the destination walk removes two more full-tree passes.
                BOOL sourceAfterExists = NO;
                NSString *sourceAfter = WQAppsSupportTreeSignature(source, YES, &sourceAfterExists, &failure);
                BOOL destinationExists = NO;
                NSString *destinationShape = nil;
                unsigned long long destinationBytes = 0;
                BOOL destinationDigestsOK = WQAppsSupportTreeDigests(destination, &destinationExists, NULL,
                                                                     &destinationShape, &destinationBytes,
                                                                     &failure);
                if (!destinationDigestsOK || !sourceAfter || !sourceAfterExists ||
                    !destinationShape || !destinationExists ||
                    ![sourceState isEqualToString:sourceAfter] ||
                    ![sourceShape isEqualToString:destinationShape]) {
                    if (!failure) {
                        // Say which of the two checks failed and where, not only that one did.
                        BOOL sourceChanged = !sourceAfter || !sourceAfterExists || ![sourceState isEqualToString:sourceAfter];
                        BOOL copyDiffers = !destinationShape || !destinationExists || ![sourceShape isEqualToString:destinationShape];
                        NSString *detail = WQMBackupDescribeMismatch(part, source, destination, checkStarted,
                                                                      sourceChanged, copyDiffers);
                        failure = [NSString stringWithFormat:
                                   WQML(@"BACKUP_ERROR_PART_CHANGED", @"%@ 在复制过程中发生变化或复制不完整"), part];
                        if (detail.length) failure = [failure stringByAppendingFormat:@"\n\n%@", detail];
                    }
                    break;
                }
                totalBytes += destinationBytes;

                BOOL stagedExists = NO;
                report([NSString stringWithFormat:
                        WQML(@"BACKUP_PROGRESS_VERIFY_PART", @"正在校验 %@…"), part]);
                NSString *contentHash = WQAppsSupportTreeContentSignaturePaced(
                    destination, &stagedExists,
                    ^(unsigned long long bytes) { [load consumeBytes:bytes]; }, &failure);
                if (!contentHash || !stagedExists) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_HASH_PART", @"无法校验 %@"), part];
                    break;
                }
                hashes[part] = contentHash;
                [parts addObject:part];
            }
        }

        if (!failure) {
            for (NSString *part in descriptor.relativePaths) {
                NSString *source = [app.containerPath stringByAppendingPathComponent:part];
                if ([sourceStates[part] isEqual:@"missing"]) {
                    struct stat absent;
                    if (lstat(source.fileSystemRepresentation, &absent) != 0 && errno == ENOENT) continue;
                    failure = WQML(@"BACKUP_ERROR_SOURCE_CHANGED", @"App 数据在备份过程中发生变化，未生成完整备份");
                    break;
                }
                BOOL exists = NO;
                NSString *current = WQAppsSupportTreeSignature(source, YES, &exists, &failure);
                if (!current || !exists || ![current isEqualToString:sourceStates[part]]) {
                    failure = failure ?: WQML(@"BACKUP_ERROR_SOURCE_CHANGED",
                                              @"App 数据在备份过程中发生变化，未生成完整备份");
                    break;
                }
            }
        }

        NSString *systemVersion = NSProcessInfo.processInfo.operatingSystemVersionString ?: @"unknown";
        NSDictionary *manifest = @{
            @"Complete": @YES,
            @"Format": descriptor.scope == WQMBackupScopeCustom ? @3 : @2,
            @"BundleID": app.bundleIdentifier,
            @"DisplayName": app.displayName ?: app.bundleIdentifier,
            @"Scope": descriptor.title,
            @"ScopeCode": descriptor.scope == WQMBackupScopeCustom ? @"custom" :
                (descriptor.scope == WQMBackupScopeFull ? @"full" : @"quick"),
            @"RequestedParts": descriptor.relativePaths,
            @"Reason": reason ?: @"",
            @"Created": created,
            @"Parts": parts,
            @"PartHashes": hashes,
            @"TotalBytes": @(totalBytes),
            @"SystemVersion": systemVersion,
            @"SourceDevice": @(app.containerDevice),
            @"SourceInode": @(app.containerInode),
        };
        NSString *manifestPath = [staging stringByAppendingPathComponent:kWQMBackupManifestName];
        if (!failure && ![manifest writeToFile:manifestPath atomically:YES]) {
            failure = WQML(@"BACKUP_ERROR_WRITE_MANIFEST", @"无法写入备份清单");
        }
        if (!failure && (!WQMSyncFile(manifestPath) || !WQMSyncDirectory(staging))) {
            failure = WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
        }

        WQMBackupRecord *record = nil;
        NSString *finalPath = nil;
        if (!failure) {
            finalPath = [root stringByAppendingPathComponent:baseName];
            NSUInteger sequence = 2;
            while ([fm fileExistsAtPath:finalPath]) {
                finalPath = [root stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"%@-%lu", baseName, (unsigned long)sequence++]];
            }
            if (rename(staging.fileSystemRepresentation, finalPath.fileSystemRepresentation) != 0) {
                failure = [NSString stringWithFormat:
                           WQML(@"BACKUP_ERROR_PUBLISH", @"无法发布备份（errno %d）"), errno];
            } else {
                (void)WQMSyncDirectory(root);
                NSString *validationError = nil;
                record = [WQMBackupRecord recordAtPath:finalPath error:&validationError];
                if (!record) failure = validationError ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败");
            }
        }

        if (failure) {
            if ([fm fileExistsAtPath:staging]) [fm removeItemAtPath:staging error:nil];
            if (finalPath && [fm fileExistsAtPath:finalPath]) {
                [fm removeItemAtPath:finalPath error:nil];
                (void)WQMSyncDirectory(root);
            }
            wq_log(@"backup %@: FAILED (%@)", app.bundleIdentifier, failure);
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:10
                                        userInfo:@{NSLocalizedDescriptionKey: failure}]);
            return;
        }

        wq_log(@"backup %@: OK (%@)", app.bundleIdentifier, finalPath);
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        finish(record, nil);
    });
}

@end

