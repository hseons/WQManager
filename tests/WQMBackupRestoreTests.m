#import <Foundation/Foundation.h>
#import "WQMBackupService.h"
#import "WQMBackupArchiveService.h"
#import "WQMMigrationTransfer.h"
#import "WQMProjectLinks.h"
#import "WQMWiFiShareSession.h"
#import "WQMRestoreService.h"
#import "WQMBackupStore.h"
#import "WQMStorageService.h"
#import "WQMOperationStore.h"
#import "WQMAppModel.h"
#import "WQMPreferences.h"
#import "WQAccess.h"
#import "WQMBackupRegistry.h"
#import "WQMBackupStorage.h"
#import "WQMEncryptedBackup.h"
#import "WQMKeyStore.h"
#import "WQMEncryptedBackupReader.h"
#import "WQMKeyChange.h"
#import "WQMRecoveryPassword.h"
#import "WQMPasswordKey.h"
#import "WQMSealedPackage.h"
#import "WQMMigrationArchive.h"
#import "WQMHousekeeping.h"
#import "WQMEncryptedCatalog.h"
#import "WQMFileCopy.h"
#import "WQManager-Swift.h"
#import "legacy/WQAppsSupport_v0.1.0.h"
#import "legacy/WQAppsSupport_v0.4.0.h"
#import "legacy/WQAppsSupport_v0.6.2.h"
#include <dirent.h>
#import <stdarg.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;

/// The device key in memory, no Secure Enclave: this Mac's keychain is never touched.
@interface TestKeyBackend : NSObject <WQMKeyStoreBackend>
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSData *> *halves;
/// Set: the halves are also kept in this file, so the child processes of the kill tests
/// (the app relaunched) read the same key.
@property (nonatomic, copy) NSString *file;
@end
/// One read of this version's keychain half fails as on a locked phone; reads work again after.
static NSUInteger failKeychainReadOnce;
@implementation TestKeyBackend
- (instancetype)init { self = [super init]; _halves = [NSMutableDictionary new]; return self; }
- (instancetype)initWithFile:(NSString *)file
{
    self = [self init];
    _file = [file copy];
    NSDictionary *stored = [NSKeyedUnarchiver unarchivedObjectOfClasses:[NSSet setWithObjects:NSDictionary.class, NSNumber.class, NSData.class, nil]
                                                               fromData:[NSData dataWithContentsOfFile:file] ?: NSData.data error:NULL];
    if ([stored isKindOfClass:NSDictionary.class]) [_halves addEntriesFromDictionary:stored];
    return self;
}
- (void)persist { if (self.file) [[NSKeyedArchiver archivedDataWithRootObject:self.halves requiringSecureCoding:YES error:NULL] writeToFile:self.file atomically:YES]; }
- (NSData *)keychainHalfForVersion:(NSUInteger)version context:(id)context error:(NSError **)error
{
    if (failKeychainReadOnce && failKeychainReadOnce == version) {
        failKeychainReadOnce = 0;
        if (error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:-25308 userInfo:nil];
        return nil;
    }
    return self.halves[@(version)];
}
- (BOOL)storeKeychainHalf:(NSData *)blob version:(NSUInteger)version error:(NSError **)error { self.halves[@(version)] = blob; [self persist]; return YES; }
- (void)deleteKeychainHalfForVersion:(NSUInteger)version { [self.halves removeObjectForKey:@(version)]; [self persist]; }
- (NSArray<NSNumber *> *)keychainHalfVersions { return self.halves.allKeys; }
- (BOOL)enclaveAvailable { return NO; }
- (id)enclaveKeyForVersion:(NSUInteger)version context:(id)context { return nil; }
- (id)createEnclaveKeyForVersion:(NSUInteger)version userPresence:(BOOL)userPresence error:(NSError **)error { return nil; }
- (void)deleteEnclaveKeyForVersion:(NSUInteger)version {}
- (NSData *)enclaveEncrypt:(NSData *)plaintext key:(id)key error:(NSError **)error { return nil; }
- (NSData *)enclaveDecrypt:(NSData *)sealed key:(id)key error:(NSError **)error { return nil; }
@end

// The real backup/restore services run against a test-owned filesystem. These
// stubs replace only the privileged access bridge, including one copy failure.
static NSString *containerRoot;
static NSUInteger failTargetCopies;
// Set: the next backup copy loosens the mode of one copied file, so the copy no longer matches.
static BOOL loosenNextCopy;
// Set: once the next backup copy is done, this source file is removed, as another process might.
static NSString *removeAfterCopy;
// Set: this source file changes again every time it is copied, as a file another process keeps writing.
static NSString *keepChanging;
static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }
static BOOL Wait(BOOL (^condition)(void)) { NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15]; while (!condition() && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; return condition(); }
BOOL wq_grant(NSString *path) { return YES; }
// Backups and restores borrow the container's grant for their whole length and
// must give every borrow back, however they end.
static NSInteger gOutstandingBorrows;
BOOL wq_grant_acquire(NSString *path) { @synchronized ([NSNull null]) { gOutstandingBorrows++; } return YES; }
void wq_grant_release(NSString *path) { @synchronized ([NSNull null]) { gOutstandingBorrows--; } }
BOOL wq_stat(NSString *path, struct stat *st) { return lstat(path.fileSystemRepresentation, st) == 0; }
NSString *wq_container_label(NSString *path) {
    // Legacy-0.1.0 and the like: the apps of the backups made before 0.7.
    if ([path.lastPathComponent hasPrefix:@"Legacy-"]) {
        return [@"com.fixture.legacy" stringByAppendingString:[[path.lastPathComponent substringFromIndex:7] stringByReplacingOccurrencesOfString:@"." withString:@""]];
    }
    return [path.lastPathComponent isEqual:@"SealedContainer"] ? @"com.fixture.sealed" : @"com.fixture.restore";
}
static WQAppRunState gRunState = WQAppRunStateNotRunning;
static WQAppRunState stateAfterCopyFailure = WQAppRunStateNotRunning;
int wq_process_id_for_bundle(NSString *bundleID) { return gRunState == WQAppRunStateRunning ? 4242 : 0; }
WQAppRunState wq_app_run_state(NSString *bundleID) { return gRunState; }
void wq_log(NSString *format, ...) { }
// Appends a byte to the keep-changing file, so the copy just made is already out of date.
static void TouchKeepChanging(NSString *copiedFrom) {
    if (!keepChanging || ![copiedFrom isEqualToString:keepChanging] && ![keepChanging hasPrefix:[copiedFrom stringByAppendingString:@"/"]]) return;
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:keepChanging];
    [handle seekToEndOfFile]; [handle writeData:[@"+" dataUsingEncoding:NSUTF8StringEncoding]]; [handle closeFile];
}
/// Set: copies are installed through -fileSystemRepresentation, as they were before
/// WQMExactPath: a name with composed characters is then stored decomposed.
static BOOL rewriteCopiedNames;
/// As the app's copies are made (wq_copy_contents_impl, wq_copy_entry): aside first, then
/// renamed into place under exactly the name asked for; never over something there.
static BOOL InstallCopy(NSString *source, NSString *destination, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *aside = [destination.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".aside-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (![fm copyItemAtPath:source toPath:aside error:error]) return NO;
    const char *place = rewriteCopiedNames ? destination.fileSystemRepresentation : WQMExactPath(destination);
    if (renamex_np(aside.fileSystemRepresentation, place, RENAME_EXCL) == 0) return YES;
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{NSLocalizedDescriptionKey: @(strerror(errno))}];
    [fm removeItemAtPath:aside error:nil];
    return NO;
}
BOOL wq_copy_contents_paced_excluding(NSString *source, NSString *destination, NSSet<NSString *> *excluded, void (^consume)(void), NSString **reason) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error;
    if (![fm createDirectoryAtPath:destination withIntermediateDirectories:YES attributes:nil error:&error]) { if (reason) *reason = error.localizedDescription; return NO; }
    NSArray *children = [fm contentsOfDirectoryAtPath:source error:&error];
    if (!children) { if (reason) *reason = error.localizedDescription; return NO; }
    for (NSString *child in children) {
        if ([excluded containsObject:child]) continue;
        if (!InstallCopy([source stringByAppendingPathComponent:child], [destination stringByAppendingPathComponent:child], &error)) { if (reason) *reason = error.localizedDescription; return NO; }
        if (consume) consume();
        if (loosenNextCopy) {
            NSString *copied = [destination stringByAppendingPathComponent:child];
            BOOL directory = NO;
            if ([fm fileExistsAtPath:copied isDirectory:&directory] && directory) {
                for (NSString *leaf in [fm subpathsOfDirectoryAtPath:copied error:nil]) {
                    NSString *file = [copied stringByAppendingPathComponent:leaf];
                    if ([fm fileExistsAtPath:file isDirectory:&directory] && !directory) {
                        chmod(file.fileSystemRepresentation, 0666); loosenNextCopy = NO; break;
                    }
                }
            }
        }
        TouchKeepChanging([source stringByAppendingPathComponent:child]);
        if (removeAfterCopy && child == children.lastObject) {
            [fm removeItemAtPath:removeAfterCopy error:nil];
            removeAfterCopy = nil;
        }
        if (failTargetCopies && [destination hasPrefix:[containerRoot stringByAppendingString:@"/"]]) {
            gRunState = stateAfterCopyFailure;
            failTargetCopies -= 1; if (reason) *reason = @"injected apply failure"; return NO;
        }
    }
    return YES;
}
BOOL wq_copy_contents_cancellable_excluding(NSString *source, NSString *destination, NSSet<NSString *> *excluded, void (^consume)(void), BOOL (^isCancelled)(void), NSString **reason) {
    if (isCancelled && isCancelled()) { if (reason) *reason = @"Cancelled"; return NO; }
    return wq_copy_contents_paced_excluding(source, destination, excluded, consume, reason);
}
BOOL wq_copy_contents_paced(NSString *source, NSString *destination, void (^consume)(void), NSString **reason) {
    return wq_copy_contents_paced_excluding(source, destination, nil, consume, reason);
}
BOOL wq_copy_entry(NSString *source, NSString *destination, NSString **reason) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *error;
    [fm removeItemAtPath:destination error:nil];
    if (!InstallCopy(source, destination, &error)) { if (reason) *reason = error.localizedDescription; return NO; }
    TouchKeepChanging(source);
    return YES;
}
BOOL wq_purge_contents(NSString *path, unsigned long long *freed) {
    NSFileManager *fm = NSFileManager.defaultManager;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return errno == ENOENT;
    if (!S_ISDIR(st.st_mode)) return NO;
    for (NSString *child in [fm contentsOfDirectoryAtPath:path error:nil]) if (![fm removeItemAtPath:[path stringByAppendingPathComponent:child] error:nil]) return NO;
    return YES;
}
static void Write(NSString *path, NSString *text) { [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil]; [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
static NSString *Read(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; }
static WQMBackupRecord *TestMigration(WQMBackupRecord *backup)
{
    if (!backup) return nil;
    __block NSURL *file = nil;
    __block NSString *digest = nil;
    __block NSData *transferKey = nil;
    __block NSError *error = nil;
    __block BOOL finished = NO;
    // Sealed with a one-time transfer key (§8.3): a plain backup is encrypted for the trip.
    [[WQMBackupArchiveService new] prepareSealedMigrationForBackup:backup deviceKey:nil
        completion:^(NSURL *url, NSString *checksum, NSData *key, NSError *failure) {
            file = url; digest = checksum; transferKey = key; error = failure; finished = YES;
        }];
    Check(Wait(^BOOL{ return finished; }) && file && digest.length == 64 && transferKey.length == 32,
          error.localizedDescription ?: @"pack verified backup");
    if (!file) return nil;
    NSData *packed = [NSData dataWithContentsOfURL:file];
    NSString *value = Read([backup.path stringByAppendingPathComponent:@"Library/Preferences/value.txt"]);
    Check(packed && [packed rangeOfData:[@"manifest.plist" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, packed.length)].location == NSNotFound &&
          (!value.length || [packed rangeOfData:[value dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, packed.length)].location == NSNotFound),
          @"what goes over the network is sealed: no manifest, no file content in the clear");
    WQMWiFiShareSession *sender = [[WQMWiFiShareSession alloc] initWithFile:file];
    __block NSURL *link = nil;
    __block NSString *message = nil;
    [sender startWithUpdate:^(NSURL *url, NSString *why) { link = url; message = why; }];
    Check(Wait(^BOOL{ return link || message; }) && link, message ?: @"start migration listener");
    WQMMigrationCode *valid = [WQMMigrationCode parse:[WQMMigrationCode codeWithDownloadURL:link digest:digest transferKey:transferKey] ?: @""];
    Check(valid != nil && [valid.transferKey isEqual:transferKey], @"parse the actual session URL and the transfer key in a transfer code");
    NSURL *external = [NSURL URLWithString:@"http://203.0.113.10:8080/bd09820c-cf18-4996-91c1-b464ccb7ac3a"];
    Check([WQMMigrationCode codeWithDownloadURL:external digest:digest transferKey:transferKey] == nil, @"network import accepts local transfer codes only");
    // 系统相机扫到的迁移码会以 deep link 进来，SceneDelegate 只放行 parse 通过的字符串。
    if (valid) {
        NSString *validCode = [WQMMigrationCode codeWithDownloadURL:valid.URL digest:digest transferKey:transferKey];
        Check([validCode hasPrefix:WQM_URL_SCHEME @"://receive?"] && [WQMMigrationCode parse:validCode] != nil,
              @"a receive deep link round-trips through the code parser");
        NSURLComponents *keyed = [NSURLComponents componentsWithString:validCode];
        NSString *keyText = nil;
        for (NSURLQueryItem *item in keyed.queryItems) if ([item.name isEqual:@"key"]) keyText = item.value;
        Check(keyText.length == 43, @"the transfer key is 43 base64url characters");
        NSString *(^withKey)(NSString *) = ^NSString *(NSString *replacement) {
            return [validCode stringByReplacingOccurrencesOfString:[@"key=" stringByAppendingString:keyText]
                                                        withString:[@"key=" stringByAppendingString:replacement]];
        };
        Check(![WQMMigrationCode parse:withKey([keyText substringToIndex:42])] &&
              ![WQMMigrationCode parse:withKey([keyText stringByAppendingString:@"A"])] &&
              ![WQMMigrationCode parse:withKey([[keyText substringToIndex:42] stringByAppendingString:@"+"])] &&
              ![WQMMigrationCode parse:withKey([[keyText substringToIndex:42] stringByAppendingString:@"="])],
              @"a transfer key of the wrong length or with other characters is rejected");
        NSURLComponents *legacy = [NSURLComponents new];
        legacy.scheme = @"wqmanager";
        legacy.host = @"receive";
        legacy.queryItems = @[[NSURLQueryItem queryItemWithName:@"url" value:valid.URL.absoluteString],
                              [NSURLQueryItem queryItemWithName:@"sha256" value:digest]];
        Check(![WQMMigrationCode parse:legacy.string] && [WQMMigrationCode isLegacyCode:legacy.string] &&
              ![WQMMigrationCode isLegacyCode:validCode],
              @"a 0.7.0 code without a key is not accepted but is recognised, to ask for an update");
        Check([WQMMigrationCode parse:[validCode stringByReplacingOccurrencesOfString:@"wqmanager://receive"
                                                                          withString:@"wqmanager://import"]] == nil,
              @"an import deep link is not accepted as a migration code");
        Check([WQMMigrationCode parse:[validCode stringByAppendingString:@"&extra=1"]] == nil,
              @"a migration code with extra query items is rejected");
        NSURLComponents *externalCode = [NSURLComponents new];
        externalCode.scheme = @"wqmanager";
        externalCode.host = @"receive";
        externalCode.queryItems = @[[NSURLQueryItem queryItemWithName:@"url"
            value:@"http://203.0.113.10:8080/bd09820c-cf18-4996-91c1-b464ccb7ac3a"],
            [NSURLQueryItem queryItemWithName:@"sha256" value:digest], [NSURLQueryItem queryItemWithName:@"key" value:keyText]];
        Check([WQMMigrationCode parse:externalCode.string] == nil,
              @"a migration code pointing off the local network is rejected");
    }
    NSUInteger baseline = WQMBackupStore.allBackups.count;
    WQMMigrationTransfer *receiver = [WQMMigrationTransfer new];
    __block WQMBackupRecord *imported = nil;
    void (^receive)(WQMMigrationCode *) = ^(WQMMigrationCode *code) {
        finished = NO;
        [receiver receiveCode:code progress:^(int64_t done, int64_t total) {}
            verifying:^{} importing:^{} deviceKey:nil completion:^(WQMBackupRecord *result, NSError *failure) {
                imported = result; error = failure; finished = YES;
            }];
    };
    if (valid) {
        NSString *wrongDigest = [digest stringByReplacingCharactersInRange:NSMakeRange(0, 1)
            withString:[digest hasPrefix:@"0"] ? @"1" : @"0"];
        WQMMigrationCode *wrong = [WQMMigrationCode parse:[WQMMigrationCode codeWithDownloadURL:link digest:wrongDigest transferKey:transferKey]];
        receive(wrong);
        Check(Wait(^BOOL{ return finished; }) && error && !imported && WQMBackupStore.allBackups.count == baseline,
              @"transfer with incorrect checksum leaves the backup store unchanged");
        WQMMigrationCode *otherKey = [WQMMigrationCode parse:[WQMMigrationCode codeWithDownloadURL:link digest:digest
                                                                                       transferKey:[WQMCrypto randomBytes:32 error:nil]]];
        receive(otherKey);
        Check(Wait(^BOOL{ return finished; }) && error && !imported && WQMBackupStore.allBackups.count == baseline,
              @"a transfer key that does not open the package imports nothing");
        receive(valid);
        Check(Wait(^BOOL{ return finished; }) && imported && !imported.encrypted && [imported.requestedParts isEqual:backup.requestedParts] &&
              [imported.partHashes isEqual:backup.partHashes] && imported.origin == WQMBackupOriginImported &&
              ![NSFileManager.defaultManager fileExistsAtPath:[imported.path stringByAppendingPathComponent:@"header.plist"]],
              error.localizedDescription ?: @"Wi-Fi migration of a plain backup arrives plain, with its content and restore scope");
        WQMBackupRecord *saved = imported;
        receive(valid);
        [receiver cancel];
        Check(Wait(^BOOL{ return finished; }) && !error && !imported && WQMBackupStore.allBackups.count == baseline + 1,
              @"cancelled download publishes no backup");
        [sender stop];
        receive(valid);
        Check(Wait(^BOOL{ return finished; }) && error && !imported && WQMBackupStore.allBackups.count == baseline + 1,
              @"closed sender produces a recoverable error without importing");
        imported = saved;
    }
    [sender stop];
    [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
    return imported;
}


#pragma mark Backups made before 0.7

/// A backup exactly as an older WQManager wrote it: the parts copied as they were, hashed with that
/// version's own code (tests/legacy), its manifest fields, in the library folder the move from
/// Documents/AppBackups produces, then adopted at launch as legacy.
static WQMBackupRecord *LegacyBackup(NSString *version, NSString *bundleID, NSString *container, NSArray<NSString *> *parts,
                                     NSString *scopeCode, NSString *scopeTitle, NSArray<NSString *> *requested, NSUInteger format)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    stamp.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    NSDate *created = [NSDate dateWithTimeIntervalSinceNow:-86400 * 30];
    NSString *relative = [bundleID stringByAppendingPathComponent:[stamp stringFromDate:created]];
    NSString *path = [WQMBackupStore.backupRoot stringByAppendingPathComponent:relative];
    NSMutableDictionary *hashes = [NSMutableDictionary new];
    for (NSString *part in parts) {
        NSString *target = [path stringByAppendingPathComponent:part];
        [fm createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [fm copyItemAtPath:[container stringByAppendingPathComponent:part] toPath:target error:nil];
        BOOL exists = NO;
        NSString *failure = nil;
        NSString *hash = [version isEqual:@"0.1.0"] ? WQAppsSupportLegacy010_TreeContentSignature(target, &exists, &failure)
                       : [version isEqual:@"0.4.0"] ? WQAppsSupportLegacy040_TreeContentSignaturePaced(target, &exists, nil, &failure)
                       : WQAppsSupportLegacy062_TreeContentSignaturePaced(target, &exists, nil, &failure);
        if (hash) hashes[part] = hash;
    }
    NSMutableDictionary *manifest = [@{@"Complete": @YES, @"Format": @(format), @"BundleID": bundleID, @"DisplayName": @"示例 App",
        @"Scope": scopeTitle, @"ScopeCode": scopeCode, @"Reason": @"", @"Created": created, @"Parts": parts, @"PartHashes": hashes,
        @"TotalBytes": @(WQMAppsSupportLegacy062_TreeSize(path)), @"SystemVersion": @"Version 18.0 (Build 22A3354)",
        @"SourceDevice": @0, @"SourceInode": @0} mutableCopy];
    if (requested) manifest[@"RequestedParts"] = requested;   // 0.1.0 did not write it
    [manifest writeToFile:[path stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
    [WQMBackupStore adoptLegacyBackups:@[relative]];
    return [WQMBackupRecord recordAtPath:path error:nil];
}

static void BackupsFromOlderVersions(NSString *base)
{
    struct { const char *version, *scope, *title; NSUInteger format; } cases[] = {
        {"0.1.0", "quick", "快速备份", 2},
        {"0.4.0", "custom", "自定义备份", 3},
        {"0.6.2", "full", "完整备份", 2},
    };
    for (size_t index = 0; index < sizeof(cases) / sizeof(cases[0]); index++) {
        @autoreleasepool {
            NSString *version = @(cases[index].version), *scope = @(cases[index].scope);
            NSString *bundleID = [@"com.fixture.legacy" stringByAppendingString:[version stringByReplacingOccurrencesOfString:@"." withString:@""]];
            NSString *container = [base stringByAppendingPathComponent:[@"Legacy-" stringByAppendingString:version]];
            Write([container stringByAppendingPathComponent:@"Documents/notes.txt"], @"notes before");
            Write([container stringByAppendingPathComponent:@"Library/Preferences/settings.plist"], @"settings before");
            Write([container stringByAppendingPathComponent:@"Library/Caches/cache.bin"], @"cache before");
            Write([container stringByAppendingPathComponent:@"tmp/work.tmp"], @"tmp before");
            NSArray *parts = [scope isEqual:@"custom"] ? @[@"Library/Preferences"]
                           : [scope isEqual:@"full"] ? @[@"Documents", @"Library", @"tmp"] : @[@"Documents", @"Library"];
            NSArray *requested = [version isEqual:@"0.1.0"] ? nil : parts;
            WQMBackupRecord *backup = LegacyBackup(version, bundleID, container, parts, scope, @(cases[index].title), requested, cases[index].format);
            NSString *what = [NSString stringWithFormat:@"%@ backup made by %@", scope, version];
            Check(backup && [backup.partHashes isEqual:backup.partHashes] && backup.origin == WQMBackupOriginLegacy &&
                  [backup.requestedParts isEqual:parts] && !backup.encrypted,
                  [NSString stringWithFormat:@"a %@ reads and is registered as from before the upgrade", what]);
            if (!backup) continue;
            BOOL listed = NO;
            for (WQMBackupRecord *record in WQMBackupStore.allBackups) listed = listed || [record.path isEqual:backup.path];
            Check(listed, [NSString stringWithFormat:@"a %@ is listed", what]);

            // Its content hashes, computed by that version, still check out.
            struct stat st; lstat(container.fileSystemRepresentation, &st);
            WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:bundleID displayName:@"示例 App" containerPath:container dataSize:1];
            app.accessAvailable = app.identityKnown = app.sizeKnown = YES;
            app.containerDevice = st.st_dev; app.containerInode = st.st_ino;
            containerRoot = container;
            __block BOOL finished = NO, verified = NO;
            __block NSString *message = nil;
            [WQMRestoreService inspectBackup:backup targetApp:app
                completion:^(BOOL ok, NSDictionary<NSString *, NSNumber *> *result, NSString *why) { verified = ok; message = why; finished = YES; }];
            Check(Wait(^BOOL{ return finished; }) && verified, [NSString stringWithFormat:@"a %@ passes the content check (%@)", what, message]);
            __block NSURL *exported = nil;
            finished = NO;
            [[WQMBackupArchiveService new] prepareExportForBackup:backup completion:^(NSURL *url, NSError *error) { exported = url; finished = YES; }];
            Check(Wait(^BOOL{ return finished; }) && exported, [NSString stringWithFormat:@"a %@ exports", what]);
            if (exported) [NSFileManager.defaultManager removeItemAtURL:exported.URLByDeletingLastPathComponent error:nil];

            // Restored over changed data: the backed-up folders come back as they were.
            NSString *pathInBackup = [scope isEqual:@"custom"] ? @"Library/Preferences/settings.plist" : @"Documents/notes.txt";
            NSString *expected = [scope isEqual:@"custom"] ? @"settings before" : @"notes before";
            Write([container stringByAppendingPathComponent:pathInBackup], @"changed since");
            __block BOOL restored = NO;
            finished = NO;
            [[WQMRestoreService new] restoreBackup:backup toApp:app targetConfirmedClosed:NO progress:nil
                completion:^(BOOL success, NSString *why, NSError *error) { restored = success; message = why; finished = YES; }];
            Check(Wait(^BOOL{ return finished; }) && restored && [Read([container stringByAppendingPathComponent:pathInBackup]) isEqual:expected],
                  [NSString stringWithFormat:@"a %@ restores (%@)", what, message]);

            // And it can be encrypted in place, still counted as from before the upgrade.
            __block WQMBackupRecord *sealed = nil;
            __block NSError *sealError = nil;
            finished = NO;
            [WQMBackupService encryptExistingBackup:[WQMBackupRecord recordAtPath:backup.path error:nil] progress:nil
                                         completion:^(WQMBackupRecord *record, NSError *error) { sealed = record; sealError = error; finished = YES; }];
            Check(Wait(^BOOL{ return finished; }) && sealed.encrypted && [WQMBackupRecord encryptedRecordAtPath:sealed.path].origin == WQMBackupOriginLegacy &&
                  [[WQMEncryptedBackupReader readerForBackup:[WQMBackupRecord encryptedRecordAtPath:sealed.path] error:nil] verifyWithProgress:nil error:nil],
                  [NSString stringWithFormat:@"a %@ can be encrypted, checked and kept as from before the upgrade (%@)", what, sealError.localizedDescription]);
            if (sealed) [WQMBackupStore removeBackupAtPath:sealed.path error:NULL];
            [NSFileManager.defaultManager removeItemAtPath:container error:nil];
        }
    }
}

#pragma mark Killed while restoring (S4b-4)

// The restore runs in a child process (this binary, --restore-child) that is killed with
// SIGKILL at a random moment; another child (--recover-child) is the app opened again and
// repairs what was left. Every file of the target must then be either what it was before
// or what the backup holds: never some of each.

static void UseRoots(NSString *base)
{
    [WQMBackupStore setBackupRootForTesting:[base stringByAppendingPathComponent:@"AppBackups"]];
    [WQMStorageService setRootsForTesting:[base stringByAppendingPathComponent:@"AppBackups"] temporaryRoot:[base stringByAppendingPathComponent:@"tmp"]];
    [WQMOperationStore setStorageRootForTesting:[base stringByAppendingPathComponent:@"Operations"]];
    [WQMRestoreService setRecoveryRootForTesting:[base stringByAppendingPathComponent:@"Recovery"]];
    [WQMBackupRegistry setPathForTesting:[base stringByAppendingPathComponent:@"BackupRegistry.plist"]];
    [WQMKeyStore setBackendForTesting:[[TestKeyBackend alloc] initWithFile:[base stringByAppendingPathComponent:@"Keychain.plist"]]];
}

static WQMAppModel *CrashApp(NSString *container)
{
    struct stat st;
    lstat(container.fileSystemRepresentation, &st);
    WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:@"com.fixture.restore" displayName:@"Fixture" containerPath:container dataSize:1];
    app.accessAvailable = app.identityKnown = app.sizeKnown = YES;
    app.containerDevice = st.st_dev;
    app.containerInode = st.st_ino;
    return app;
}

static int RestoreChild(NSString *base, NSString *container, NSString *backupPath)
{
    UseRoots(base);
    containerRoot = container;
    WQMBackupRecord *backup = [WQMBackupRecord recordAtPath:backupPath error:nil] ?: [WQMBackupRecord encryptedRecordAtPath:backupPath];
    if (!backup) { fprintf(stderr, "restore child: no backup at %s\n", backupPath.UTF8String); return 2; }
    __block BOOL finished = NO, restored = NO;
    [[WQMRestoreService new] restoreBackup:backup toApp:CrashApp(container) targetConfirmedClosed:NO progress:nil
        completion:^(BOOL success, NSString *message, NSError *error) {
        restored = success; finished = YES;
        if (!success) fprintf(stderr, "restore child: %s\n", message.UTF8String ?: "no answer");
    }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60];
    while (!finished && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return restored ? 0 : 1;
}

/// The app opened again: repair an interrupted restore when there is one. 0: nothing to
/// repair or repaired; 1: a repair that failed.
static int RecoverChild(NSString *base)
{
    UseRoots(base);
    // What the app does first at launch: staging left from before goes, except what a
    // restore journal still names.
    [WQMHousekeeping removeStagingIn:WQMBackupStorage.stagingPath keepingFor:[base stringByAppendingPathComponent:@"Recovery"]
                       changedBefore:NSDate.date];
    if (![WQMRestoreService activeRecoveryBundleIdentifier]) {
        // A finished restore that stopped before moving its safety backup is completed
        // by the next restore or repair; ask for one to run it.
        __block BOOL finished = NO;
        [WQMRestoreService recoverActiveRecoveryWithTargetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) { finished = YES; }];
        while (!finished) [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        return 0;
    }
    __block BOOL finished = NO, recovered = NO;
    __block NSString *why = nil;
    [WQMRestoreService recoverActiveRecoveryWithTargetConfirmedClosed:NO progress:nil
        completion:^(BOOL success, NSString *message, NSError *error) { recovered = success; why = message; finished = YES; }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60];
    while (!finished && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    if (!recovered) fprintf(stderr, "recover child: %s\n", why.UTF8String ?: "no answer");
    return recovered ? 0 : 1;
}

static pid_t SpawnSelf(NSArray<NSString *> *arguments)
{
    char path[PATH_MAX];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) != 0) return -1;
    NSMutableArray<NSString *> *all = [NSMutableArray arrayWithObject:@(path)];
    [all addObjectsFromArray:arguments];
    char **argv = calloc(all.count + 1, sizeof(char *));
    for (NSUInteger index = 0; index < all.count; index++) argv[index] = strdup(all[index].fileSystemRepresentation);
    pid_t pid = -1;
    if (posix_spawn(&pid, path, NULL, NULL, argv, environ) != 0) pid = -1;
    for (NSUInteger index = 0; index < all.count; index++) free(argv[index]);
    free(argv);
    return pid;
}

static int WaitFor(pid_t pid)
{
    int status = 0;
    if (pid <= 0 || waitpid(pid, &status, 0) != pid) return -1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

/// "old-<trial>" everywhere, "backup" everywhere, or "mixed".
static NSString *TargetState(NSString *preferences, NSUInteger count, NSString *old)
{
    NSUInteger olds = 0, news = 0;
    for (NSUInteger index = 0; index < count; index++) {
        NSString *text = Read([preferences stringByAppendingPathComponent:[NSString stringWithFormat:@"f%02lu.txt", (unsigned long)index]]);
        if ([text hasPrefix:old]) olds++;
        else if ([text hasPrefix:@"backup-"]) news++;
    }
    NSUInteger total = [NSFileManager.defaultManager contentsOfDirectoryAtPath:preferences error:nil].count;
    if (olds == count && total == count) return @"old";
    if (news == count && total == count) return @"backup";
    return [NSString stringWithFormat:@"mixed (%lu old, %lu from the backup, %lu files)", (unsigned long)olds, (unsigned long)news, (unsigned long)total];
}

/// The registry after an interruption: its current version unreadable with the previous one
/// still readable (written before the safety backup was registered), or both unreadable.
/// Either way the repair goes by the manifest and its place, and puts the old data back.
static void KilledThenRegistryDamaged(NSString *base, NSString *container, NSString *preferences, NSUInteger count,
                                      void (^fill)(NSString *), WQMBackupRecord *backup, NSTimeInterval whole)
{
    NSString *registry = [base stringByAppendingPathComponent:@"BackupRegistry.plist"];
    NSString *previous = [base stringByAppendingPathComponent:@"BackupRegistry.previous.plist"];
    NSData *junk = [@"not a property list" dataUsingEncoding:NSUTF8StringEncoding];
    for (int mode = 1; mode <= 2; mode++) {
        BOOL interrupted = NO;
        for (NSUInteger trial = 0; trial < 5 && !interrupted; trial++) {
            NSString *old = [NSString stringWithFormat:@"reg%d-%03lu", mode, (unsigned long)trial];
            fill(old);
            // Killed as soon as its journal says it is writing to the target.
            pid_t pid = SpawnSelf(@[@"--restore-child", base, container, backup.path]);
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(whole * 20, 10)];
            int status = 0;
            while (deadline.timeIntervalSinceNow > 0 && waitpid(pid, &status, WNOHANG) == 0 &&
                   ![WQMRestoreService activeRecoveryBundleIdentifier]) usleep(500);
            kill(pid, SIGKILL);
            waitpid(pid, &status, 0);
            interrupted = [WQMRestoreService activeRecoveryBundleIdentifier] != nil;
            if (!interrupted) {
                WaitFor(SpawnSelf(@[@"--recover-child", base]));
                continue;
            }
            BOOL previousReadable = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:previous] ?: NSData.data
                                                                              options:0 format:NULL error:NULL] != nil;
            [junk writeToFile:registry atomically:YES];
            if (mode == 2) [junk writeToFile:previous atomically:YES];
            int recovered = WaitFor(SpawnSelf(@[@"--recover-child", base]));
            NSString *state = TargetState(preferences, count, old);
            NSString *what = mode == 1 ? @"only the previous registry readable" : @"neither registry version readable";
            Check(mode == 2 || previousReadable, @"the previous registry version exists to fall back to");
            Check(recovered == 0 && [state isEqual:@"old"],
                  [NSString stringWithFormat:@"%@: the interrupted restore is rolled back (repair %d, target %@)", what, recovered, state]);
            Check(![WQMRestoreService activeRecoveryBundleIdentifier], [NSString stringWithFormat:@"%@: nothing is left waiting for a repair", what]);
        }
        Check(interrupted, [NSString stringWithFormat:@"a restore was interrupted for registry case %d", mode]);
    }
}

/// A finished restore whose safety backup could not be moved into the library (here: the
/// library is read-only): the journal stays, launch housekeeping keeps the staged copy, and
/// the next launch moves it in once it can.
static void SafetyMoveRetried(NSString *base, NSString *container, void (^fill)(NSString *), WQMBackupRecord *backup)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *library = [base stringByAppendingPathComponent:@"AppBackups"];
    NSString *recovery = [base stringByAppendingPathComponent:@"Recovery"];
    NSArray<NSString *> *locked = @[library, [library stringByAppendingPathComponent:@"_encrypted"],
                                    [library stringByAppendingPathComponent:@"com.fixture.restore"]];
    NSUInteger (^safetiesStaged)(void) = ^NSUInteger{
        return [[fm contentsOfDirectoryAtPath:WQMBackupStorage.stagingPath error:nil] ?: @[]
                filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'Safety-'"]].count;
    };
    NSUInteger (^journals)(void) = ^NSUInteger{
        return [[fm contentsOfDirectoryAtPath:recovery error:nil] ?: @[]
                filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF ENDSWITH '.plist' AND NOT SELF BEGINSWITH '.'"]].count;
    };
    NSUInteger (^kept)(void) = ^NSUInteger{
        NSUInteger count = 0;
        for (NSString *dir in @[locked[1], locked[2]]) count += [[fm contentsOfDirectoryAtPath:dir error:nil] ?: @[] count];
        return count;
    };
    WaitFor(SpawnSelf(@[@"--recover-child", base]));
    NSUInteger before = kept();
    fill(@"old-move");
    for (NSString *dir in locked) [fm setAttributes:@{NSFilePosixPermissions: @0555} ofItemAtPath:dir error:nil];
    int restored = WaitFor(SpawnSelf(@[@"--restore-child", base, container, backup.path]));
    Check(restored == 0 && journals() == 1 && safetiesStaged() == 1,
          @"a restore whose safety backup cannot move in succeeds and keeps its journal and staged safety backup");
    WaitFor(SpawnSelf(@[@"--launch-child", base]));
    Check(journals() == 1 && safetiesStaged() == 1, @"while it still cannot move in, launch keeps both");
    for (NSString *dir in locked) [fm setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:dir error:nil];
    WaitFor(SpawnSelf(@[@"--launch-child", base]));
    Check(journals() == 0 && safetiesStaged() == 0 && kept() == before + 1, @"the next launch moves the safety backup in and closes the journal");
}

/// The app launched: housekeeping, then a finished restore's pending safety backup moved in.
static int LaunchChild(NSString *base)
{
    UseRoots(base);
    [WQMHousekeeping removeStagingIn:WQMBackupStorage.stagingPath keepingFor:[base stringByAppendingPathComponent:@"Recovery"]
                       changedBefore:NSDate.date];
    [WQMRestoreService finishCompletedRestoresAtLaunch];
    // It runs in the background: wait for its journal to go, or give up after a while.
    NSString *recovery = [base stringByAppendingPathComponent:@"Recovery"];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (deadline.timeIntervalSinceNow > 0 &&
           [[[NSFileManager.defaultManager contentsOfDirectoryAtPath:recovery error:nil] ?: @[]
             filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF ENDSWITH '.plist' AND NOT SELF BEGINSWITH '.'"]] count]) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return 0;
}

#pragma mark Names with composed characters

// An app that makes its files without Foundation (a game engine, a cross-platform framework,
// an unpacked archive) stores names like "한글.txt" or "café.txt" composed.
// -fileSystemRepresentation writes them decomposed; the file system takes either spelling
// for the same entry but keeps the one it was given. A backup has to keep the bytes: its
// content signature covers names, and its entry-by-entry check compares listings.

/// Every name under `directory` as stored ("a/b" inside folders), as hex, sorted.
static NSArray<NSString *> *StoredNames(NSString *directory)
{
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    NSMutableArray<NSArray<NSString *> *> *pending = [NSMutableArray arrayWithObject:@[directory, @""]];
    while (pending.count) {
        NSString *path = pending.lastObject[0], *prefix = pending.lastObject[1];
        [pending removeLastObject];
        DIR *opened = opendir(path.fileSystemRepresentation);
        struct dirent *entry;
        while (opened && (entry = readdir(opened))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            NSMutableString *name = [prefix mutableCopy];
            for (const unsigned char *byte = (const unsigned char *)entry->d_name; *byte; byte++) [name appendFormat:@"%02x", *byte];
            [names addObject:name];
            if (entry->d_type == DT_DIR) {
                char below[PATH_MAX];
                snprintf(below, sizeof(below), "%s/%s", path.fileSystemRepresentation, entry->d_name);
                [pending addObject:@[[NSFileManager.defaultManager stringWithFileSystemRepresentation:below length:strlen(below)], [name stringByAppendingString:@"/"]]];
            }
        }
        if (opened) closedir(opened);
    }
    return [names sortedArrayUsingSelector:@selector(compare:)];
}

static void RawWrite(NSString *directory, const char *name, const char *text)
{
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%s", directory.fileSystemRepresentation, name);
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) { (void)write(fd, text, strlen(text)); close(fd); }
}

static void NamesWithComposedCharacters(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    const char *korean = "\xed\x95\x9c\xea\xb8\x80", *accented = "caf\xc3\xa9.txt", *kana = "\xe3\x81\x8c.txt";
    // 0: unencrypted; 1: encrypted; 2: unencrypted, with copies that rewrite names as they did.
    for (int pass = 0; pass < 3; pass++) {
        NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"names-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        UseRoots(base);
        NSString *container = [base stringByAppendingPathComponent:@"NamedContainer"];
        containerRoot = container;
        NSString *preferences = [container stringByAppendingPathComponent:@"Library/Preferences"];
        [fm createDirectoryAtPath:[preferences stringByAppendingPathComponent:@"sub"] withIntermediateDirectories:YES attributes:nil error:nil];
        char name[PATH_MAX];
        RawWrite(preferences, "plain.txt", "one");
        snprintf(name, sizeof(name), "%s.txt", korean);
        RawWrite(preferences, name, "two");                               // directly under the part
        RawWrite(preferences, accented, "three");
        snprintf(name, sizeof(name), "%s/%s-dir", preferences.fileSystemRepresentation, korean);
        mkdir(name, 0755);                                                // a folder directly under the part
        RawWrite([fm stringWithFileSystemRepresentation:name length:strlen(name)], "inner.txt", "four");
        RawWrite([preferences stringByAppendingPathComponent:@"sub"], kana, "five");   // one level down
        NSArray<NSString *> *before = StoredNames(preferences);
        Check(before.count == 7, @"the named fixture is in place");

        rewriteCopiedNames = pass == 2;
        WQMBackupService *service = [WQMBackupService new];
        service.encrypt = pass == 1;
        __block WQMBackupRecord *backup = nil;
        __block BOOL finished = NO;
        [service backupApp:CrashApp(container) selection:[WQMBackupScopeDescriptor descriptorForPaths:@[@"Library/Preferences"]]
                    reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { backup = record; finished = YES; }];
        NSString *kind = pass == 1 ? @"an encrypted" : @"an unencrypted";
        Check(Wait(^BOOL{ return finished; }) && backup, [NSString stringWithFormat:@"%@ backup of names with composed characters is made", kind]);
        if (!backup) { rewriteCopiedNames = NO; continue; }

        if (pass == 2) {
            // The guard on its own: even a copy listed under another spelling of its source's
            // name is never taken for an extra and removed.
            NSArray<NSString *> *held = StoredNames([backup.path stringByAppendingPathComponent:@"Library/Preferences"]);
            Check(held.count == before.count, [NSString stringWithFormat:@"a copy under another spelling of its name stays in the backup (%lu of %lu entries)",
                                               (unsigned long)held.count, (unsigned long)before.count]);
            rewriteCopiedNames = NO;
            [fm removeItemAtPath:base error:nil];
            continue;
        }
        if (!backup.encrypted) {
            NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:[backup.path stringByAppendingPathComponent:@"manifest.plist"]];
            Check(!manifest[@"ChangedDuringBackup"], @"nothing is noted as having kept changing");
            Check([StoredNames([backup.path stringByAppendingPathComponent:@"Library/Preferences"]) isEqualToArray:before],
                  @"the backup holds every entry under the bytes of its name");
        }
        // The app changes, then is restored.
        RawWrite(preferences, "plain.txt", "changed");
        snprintf(name, sizeof(name), "%s/%s.txt", preferences.fileSystemRepresentation, korean);
        unlink(name);
        __block BOOL restored = NO;
        __block NSString *said = nil;
        finished = NO;
        [[WQMRestoreService new] restoreBackup:backup toApp:CrashApp(container) targetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) { restored = success; said = message; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && restored, [NSString stringWithFormat:@"%@ backup of such names restores (%@)", kind, said]);
        Check([StoredNames(preferences) isEqualToArray:before], @"and the app has every entry back under the bytes of its name");
        Check([Read([preferences stringByAppendingPathComponent:@"plain.txt"]) isEqualToString:@"one"], @"with the content of the backup");
        [fm removeItemAtPath:base error:nil];
    }
    rewriteCopiedNames = NO;
}


static void KilledWhileRestoring(BOOL encryptedSource)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"crash-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    UseRoots(base);
    NSString *container = [base stringByAppendingPathComponent:@"CrashContainer"];
    containerRoot = container;
    NSString *preferences = [container stringByAppendingPathComponent:@"Library/Preferences"];
    NSUInteger count = 40;
    NSString *filler = [@"" stringByPaddingToLength:60000 withString:@"0123456789" startingAtIndex:0];
    void (^fill)(NSString *) = ^(NSString *prefix) {
        [fm removeItemAtPath:preferences error:nil];
        for (NSUInteger index = 0; index < count; index++) {
            Write([preferences stringByAppendingPathComponent:[NSString stringWithFormat:@"f%02lu.txt", (unsigned long)index]],
                  [NSString stringWithFormat:@"%@-%02lu %@", prefix, (unsigned long)index, filler]);
        }
    };
    fill(@"backup");
    __block WQMBackupRecord *backup = nil;
    __block BOOL finished = NO;
    WQMBackupService *service = [WQMBackupService new];
    service.encrypt = encryptedSource;
    [service backupApp:CrashApp(container) selection:[WQMBackupScopeDescriptor descriptorForPaths:@[@"Library/Preferences"]]
                reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { backup = record; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && backup && backup.encrypted == encryptedSource, @"a backup to restore while being killed");
    if (!backup) return;

    // How long a whole restore takes in a child, to spread the kills over it.
    fill(@"old-calibration");
    NSDate *start = NSDate.date;
    int exitCode = WaitFor(SpawnSelf(@[@"--restore-child", base, container, backup.path]));
    NSTimeInterval whole = MAX(-start.timeIntervalSinceNow, 0.05);
    Check(exitCode == 0 && [TargetState(preferences, count, @"old-calibration") isEqual:@"backup"], @"an uninterrupted restore in a child restores");

    NSUInteger trials = 16;
    NSMutableDictionary<NSString *, NSNumber *> *outcomes = [NSMutableDictionary new];
    for (NSUInteger trial = 0; trial < trials; trial++) {
        NSString *old = [NSString stringWithFormat:@"old%02lu", (unsigned long)trial];
        fill(old);
        pid_t pid = SpawnSelf(@[@"--restore-child", base, container, backup.path]);
        useconds_t delay = (useconds_t)(whole * 1.1 * 1e6 * arc4random_uniform(1000) / 1000.0);
        usleep(delay);
        kill(pid, SIGKILL);
        WaitFor(pid);
        BOOL interrupted = [WQMRestoreService activeRecoveryBundleIdentifier] != nil;
        int recovered = WaitFor(SpawnSelf(@[@"--recover-child", base]));
        NSString *state = TargetState(preferences, count, old);
        Check(recovered == 0, [NSString stringWithFormat:@"the app opened again repairs a restore killed at %.0f ms", delay / 1000.0]);
        Check([state isEqual:@"old"] || [state isEqual:@"backup"],
              [NSString stringWithFormat:@"after a kill at %.0f ms the app holds its old data or the backup, not %@", delay / 1000.0, state]);
        Check(!interrupted || [state isEqual:@"old"], @"an interrupted restore is rolled back to the data from before");
        Check(![WQMRestoreService activeRecoveryBundleIdentifier], @"nothing is left waiting for a repair");
        NSArray *leftovers = [[fm contentsOfDirectoryAtPath:WQMBackupStorage.stagingPath error:nil] ?: @[]
                              filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'Restore-'"]];
        Check(leftovers.count == 0, @"no decrypted or staged source is left once repaired");
        NSString *key = interrupted ? @"rolled back" : state;
        outcomes[key] = @(outcomes[key].integerValue + 1);
    }
    printf("KILLED a %.0f ms restore from %s backup %lu times: %s\n", whole * 1000, encryptedSource ? "an encrypted" : "a plain",
           (unsigned long)trials, outcomes.description.UTF8String);
    if (!encryptedSource) {
        KilledThenRegistryDamaged(base, container, preferences, count, fill, backup, whole);
        SafetyMoveRetried(base, container, fill, backup);
    }
    [fm removeItemAtPath:base error:nil];
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc == 5 && strcmp(argv[1], "--restore-child") == 0) return RestoreChild(@(argv[2]), @(argv[3]), @(argv[4]));
    if (argc == 3 && strcmp(argv[1], "--recover-child") == 0) return RecoverChild(@(argv[2]));
    if (argc == 3 && strcmp(argv[1], "--launch-child") == 0) return LaunchChild(@(argv[2]));
    setenv("WQM_UI_WIFI_LOOPBACK", "1", 1);
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    containerRoot = [base stringByAppendingPathComponent:@"Container"];
    NSString *backupRoot = [base stringByAppendingPathComponent:@"AppBackups"];
    [WQMBackupStore setBackupRootForTesting:backupRoot];
    [WQMStorageService setRootsForTesting:backupRoot temporaryRoot:[base stringByAppendingPathComponent:@"tmp"]];
    [WQMOperationStore setStorageRootForTesting:[base stringByAppendingPathComponent:@"Operations"]];
    [WQMRestoreService setRecoveryRootForTesting:[base stringByAppendingPathComponent:@"Recovery"]];
    [WQMBackupRegistry setPathForTesting:[base stringByAppendingPathComponent:@"BackupRegistry.plist"]];
    [WQMKeyStore setBackendForTesting:[TestKeyBackend new]];
    WQMLoadProfile previous = WQMLoadProfileCurrent(); WQMLoadProfileSetCurrent(WQMLoadProfileStandard);
    NSString *selected = [containerRoot stringByAppendingPathComponent:@"Library/Preferences/value.txt"];
    NSString *sibling = [containerRoot stringByAppendingPathComponent:@"Library/Caches/untouched.txt"];
    NSString *document = [containerRoot stringByAppendingPathComponent:@"Documents/untouched.txt"];
    Write([containerRoot stringByAppendingPathComponent:@"Library/Preferences/子目录/空.txt"], @"");
    Write(selected, @"old selected"); Write(sibling, @"keep cache"); Write(document, @"keep documents");
    struct stat st; lstat(containerRoot.fileSystemRepresentation, &st);
    WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:@"com.fixture.restore" displayName:@"Fixture" containerPath:containerRoot dataSize:1];
    app.accessAvailable = app.identityKnown = app.sizeKnown = YES; app.containerDevice = st.st_dev; app.containerInode = st.st_ino;
    WQMBackupScopeDescriptor *selection = [WQMBackupScopeDescriptor descriptorForPaths:@[@"Library/Preferences"]];
    __block WQMBackupRecord *backup;
    __block BOOL finished = NO;
    [[WQMBackupService new] backupApp:app selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { backup = record; finished = YES; if (error) fprintf(stderr, "backup error: %s\n", error.localizedDescription.UTF8String); }];
    Check(Wait(^BOOL{ return finished; }) && backup != nil, @"custom backup service publishes a valid format 3 package");
    Check(backup.origin == WQMBackupOriginLocal && !backup.encrypted &&
          [WQMBackupRecord recordAtPath:backup.path error:nil].origin == WQMBackupOriginLocal,
          @"a plaintext backup is registered as made on this device");
    // An app seen running is not backed up: its files could be copied mid-write.
    gRunState = WQAppRunStateRunning; finished = NO; __block WQMBackupRecord *whileRunning = backup;
    [[WQMBackupService new] backupApp:app selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { whileRunning = record; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && whileRunning == nil, @"a running app is not backed up");
    // A copied entry that no longer matches its source is read again, so the backup still succeeds and matches.
    gRunState = WQAppRunStateNotRunning; loosenNextCopy = YES; finished = NO;
    __block WQMBackupRecord *loosened = nil;
    [[WQMBackupService new] backupApp:app selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { loosened = record; finished = YES; if (error) fprintf(stderr, "loosened backup error: %s\n", error.localizedDescription.UTF8String); }];
    Check(Wait(^BOOL{ return finished; }) && loosened != nil, @"a copied entry that differs is read again and the backup succeeds");
    loosenNextCopy = NO;
    NSDictionary *loosenedManifest = [NSDictionary dictionaryWithContentsOfFile:[loosened.path stringByAppendingPathComponent:@"manifest.plist"]];
    Check(loosened && !loosenedManifest[@"ChangedDuringBackup"], @"an entry that settles after one re-read is not listed as changing");
    for (NSString *leaf in [NSFileManager.defaultManager subpathsOfDirectoryAtPath:[loosened.path stringByAppendingPathComponent:@"Library/Preferences"] error:nil]) {
        struct stat copied; lstat([[loosened.path stringByAppendingPathComponent:@"Library/Preferences"] stringByAppendingPathComponent:leaf].fileSystemRepresentation, &copied);
        Check((copied.st_mode & 0777) != 0666, @"the re-read entry has the source's mode, not the loosened one");
    }
    if (loosened) [NSFileManager.defaultManager removeItemAtPath:loosened.path error:nil];

    // A source entry removed by someone else while the part is copied is left out of the backup.
    NSString *vanishing = [containerRoot stringByAppendingPathComponent:@"Library/Preferences/vanishing.plist"];
    Write(vanishing, @"gone soon");
    removeAfterCopy = vanishing; finished = NO;
    __block WQMBackupRecord *vanished = nil;
    [[WQMBackupService new] backupApp:app selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { vanished = record; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && vanished != nil, @"a source entry removed during the copy does not fail the backup");
    Check(vanished && ![NSFileManager.defaultManager fileExistsAtPath:[vanished.path stringByAppendingPathComponent:@"Library/Preferences/vanishing.plist"]],
          @"the removed entry is not in the backup");
    removeAfterCopy = nil;
    if (vanished) [NSFileManager.defaultManager removeItemAtPath:vanished.path error:nil];

    // A file that changes every time it is read is noted in the manifest; the backup keeps the last version read.
    NSString *busy = [containerRoot stringByAppendingPathComponent:@"Library/Preferences/busy.log"];
    Write(busy, @"log");
    keepChanging = busy; finished = NO;
    __block WQMBackupRecord *busyBackup = nil;
    [[WQMBackupService new] backupApp:app selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { busyBackup = record; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && busyBackup != nil, @"a file that keeps changing does not fail the backup");
    keepChanging = nil;
    NSDictionary *busyManifest = [NSDictionary dictionaryWithContentsOfFile:[busyBackup.path stringByAppendingPathComponent:@"manifest.plist"]];
    Check([busyManifest[@"ChangedDuringBackup"] isEqual:@[@"Library/Preferences/busy.log"]] &&
          [busyManifest[@"ChangedDuringBackupCount"] isEqual:@1], @"the file that kept changing is listed in the manifest");
    Check(busyBackup && [NSFileManager.defaultManager fileExistsAtPath:[busyBackup.path stringByAppendingPathComponent:@"Library/Preferences/busy.log"]],
          @"the backup keeps the last version of the changing file");
    if (busyBackup) [NSFileManager.defaultManager removeItemAtPath:busyBackup.path error:nil];
    [NSFileManager.defaultManager removeItemAtPath:busy error:nil];

    // A quick backup leaves out Library/Caches and says so in its manifest.
    finished = NO;
    __block WQMBackupRecord *quickBackup = nil;
    [[WQMBackupService new] backupApp:app selection:[WQMBackupScopeDescriptor descriptorForScope:WQMBackupScopeQuick] reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { quickBackup = record; finished = YES; if (error) fprintf(stderr, "quick backup error: %s\n", error.localizedDescription.UTF8String); }];
    Check(Wait(^BOOL{ return finished; }) && quickBackup != nil, @"a quick backup succeeds");
    NSDictionary *quickManifest = [NSDictionary dictionaryWithContentsOfFile:[quickBackup.path stringByAppendingPathComponent:@"manifest.plist"]];
    Check([quickManifest[@"ExcludedPaths"] isEqual:@[@"Library/Caches"]], @"the quick backup records that Library/Caches is left out");
    Check(quickBackup && ![NSFileManager.defaultManager fileExistsAtPath:[quickBackup.path stringByAppendingPathComponent:@"Library/Caches"]] &&
          [NSFileManager.defaultManager fileExistsAtPath:[quickBackup.path stringByAppendingPathComponent:@"Library/Preferences/value.txt"]] &&
          [NSFileManager.defaultManager fileExistsAtPath:[quickBackup.path stringByAppendingPathComponent:@"Documents/untouched.txt"]],
          @"the quick backup has Documents and Library but not Library/Caches");
    // Restoring a quick backup while Library/Caches has content: the backup left it out, so
    // comparisons with the app leave it out too (it used to fail as "changed after the safety backup").
    if (quickBackup) {
        __block BOOL quickVerified = NO;
        __block NSDictionary<NSString *, NSNumber *> *quickImpacts = nil;
        finished = NO;
        [WQMRestoreService inspectBackup:quickBackup targetApp:app
            completion:^(BOOL ok, NSDictionary<NSString *, NSNumber *> *result, NSString *message) { quickVerified = ok; quickImpacts = result; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && quickVerified &&
              [quickImpacts[@"Library"] isEqual:@(WQMRestorePartImpactUnchanged)] &&
              [quickImpacts[@"Documents"] isEqual:@(WQMRestorePartImpactUnchanged)],
              @"an unchanged app matches its quick backup although Library/Caches has content");
        __block BOOL quickRestored = NO;
        __block NSString *quickMessage = nil;
        finished = NO;
        [[WQMRestoreService new] restoreBackup:quickBackup toApp:app targetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) { quickRestored = success; quickMessage = message; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && quickRestored,
              [NSString stringWithFormat:@"a quick backup restores while Library/Caches has content (%@)", quickMessage]);
        Check([Read(document) isEqual:@"keep documents"], @"the quick restore brings Documents back");
        Write(sibling, @"keep cache");   // the restore replaced all of Library, caches included
    }
    if (quickBackup) [NSFileManager.defaultManager removeItemAtPath:quickBackup.path error:nil];
    gRunState = WQAppRunStateNotRunning;
    Check(backup.formatVersion == 3 && [backup.requestedParts isEqual:@[@"Library/Preferences"]], @"partial restore scope round-trips");
    __block NSURL *exportURL;
    finished = NO;
    WQMBackupArchiveService *archive = [WQMBackupArchiveService new];
    [archive prepareExportForBackup:backup completion:^(NSURL *url, NSError *error) { exportURL = url; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && exportURL != nil, @"custom backup exports with nested paths");
    finished = NO; __block WQMBackupRecord *imported;
    [archive importBackupAtURL:exportURL completion:^(WQMBackupRecord *record, NSError *error) { imported = record; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && [imported.requestedParts isEqual:backup.requestedParts], @"format 3 export/import preserves exact restore scope");
    if (exportURL) [NSFileManager.defaultManager removeItemAtURL:exportURL.URLByDeletingLastPathComponent error:nil];
    // Exported with a password (§8.1, §8.2): a plain backup is encrypted on the way out, and comes
    // back in as an encrypted backup of this device; a wrong password imports nothing.
    [WQMPasswordKey setIterationsForTesting:600000];
    __block NSError *sealedError = nil;
    finished = NO; exportURL = nil;
    [archive prepareSealedExportForBackup:backup password:@"export password" deviceKey:nil progress:nil
                               completion:^(NSURL *url, NSError *error) { exportURL = url; sealedError = error; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && exportURL && [WQMBackupArchiveService isSealedPackageAtURL:exportURL],
          [NSString stringWithFormat:@"a plain backup exports sealed with a password (%@)", sealedError]);
    NSURL *exportDir = [NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"ExportUnpacked.wqbackup"] isDirectory:YES];
    BOOL unpackedExport = exportURL && [WQMMigrationArchive unpackBackupFile:exportURL toNewDirectory:exportDir
                                                                 cancellation:[NSProgress discreteProgressWithTotalUnitCount:1] error:nil];
    Check(unpackedExport, @"the sealed export is a single-file archive that unpacks");
    NSArray *exportWraps = unpackedExport ? [WQMEncryptedBackup headerAtPath:exportDir.path][@"KeyWraps"] : nil;
    Check(exportWraps.count == 1 && [exportWraps.firstObject[@"Kind"] isEqual:@"password"] &&
          ![NSFileManager.defaultManager fileExistsAtPath:[exportDir.path stringByAppendingPathComponent:@"manifest.plist"]],
          @"the package holds only the password's wrap and no plaintext manifest");
    NSMutableData *importKey = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:nil];
    NSUInteger beforeImport = WQMBackupStore.allBackups.count;
    finished = NO; imported = nil;
    [archive importSealedBackupAtURL:exportURL password:@"not it at all" deviceKey:importKey keyVersion:WQMKeyStore.keyVersion progress:nil
                          completion:^(WQMBackupRecord *record, NSError *error) { imported = record; sealedError = error; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && !imported && [sealedError.domain isEqual:WQMSealedPackageErrorDomain] &&
          sealedError.code == WQMSealedPackageErrorWrongPassword && WQMBackupStore.allBackups.count == beforeImport,
          @"a wrong export password imports nothing");
    finished = NO;
    [archive importSealedBackupAtURL:exportURL password:@"export password" deviceKey:importKey keyVersion:WQMKeyStore.keyVersion progress:nil
                          completion:^(WQMBackupRecord *record, NSError *error) { imported = record; sealedError = error; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && imported.encrypted && imported.origin == WQMBackupOriginImported &&
          [imported.requestedParts isEqual:backup.requestedParts] && [imported.bundleIdentifier isEqual:backup.bundleIdentifier] &&
          [WQMEncryptedBackupReader readerForBackup:imported error:nil] && WQMBackupStore.allBackups.count == beforeImport + 1,
          [NSString stringWithFormat:@"the password package comes in as an encrypted backup of this device (%@)", sealedError]);
    finished = NO;
    __block WQMBackupRecord *twice = nil;
    [archive importSealedBackupAtURL:exportURL password:@"export password" deviceKey:importKey keyVersion:WQMKeyStore.keyVersion progress:nil
                          completion:^(WQMBackupRecord *record, NSError *error) { twice = record; sealedError = error; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && !twice && sealedError.code == WQMSealedPackageErrorAlreadyThere,
          @"the same package is not imported twice");
    // The encrypted one exported again: only its header changes, and it opens with the password.
    finished = NO;
    NSURL *again = nil;
    __block NSURL *againURL = nil;
    [archive prepareSealedExportForBackup:imported password:@"second password" deviceKey:importKey progress:nil
                               completion:^(NSURL *url, NSError *error) { againURL = url; sealedError = error; finished = YES; }];
    Wait(^BOOL{ return finished; });
    again = againURL;
    NSURL *againDir = [NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"AgainUnpacked.wqbackup"] isDirectory:YES];
    BOOL unpackedAgain = again && [WQMMigrationArchive unpackBackupFile:again toNewDirectory:againDir
                                                             cancellation:[NSProgress discreteProgressWithTotalUnitCount:1] error:nil];
    NSDictionary *againWrap = unpackedAgain ? [[WQMEncryptedBackup headerAtPath:againDir.path][@"KeyWraps"] firstObject] : nil;
    NSMutableData *againKey = againWrap ? [WQMPasswordKey keyFromPassword:@"second password" parameters:againWrap error:nil] : nil;
    Check(unpackedAgain && [WQMSealedPackage openPackageAtPath:againDir.path kind:@"password" wrappingKey:againKey error:nil] &&
          [[WQMEncryptedBackup headerAtPath:againDir.path][@"KeyWraps"] count] == 1,
          [NSString stringWithFormat:@"an encrypted backup exports with a password in place of this device's key (%@)", sealedError]);
    Check(![WQMSealedPackage passwordParametersAtPath:[base stringByAppendingPathComponent:@"nothing-here"]], @"no parameters from nothing");
    if (imported) [WQMBackupStore removeBackupAtPath:imported.path error:NULL];
    // A package from elsewhere does not say where it goes or what comes with it (§8.2): one that
    // names itself "../Escaped" is not moved out of the encrypted library, and one carrying files
    // of its own, or a link in place of a folder of blocks, is not kept.
    if (exportURL) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *libraryFolder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
        NSArray<NSString *> *(^library)(void) = ^NSArray<NSString *> *{
            return [[fm contentsOfDirectoryAtPath:libraryFolder error:nil] ?: @[] sortedArrayUsingSelector:@selector(compare:)];
        };
        NSArray<NSString *> *libraryBefore = library();
        WQMBackupRecord *(^take)(NSString *) = ^WQMBackupRecord *(NSString *path) {
            __block WQMBackupRecord *record = nil;
            __block BOOL answered = NO;
            sealedError = nil;
            BOOL isDir = NO;
            [fm fileExistsAtPath:path isDirectory:&isDir];
            [archive importSealedBackupAtURL:[NSURL fileURLWithPath:path isDirectory:isDir] password:@"export password" deviceKey:importKey
                                  keyVersion:WQMKeyStore.keyVersion progress:nil
                                  completion:^(WQMBackupRecord *taken, NSError *error) { record = taken; sealedError = error; answered = YES; }];
            Wait(^BOOL{ return answered; });
            return record;
        };
        // The same content and password, its header naming another place; K is wrapped again for
        // that name, as whoever made the package could do.
        NSString *escaping = [base stringByAppendingPathComponent:@"Escaping.wqbackup"];
        [fm copyItemAtPath:exportDir.path toPath:escaping error:nil];
        NSDictionary *honestHeader = [WQMEncryptedBackup headerAtPath:escaping];
        NSDictionary *honestWrap = [honestHeader[@"KeyWraps"] firstObject];
        NSMutableData *exportKey = honestWrap ? [WQMPasswordKey keyFromPassword:@"export password" parameters:honestWrap error:nil] : nil;
        WQMEncryptedBackup *honest = exportKey ? [WQMSealedPackage openPackageAtPath:escaping kind:@"password" wrappingKey:exportKey error:nil] : nil;
        NSDictionary *escapingWrap = honest ? [WQMEncryptedBackup wrapContentKey:honest.contentKey backupID:@"../Escaped" kind:@"password"
            wrappingKey:exportKey fields:@{@"KDF": honestWrap[@"KDF"], @"Normalization": honestWrap[@"Normalization"],
                                           @"Salt": honestWrap[@"Salt"], @"Iterations": honestWrap[@"Iterations"]} error:nil] : nil;
        NSMutableDictionary *escapingHeader = [honestHeader mutableCopy] ?: [NSMutableDictionary new];
        escapingHeader[@"BackupID"] = @"../Escaped";
        if (escapingWrap) escapingHeader[@"KeyWraps"] = @[escapingWrap];
        [[NSPropertyListSerialization dataWithPropertyList:escapingHeader format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]
            writeToFile:[escaping stringByAppendingPathComponent:@"header.plist"] atomically:YES];
        NSString *outside = [WQMBackupStore.backupRoot stringByAppendingPathComponent:@"Escaped"];
        WQMBackupRecord *escaped = take(escaping);
        Check(escapingWrap && !escaped && sealedError.code == WQMSealedPackageErrorInvalid && ![fm fileExistsAtPath:outside] &&
              [library() isEqualToArray:libraryBefore] && ![WQMEncryptedBackup isContainerAtPath:escaping],
              [NSString stringWithFormat:@"a package whose BackupID is not one this app gives is refused, and nothing lands outside the encrypted library (%@)", sealedError]);
        [fm removeItemAtPath:outside error:nil];
        // Files of its own beside the container's.
        NSString *carrying = [base stringByAppendingPathComponent:@"Carrying.wqbackup"];
        [fm copyItemAtPath:exportDir.path toPath:carrying error:nil];
        Write([carrying stringByAppendingPathComponent:@"manifest.plist"], @"not the container's");
        WQMBackupRecord *carried = take(carrying);
        Check(!carried && sealedError.code == WQMSealedPackageErrorInvalid && [library() isEqualToArray:libraryBefore],
              [NSString stringWithFormat:@"a package carrying files that are not the container's is refused (%@)", sealedError]);
        if (carried) [WQMBackupStore removeBackupAtPath:carried.path error:NULL];
        // A link where a folder of blocks should be, to that folder kept elsewhere: every byte still
        // checks out, and the link would move into the library with the rest.
        NSString *linking = [base stringByAppendingPathComponent:@"Linking.wqbackup"];
        [fm copyItemAtPath:exportDir.path toPath:linking error:nil];
        NSString *dataFolder = [linking stringByAppendingPathComponent:@"data"];
        NSString *blocks = nil;
        for (NSString *folder in [fm contentsOfDirectoryAtPath:dataFolder error:nil] ?: @[]) {
            NSString *path = [dataFolder stringByAppendingPathComponent:folder];
            if ([[fm contentsOfDirectoryAtPath:path error:nil] count]) { blocks = path; break; }
        }
        NSString *elsewhere = [base stringByAppendingPathComponent:@"blocks-kept-elsewhere"];
        BOOL linked = blocks && [fm moveItemAtPath:blocks toPath:elsewhere error:nil] && [fm createSymbolicLinkAtPath:blocks withDestinationPath:elsewhere error:nil];
        WQMBackupRecord *linkedIn = take(linking);
        Check(linked && !linkedIn && sealedError.code == WQMSealedPackageErrorInvalid && [library() isEqualToArray:libraryBefore],
              [NSString stringWithFormat:@"a package with a link in place of a folder of blocks is refused (linked %d, taken %d, %@)", linked, linkedIn != nil, sealedError]);
        if (linkedIn) [WQMBackupStore removeBackupAtPath:linkedIn.path error:NULL];
        // And the package as it was exported still comes in.
        WQMBackupRecord *untouched = take(exportURL.path);
        Check(untouched.encrypted && [WQMEncryptedBackupReader readerForBackup:untouched error:nil],
              [NSString stringWithFormat:@"the package as exported is still taken in (%@)", sealedError]);
        if (untouched) [WQMBackupStore removeBackupAtPath:untouched.path error:NULL];
        if (exportKey) [exportKey resetBytesInRange:NSMakeRange(0, exportKey.length)];
        for (NSString *path in @[escaping, carrying, linking, elsewhere]) [fm removeItemAtPath:path error:nil];
    }
    [NSFileManager.defaultManager removeItemAtURL:exportDir error:nil];
    if (againDir) [NSFileManager.defaultManager removeItemAtURL:againDir error:nil];
    if (exportURL) [NSFileManager.defaultManager removeItemAtURL:exportURL.URLByDeletingLastPathComponent error:nil];
    if (again) [NSFileManager.defaultManager removeItemAtURL:again.URLByDeletingLastPathComponent error:nil];
    [importKey resetBytesInRange:NSMakeRange(0, importKey.length)];
    Write(selected, @"new selected");
    finished = NO; __block BOOL restored = NO;
    [[WQMRestoreService new] restoreBackup:backup toApp:app targetConfirmedClosed:NO progress:nil completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; if (!success) fprintf(stderr, "restore error: %s\n", message.UTF8String); }];
    Check(Wait(^BOOL{ return finished; }) && restored, @"real restore service restores selected nested directory");
    Check([Read(selected) isEqual:@"old selected"], @"selected payload restored");
    Check([Read(sibling) isEqual:@"keep cache"] && [Read(document) isEqual:@"keep documents"], @"sibling and unselected roots untouched");
    // An app seen running stops the restore whatever the user says; one that
    // cannot be checked stops it too, until the user vouches that it is closed.
    Write(selected, @"new while running");
    gRunState = WQAppRunStateRunning; finished = NO; restored = YES;
    WQMRestoreService *refused = [WQMRestoreService new];
    [refused restoreBackup:backup toApp:app targetConfirmedClosed:YES progress:nil completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && !restored && [Read(selected) isEqual:@"new while running"], @"running target is refused even when confirmed closed");
    Check(refused.outcome == WQMRestoreOutcomeNotStarted && refused.reason.length, @"a refused restore says nothing was changed, and why");
    gRunState = WQAppRunStateUnknown; finished = NO; restored = YES;
    [[WQMRestoreService new] restoreBackup:backup toApp:app targetConfirmedClosed:NO progress:nil completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && !restored && [Read(selected) isEqual:@"new while running"], @"unknown target state is refused without the user's word");
    finished = NO; restored = NO;
    WQMRestoreService *vouched = [WQMRestoreService new];
    [vouched restoreBackup:backup toApp:app targetConfirmedClosed:YES progress:nil completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && restored && [Read(selected) isEqual:@"old selected"], @"unknown target state restores once the user confirms");
    Check(vouched.outcome == WQMRestoreOutcomeRestored && !vouched.reason && vouched.keptSafety.encrypted,
          @"a restore that worked says so and names its encrypted safety backup");
    gRunState = WQAppRunStateNotRunning;
    WQMBackupRecord *migrated = TestMigration(backup);
    NSString *newRoot = [base stringByAppendingPathComponent:@"ReinstalledContainer"];
    NSString *newSelected = [newRoot stringByAppendingPathComponent:@"Library/Preferences/value.txt"];
    Write(newSelected, @"fresh install");
    struct stat newStat = {0};
    Check(lstat(newRoot.fileSystemRepresentation, &newStat) == 0 &&
          (newStat.st_dev != st.st_dev || newStat.st_ino != st.st_ino), @"reinstalled fixture has a new container identity");
    WQMAppModel *reinstalled = [[WQMAppModel alloc] initWithBundleIdentifier:app.bundleIdentifier
        displayName:app.displayName containerPath:newRoot dataSize:1];
    reinstalled.accessAvailable = reinstalled.identityKnown = reinstalled.sizeKnown = YES;
    reinstalled.containerDevice = newStat.st_dev;
    reinstalled.containerInode = newStat.st_ino;
    finished = NO; restored = NO;
    Write([newRoot stringByAppendingPathComponent:@"Documents/preserved.txt"], @"keep fresh documents");
    [[WQMRestoreService new] restoreBackup:migrated ?: backup toApp:reinstalled targetConfirmedClosed:NO progress:nil
        completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && restored && [Read(newSelected) isEqual:@"old selected"],
          @"same bundle ID restores to a newly indexed container with a different identity");
    Check([Read([newRoot stringByAppendingPathComponent:@"Documents/preserved.txt"]) isEqual:@"keep fresh documents"],
          @"migration restore preserves fresh data outside the backed-up scope");
    WQMLoadProfileSetCurrent(WQMLoadProfileLowLoad);
    Write(selected, @"new low-load data");
    finished = NO; restored = NO;
    [[WQMRestoreService new] restoreBackup:backup toApp:app targetConfirmedClosed:NO progress:nil completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && restored && [Read(selected) isEqual:@"old selected"], @"partial restore works with reduced metadata verification");
    WQMLoadProfileSetCurrent(WQMLoadProfileStandard);
    Write(selected, @"before failing restore");
    failTargetCopies = 1; finished = NO; restored = YES;
    WQMRestoreService *failing = [WQMRestoreService new];
    NSMutableSet<NSNumber *> *stagesHeard = [NSMutableSet new];
    failing.stageHandler = ^(WQMRestoreStage stage, double fraction) { [stagesHeard addObject:@(stage)]; };
    [failing restoreBackup:backup toApp:app targetConfirmedClosed:NO progress:nil completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && !restored, @"injected partial apply is reported as failure");
    Check(failing.outcome == WQMRestoreOutcomeRolledBack && [failing.reason isEqualToString:@"injected apply failure"] && failing.keptSafety,
          @"a failed write that was put back says so, with the short reason and the kept safety backup");
    Check([stagesHeard containsObject:@(WQMRestoreStageSafety)] && [stagesHeard containsObject:@(WQMRestoreStageWrite)],
          @"the restore sheet hears the safety and write stages");
    Check([Read(selected) isEqual:@"before failing restore"], @"automatic safety backup rolls selected subtree back");
    Check([Read(sibling) isEqual:@"keep cache"] && [Read(document) isEqual:@"keep documents"], @"rollback does not widen the directory scope");
    Check([WQMRestoreService activeRecoverySummary] == nil, @"successful rollback clears recovery journal");
    // A preflight check cannot tell whether the app restarted while the copy ran.
    for (NSNumber *state in @[@(WQAppRunStateRunning), @(WQAppRunStateUnknown)]) {
        Write(selected, @"before interrupted write");
        stateAfterCopyFailure = state.integerValue;
        failTargetCopies = 1;
        finished = NO;
        WQMRestoreService *interrupted = [WQMRestoreService new];
        [interrupted restoreBackup:backup toApp:app targetConfirmedClosed:(state.integerValue == WQAppRunStateRunning)
                          progress:nil completion:^(BOOL success, NSString *message, NSError *error) { finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && interrupted.outcome == WQMRestoreOutcomeRollbackFailed &&
              [WQMRestoreService activeRecoverySummary] && ![Read(selected) isEqual:@"before interrupted write"],
              @"unsafe automatic rollback must leave the target alone and keep the journal");
        gRunState = stateAfterCopyFailure = WQAppRunStateNotRunning;
        finished = NO;
        [WQMRestoreService recoverActiveRecoveryWithTargetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && restored && ![WQMRestoreService activeRecoverySummary] &&
              [Read(selected) isEqual:@"before interrupted write"], @"after close, the retained safety copy restores the original");
    }
    Write(selected, @"before manual recovery");
    failTargetCopies = 2; finished = NO;
    [[WQMRestoreService new] restoreBackup:backup toApp:app targetConfirmedClosed:NO progress:nil completion:^(BOOL success, NSString *message, NSError *error) { finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && [WQMRestoreService activeRecoverySummary] != nil, @"failed apply and rollback retain a recoverable journal");
    finished = NO; __block BOOL recovered = NO;
    [WQMRestoreService recoverActiveRecoveryWithTargetConfirmedClosed:NO progress:nil completion:^(BOOL success, NSString *message, NSError *error) { recovered = success; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && recovered, @"manual journal recovery supports nested custom selections");
    Check([Read(selected) isEqual:@"before manual recovery"] && [Read(sibling) isEqual:@"keep cache"], @"manual recovery preserves the exact recorded scope");
    Check([WQMRestoreService activeRecoverySummary] == nil, @"manual recovery clears its journal");
    // A linked parent must fail before backup publication or target mutation.
    [NSFileManager.defaultManager moveItemAtPath:[containerRoot stringByAppendingPathComponent:@"Library"] toPath:[base stringByAppendingPathComponent:@"MovedLibrary"] error:nil];
    [NSFileManager.defaultManager createSymbolicLinkAtPath:[containerRoot stringByAppendingPathComponent:@"Library"] withDestinationPath:[base stringByAppendingPathComponent:@"MovedLibrary"] error:nil];
    finished = NO; __block WQMBackupRecord *linked;
    [[WQMBackupService new] backupApp:app selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { linked = record; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && linked == nil, @"linked selection ancestors rejected by backup service");
    // A preview uses requested paths, even if the backup had no payload for one of them.
    NSString *absent = [containerRoot stringByAppendingPathComponent:@"Documents/Absent"];
    NSString *unknown = [containerRoot stringByAppendingPathComponent:@"Documents/Unreadable"];
    WQMBackupScopeDescriptor *wideSelection = [WQMBackupScopeDescriptor descriptorForPaths:
        @[@"Documents/Absent", @"Documents/Unreadable", @"Documents/Included"]];
    NSString *included = [containerRoot stringByAppendingPathComponent:@"Documents/Included/value.txt"];
    Write(included, @"saved");
    finished = NO;
    __block WQMBackupRecord *wideBackup;
    [[WQMBackupService new] backupApp:app selection:wideSelection reason:@"" progress:nil
        completion:^(WQMBackupRecord *record, NSError *error) { wideBackup = record; finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && wideBackup.parts.count == 1 && wideBackup.requestedParts.count == 3,
          @"backup manifest preserves requested but absent paths");
    Write(included, @"current");
    Write([absent stringByAppendingPathComponent:@"created-later.txt"], @"new");
    Write(unknown, @"file instead of directory");
    __block BOOL verified = NO;
    __block NSDictionary<NSString *, NSNumber *> *impacts;
    void (^inspect)(void) = ^{
        finished = NO;
        [WQMRestoreService inspectBackup:wideBackup targetApp:app
            completion:^(BOOL ok, NSDictionary<NSString *, NSNumber *> *result, NSString *message) {
            verified = ok; impacts = result; finished = YES;
        }];
    };
    if (wideBackup) {
        inspect();
        Check(Wait(^BOOL{ return finished; }) && verified, @"preview verifies backup contents");
        Check([impacts[@"Documents/Absent"] isEqual:@(WQMRestorePartImpactClear)], @"preview shows that a requested but absent backup path will be cleared");
        Check([impacts[@"Documents/Included"] isEqual:@(WQMRestorePartImpactReplace)], @"changed bytes are shown as replacement");
        Check([impacts[@"Documents/Unreadable"] isEqual:@(WQMRestorePartImpactUnknown)], @"non-directory target is shown as unknown");
        Check(impacts[@"Documents/untouched.txt"] == nil && [Read(document) isEqual:@"keep documents"], @"preview leaves unrelated content alone");
        [NSFileManager.defaultManager removeItemAtPath:unknown error:nil];
        finished = NO; restored = NO;
        [[WQMRestoreService new] restoreBackup:wideBackup toApp:app targetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) { restored = success; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && restored, @"restore succeeds after the unavailable path is addressed");
        Check(![NSFileManager.defaultManager fileExistsAtPath:[absent stringByAppendingPathComponent:@"created-later.txt"]],
              @"the scope identified as clearing actually clears");
        Check([Read(included) isEqual:@"saved"] && [Read(document) isEqual:@"keep documents"], @"restore replaces only the selected scope");
        inspect();
        Check(Wait(^BOOL{ return finished; }) && verified &&
              [impacts[@"Documents/Included"] isEqual:@(WQMRestorePartImpactUnchanged)] &&
              [impacts[@"Documents/Absent"] isEqual:@(WQMRestorePartImpactEmpty)], @"preview reports matching and empty paths after restore");
        Write([wideBackup.path stringByAppendingPathComponent:@"Documents/Included/value.txt"], @"tampered");
        inspect();
        Check(Wait(^BOOL{ return finished; }) && !verified && impacts.count == 0, @"changed backup bytes fail verification");
    }
    {
        // A finished restore moves its safety backup from staging into the library, encrypted,
        // registered as safety with its RestoreID (§9.1 step 6, §9.3).
        NSUInteger safeties = 0, sealedSafeties = 0;
        for (WQMBackupRecord *record in [WQMBackupStore allBackups]) {
            if (record.origin != WQMBackupOriginSafety) continue;
            safeties++;
            WQMBackupRegistryEntry *entry = [WQMBackupRegistry entryForPath:record.path];
            if (record.encrypted && [[NSUUID alloc] initWithUUIDString:entry.safetyFor ?: @""]) sealedSafeties++;
        }
        Check(safeties > 0 && sealedSafeties == safeties,
              @"restores keep their safety backups in the library, encrypted and registered with the RestoreID");
        NSPredicate *restoreStaging = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'Restore-' OR SELF BEGINSWITH 'Safety-'"];
        Check([[NSFileManager.defaultManager contentsOfDirectoryAtPath:WQMBackupStorage.stagingPath error:nil]
                  filteredArrayUsingPredicate:restoreStaging].count == 0, @"finished restores leave nothing in staging");

        // An encrypted backup: container in _encrypted, registered, listed without a key, deletable.
        // Its own container: the cases above leave links and moved folders in the shared one.
        NSString *sealedRoot = [base stringByAppendingPathComponent:@"SealedContainer"];
        containerRoot = sealedRoot;
        Write([sealedRoot stringByAppendingPathComponent:@"Library/Preferences/value.txt"], @"sealed value");
        struct stat sealedStat; lstat(sealedRoot.fileSystemRepresentation, &sealedStat);
        WQMAppModel *sealedApp = [[WQMAppModel alloc] initWithBundleIdentifier:@"com.fixture.sealed" displayName:@"Fixture"
                                                               containerPath:sealedRoot dataSize:1];
        sealedApp.accessAvailable = sealedApp.identityKnown = sealedApp.sizeKnown = YES;
        sealedApp.containerDevice = sealedStat.st_dev; sealedApp.containerInode = sealedStat.st_ino;
        WQMBackupService *service = [WQMBackupService new];
        service.encrypt = YES;
        __block WQMBackupRecord *sealed = nil;
        finished = NO;
        [service backupApp:sealedApp selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) {
            sealed = record; finished = YES;
            if (error) fprintf(stderr, "encrypted backup error: %s\n", error.localizedDescription.UTF8String);
        }];
        Check(Wait(^BOOL{ return finished; }) && sealed.encrypted, @"an encrypted backup is written");
        if (sealed) {
        Check([sealed.path.stringByDeletingLastPathComponent isEqualToString:[backupRoot stringByAppendingPathComponent:@"_encrypted"]] &&
              [WQMBackupStore isEncryptedBackupAtPath:sealed.path], @"it is a container under _encrypted");
        Check(![NSFileManager.defaultManager fileExistsAtPath:[sealed.path stringByAppendingPathComponent:@"manifest.plist"]],
              @"no plaintext manifest is left in it");
        Check(![NSFileManager.defaultManager fileExistsAtPath:[backupRoot stringByAppendingPathComponent:@"com.fixture.sealed"]],
              @"no empty app folder is made in the library for an encrypted backup");
        NSArray *staged = [NSFileManager.defaultManager contentsOfDirectoryAtPath:WQMBackupStorage.stagingPath error:nil];
        Check([staged filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH '.incomplete-'"]].count == 0,
              @"the plaintext staging copy is removed");
        WQMBackupRecord *listed = nil;
        for (WQMBackupRecord *record in [WQMBackupStore allBackups]) if ([record.path isEqual:sealed.path]) listed = record;
        Check(listed.encrypted && listed.origin == WQMBackupOriginLocal && [listed.displayName isEqual:@"Fixture"] &&
              [listed.bundleIdentifier isEqual:@"com.fixture.sealed"] && listed.totalBytes == sealed.totalBytes,
              @"the list shows it from the registry, without decrypting");
        NSMutableData *deviceKey = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:nil];
        WQMEncryptedBackup *opened = [WQMEncryptedBackup openAtPath:sealed.path deviceKey:deviceKey error:nil];
        Check([opened.summary[@"BundleID"] isEqual:@"com.fixture.sealed"] && [opened verifyWithProgress:nil error:nil],
              @"it opens with the device key and verifies");
        // Changed on disk: no longer the registered backup.
        NSString *summaryPath = [sealed.path stringByAppendingPathComponent:@"summary.enc"];
        NSData *original = [NSData dataWithContentsOfFile:summaryPath];
        NSMutableData *touched = [original mutableCopy];
        ((uint8_t *)touched.mutableBytes)[touched.length - 1] ^= 1;
        [touched writeToFile:summaryPath atomically:YES];
        Check([WQMBackupRecord encryptedRecordAtPath:sealed.path].origin == WQMBackupOriginUnverified &&
              [[WQMBackupRecord encryptedRecordAtPath:sealed.path].displayName isEqual:@"已加密的备份"],
              @"a changed container is unverified and shows nothing about itself");
        [original writeToFile:summaryPath atomically:YES];
        // Lost from the registry (S4 review): this device's key opens it, so it is read and listed
        // again with its app, as imported (never as a safety backup); one another key made stays
        // a placeholder.
        WQMBackupRegistryEntry *sealedRegistered = [WQMBackupRegistry entryForPath:sealed.path];
        [WQMBackupRegistry removeEntryForPath:sealed.path];
        Check([WQMBackupRecord encryptedRecordAtPath:sealed.path].bundleIdentifier.length == 0, @"an unregistered container is a placeholder");
        NSMutableData *foreignKey = [[WQMCrypto randomBytes:32 error:nil] mutableCopy];
        NSString *foreign = [WQMEncryptedBackup writeFromDirectory:sealedRoot parts:@[@"Library"] summary:opened.summary
                                                         deviceKey:foreignKey keyVersion:1 library:backupRoot
                                                           staging:WQMBackupStorage.stagingPath stats:nil progress:nil error:nil];
        NSUInteger adopted = [WQMEncryptedBackupReader adoptUnregisteredBackupsWithDeviceKey:nil];
        WQMBackupRecord *back = [WQMBackupRecord encryptedRecordAtPath:sealed.path];
        Check(foreign && adopted == 1 && back.origin == WQMBackupOriginImported && [back.bundleIdentifier isEqual:@"com.fixture.sealed"] &&
              [back.displayName isEqual:@"Fixture"] && back.totalBytes == sealed.totalBytes && !back.safetyFor &&
              ![WQMBackupRegistry entryForPath:sealed.path].safetyFor,
              [NSString stringWithFormat:@"an unregistered container this key opens is listed again as imported (%lu)", (unsigned long)adopted]);
        Check([WQMBackupRecord encryptedRecordAtPath:foreign].bundleIdentifier.length == 0 &&
              [WQMEncryptedBackupReader adoptUnregisteredBackupsWithDeviceKey:nil] == 0,
              @"one made with another key stays a placeholder, and nothing is read twice");
        if (foreign) [WQMBackupStore removeBackupAtPath:foreign error:NULL];
        [WQMBackupRegistry registerEntry:sealedRegistered];
        // Restoring it (§9.1): decrypted into staging and checked, with a safety backup first.
        NSString *sealedValue = [sealedRoot stringByAppendingPathComponent:@"Library/Preferences/value.txt"];
        Write(sealedValue, @"changed after the backup");
        __block BOOL inspected = NO;
        __block NSDictionary<NSString *, NSNumber *> *sealedImpacts = nil;
        finished = NO;
        [WQMRestoreService inspectBackup:listed targetApp:sealedApp
            completion:^(BOOL ok, NSDictionary<NSString *, NSNumber *> *result, NSString *message) {
            inspected = ok; sealedImpacts = result; finished = YES;
        }];
        Check(Wait(^BOOL{ return finished; }) && inspected &&
              [sealedImpacts[@"Library/Preferences"] isEqual:@(WQMRestorePartImpactReplace)] &&
              [listed.parts isEqual:@[@"Library/Preferences"]],
              @"the workbench check decrypts and verifies an encrypted backup and lists its parts");
        __block BOOL restoredEncrypted = NO;
        finished = NO;
        [[WQMRestoreService new] restoreBackup:listed toApp:sealedApp targetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) {
            restoredEncrypted = success; finished = YES;
            if (!success) fprintf(stderr, "encrypted restore error: %s\n", message.UTF8String);
        }];
        Check(Wait(^BOOL{ return finished; }) && restoredEncrypted && [Read(sealedValue) isEqual:@"sealed value"],
              @"an encrypted backup restores");
        Check([[NSFileManager.defaultManager contentsOfDirectoryAtPath:WQMBackupStorage.stagingPath error:nil]
                  filteredArrayUsingPredicate:restoreStaging].count == 0,
              @"neither the decrypted copy nor the staged safety backup is left in staging");
        WQMBackupRecord *keptSafety = nil;
        for (WQMBackupRecord *record in [WQMBackupStore allBackups]) {
            if (record.encrypted && record.origin == WQMBackupOriginSafety && [record.bundleIdentifier isEqual:@"com.fixture.sealed"]) keptSafety = record;
        }
        Check(keptSafety && [[NSUUID alloc] initWithUUIDString:[WQMBackupRegistry entryForPath:keptSafety.path].safetyFor ?: @""],
              @"the safety backup of an encrypted restore is encrypted into the library with its RestoreID");

        // Attributes that could not be set are named in the result; the restore still succeeds.
        [WQMEncryptedBackup setAttributeFailureHookForTesting:^BOOL(NSString *path) { return [path hasSuffix:@"value.txt"]; }];
        Write(sealedValue, @"changed again");
        __block NSString *attributeMessage = nil;
        finished = NO; restoredEncrypted = NO;
        [[WQMRestoreService new] restoreBackup:listed toApp:sealedApp targetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) { restoredEncrypted = success; attributeMessage = message; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && restoredEncrypted && [Read(sealedValue) isEqual:@"sealed value"] &&
              [attributeMessage containsString:@"Library/Preferences/value.txt"],
              @"entries whose attributes were not set back are listed in the restore result");
        [WQMEncryptedBackup setAttributeFailureHookForTesting:nil];

        // A changed block: refused before the app is touched.
        NSString *blocks = [sealed.path stringByAppendingPathComponent:@"data"];
        NSString *block = nil;
        for (NSString *leaf in [NSFileManager.defaultManager subpathsOfDirectoryAtPath:blocks error:nil]) {
            BOOL directory = NO;
            NSString *candidate = [blocks stringByAppendingPathComponent:leaf];
            if ([NSFileManager.defaultManager fileExistsAtPath:candidate isDirectory:&directory] && !directory) { block = candidate; break; }
        }
        NSData *blockData = block ? [NSData dataWithContentsOfFile:block] : nil;
        Check(blockData.length > 0, @"the encrypted backup has a data block");
        if (blockData.length) {
            NSMutableData *flipped = [blockData mutableCopy];
            ((uint8_t *)flipped.mutableBytes)[flipped.length - 1] ^= 1;
            [flipped writeToFile:block atomically:YES];
            Write(sealedValue, @"must stay");
            finished = NO; restoredEncrypted = YES;
            [[WQMRestoreService new] restoreBackup:listed toApp:sealedApp targetConfirmedClosed:NO progress:nil
                completion:^(BOOL success, NSString *message, NSError *error) { restoredEncrypted = success; finished = YES; }];
            Check(Wait(^BOOL{ return finished; }) && !restoredEncrypted && [Read(sealedValue) isEqual:@"must stay"],
                  @"a changed encrypted backup is refused and the app is left alone");
            [blockData writeToFile:block atomically:YES];
            Check([[NSFileManager.defaultManager contentsOfDirectoryAtPath:WQMBackupStorage.stagingPath error:nil]
                      filteredArrayUsingPredicate:restoreStaging].count == 0, @"a refused restore leaves nothing in staging");
        }

        // Apply and rollback both fail: the journal names a RestoreID and the safety backup
        // waits in Staging/Safety-<RestoreID>.
        failTargetCopies = 2; finished = NO;
        [[WQMRestoreService new] restoreBackup:listed toApp:sealedApp targetConfirmedClosed:NO progress:nil
            completion:^(BOOL success, NSString *message, NSError *error) { finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && [WQMRestoreService activeRecoverySummary] != nil,
              @"an interrupted encrypted restore keeps its journal");
        NSString *recoveryRoot = [base stringByAppendingPathComponent:@"Recovery"];
        NSString *journalFile = nil;
        NSDictionary *journal = nil;
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:recoveryRoot error:nil]) {
            NSDictionary *candidate = [NSDictionary dictionaryWithContentsOfFile:[recoveryRoot stringByAppendingPathComponent:name]];
            if ([candidate[@"State"] isEqual:@"Active"]) { journal = candidate; journalFile = [recoveryRoot stringByAppendingPathComponent:name]; }
        }
        NSString *restoreID = journal[@"RestoreID"];
        NSString *stagedSafety = restoreID ? [WQMBackupStorage.stagingPath stringByAppendingPathComponent:[@"Safety-" stringByAppendingString:restoreID]] : nil;
        Check(stagedSafety && [NSFileManager.defaultManager fileExistsAtPath:stagedSafety],
              @"the journal's RestoreID names the safety backup waiting in staging");
        __block BOOL recovered = YES;
        void (^recover)(void) = ^{
            finished = NO; recovered = YES;
            [WQMRestoreService recoverActiveRecoveryWithTargetConfirmedClosed:NO progress:nil
                completion:^(BOOL success, NSString *message, NSError *error) { recovered = success; finished = YES; }];
        };
        if (stagedSafety) {
            // Not in the registry (put there by someone else): not a rollback source.
            WQMBackupRegistryEntry *stagedEntry = [WQMBackupRegistry entryForPath:stagedSafety];
            [WQMBackupRegistry removeEntryForPath:stagedSafety];
            recover();
            Check(Wait(^BOOL{ return finished; }) && !recovered && [WQMRestoreService activeRecoverySummary] != nil,
                  @"a staged safety backup the registry does not list is refused");
            if (stagedEntry) [WQMBackupRegistry registerEntry:stagedEntry];
            // The journal says where to look only through its RestoreID: another one finds nothing.
            NSMutableDictionary *forged = [journal mutableCopy];
            forged[@"RestoreID"] = NSUUID.UUID.UUIDString;
            [forged writeToFile:journalFile atomically:YES];
            recover();
            Check(Wait(^BOOL{ return finished; }) && !recovered, @"a journal with another RestoreID finds no safety backup");
            [journal writeToFile:journalFile atomically:YES];
            // A safety backup whose manifest names another restore is refused too.
            NSString *manifestPath = [stagedSafety stringByAppendingPathComponent:@"manifest.plist"];
            NSData *manifestBytes = [NSData dataWithContentsOfFile:manifestPath];
            NSMutableDictionary *other = [[NSDictionary dictionaryWithContentsOfFile:manifestPath] mutableCopy];
            other[@"SafetyFor"] = NSUUID.UUID.UUIDString;
            [other writeToFile:manifestPath atomically:YES];
            recover();
            Check(Wait(^BOOL{ return finished; }) && !recovered, @"a safety backup made for another restore is refused");
            [manifestBytes writeToFile:manifestPath atomically:YES];
            // Registered, its own RestoreID, this container: the rollback goes through.
            recover();
            Check(Wait(^BOOL{ return finished; }) && recovered && [Read(sealedValue) isEqual:@"must stay"] &&
                  [WQMRestoreService activeRecoverySummary] == nil, @"the interrupted encrypted restore rolls back from its staged safety backup");
            Check(![NSFileManager.defaultManager fileExistsAtPath:stagedSafety],
                  @"after the rollback the safety backup moves out of staging");
        }

        // Stopped after a restore was committed but before its safety backup moved: the next
        // repair (or restore) finishes the move first.
        NSString *committedID = NSUUID.UUID.UUIDString;
        NSString *committedSafety = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:[@"Safety-" stringByAppendingString:committedID]];
        WQMBackupService *safetyService = [WQMBackupService new];
        safetyService.origin = WQMBackupOriginSafety;
        safetyService.safetyFor = committedID;
        safetyService.destinationPath = committedSafety;
        finished = NO;
        [safetyService backupApp:sealedApp selection:selection reason:@"恢复前自动安全备份" progress:nil
            completion:^(WQMBackupRecord *record, NSError *error) { finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && [NSFileManager.defaultManager fileExistsAtPath:committedSafety],
              @"a staged safety backup is written where it is asked to go");
        NSString *committedJournal = [recoveryRoot stringByAppendingPathComponent:@"committed.plist"];
        [@{@"Format": @"WQMRestoreJournal", @"State": @"Committed", @"RestoreID": committedID, @"BundleID": @"com.fixture.sealed"}
            writeToFile:committedJournal atomically:YES];
        recover();
        Check(Wait(^BOOL{ return finished; }) && !recovered, @"with nothing interrupted, repair has nothing to roll back");
        BOOL promoted = NO;
        for (WQMBackupRecord *record in [WQMBackupStore allBackups]) {
            if (record.origin == WQMBackupOriginSafety && [[WQMBackupRegistry entryForPath:record.path].safetyFor isEqual:committedID]) promoted = YES;
        }
        Check(promoted && ![NSFileManager.defaultManager fileExistsAtPath:committedSafety] &&
              ![NSFileManager.defaultManager fileExistsAtPath:committedJournal],
              @"a committed journal's staged safety backup is moved into the library and the journal removed");

        // Only the newest safety backup of an app is kept, counted from the registry.
        [WQMStorageService pruneSafetyBackupsKeeping:1 excluding:[NSSet set] deletedBytes:NULL];
        NSUInteger sealedSafeties = 0;
        for (WQMBackupRecord *record in [WQMBackupStore allBackups]) {
            if (record.origin == WQMBackupOriginSafety && [record.bundleIdentifier isEqual:@"com.fixture.sealed"]) sealedSafeties++;
        }
        Check(sealedSafeties == 1, @"encrypted safety backups are pruned to the newest one");
        // Reading on demand (§9.2): what is in it, one file decrypted, hashes, a check, a new note.
        [WQMEncryptedBackupReader setTemporaryRootForTesting:[base stringByAppendingPathComponent:@"ReaderTmp"]];
        NSError *readError = nil;
        WQMEncryptedBackupReader *reader = [WQMEncryptedBackupReader readerForBackup:listed error:&readError];
        WQMEncryptedEntry *valueEntry = [reader entryAtPath:@"Library/Preferences/value.txt" error:nil];
        Check(reader && valueEntry, [NSString stringWithFormat:@"the reader opens an encrypted backup and finds a file (%@)", readError]);
        NSURL *single = valueEntry ? [reader temporaryCopyOfEntry:valueEntry error:nil] : nil;
        Check([[NSString stringWithContentsOfURL:single encoding:NSUTF8StringEncoding error:nil] isEqual:@"sealed value"] &&
              [single.lastPathComponent isEqual:@"value.txt"], @"one file comes out decrypted, under its own name");
        Check([reader fileHashesWithError:nil][@"Library/Preferences/value.txt"].length == 32, @"plaintext hashes come from the file table");
        Check([reader verifyWithProgress:nil error:nil] && [WQMBackupStore contentVerifiedAtForPath:listed.path] != nil,
              @"checking an encrypted backup records the pass");
        NSString *readerFolder = single.path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        [reader discardTemporaryCopies];
        Check(readerFolder.length && ![NSFileManager.defaultManager fileExistsAtPath:readerFolder], @"temporary copies go with the reader");
        Check([WQMEncryptedBackupReader updateBackup:listed note:@"before the trip" protected:YES error:&readError],
              [NSString stringWithFormat:@"an encrypted backup takes a new note (%@)", readError]);
        WQMBackupRecord *edited = [WQMBackupRecord encryptedRecordAtPath:listed.path];
        Check(edited.origin == WQMBackupOriginLocal && [edited.note isEqual:@"before the trip"] && edited.protectedBackup &&
              [[WQMEncryptedBackupReader readerForBackup:edited error:nil].summary[@"Note"] isEqual:@"before the trip"],
              @"the note is in the encrypted summary and the backup stays registered as made here");
        NSString *current = listed.manifestFingerprint;
        listed.manifestFingerprint = @"stale";
        Check(![WQMEncryptedBackupReader updateBackup:listed note:@"x" protected:NO error:nil], @"a stale record is not written over");
        listed.manifestFingerprint = current;
        Check([WQMEncryptedBackupReader updateBackup:listed note:@"" protected:NO error:nil], @"and the protection comes off again");
        // An existing unencrypted backup encrypted in place: checked, sealed, read back,
        // registered as it was, and only then the plaintext goes.
        WQMBackupService *plainService = [WQMBackupService new];
        plainService.encrypt = NO;
        __block WQMBackupRecord *plainCopy = nil;
        finished = NO;
        [plainService backupApp:sealedApp selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { plainCopy = record; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && plainCopy && !plainCopy.encrypted, @"an unencrypted backup to encrypt later");
        __block WQMBackupRecord *nowSealed = nil;
        __block NSError *sealError = nil;
        __block double lastFraction = 0;
        finished = NO;
        [WQMBackupService encryptExistingBackup:plainCopy progress:^(double fraction) { lastFraction = fraction; }
                                     completion:^(WQMBackupRecord *record, NSError *error) { nowSealed = record; sealError = error; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && nowSealed.encrypted && lastFraction == 1,
              [NSString stringWithFormat:@"an existing backup is encrypted (%@)", sealError.localizedDescription]);
        Check(nowSealed && ![NSFileManager.defaultManager fileExistsAtPath:plainCopy.path] && ![WQMBackupRegistry entryForPath:plainCopy.path],
              @"its plaintext and registry row are gone");
        Check([WQMBackupRecord encryptedRecordAtPath:nowSealed.path].origin == WQMBackupOriginLocal &&
              [WQMBackupStore contentVerifiedAtForPath:nowSealed.path] != nil, @"it stays a backup made here, checked");
        WQMEncryptedBackupReader *sealedReader = nowSealed ? [WQMEncryptedBackupReader readerForBackup:[WQMBackupRecord encryptedRecordAtPath:nowSealed.path] error:nil] : nil;
        WQMEncryptedEntry *sealedEntry = [sealedReader entryAtPath:@"Library/Preferences/value.txt" error:nil];
        NSURL *sealedCopy = sealedEntry ? [sealedReader temporaryCopyOfEntry:sealedEntry error:nil] : nil;
        Check(sealedCopy && [[NSString stringWithContentsOfURL:sealedCopy encoding:NSUTF8StringEncoding error:nil] isEqual:Read(sealedValue)],
              @"what comes out is what went in");
        [sealedReader discardTemporaryCopies];
        // The file pages see an encrypted backup through its file table (S4b-3): every file with its
        // plaintext digest, so comparing needs no decryption; one file comes out on request.
        WQMBackupRecord *sealedRecord = nowSealed ? [WQMBackupRecord encryptedRecordAtPath:nowSealed.path] : nil;
        NSString *catalogFailure = nil;
        WQMFileCatalog *sealedCatalog = sealedRecord ? [WQMEncryptedCatalog catalogForBackup:sealedRecord error:&catalogFailure] : nil;
        WQMFileEntry *sealedFile = nil;
        for (WQMFileEntry *file in sealedCatalog.files) if ([file.relativePath isEqual:@"Library/Preferences/value.txt"]) sealedFile = file;
        Check(sealedCatalog.complete && sealedFile && sealedFile.contentDigest.length == 32 && sealedFile.bytes == Read(sealedValue).length,
              [NSString stringWithFormat:@"an encrypted backup lists its files with their digests (%@)", catalogFailure]);
        NSArray *sameChanges = sealedCatalog ? [WQMFileCatalog compareOlder:sealedCatalog newer:sealedCatalog exact:YES
                                                               cancellation:[WQMFileCatalogCancellation new]] : nil;
        Check(sameChanges && sameChanges.count == 0, @"an encrypted backup compared with itself by content shows no change");
        NSURL *outside = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        Check(sealedRecord && [WQMEncryptedCatalog copyFile:@"Library/Preferences/value.txt" ofBackup:sealedRecord toURL:outside error:nil] &&
              [[NSString stringWithContentsOfURL:outside encoding:NSUTF8StringEncoding error:nil] isEqual:Read(sealedValue)],
              @"one file of an encrypted backup comes out decrypted");
        [NSFileManager.defaultManager removeItemAtURL:outside error:nil];
        // The plaintext cannot be moved out (its folder is read-only): the encrypted one is kept,
        // the plaintext stays listed and registered, and the person is told.
        __block WQMBackupRecord *stuckPlain = nil;
        finished = NO;
        [plainService backupApp:sealedApp selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { stuckPlain = record; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && stuckPlain, @"an unencrypted backup whose folder will be read-only");
        if (stuckPlain) {
            NSString *folder = stuckPlain.path.stringByDeletingLastPathComponent;
            [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0555} ofItemAtPath:folder error:nil];
            finished = NO; nowSealed = nil; sealError = nil;
            [WQMBackupService encryptExistingBackup:stuckPlain progress:nil
                                         completion:^(WQMBackupRecord *record, NSError *error) { nowSealed = record; sealError = error; finished = YES; }];
            Check(Wait(^BOOL{ return finished; }) && nowSealed.encrypted && sealError.localizedDescription.length &&
                  [NSFileManager.defaultManager fileExistsAtPath:stuckPlain.path] && [WQMBackupRegistry entryForPath:stuckPlain.path],
                  @"a plaintext that cannot be removed is reported, and stays listed and registered");
            [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:folder error:nil];
        }
        // One whose content no longer matches its manifest is left as it is.
        __block WQMBackupRecord *damagedPlain = nil;
        finished = NO;
        [plainService backupApp:sealedApp selection:selection reason:@"" progress:nil completion:^(WQMBackupRecord *record, NSError *error) { damagedPlain = record; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && damagedPlain, @"another unencrypted backup");
        if (damagedPlain) {
            Write([damagedPlain.path stringByAppendingPathComponent:@"Library/Preferences/value.txt"], @"changed inside the backup");
            NSString *sealedFolder = [WQMBackupStore.backupRoot stringByAppendingPathComponent:@"_encrypted"];
            NSUInteger containersBefore = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:sealedFolder error:nil] count];
            finished = NO; nowSealed = nil;
            [WQMBackupService encryptExistingBackup:damagedPlain progress:nil
                                         completion:^(WQMBackupRecord *record, NSError *error) { nowSealed = record; finished = YES; }];
            Check(Wait(^BOOL{ return finished; }) && !nowSealed && [NSFileManager.defaultManager fileExistsAtPath:damagedPlain.path],
                  @"a backup that does not match its manifest is not encrypted and is kept");
            Check([[NSFileManager.defaultManager contentsOfDirectoryAtPath:sealedFolder error:nil] count] == containersBefore,
                  @"what was encrypted alongside the failed check is not kept");
        }
        // Resetting the key (§5.6). First what must not cost a backup: one whose header cannot
        // be rewritten just now (a full disk), and a next key that cannot be read just now.
        NSArray<NSString *> *(^opening)(void) = ^NSArray<NSString *> *{
            NSMutableArray<NSString *> *paths = [NSMutableArray new];
            for (WQMBackupRecord *record in WQMBackupStore.allBackups) {
                if (record.encrypted && [WQMEncryptedBackupReader readerForBackup:record error:nil]) [paths addObject:record.path];
            }
            return [paths sortedArrayUsingSelector:@selector(compare:)];
        };
        NSArray<NSString *> *openedBefore = opening();
        NSUInteger versionBefore = WQMKeyStore.keyVersion;
        Check([openedBefore containsObject:listed.path], @"the backup to reset the key under opens with the key in use");
        __block BOOL resetAnswered = NO, resetChanged = YES;
        __block NSError *resetError = nil;
        chmod(listed.path.fileSystemRepresentation, 0555);
        [WQMKeyChange changeKeyWithContext:nil progress:nil completion:^(BOOL changed, NSUInteger skipped, NSError *error) {
            resetChanged = changed; resetError = error; resetAnswered = YES;
        }];
        Wait(^BOOL{ return resetAnswered; });
        chmod(listed.path.fileSystemRepresentation, 0755);
        Check(!resetChanged && [resetError.domain isEqualToString:WQMKeyChangeErrorDomain] && resetError.code == WQMKeyChangeErrorHandover,
              @"a reset is not completed while a backup the key opens cannot be given the new key");
        Check(WQMKeyStore.keyVersion == versionBefore && WQMKeyStore.hasPendingKeyChange && [opening() isEqualToArray:openedBefore],
              @"and nothing is lost by it: the key in use stays the key, and every backup it opened still opens");
        // Carrying on, the next key cannot be read once (a locked phone): it is not thrown away.
        NSUInteger pendingVersion = WQMKeyStore.pendingKeyVersion;
        failKeychainReadOnce = pendingVersion;
        resetAnswered = NO; resetChanged = YES; resetError = nil;
        [WQMKeyChange changeKeyWithContext:nil progress:nil completion:^(BOOL changed, NSUInteger skipped, NSError *error) {
            resetChanged = changed; resetError = error; resetAnswered = YES;
        }];
        Wait(^BOOL{ return resetAnswered; });
        Check(!resetChanged && resetError.code == WQMKeyStoreErrorUnavailable && failKeychainReadOnce == 0,
              @"a next key that cannot be read right now stops the reset");
        Check(WQMKeyStore.pendingKeyVersion == pendingVersion && WQMKeyStore.keyVersion == versionBefore && [opening() isEqualToArray:openedBefore],
              @"and is kept, with every backup still opening");
        // A recovery password set now belongs to the key in use (§5.7).
        [WQMPasswordKey setIterationsForTesting:600000];
        NSError *recoveryError = nil;
        Check(![WQMRecoveryPassword setPassword:@"short" deviceKey:[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:nil]
                                     keyVersion:WQMKeyStore.keyVersion error:&recoveryError] &&
              recoveryError.code == WQMRecoveryPasswordErrorTooShort && !WQMRecoveryPassword.isSet, @"a recovery password needs 8 characters");
        Check([WQMRecoveryPassword setPassword:@"before the reset" deviceKey:[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:nil]
                                    keyVersion:WQMKeyStore.keyVersion error:&recoveryError] && WQMRecoveryPassword.isSet &&
              WQMRecoveryPassword.setDate, [NSString stringWithFormat:@"a recovery password is set for the key in use (%@)", recoveryError]);
        // Now the reset itself: every encrypted backup is handed over to the new key.
        NSData *oldKeyID = [WQMEncryptedBackup deviceKeyIDAtPath:listed.path];
        Check([WQMEncryptedBackup deviceKeyIDsAtPath:listed.path].count == 1, @"the backup that could not be rewritten still holds only its old wrap");
        oldKeyID = [WQMEncryptedBackup deviceKeyIDsAtPath:listed.path].lastObject;
        __block BOOL keyChanged = NO;
        __block NSUInteger notHandedOver = 99;
        // What the interface hears of it arrives on the main thread only (a refresh from the
        // reset's queue crashed the Settings page on a phone), and after the reset finished.
        __block NSUInteger keyNotes = 0, storeNotes = 0, offMain = 0, beforeDone = 0;
        NSMutableArray *observers = [NSMutableArray new];
        for (NSNotificationName name in @[WQMKeyStoreDidChangeNotification, WQMBackupStoreDidChangeNotification]) {
            [observers addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                if ([note.name isEqual:WQMKeyStoreDidChangeNotification]) keyNotes++; else storeNotes++;
                if (!NSThread.isMainThread) offMain++;
                if (!finished) beforeDone++;
            }]];
        }
        finished = NO;
        [WQMKeyChange changeKeyWithContext:nil progress:nil completion:^(BOOL changed, NSUInteger skipped, NSError *error) {
            keyChanged = changed; notHandedOver = skipped; finished = YES;
        }];
        Check(Wait(^BOOL{ return finished; }) && keyChanged && notHandedOver == 0 && oldKeyID &&
              ![[WQMEncryptedBackup deviceKeyIDAtPath:listed.path] isEqualToData:oldKeyID], @"the key reset hands every encrypted backup to a new key");
        Wait(^BOOL{ return keyNotes > 0 && storeNotes > 0; });
        Check(keyNotes > 0 && storeNotes > 0 && offMain == 0,
              [NSString stringWithFormat:@"the key reset is announced on the main thread only (key %lu, library %lu, off the main thread %lu)",
               (unsigned long)keyNotes, (unsigned long)storeNotes, (unsigned long)offMain]);
        for (id observer in observers) [NSNotificationCenter.defaultCenter removeObserver:observer];
        Check(WQMKeyStore.keyVersion == pendingVersion && [opening() isEqualToArray:openedBefore],
              @"the reset that then goes through uses the next key that was kept, and every backup still opens");
        BOOL oneWrapEach = YES;
        for (NSString *path in openedBefore) oneWrapEach = oneWrapEach && [WQMEncryptedBackup deviceKeyIDsAtPath:path].count == 1;
        Check(oneWrapEach, @"with the old key's wraps gone from every backup");
        Check(!WQMRecoveryPassword.isSet && !WQMRecoveryPassword.hasAnyFile,
              @"the reset removes the recovery password of the old key, which seals nothing any more");
        WQMBackupRecord *afterReset = [WQMBackupRecord encryptedRecordAtPath:listed.path];
        Check(afterReset.origin == WQMBackupOriginLocal && [WQMEncryptedBackupReader readerForBackup:afterReset error:nil] &&
              !WQMKeyStore.hasPendingKeyChange, @"after the reset it still opens and is still registered as made here");
        // The recovery password (§5.7): set with the key in use, typed later in another Unicode
        // form, after the key was lost and replaced; every backup the old key sealed opens again.
        NSString *composed = @"caf\u00e9 recovery", *decomposed = @"cafe\u0301 recovery";
        Check([WQMRecoveryPassword setPassword:composed deviceKey:[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:nil]
                                    keyVersion:WQMKeyStore.keyVersion error:&recoveryError] && WQMRecoveryPassword.isSet,
              [NSString stringWithFormat:@"a recovery password is set again (%@)", recoveryError]);
        NSArray<NSString *> *sealedBefore = opening();
        NSMutableData *replaced = [WQMKeyStore replaceLostDeviceKeyWithVerification:NO context:nil error:nil];
        Check(replaced && opening().count == 0 && !WQMRecoveryPassword.isSet && WQMRecoveryPassword.hasAnyFile,
              @"with a new key nothing opens, and the old key's recovery file waits in the library");
        NSString *fingerprintBefore = [WQMBackupStore encryptedFingerprintAtPath:listed.path];
        WQMRecoveryResult *recovery = [WQMRecoveryPassword recoverWithPassword:@"not the password" deviceKey:replaced
                                                                    keyVersion:WQMKeyStore.keyVersion progress:nil error:&recoveryError];
        Check(!recovery && recoveryError.code == WQMRecoveryPasswordErrorWrongPassword &&
              [[WQMBackupStore encryptedFingerprintAtPath:listed.path] isEqual:fingerprintBefore] &&
              [[WQMBackupRegistry entryForPath:listed.path].fingerprint isEqual:fingerprintBefore],
              @"a wrong recovery password changes no backup and no registry entry");
        __block NSUInteger recoveryProgress = 0;
        recovery = [WQMRecoveryPassword recoverWithPassword:decomposed deviceKey:replaced keyVersion:WQMKeyStore.keyVersion
                                                   progress:^(NSUInteger done, NSUInteger total) { recoveryProgress = done; } error:&recoveryError];
        Check(recovery.recovered == sealedBefore.count && recovery.failed == 0 && recoveryProgress >= sealedBefore.count &&
              [opening() isEqualToArray:sealedBefore],
              [NSString stringWithFormat:@"the recovery password (typed decomposed) hands every backup to the new key (%lu of %lu, %@)",
               (unsigned long)recovery.recovered, (unsigned long)sealedBefore.count, recoveryError]);
        BOOL newWrapOnly = YES;
        NSData *replacedID = [WQMKeyStore keyIDForDeviceKey:replaced];
        for (NSString *path in sealedBefore) newWrapOnly = newWrapOnly && [[WQMEncryptedBackup deviceKeyIDsAtPath:path] isEqualToArray:@[replacedID]];
        listed = [WQMBackupRecord encryptedRecordAtPath:listed.path];
        Check(newWrapOnly && listed.origin == WQMBackupOriginLocal && [WQMEncryptedBackupReader readerForBackup:listed error:nil],
              @"each holds only the new key's wrap and stays registered as made here");
        Check(WQMRecoveryPassword.isSet && [[NSFileManager.defaultManager contentsOfDirectoryAtPath:WQMRecoveryPassword.folderPath error:nil] count] == 1,
              @"the recovery password is kept for the new key, and the old key's file is gone");
        [replaced resetBytesInRange:NSMakeRange(0, replaced.length)];
        Check(![WQMPasswordKey acceptsParameters:@{@"KDF": @"PBKDF2-SHA256", @"Normalization": @"NFC", @"Salt": [NSMutableData dataWithLength:16], @"Iterations": @100}] &&
              ![WQMPasswordKey acceptsParameters:@{@"KDF": @"PBKDF2-SHA256", @"Normalization": @"NFC", @"Salt": [NSMutableData dataWithLength:16], @"Iterations": @30000000}] &&
              ![WQMPasswordKey acceptsParameters:@{@"KDF": @"PBKDF2-SHA256", @"Normalization": @"NFC", @"Salt": [NSMutableData dataWithLength:8], @"Iterations": @600000}] &&
              [WQMPasswordKey acceptsParameters:@{@"KDF": @"PBKDF2-SHA256", @"Normalization": @"NFC", @"Salt": [NSMutableData dataWithLength:16], @"Iterations": @600000}],
              @"password parameters out of range are refused before any work");
        // A recovery file goes only once no backup needs its key (§5.7). The key is lost again:
        // until the backups are recovered the old key's file is what opens them, whatever else is
        // done with recovery passwords and keys meanwhile.
        NSUInteger (^recoveryFiles)(void) = ^NSUInteger{
            return [[NSFileManager.defaultManager contentsOfDirectoryAtPath:WQMRecoveryPassword.folderPath error:nil] count];
        };
        Check(recovery.passwordKept && !WQMRecoveryPassword.hasFileForOtherKey,
              @"the password typed to recover became the new key's recovery password, and no other key's file is left to recover with");
        NSMutableData *second = [WQMKeyStore replaceLostDeviceKeyWithVerification:NO context:nil error:nil];
        Check(second && opening().count == 0 && recoveryFiles() == 1 && !WQMRecoveryPassword.isSet && WQMRecoveryPassword.hasFileForOtherKey,
              @"the key is lost a second time, and the recovery file of the key before waits in the library");
        Check([WQMRecoveryPassword setPassword:@"for the second key" deviceKey:second keyVersion:WQMKeyStore.keyVersion error:&recoveryError] &&
              WQMRecoveryPassword.isSet && recoveryFiles() == 2 && [WQMRecoveryPassword passwordOpensAnyFile:decomposed] &&
              WQMRecoveryPassword.hasFileForOtherKey,
              @"a recovery password set for the new key leaves the one the backups still need, and recovering is still offered");
        Check([WQMRecoveryPassword removeWithError:nil] && !WQMRecoveryPassword.isSet && recoveryFiles() == 1 &&
              [WQMRecoveryPassword passwordOpensAnyFile:decomposed],
              @"removing the recovery password removes the current key's, not the one the backups still need");
        Check([WQMRecoveryPassword setPassword:@"for the second key" deviceKey:second keyVersion:WQMKeyStore.keyVersion error:&recoveryError] &&
              recoveryFiles() == 2, @"set again for the second key");
        [second resetBytesInRange:NSMakeRange(0, second.length)];
        // A key reset now hands nothing over (no backup opens with the key in use): the replaced
        // key's recovery file goes, the one the backups need stays.
        finished = NO; keyChanged = NO;
        [WQMKeyChange changeKeyWithContext:nil progress:nil completion:^(BOOL changed, NSUInteger skipped, NSError *error) {
            keyChanged = changed; finished = YES;
        }];
        Check(Wait(^BOOL{ return finished; }) && keyChanged && !WQMRecoveryPassword.isSet && recoveryFiles() == 1 &&
              [WQMRecoveryPassword passwordOpensAnyFile:decomposed] && ![WQMRecoveryPassword passwordOpensAnyFile:@"for the second key"],
              @"a key reset removes the replaced key's recovery file and keeps the one of a key that backups still need");
        NSMutableData *third = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:nil];
        Check(third && [WQMRecoveryPassword setPassword:@"for the third key" deviceKey:third keyVersion:WQMKeyStore.keyVersion error:&recoveryError] &&
              WQMRecoveryPassword.isSet && recoveryFiles() == 2, @"a recovery password for the key after the reset");
        // One backup cannot be rewritten just now (a full disk): the others come back, the old key's
        // file stays for the one left behind, and the current key's own recovery password is not
        // replaced by the one typed to recover.
        chmod(listed.path.fileSystemRepresentation, 0555);
        recovery = [WQMRecoveryPassword recoverWithPassword:decomposed deviceKey:third keyVersion:WQMKeyStore.keyVersion progress:nil error:&recoveryError];
        chmod(listed.path.fileSystemRepresentation, 0755);
        Check(recovery.failed == 1 && recovery.recovered == sealedBefore.count - 1 && opening().count == sealedBefore.count - 1 &&
              recoveryFiles() == 2 && [WQMRecoveryPassword passwordOpensAnyFile:decomposed],
              [NSString stringWithFormat:@"a recovery that leaves one backup behind keeps the old key's recovery file (recovered %lu, failed %lu, files %lu)",
               (unsigned long)recovery.recovered, (unsigned long)recovery.failed, (unsigned long)recoveryFiles()]);
        Check(WQMRecoveryPassword.isSet && [WQMRecoveryPassword passwordOpensAnyFile:@"for the third key"] && !recovery.passwordKept &&
              WQMRecoveryPassword.hasFileForOtherKey,
              @"and the recovery password already set for the key in use stays as it was set, with recovering still offered");
        recovery = [WQMRecoveryPassword recoverWithPassword:decomposed deviceKey:third keyVersion:WQMKeyStore.keyVersion progress:nil error:&recoveryError];
        Check(recovery.recovered == 1 && recovery.failed == 0 && [opening() isEqualToArray:sealedBefore] && recoveryFiles() == 1 &&
              WQMRecoveryPassword.isSet && [WQMRecoveryPassword passwordOpensAnyFile:@"for the third key"] &&
              ![WQMRecoveryPassword passwordOpensAnyFile:decomposed] && !WQMRecoveryPassword.hasFileForOtherKey,
              [NSString stringWithFormat:@"recovering again brings the last one back, and only then does the old key's file go (recovered %lu, failed %lu, files %lu)",
               (unsigned long)recovery.recovered, (unsigned long)recovery.failed, (unsigned long)recoveryFiles()]);
        [third resetBytesInRange:NSMakeRange(0, third.length)];
        listed = [WQMBackupRecord encryptedRecordAtPath:listed.path];
        Check([WQMRecoveryPassword removeWithError:nil] && !WQMRecoveryPassword.hasAnyFile, @"the recovery password can be removed");
        __block BOOL deleted = NO;
        finished = NO;
        [[WQMBackupArchiveService new] deleteBackup:listed completion:^(BOOL success, NSError *error) { deleted = success; finished = YES; }];
        Check(Wait(^BOOL{ return finished; }) && deleted && ![NSFileManager.defaultManager fileExistsAtPath:sealed.path] &&
              ![WQMBackupRegistry entryForPath:sealed.path], @"an encrypted backup is deleted with its registry entry");
        Check(![[NSFileManager.defaultManager contentsOfDirectoryAtPath:WQMBackupStorage.stagingPath error:nil] ?: @[]
                 filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH '.deleting-'"]].count,
              @"a deleted backup leaves nothing behind once deletion finishes");
        // An encrypted backup over Wi‑Fi (§8.3): sealed with a transfer key, it arrives encrypted with
        // the receiving phone's key. (The same phone here: the original goes first, as a new phone
        // would not have it.)
        WQMBackupRecord *travelling = nil;
        for (WQMBackupRecord *record in WQMBackupStore.allBackups) if (record.encrypted && record.bundleIdentifier.length) travelling = record;
        if (travelling) {
            NSMutableData *travelKey = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:nil];
            __block NSURL *travelFile = nil; __block NSString *travelDigest = nil; __block NSData *travelT = nil;
            finished = NO;
            [[WQMBackupArchiveService new] prepareSealedMigrationForBackup:travelling deviceKey:travelKey
                completion:^(NSURL *url, NSString *checksum, NSData *key, NSError *failure) {
                    travelFile = url; travelDigest = checksum; travelT = key; finished = YES;
                }];
            Check(Wait(^BOOL{ return finished; }) && travelFile && travelT.length == 32, @"an encrypted backup is sealed for a Wi‑Fi migration");
            NSURL *staged = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
                             [@"WQMImport-Migration-" stringByAppendingString:NSUUID.UUID.UUIDString]] isDirectory:YES];
            [NSFileManager.defaultManager createDirectoryAtURL:staged withIntermediateDirectories:NO attributes:nil error:nil];
            NSURL *arrived = [staged URLByAppendingPathComponent:@"Backup.wqbackup" isDirectory:YES];
            BOOL unpacked = travelFile && [WQMMigrationArchive unpackFile:travelFile expectedDigest:travelDigest toNewDirectory:arrived
                                                             cancellation:[NSProgress discreteProgressWithTotalUnitCount:1] error:nil];
            NSArray *arrivedWraps = [WQMEncryptedBackup headerAtPath:arrived.path][@"KeyWraps"];
            Check(unpacked && [WQMBackupArchiveService stagedMigrationNeedsDeviceKey:arrived] && arrivedWraps.count == 1 &&
                  [arrivedWraps.firstObject[@"Kind"] isEqual:@"transfer"], @"what travels holds only the transfer key's wrap");
            [WQMBackupStore removeBackupAtPath:travelling.path error:NULL];
            __block WQMBackupRecord *received = nil; __block NSError *receiveError = nil;
            finished = NO;
            [[WQMBackupArchiveService new] importStagedSealedMigrationAtURL:arrived transferKey:[WQMCrypto randomBytes:32 error:nil]
                deviceKey:travelKey keyVersion:WQMKeyStore.keyVersion completion:^(WQMBackupRecord *record, NSError *error) {
                    received = record; receiveError = error; finished = YES;
                }];
            Check(Wait(^BOOL{ return finished; }) && !received && receiveError.code == WQMSealedPackageErrorInvalid,
                  @"another transfer key does not open it");
            finished = NO;
            [[WQMBackupArchiveService new] importStagedSealedMigrationAtURL:arrived transferKey:travelT
                deviceKey:travelKey keyVersion:WQMKeyStore.keyVersion completion:^(WQMBackupRecord *record, NSError *error) {
                    received = record; receiveError = error; finished = YES;
                }];
            Check(Wait(^BOOL{ return finished; }) && received.encrypted && received.origin == WQMBackupOriginImported &&
                  [received.bundleIdentifier isEqual:travelling.bundleIdentifier] && [WQMEncryptedBackupReader readerForBackup:received error:nil],
                  [NSString stringWithFormat:@"a received encrypted backup stays encrypted, with this phone's key (%@)", receiveError]);
            [travelKey resetBytesInRange:NSMakeRange(0, travelKey.length)];
            [NSFileManager.defaultManager removeItemAtURL:staged error:nil];
            if (travelFile) [NSFileManager.defaultManager removeItemAtURL:travelFile.URLByDeletingLastPathComponent error:nil];
        }
        }
    }
    NamesWithComposedCharacters();
    BackupsFromOlderVersions(base);
    KilledWhileRestoring(NO);
    KilledWhileRestoring(YES);
    WQMLoadProfileSetCurrent(previous);
    [NSFileManager.defaultManager removeItemAtPath:base error:nil];
    // Leave injected roots pointing at this test's directory until process exit:
    // a background retention callback must never fall back to real Documents.
    Check(gOutstandingBorrows == 0, [NSString stringWithFormat:@"every borrowed grant was given back (%ld outstanding)", (long)gOutstandingBorrows]);
} printf("WQM backup/restore integration tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
