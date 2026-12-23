#import "WQMBackupStorage.h"
#import "WQMBackupService.h"
#import "WQMAppModel.h"
#import "WQMBackupStore.h"
#import "WQMLanguageManager.h"
#import "WQMLoadController.h"
#import "WQMOperationStore.h"
#import "WQAccess.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"
#import "WQMEncryptedBackup.h"
#import <stdatomic.h>
#import "WQMKeyStore.h"
#import "WQMEncryptedBackupReader.h"
#import "WQMRestoreService.h"
#import "WQMPerf.h"

#import <errno.h>
#import <math.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const kWQMBackupManifestName = @"manifest.plist";
static NSString *const kWQMBackupStagingPrefix = @".incomplete-";

static int WQMBackupOpenDirectory(NSString *path)
{
    int fd = WQOpenDirectoryNoLinks(path);
    if (fd < 0 && (errno == EACCES || errno == EPERM) && wq_grant(path)) fd = WQOpenDirectoryNoLinks(path);
    return fd;
}

static BOOL WQMBackupStat(NSString *path, struct stat *info)
{
    if (wq_stat(path, info)) return YES;
    if (errno != EACCES && errno != EPERM) return NO;
    if (!wq_grant(path)) return NO;
    return wq_stat(path, info);
}

/// What lstat says about one entry, in the fields the tree signatures use.
static NSDictionary<NSString *, id> *WQMBackupEntryFacts(NSString *path)
{
    struct stat st;
    if (WQAppsSupportLstatWithGrant(path, &st) != 0) return nil;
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
        ssize_t length = WQAppsSupportReadlinkWithGrant(path, target, sizeof(target) - 1);
        if (length >= 0) facts[@"link"] = [[NSString alloc] initWithBytes:target length:(NSUInteger)length
                                                                 encoding:NSUTF8StringEncoding] ?: @"?";
    }
    return facts;
}

/// What the person reads when a backup fails. Data that kept changing usually
/// means the app is still running (background audio, downloads, sync), which
/// the running check does not always see: say so and what to do, and keep the
/// technical detail underneath for a report.
static NSString *WQMBackupFailureMessage(NSString *failure)
{
    NSString *changed = WQML(@"BACKUP_ERROR_SOURCE_CHANGED", @"App 数据在备份过程中发生变化，未生成完整备份");
    BOOL keptChanging = [failure containsString:@"changed while it was read"] ||
        [failure containsString:@"The source changed while it was copied"] || [failure isEqualToString:changed];
    if (!keptChanging) return failure;
    NSString *advice = WQML(@"BACKUP_ERROR_APP_BUSY",
        @"备份时 App 的数据一直在变化，没有生成完整备份。请确认这个 App 没有在运行（包括后台播放、下载或同步）：在多任务界面完全关闭它，稍等片刻后重试。");
    if ([failure isEqualToString:changed]) return advice;
    return [NSString stringWithFormat:@"%@\n\n%@", advice,
            [NSString stringWithFormat:WQML(@"BACKUP_ERROR_DETAIL", @"详细信息：%@"), failure]];
}

/// How many times entries that changed while a part was copied are read again.
static const NSUInteger kWQMBackupRecopyRounds = 3;

/// Calls `visit` for every entry under `root`, relative path → facts, leaving
/// out the subtrees of the top-level names in `excludedTop`. Entries are visited
/// one at a time so a container with hundreds of thousands of files never has
/// its whole tree held in memory. NO, with `errorOut` set, when the tree cannot
/// be listed.
static BOOL WQMBackupWalkTree(NSString *root, NSSet<NSString *> *excludedTop, NSString **errorOut,
                              BOOL (^visit)(NSString *relative, NSDictionary *facts))
{
    NSString *failure = nil;
    NSError *scanError = nil;
    for (int attempt = 0; attempt < 2; attempt++) {
        failure = nil;
        scanError = nil;
        __block NSError *handlerError = nil;
        __block NSURL *handlerURL = nil;
        NSURL *url = [NSURL fileURLWithPath:root isDirectory:YES];
        NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
            enumeratorAtURL:url includingPropertiesForKeys:@[NSURLFileResourceTypeKey] options:0
            errorHandler:^BOOL(NSURL *item, NSError *error) {
                handlerURL = item;
                handlerError = error;
                return NO;
            }];
        if (!enumerator) {
            failure = [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
            break;
        }
        for (NSURL *item in enumerator) {
            @autoreleasepool {
                NSArray<NSString *> *components = item.pathComponents;
                NSUInteger depth = enumerator.level;
                if (!depth || depth >= components.count) {
                    failure = [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
                    break;
                }
                NSRange relativeRange = NSMakeRange(components.count - depth, depth);
                NSString *relative = [[components subarrayWithRange:relativeRange] componentsJoinedByString:@"/"];
                if (depth == 1 && [excludedTop containsObject:relative]) {
                    [enumerator skipDescendants];
                    continue;
                }
                NSString *type = nil;
                [item getResourceValue:&type forKey:NSURLFileResourceTypeKey error:NULL];
                // Sockets, pipes and device nodes are left out of backups (see WQMFileCopy.h).
                if ([type isEqualToString:NSURLFileResourceTypeSocket] ||
                    [type isEqualToString:NSURLFileResourceTypeNamedPipe] ||
                    [type isEqualToString:NSURLFileResourceTypeCharacterSpecial] ||
                    [type isEqualToString:NSURLFileResourceTypeBlockSpecial]) continue;
                NSDictionary *facts = WQMBackupEntryFacts(item.path);
                if (facts && !visit(relative, facts)) return YES;
            }
        }
        if (failure) break;
        scanError = handlerError;
        if (!scanError) return YES;
        if (attempt == 0 && WQAppsSupportErrorIsPermission(scanError)) {
            NSString *failedPath = handlerURL.path ?: root;
            if (WQAppsSupportRequestAccessIfAvailable(failedPath)) continue;
            if (![failedPath isEqualToString:root] && WQAppsSupportRequestAccessIfAvailable(root)) continue;
        }
        if (errorOut) *errorOut = scanError.localizedDescription ?:
            [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
        return NO;
    }
    if (errorOut) *errorOut = failure ?: [NSString stringWithFormat:@"Cannot enumerate %@", root.lastPathComponent];
    return NO;
}

/// Whether a copied entry still matches its source in what a reader of the
/// backup would notice: kind, permissions, link target, and for a file its size
/// and modification time. Folder times, inode numbers and change times are left
/// out: they move when nothing a reader sees has changed (the copy itself sets
/// them, and system services touch them on their own).
static BOOL WQMBackupFactsMatch(NSDictionary *source, NSDictionary *copy)
{
    if (!source || !copy) return NO;
    if (![source[@"type"] isEqual:copy[@"type"]] || ![source[@"mode"] isEqual:copy[@"mode"]]) return NO;
    if (source[@"link"] || copy[@"link"]) return [source[@"link"] isEqual:copy[@"link"]];
    if ([source[@"type"] unsignedLongLongValue] != S_IFREG) return YES;
    return [source[@"size"] isEqual:copy[@"size"]] &&
        fabs([source[@"mtime"] doubleValue] - [copy[@"mtime"] doubleValue]) < 0.001;
}

/// Relative paths, sorted, whose entry is missing on one side or does not match.
/// Both trees are walked one entry at a time: on a 200 GB container the two full
/// property maps this replaced could reach gigabytes and get the app killed.
static NSArray<NSString *> *WQMBackupDifferencesStreaming(NSString *source, NSString *destination,
                                                          NSSet<NSString *> *excludedTop, NSString **errorOut)
{
    NSMutableSet<NSString *> *differences = [NSMutableSet new];
    BOOL listed = WQMBackupWalkTree(source, excludedTop, errorOut, ^BOOL(NSString *relative, NSDictionary *facts) {
        NSDictionary *copy = WQMBackupEntryFacts([destination stringByAppendingPathComponent:relative]);
        if (!WQMBackupFactsMatch(facts, copy)) [differences addObject:relative];
        return YES;
    });
    if (!listed) return nil;
    listed = WQMBackupWalkTree(destination, [NSSet set], errorOut, ^BOOL(NSString *relative, NSDictionary *facts) {
        (void)facts;
        struct stat original;
        if (WQAppsSupportLstatWithGrant([source stringByAppendingPathComponent:relative], &original) == 0) return YES;
        // A copy listed under another spelling of its source's name (composed or
        // decomposed characters name the same entry to the file system) is not an
        // extra: removing it would leave the backup without that entry.
        if (errno == ENOENT) [differences addObject:relative];
        return YES;
    });
    if (!listed) return nil;
    return [[differences allObjects] sortedArrayUsingSelector:@selector(compare:)];
}

/// Brings the copy of a part in line with its source, entry by entry, for
/// entries that changed after the whole part was copied: a file is read again,
/// one that is gone is removed from the copy. Repeats while something still
/// differs, up to kWQMBackupRecopyRounds times. Returns the relative paths that
/// were still changing after the last round (the copy keeps what was read last),
/// or nil with `errorOut` set when a tree cannot be listed.
static NSArray<NSString *> *WQMBackupSettleCopy(NSString *source, NSString *destination, NSSet<NSString *> *excludedTop,
                                               NSString **errorOut)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSUInteger round = 0;; round++) {
        NSArray<NSString *> *differences = WQMBackupDifferencesStreaming(source, destination, excludedTop, errorOut);
        if (!differences) return nil;
        if (!differences.count) return @[];
        if (round == kWQMBackupRecopyRounds) return differences;
        NSMutableSet<NSString *> *handled = [NSMutableSet new];
        for (NSString *relative in differences) {
            @autoreleasepool {
                // A folder read again brings its contents with it.
                BOOL covered = NO;
                for (NSString *ancestor = relative.stringByDeletingLastPathComponent; ancestor.length;
                     ancestor = ancestor.stringByDeletingLastPathComponent) {
                    if ([handled containsObject:ancestor]) { covered = YES; break; }
                }
                if (covered) continue;
                NSString *from = [source stringByAppendingPathComponent:relative];
                NSString *to = [destination stringByAppendingPathComponent:relative];
                struct stat original;
                if (WQAppsSupportLstatWithGrant(from, &original) != 0) {
                    // Only what the source really no longer has; an unreadable source is
                    // left alone rather than deleted from the copy.
                    if (errno == ENOENT) [fm removeItemAtPath:to error:nil];
                } else {
                    NSString *copyError = nil;
                    if (!wq_copy_entry(from, to, &copyError))
                        wq_log(@"backup recopy %@: %@", relative, copyError ?: @"failed");
                }
                [handled addObject:relative];
            }
        }
    }
}

static BOOL WQMSyncFile(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    // The manifest is small: flush it past the drive's cache too.
    BOOL ok = fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0;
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

@implementation WQMBackupService {
    WQMBackupPhase _reportedPhase;
    double _reportedFraction;
    CFAbsoluteTime _reportedTime;
    BOOL _cancelled;
    NSProgress *_cancelProgress;
}

- (BOOL)isCancelled
{
    @synchronized (self) { return _cancelled; }
}

- (void)cancel
{
    NSProgress *progress = nil;
    @synchronized (self) {
        _cancelled = YES;
        progress = _cancelProgress;
    }
    [progress cancel];
}

/// At most every 0.1 s or 0.5 % within a phase (a new phase and the end always go through):
/// the encryption reports every block from several threads, which would flood the main queue.
- (void)reportPhase:(WQMBackupPhase)phase fraction:(double)fraction
{
    void (^handler)(WQMBackupPhase, double) = self.phaseHandler;
    if (!handler) return;
    fraction = MAX(0, MIN(1, fraction));
    @synchronized (self) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        BOOL samePhase = _reportedPhase == phase && _reportedTime > 0;
        if (samePhase && fraction < 1 && fraction - _reportedFraction < 0.005 && now - _reportedTime < 0.1) return;
        _reportedPhase = phase;
        _reportedFraction = fraction;
        _reportedTime = now;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ handler(phase, fraction); });
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _origin = WQMBackupOriginLocal;
#if WQM_PERF_ENABLED && WQM_S0
        // Test builds encrypt ordinary backups so S4 can be checked on a device.
        _encrypt = YES;
#endif
    }
    return self;
}

/// Turns the finished staging tree into an encrypted container in the library and
/// removes the plaintext. Returns the record, or nil with `failure` set.
- (WQMBackupRecord *)encryptStaging:(NSString *)staging app:(WQMAppModel *)app
                                load:(WQMLoadController *)load report:(void (^)(NSString *))report
                             failure:(NSString **)failure
{
    NSString *validation = nil;
    WQMBackupRecord *plain = [WQMBackupRecord recordAtPath:staging error:&validation];
    NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:[staging stringByAppendingPathComponent:kWQMBackupManifestName]];
    if (!plain || ![manifest isKindOfClass:NSDictionary.class]) {
        *failure = validation ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败");
        return nil;
    }
    // Ciphertext takes real space, unlike the clone (§6.7 step 4).
    unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(staging);
    if (freeBytes < plain.totalBytes + WQM_MIN_FREE_SPACE) {
        *failure = [NSString stringWithFormat:WQML(@"BACKUP_ERROR_ENCRYPT_SPACE", @"可用空间不足以加密：需要 %@，当前 %@。"),
                    WQMFormatBytes(plain.totalBytes + WQM_MIN_FREE_SPACE), WQMFormatBytes(freeBytes)];
        return nil;
    }
    NSError *keyError = nil;
    NSMutableData *deviceKey = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&keyError];
    if (!deviceKey) {
        *failure = keyError.code == WQMKeyStoreErrorUnavailable
            ? WQML(@"KEY_ERROR_LOCKED", @"手机已锁定，暂时无法使用加密密钥，请解锁后再试。")
            : keyError.code == WQMKeyStoreErrorLost
            ? WQML(@"BACKUP_ERROR_KEY_LOST", @"这台手机的加密密钥已丢失，无法创建加密备份。")
            : [NSString stringWithFormat:WQML(@"BACKUP_ERROR_KEY_FAILED", @"无法取得加密密钥：%@"),
               keyError.localizedDescription ?: @""];
        return nil;
    }
    report(WQML(@"BACKUP_PROGRESS_ENCRYPT", @"正在加密备份…"));
    NSError *writeError = nil;
    WQMEncryptedBackupStats *stats = [WQMEncryptedBackupStats new];
    __block unsigned long long done = 0;
    __block double reported = -1;
    [self reportPhase:WQMBackupPhaseEncrypt fraction:0];
    NSString *path = [WQMEncryptedBackup writeFromDirectory:staging parts:plain.parts summary:manifest
                                                  deviceKey:deviceKey keyVersion:WQMKeyStore.keyVersion
                                                    library:WQMBackupStore.backupRoot
                                                    staging:WQMBackupStorage.stagingPath
                                                      stats:stats
                                                   progress:^BOOL(int64_t bytes) {
        if (self.isCancelled) return NO;
        [load consumeBytes:(unsigned long long)bytes];
        if (self.isCancelled) return NO;
        // Encryption reports every plaintext byte once, then the read-back does again.
        @synchronized (stats) {
            done += (unsigned long long)bytes;
            unsigned long long total = MAX(plain.totalBytes, 1ULL);
            double now = (double)done / total;
            if (now - reported >= 0.01) {
                reported = now;
                if (now <= 1) [self reportPhase:WQMBackupPhaseEncrypt fraction:now];
                else [self reportPhase:WQMBackupPhaseVerify fraction:MIN(now - 1, 1.0)];
            }
        }
        return !self.isCancelled;
    } error:&writeError];
    [deviceKey resetBytesInRange:NSMakeRange(0, deviceKey.length)];
    // Where the encryption time went, for tuning (timing builds only).
    NSString *timing = [NSString stringWithFormat:
        @"backup.encrypt %@: %lu files, %llu bytes, width %lu; wall %.2fs = walk %.2fs + files %.2fs + metadata %.2fs + verify %.2fs; "
        @"summed per file: open %.2fs, create %.2fs, encrypt+write %.2fs, pacing %.2fs",
        app.bundleIdentifier, (unsigned long)stats.files, stats.bytes, (unsigned long)stats.width, stats.wallSeconds,
        stats.walkSeconds, stats.encryptWallSeconds, stats.metadataSeconds, stats.verifySeconds, stats.openSeconds, stats.createSeconds,
        stats.encryptSeconds, stats.progressSeconds];
    wq_log(@"%@", timing);
#if defined(WQM_PERF) && WQM_PERF
    WQMPerfNote(@"%@", timing);
#endif
    if (!path) {
        *failure = [NSString stringWithFormat:WQML(@"BACKUP_ERROR_ENCRYPT", @"加密失败：%@"),
                    writeError.localizedDescription ?: @""];
        return nil;
    }
    // The plaintext staging copy goes once the container is registered (-backupApp:…): removing
    // many files takes a while, and an interruption then must not leave it unregistered.
    plain.path = path;
    plain.encrypted = YES;
    plain.manifestFingerprint = [WQMBackupStore encryptedFingerprintAtPath:path];
    return plain;
}

#pragma mark Encrypting a backup that exists

static NSError *WQMEncryptExistingError(NSString *message)
{
    return [NSError errorWithDomain:@"WQMBackupService" code:20 userInfo:@{NSLocalizedDescriptionKey: message}];
}

+ (void)encryptExistingBackup:(WQMBackupRecord *)backup
                     progress:(void (^)(double))progress
                   completion:(void (^)(WQMBackupRecord *, NSError *))completion
{
    // Reported at most every 0.1 s or 0.5 %: the writer calls back for every block from several
    // threads, and a report per block floods the main queue (the sheet froze on a phone).
    NSObject *reportLock = [NSObject new];
    __block double lastFraction = -1;
    __block CFAbsoluteTime lastTime = 0;
    void (^report)(double) = ^(double fraction) {
        if (!progress) return;
        fraction = MAX(0, MIN(1, fraction));
        @synchronized (reportLock) {
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (fraction < 1 && fraction - lastFraction < 0.005 && now - lastTime < 0.1) return;
            lastFraction = fraction;
            lastTime = now;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ progress(fraction); });
    };
    void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *record, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(record, error); });
    };
    WQMLoadController *load = [WQMLoadController controllerForCurrentPreferences];
    dispatch_async(dispatch_get_global_queue(load.plan.qos, 0), ^{
        if (backup.encrypted) {
            finish(nil, WQMEncryptExistingError(WQML(@"ENCRYPT_EXISTING_ALREADY", @"这份备份已经加密。")));
            return;
        }
        NSString *root = [WQMBackupStore backupRoot].stringByStandardizingPath;
        NSString *path = backup.path.stringByStandardizingPath;
        NSString *relative = [path hasPrefix:[root stringByAppendingString:@"/"]] ? [path substringFromIndex:root.length + 1] : @"";
        if (relative.pathComponents.count != 2 || [relative hasPrefix:@"_"] || [relative.lastPathComponent hasPrefix:@"."]) {
            finish(nil, WQMEncryptExistingError(WQML(@"RESTORE_ERROR_BACKUP_OUTSIDE_ROOT", @"备份不在 {APP} 的备份目录内")));
            return;
        }
        for (NSString *pending in [WQMRestoreService pendingRecoveryBackupPaths]) {
            if ([pending.stringByStandardizingPath isEqualToString:path]) {
                finish(nil, WQMEncryptExistingError(WQML(@"ENCRYPT_EXISTING_PENDING", @"上次中断的恢复还要用这份备份，修复之后再加密。")));
                return;
            }
        }
        NSString *loadError = nil;
        WQMBackupRecord *fresh = [WQMBackupRecord recordAtPath:path error:&loadError];
        if (!fresh || ![fresh.manifestFingerprint isEqualToString:backup.manifestFingerprint]) {
            finish(nil, WQMEncryptExistingError(loadError ?: WQML(@"RESTORE_ERROR_BACKUP_CHANGED", @"备份清单已变化或无效")));
            return;
        }
        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        unsigned long long total = MAX(fresh.totalBytes, 1ULL);
        unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(path);
        if (freeBytes < fresh.totalBytes + WQM_MIN_FREE_SPACE) {
            finish(nil, WQMEncryptExistingError([NSString stringWithFormat:
                WQML(@"BACKUP_ERROR_ENCRYPT_SPACE", @"可用空间不足以加密：需要 %@，当前 %@。"),
                WQMFormatBytes(fresh.totalBytes + WQM_MIN_FREE_SPACE), WQMFormatBytes(freeBytes)]));
            return;
        }
        NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:kWQMBackupManifestName]];
        NSError *keyError = nil;
        NSMutableData *deviceKey = [manifest isKindOfClass:NSDictionary.class]
            ? [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&keyError] : nil;
        if (!deviceKey) {
            finish(nil, WQMEncryptExistingError(keyError ? [WQMEncryptedBackupReader messageForError:keyError]
                                                         : WQML(@"RESTORE_ERROR_BACKUP_CHANGED", @"备份清单已变化或无效")));
            return;
        }
        // Where it came from stays: a safety backup stays one, one not registered here is
        // treated as imported rather than becoming "made here" by being encrypted.
        WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:path];
        WQMBackupOrigin origin = fresh.origin == WQMBackupOriginUnverified ? WQMBackupOriginImported : fresh.origin;
        NSString *safetyFor = origin == WQMBackupOriginSafety ? entry.safetyFor : nil;

        // The content is checked against the manifest while it is encrypted: both read the same
        // files, the second read mostly from memory, so the check costs little time on top.
        // Damaged content stops the encryption and nothing encrypted is kept (the hashes would
        // seal the damage in); the plaintext goes only once both passed.
        NSObject *progressLock = [NSObject new];
        __block unsigned long long checkedBytes = 0, sealed = 0;
        __block atomic_bool damaged = false;
        __block CFAbsoluteTime checked = 0;
        void (^overall)(void) = ^{
            // The check is about a third of the work, the encryption with its read-back the rest.
            report(0.95 * (0.3 * MIN(1.0, (double)checkedBytes / total) + 0.7 * MIN(1.0, (double)sealed / (2.0 * total))));
        };
        dispatch_group_t checking = dispatch_group_create();
        dispatch_group_async(checking, dispatch_get_global_queue(load.plan.qos, 0), ^{
            for (NSString *part in fresh.parts) {
                if (atomic_load(&damaged)) break;
                BOOL exists = NO;
                NSString *failure = nil;
                NSString *hash = WQAppsSupportTreeContentSignaturePaced([path stringByAppendingPathComponent:part], &exists,
                    ^(unsigned long long bytes) {
                        [load consumeBytes:bytes];
                        @synchronized (progressLock) {
                            checkedBytes += bytes;
                            overall();
                        }
                    }, &failure);
                if (!hash || !exists || ![hash isEqualToString:fresh.partHashes[part]]) {
                    atomic_store(&damaged, true);
                    break;
                }
            }
            checked = CFAbsoluteTimeGetCurrent();
        });
        NSError *writeError = nil;
        WQMEncryptedBackupStats *stats = [WQMEncryptedBackupStats new];
        NSString *container = [WQMEncryptedBackup writeFromDirectory:path parts:fresh.parts summary:manifest
                                                           deviceKey:deviceKey keyVersion:WQMKeyStore.keyVersion
                                                             library:WQMBackupStore.backupRoot
                                                             staging:WQMBackupStorage.stagingPath stats:stats
                                                            progress:^BOOL(int64_t bytes) {
            [load consumeBytes:(unsigned long long)bytes];
            @synchronized (progressLock) {
                sealed += (unsigned long long)bytes;   // written, then read back
                overall();
            }
            return !atomic_load(&damaged);
        } error:&writeError];
        [deviceKey resetBytesInRange:NSMakeRange(0, deviceKey.length)];
        dispatch_group_wait(checking, DISPATCH_TIME_FOREVER);
        if (atomic_load(&damaged)) {
            // Not registered: it goes as any backup does, never half deleted in the library.
            if (container) [WQMBackupStore removeBackupAtPath:container error:NULL];
            finish(nil, WQMEncryptExistingError(WQML(@"ENCRYPT_EXISTING_DAMAGED", @"备份内容与清单不一致，没有加密。")));
            return;
        }
        if (!container) {
            finish(nil, WQMEncryptExistingError([NSString stringWithFormat:WQML(@"BACKUP_ERROR_ENCRYPT", @"加密失败：%@"),
                                                 [WQMEncryptedBackupReader messageForError:writeError]]));
            return;
        }
        WQMBackupRecord *encrypted = [WQMBackupRecord recordAtPath:path error:nil] ?: fresh;
        encrypted.path = container;
        encrypted.encrypted = YES;
        encrypted.manifestFingerprint = [WQMBackupStore encryptedFingerprintAtPath:container];
        [WQMBackupStore registerBackup:encrypted origin:origin safetyFor:safetyFor];
        // Read back and checked by the write: record it like a check.
        [WQMBackupStore recordContentVerifiedForPath:container error:NULL];
        // The plaintext goes only now: first out of the library in one rename (into staging,
        // which launch housekeeping empties), so it is either listed and registered or gone.
        NSString *discarded = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:
                               [kWQMBackupStagingPrefix stringByAppendingString:NSUUID.UUID.UUIDString]];
        if (rename(path.fileSystemRepresentation, discarded.fileSystemRepresentation) != 0) {
            wq_log(@"backup %@: encrypted, but the plaintext %@ could not be removed (errno %d)", fresh.bundleIdentifier, relative, errno);
            [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
            report(1);
            finish(encrypted, WQMEncryptExistingError(WQML(@"ENCRYPT_EXISTING_PLAIN_LEFT",
                                                           @"已生成加密的备份，但原来未加密的备份没能删除，请在列表里手动删除。")));
            return;
        }
        (void)WQMSyncDirectory(path.stringByDeletingLastPathComponent);
        [WQMBackupRegistry removeEntryForPath:path];
        CFAbsoluteTime encryptedAt = CFAbsoluteTimeGetCurrent();
        [NSFileManager.defaultManager removeItemAtPath:discarded error:nil];
        // Where the time went, for tuning: the check, the encryption (with its read-back), the clean-up.
        NSString *timing = [NSString stringWithFormat:
            @"backup.encryptExisting %@: %llu bytes, %lu files; check (alongside) %.2fs, encrypt %.2fs (verify %.2fs, pacing %.2fs), delete %.2fs; profile %ld",
            fresh.bundleIdentifier, fresh.totalBytes, (unsigned long)stats.files, checked - started, stats.wallSeconds, stats.verifySeconds,
            stats.progressSeconds, CFAbsoluteTimeGetCurrent() - encryptedAt, (long)load.plan.profile];
        wq_log(@"%@", timing);
#if defined(WQM_PERF) && WQM_PERF
        WQMPerfNote(@"%@", timing);
#endif
        wq_log(@"backup %@: encrypted the existing %@ into %@", fresh.bundleIdentifier, relative, container.lastPathComponent);
        [NSNotificationCenter.defaultCenter postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        report(1);
        finish(encrypted, nil);
    });
}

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
    NSProgress *cancelProgress = [NSProgress discreteProgressWithTotalUnitCount:1];
    @synchronized (self) {
        _cancelProgress = cancelProgress;
        if (_cancelled) [cancelProgress cancel];
    }
    __weak typeof(self) weakSelf = self;
    load.shouldStop = ^BOOL {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        return strongSelf ? strongSelf.isCancelled : YES;
    };
    dispatch_async(dispatch_get_global_queue(load.plan.qos, 0), ^{
        __block WQMOperationRecord *operation = nil;
        // Entries that kept changing while they were copied; filled in per part below.
        NSMutableArray<NSString *> *changedDuringBackup = [NSMutableArray new];
        __block NSString *lastStatus = WQML(@"PREPARING", @"准备中…");
        void (^report)(NSString *) = ^(NSString *status) {
            if (status.length) lastStatus = status;
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
        };
        load.thermalPauseHandler = ^(BOOL paused) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            NSString *status = paused
                ? WQML(@"THERMAL_PAUSED_STATUS", @"设备温度较高，已暂停等待降温…")
                : (lastStatus ?: WQML(@"PREPARING", @"准备中…"));
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(status); });
            void (^handler)(BOOL) = strongSelf.thermalPauseHandler;
            if (handler) dispatch_async(dispatch_get_main_queue(), ^{ handler(paused); });
        };
        // Borrowed for the whole backup and given back in finish, which every
        // exit goes through, so no other work can release it mid-copy.
        __block NSString *borrowedPath = nil;
        void (^finish)(WQMBackupRecord *, NSError *) = ^(WQMBackupRecord *backup, NSError *error) {
            if (borrowedPath) { wq_grant_release(borrowedPath); borrowedPath = nil; }
            if (operation) {
                BOOL userCancelled = !backup && [error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSUserCancelledError;
                operation.status = backup ? WQMOperationStatusSuccess
                    : (userCancelled ? WQMOperationStatusCancelled : WQMOperationStatusFailure);
                operation.finishedAt = NSDate.date;
                operation.backupPath = backup.path ?: operation.backupPath;
                operation.bytes = backup.totalBytes;
                operation.errorMessage = userCancelled ? @"" : (error.localizedDescription ?: @"");
                if (userCancelled) {
                    operation.message = WQML(@"BACKUP_CANCELLED_MESSAGE", @"备份已取消");
                } else if (backup && changedDuringBackup.count) {
                    operation.message = [NSString stringWithFormat:
                        WQML(@"BACKUP_CHANGED_DURING", @"%lu 个文件在备份期间一直在变化，备份里保存的是最后一次读到的版本。"),
                        (unsigned long)changedDuringBackup.count];
                }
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
        if (!WQAppsSupportBundleIDValid(app.bundleIdentifier)) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:2
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_NO_ACCESS",
                                                            @"当前 App 缺少有效访问或容器身份")}]);
            return;
        }
        if (!wq_grant_acquire(app.containerPath)) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:5
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_GRANT_FAILED",
                                                            @"无法取得 App 容器访问权限")}]);
            return;
        }
        borrowedPath = app.containerPath;

        struct stat containerStat = {0};
        if (!WQMBackupStat(app.containerPath, &containerStat) || !S_ISDIR(containerStat.st_mode) ||
            (app.identityKnown && (containerStat.st_dev != app.containerDevice ||
                                   containerStat.st_ino != app.containerInode))) {
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:3
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                       WQML(@"BACKUP_ERROR_CONTAINER_CHANGED",
                                                            @"App 容器在扫描后发生变化，请刷新后重试")}]);
            return;
        }
        if (!app.identityKnown) {
            app.containerDevice = containerStat.st_dev;
            app.containerInode = containerStat.st_ino;
            app.identityKnown = YES;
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
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [[WQMBackupStore backupRoot]
                          stringByAppendingPathComponent:app.bundleIdentifier];
        NSError *fileError = nil;
        // The app's folder in the library is made only when a plaintext backup is
        // published into it; an encrypted one goes to _encrypted.
        [WQMBackupStorage prepareDirectories];
        if (![fm createDirectoryAtPath:WQMBackupStore.backupRoot withIntermediateDirectories:YES attributes:nil error:&fileError]) {
            finish(nil, fileError);
            return;
        }
        unsigned long long freeBytes = WQMAppsSupportVolumeAvailableBytes(WQMBackupStore.backupRoot);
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
        // Copied outside the library, which the Files app may show, and moved in
        // by one rename once complete.
        [WQMBackupStorage prepareDirectories];
        NSString *staging = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:
                             [kWQMBackupStagingPrefix stringByAppendingString:NSUUID.UUID.UUIDString]];
        if (![fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:&fileError]) {
            finish(nil, fileError);
            return;
        }

        NSMutableArray<NSString *> *parts = [NSMutableArray new];
        NSMutableDictionary<NSString *, NSString *> *hashes = [NSMutableDictionary new];
        NSMutableSet<NSString *> *missingParts = [NSMutableSet new];
        NSMutableArray<NSString *> *excludedPaths = [NSMutableArray new];
        unsigned long long totalBytes = 0;
        NSString *failure = nil;

        NSUInteger partIndex = 0, partCount = MAX(descriptor.relativePaths.count, (NSUInteger)1);
        for (NSString *part in descriptor.relativePaths) {
            if (self.isCancelled) break;
            @autoreleasepool {
                [self reportPhase:WQMBackupPhaseCopy fraction:(double)partIndex / partCount];
                [self reportPhase:WQMBackupPhaseCheck fraction:(double)partIndex / partCount];
                partIndex++;
                report([NSString stringWithFormat:WQML(@"BACKUP_PROGRESS_PART", @"正在备份 %@…"), part]);
                NSString *source = [app.containerPath stringByAppendingPathComponent:part];
                int sourceFD = WQMBackupOpenDirectory(source);
                if (sourceFD < 0 && errno != ENOENT) {
                    failure = WQML(@"BACKUP_SELECTION_UNAVAILABLE", @"所选目录含链接、已变化或不可访问，请刷新后重试。");
                    break;
                }
                if (sourceFD >= 0) close(sourceFD);
                struct stat sourceStat = {0};
                if (!WQMBackupStat(source, &sourceStat)) {
                    if (errno == ENOENT) { [missingParts addObject:part]; continue; }
                    failure = [NSString stringWithFormat:
                               WQML(@"BACKUP_ERROR_READ_PART", @"无法读取 %@"), part];
                    break;
                }
                if (!S_ISDIR(sourceStat.st_mode)) {
                    failure = [NSString stringWithFormat:
                               WQML(@"BACKUP_ERROR_PART_NOT_DIRECTORY", @"%@ 不是目录"), part];
                    break;
                }

                // Quick backups leave out Library/Caches, as Apple's own backups do:
                // the system and the app change and purge it all the time.
                NSSet<NSString *> *excludedTop = (descriptor.scope == WQMBackupScopeQuick && [part isEqualToString:@"Library"])
                    ? [NSSet setWithObject:@"Caches"] : [NSSet set];
                for (NSString *name in excludedTop) [excludedPaths addObject:[part stringByAppendingPathComponent:name]];

                NSString *destination = [staging stringByAppendingPathComponent:part];
                if (!wq_copy_contents_cancellable_excluding(source, destination, excludedTop,
                                                            ^{ [load consumeEntry]; },
                                                            ^BOOL { return self.isCancelled; },
                                                            &failure)) {
                    if (self.isCancelled) break;
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_COPY_PART", @"复制 %@ 失败"), part];
                    break;
                }
                if (self.isCancelled) break;

                // Entry by entry, as backup tools do: what changed after it was
                // copied is read again; what keeps changing is noted in the
                // manifest instead of failing the whole backup.
                NSArray<NSString *> *unsettled = WQMBackupSettleCopy(source, destination, excludedTop, &failure);
                [self reportPhase:WQMBackupPhaseCopy fraction:(double)partIndex / partCount];
                if (!unsettled) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_VERIFY_PART", @"无法验证 %@"), part];
                    break;
                }
                for (NSString *relative in unsettled) {
                    [changedDuringBackup addObject:[part stringByAppendingPathComponent:relative]];
                    wq_log(@"backup %@: %@/%@ kept changing; the backup keeps the last version read",
                           app.bundleIdentifier, part, relative);
                }

                BOOL destinationExists = NO;
                unsigned long long destinationBytes = 0;
                if (!WQAppsSupportTreeDigests(destination, &destinationExists, NULL, NULL, &destinationBytes, &failure) ||
                    !destinationExists) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_VERIFY_PART", @"无法验证 %@"), part];
                    break;
                }
                totalBytes += destinationBytes;

                BOOL stagedExists = NO;
                report([NSString stringWithFormat:
                        WQML(@"BACKUP_PROGRESS_VERIFY_PART", @"正在校验 %@…"), part]);
                NSString *contentHash = WQAppsSupportTreeContentSignatureCancellable(
                    destination, &stagedExists,
                    ^(unsigned long long bytes) { [load consumeBytes:bytes]; },
                    cancelProgress, &failure);
                if (self.isCancelled) break;
                if (!contentHash || !stagedExists) {
                    failure = failure ?: [NSString stringWithFormat:
                                          WQML(@"BACKUP_ERROR_HASH_PART", @"无法校验 %@"), part];
                    break;
                }
                hashes[part] = contentHash;
                [parts addObject:part];
                [self reportPhase:WQMBackupPhaseCheck fraction:(double)partIndex / partCount];
            }
        }

        // A part that did not exist must not have appeared meanwhile: the backup
        // would say the app had no such folder when it now has one.
        if (!failure) {
            for (NSString *part in missingParts) {
                NSString *source = [app.containerPath stringByAppendingPathComponent:part];
                struct stat absent;
                if (lstat(source.fileSystemRepresentation, &absent) != 0 && errno == ENOENT) continue;
                failure = WQML(@"BACKUP_ERROR_SOURCE_CHANGED", @"App 数据在备份过程中发生变化，未生成完整备份");
                break;
            }
        }

        NSString *systemVersion = NSProcessInfo.processInfo.operatingSystemVersionString ?: @"unknown";
        NSMutableDictionary *manifest = [@{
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
        } mutableCopy];
        if (excludedPaths.count) manifest[@"ExcludedPaths"] = excludedPaths;
        if (self.safetyFor.length) manifest[@"SafetyFor"] = self.safetyFor;
        if (changedDuringBackup.count) {
            manifest[@"ChangedDuringBackupCount"] = @(changedDuringBackup.count);
            manifest[@"ChangedDuringBackup"] = changedDuringBackup.count > 200
                ? [changedDuringBackup subarrayWithRange:NSMakeRange(0, 200)] : changedDuringBackup;
        }
        NSString *manifestPath = [staging stringByAppendingPathComponent:kWQMBackupManifestName];
        if (!failure && ![manifest writeToFile:manifestPath atomically:YES]) {
            failure = WQML(@"BACKUP_ERROR_WRITE_MANIFEST", @"无法写入备份清单");
        }
        if (!failure && (!WQMSyncFile(manifestPath) || !WQMSyncDirectory(staging))) {
            failure = WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
        }

        WQMBackupRecord *record = nil;
        NSString *finalPath = nil;
        BOOL encrypt = self.encrypt && self.origin != WQMBackupOriginSafety && !self.destinationPath.length;
        [self reportPhase:WQMBackupPhaseCopy fraction:1];
        [self reportPhase:WQMBackupPhaseCheck fraction:1];
        if (!failure && !self.isCancelled && encrypt) {
            // Encrypted: the plaintext copy never enters the library (§6.7 step 3).
            record = [self encryptStaging:staging app:app load:load report:report failure:&failure];
            if (record) finalPath = record.path;
        } else if (self.isCancelled) {
            // Cancelled before publishing: staging will be cleaned below.
        } else if (!failure && self.destinationPath.length) {
            // A given place (a restore's safety backup): exactly there, never next to something.
            root = self.destinationPath.stringByDeletingLastPathComponent;
            finalPath = self.destinationPath;
            if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fileError]) {
                failure = fileError.localizedDescription ?: WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
                finalPath = nil;
            } else if (rename(staging.fileSystemRepresentation, finalPath.fileSystemRepresentation) != 0) {
                failure = [NSString stringWithFormat:WQML(@"BACKUP_ERROR_PUBLISH", @"无法发布备份（errno %d）"), errno];
                finalPath = nil;   // something else was there: not ours to remove
            } else {
                (void)WQMSyncDirectory(root);
                NSString *validationError = nil;
                record = [WQMBackupRecord recordAtPath:finalPath error:&validationError];
                if (!record) failure = validationError ?: WQML(@"BACKUP_ERROR_VALIDATION", @"备份校验失败");
            }
        } else if (!failure) {
            if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&fileError]) {
                failure = fileError.localizedDescription ?: WQML(@"BACKUP_ERROR_SYNC", @"无法将备份写入磁盘");
            }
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

        if (self.isCancelled) {
            if ([fm fileExistsAtPath:staging]) [fm removeItemAtPath:staging error:nil];
            if (finalPath && [fm fileExistsAtPath:finalPath]) {
                [fm removeItemAtPath:finalPath error:nil];
                (void)WQMSyncDirectory(root);
            }
            wq_log(@"backup %@: CANCELLED", app.bundleIdentifier);
            finish(nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError
                                        userInfo:@{NSLocalizedDescriptionKey: WQML(@"BACKUP_CANCELLED_MESSAGE", @"备份已取消")}]);
            return;
        }
        if (failure) {
            if ([fm fileExistsAtPath:staging]) [fm removeItemAtPath:staging error:nil];
            if (finalPath && [fm fileExistsAtPath:finalPath]) {
                [fm removeItemAtPath:finalPath error:nil];
                (void)WQMSyncDirectory(root);
            }
            wq_log(@"backup %@: FAILED (%@)", app.bundleIdentifier, failure);
            finish(nil, [NSError errorWithDomain:@"WQMBackupService" code:10
                                        userInfo:@{NSLocalizedDescriptionKey: WQMBackupFailureMessage(failure)}]);
            return;
        }

        [WQMBackupStore registerBackup:record origin:self.origin safetyFor:self.safetyFor];
        if (encrypt && [fm fileExistsAtPath:staging]) [fm removeItemAtPath:staging error:nil];
        wq_log(@"backup %@: OK (%@%@)", app.bundleIdentifier, encrypt ? @"encrypted " : @"", finalPath);
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMBackupStoreDidChangeNotification object:nil];
        finish(record, nil);
    });
}

@end
