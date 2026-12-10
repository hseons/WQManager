#import <Foundation/Foundation.h>
#import "WQMEncryptedBackup.h"
#import "WQMKeyStore.h"
#import "WQManager-Swift.h"
#import "WQAppsSupport.h"
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/xattr.h>

static NSUInteger gFailures = 0;

@interface WQMEncryptedEntry (FileTableRows)
+ (nullable instancetype)entryWithDictionary:(NSDictionary *)row;
@end

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static NSData *WQMPattern(NSUInteger length, uint8_t seed)
{
    NSMutableData *data = [NSMutableData dataWithLength:length];
    for (NSUInteger index = 0; index < length; index++) ((uint8_t *)data.mutableBytes)[index] = (uint8_t)(index * 13 + seed);
    return data;
}

static void WQMWrite(NSString *path, NSData *data)
{
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path atomically:NO];
}

static BOOL WQMContains(NSData *haystack, NSData *needle)
{
    return [haystack rangeOfData:needle options:0 range:NSMakeRange(0, haystack.length)].location != NSNotFound;
}

static NSArray<NSString *> *WQMBlocks(NSString *container)
{
    NSMutableArray *paths = [NSMutableArray new];
    NSString *data = [container stringByAppendingPathComponent:@"data"];
    for (NSString *folder in [NSFileManager.defaultManager contentsOfDirectoryAtPath:data error:NULL]) {
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[data stringByAppendingPathComponent:folder] error:NULL]) {
            [paths addObject:[[data stringByAppendingPathComponent:folder] stringByAppendingPathComponent:name]];
        }
    }
    return paths;
}

static WQMEncryptedEntry *WQMEntry(NSArray<WQMEncryptedEntry *> *entries, NSString *path)
{
    for (WQMEncryptedEntry *entry in entries) if ([entry.path isEqualToString:path]) return entry;
    return nil;
}

/// Every name under `directory` as the bytes the file system stores ("a/b" for what is
/// inside a folder), sorted.
static NSArray<NSData *> *WQMStoredNames(NSString *directory)
{
    NSMutableArray<NSData *> *names = [NSMutableArray new];
    NSMutableArray<NSArray *> *pending = [NSMutableArray arrayWithObject:@[[NSData dataWithBytes:directory.fileSystemRepresentation length:strlen(directory.fileSystemRepresentation)], NSData.data]];
    while (pending.count) {
        NSData *path = pending.lastObject[0], *prefix = pending.lastObject[1];
        [pending removeLastObject];
        NSMutableData *cPath = [path mutableCopy];
        [cPath appendBytes:"" length:1];
        DIR *opened = opendir(cPath.bytes);
        struct dirent *entry;
        while (opened && (entry = readdir(opened))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            NSMutableData *name = [prefix mutableCopy];
            [name appendBytes:entry->d_name length:strlen(entry->d_name)];
            [names addObject:name];
            if (entry->d_type != DT_DIR) continue;
            NSMutableData *below = [path mutableCopy], *under = [name mutableCopy];
            [below appendBytes:"/" length:1];
            [below appendBytes:entry->d_name length:strlen(entry->d_name)];
            [under appendBytes:"/" length:1];
            [pending addObject:@[below, under]];
        }
        if (opened) closedir(opened);
    }
    [names sortUsingComparator:^NSComparisonResult(NSData *a, NSData *b) {
        int order = memcmp(a.bytes, b.bytes, MIN(a.length, b.length));
        return order < 0 ? NSOrderedAscending : order > 0 ? NSOrderedDescending : [@(a.length) compare:@(b.length)];
    }];
    return names;
}

/// A file made under exactly these name bytes, as an app does that does not go through
/// Foundation (a game engine, a cross-platform framework, an unpacked archive).
static void WQMWriteRaw(NSString *directory, const char *name, const char *text)
{
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%s", directory.fileSystemRepresentation, name);
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd >= 0) { (void)write(fd, text, strlen(text)); close(fd); }
}

static NSString *WQMDamagedPath(NSError *error)
{
    return error.code == WQMEncryptedBackupErrorDamaged ? error.userInfo[NSFilePathErrorKey] : nil;
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *source = [scratch stringByAppendingPathComponent:@"source"];
        NSString *library = [scratch stringByAppendingPathComponent:@"library"];
        NSString *staging = [scratch stringByAppendingPathComponent:@"staging"];
        [fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:NULL];

        // A small app container.
        NSData *secret = [@"the secret notes of 示例 App" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *big = WQMPattern(2 * (1 << 20) + 3, 5);
        WQMWrite([source stringByAppendingPathComponent:@"Documents/notes.txt"], secret);
        WQMWrite([source stringByAppendingPathComponent:@"Documents/big.bin"], big);
        WQMWrite([source stringByAppendingPathComponent:@"Documents/empty.txt"], NSData.data);
        WQMWrite([source stringByAppendingPathComponent:@"Library/Preferences/com.example.plist"], WQMPattern(300, 9));
        [fm createDirectoryAtPath:[source stringByAppendingPathComponent:@"Documents/sub/empty-folder"]
      withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *notes = [source stringByAppendingPathComponent:@"Documents/notes.txt"];
        setxattr(notes.fileSystemRepresentation, "com.example.tag", "kept", 4, 0, 0);
        chmod(notes.fileSystemRepresentation, 0640);
        struct timespec times[2] = {{0, UTIME_OMIT}, {1700000000, 123456789}};
        utimensat(AT_FDCWD, notes.fileSystemRepresentation, times, 0);
        symlink("notes.txt", [source stringByAppendingPathComponent:@"Documents/link"].fileSystemRepresentation);
        NSString *sub = [source stringByAppendingPathComponent:@"Documents/sub"];
        utimensat(AT_FDCWD, sub.fileSystemRepresentation, times, 0);

        NSData *deviceKey = [WQMCrypto randomBytes:32 error:NULL];
        NSDictionary *summary = @{@"BundleID": @"com.example.app", @"DisplayName": @"示例 App",
                                  @"PartHashes": @{@"Documents": @"abc"}, @"Format": @2};
        NSError *error = nil;
        NSString *path = [WQMEncryptedBackup writeFromDirectory:source parts:@[@"Library", @"Documents", @"tmp"]
                                                        summary:summary deviceKey:deviceKey keyVersion:1
                                                        library:library staging:staging stats:nil progress:nil error:&error];
        WQMAssert(path != nil, [NSString stringWithFormat:@"the backup is written: %@", error]);
        WQMAssert([path.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"_encrypted"],
                  @"it lands in <library>/_encrypted/<BackupID>");
        WQMAssert([fm contentsOfDirectoryAtPath:staging error:NULL].count == 0, @"nothing is left in staging");
        WQMAssert([WQMEncryptedBackup isContainerAtPath:path], @"it is recognised as a container");

        // Nothing readable on disk: names, contents, the app's identity.
        NSData *header = [NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:@"header.plist"]];
        NSData *appID = [@"com.example.app" dataUsingEncoding:NSUTF8StringEncoding];
        WQMAssert(!WQMContains(header, appID), @"the header does not name the app");
        for (NSString *file in @[@"summary.enc", @"index.enc"]) {
            NSData *sealed = [NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:file]];
            WQMAssert(sealed.length && !WQMContains(sealed, appID) &&
                      !WQMContains(sealed, [@"notes.txt" dataUsingEncoding:NSUTF8StringEncoding]),
                      [file stringByAppendingString:@" is encrypted"]);
        }
        NSArray *blocks = WQMBlocks(path);
        WQMAssert(blocks.count == 4, @"one data block per regular file");
        for (NSString *block in blocks) {
            NSData *sealed = [NSData dataWithContentsOfFile:block];
            WQMAssert(!WQMContains(sealed, secret) && block.lastPathComponent.length == 32 &&
                      [[block.lastPathComponent substringToIndex:2] isEqualToString:block.stringByDeletingLastPathComponent.lastPathComponent],
                      @"blocks are encrypted, randomly named, filed by their first two characters");
        }
        WQMAssert([[WQMEncryptedBackup deviceKeyIDAtPath:path] isEqualToData:[WQMKeyStore keyIDForDeviceKey:deviceKey]],
                  @"the key ID can be read without a key");

        // Open, list, verify.
        WQMEncryptedBackup *backup = [WQMEncryptedBackup openAtPath:path deviceKey:deviceKey error:&error];
        WQMAssert([backup.summary isEqualToDictionary:summary], @"the summary opens with the device key");
        NSArray<WQMEncryptedEntry *> *entries = [backup entriesWithError:&error];
        WQMEncryptedEntry *notesEntry = WQMEntry(entries, @"Documents/notes.txt");
        WQMAssert(notesEntry.size == secret.length && notesEntry.mode == 0640 && notesEntry.modifiedSeconds == 1700000000 &&
                  notesEntry.modifiedNanoseconds == 123456789 && [notesEntry.extendedAttributes[@"com.example.tag"] isEqualToData:[@"kept" dataUsingEncoding:NSUTF8StringEncoding]],
                  @"the file table keeps size, mode, time and extended attributes");
        WQMAssert(WQMEntry(entries, @"Documents/sub/empty-folder").type == WQMEncryptedEntryTypeDirectory, @"empty folders are listed");
        WQMAssert([WQMEntry(entries, @"Documents/link").linkTarget isEqualToString:@"notes.txt"], @"links are listed with their target");
        WQMAssert(!WQMEntry(entries, @"tmp"), @"a missing part is simply absent");
        WQMAssert([backup verifyWithProgress:nil error:&error], [NSString stringWithFormat:@"an intact backup verifies: %@", error]);

        // Restore everything.
        NSString *restored = [scratch stringByAppendingPathComponent:@"restored"];
        [fm createDirectoryAtPath:restored withIntermediateDirectories:YES attributes:nil error:NULL];
        NSArray<NSString *> *failures = nil;
        WQMAssert([backup restoreToDirectory:restored progress:nil attributeFailures:&failures error:&error],
                  [NSString stringWithFormat:@"restore works: %@", error]);
        WQMAssert(failures.count == 0, [NSString stringWithFormat:@"every attribute is set back: %@", failures]);
        NSString *restoredNotes = [restored stringByAppendingPathComponent:@"Documents/notes.txt"];
        WQMAssert([[NSData dataWithContentsOfFile:restoredNotes] isEqualToData:secret] &&
                  [[NSData dataWithContentsOfFile:[restored stringByAppendingPathComponent:@"Documents/big.bin"]] isEqualToData:big] &&
                  [[NSData dataWithContentsOfFile:[restored stringByAppendingPathComponent:@"Documents/empty.txt"]] isEqualToData:NSData.data],
                  @"contents come back byte for byte");
        struct stat info;
        lstat(restoredNotes.fileSystemRepresentation, &info);
        char tag[8] = {0};
        WQMAssert((info.st_mode & 0777) == 0640 && info.st_mtimespec.tv_sec == 1700000000 &&
                  getxattr(restoredNotes.fileSystemRepresentation, "com.example.tag", tag, sizeof(tag), 0, 0) == 4,
                  @"mode, time and extended attributes come back");
        lstat([restored stringByAppendingPathComponent:@"Documents/sub"].fileSystemRepresentation, &info);
        WQMAssert(info.st_mtimespec.tv_sec == 1700000000, @"folder times come back");
        BOOL folder = NO;
        WQMAssert([fm fileExistsAtPath:[restored stringByAppendingPathComponent:@"Documents/sub/empty-folder"] isDirectory:&folder] && folder,
                  @"empty folders come back");
        WQMAssert([[fm destinationOfSymbolicLinkAtPath:[restored stringByAppendingPathComponent:@"Documents/link"] error:NULL] isEqualToString:@"notes.txt"],
                  @"links come back");
        WQMAssert(![backup restoreToDirectory:restored progress:nil error:NULL], @"restore refuses a folder that is not empty");
        // An attribute that cannot be set: the contents still come back and the entry is named (§14).
        [WQMEncryptedBackup setAttributeFailureHookForTesting:^BOOL(NSString *path) { return [path isEqualToString:@"Documents/notes.txt"]; }];
        NSString *partly = [scratch stringByAppendingPathComponent:@"partly"];
        [fm createDirectoryAtPath:partly withIntermediateDirectories:YES attributes:nil error:NULL];
        failures = nil;
        WQMAssert([backup restoreToDirectory:partly progress:nil attributeFailures:&failures error:&error] &&
                  [failures isEqualToArray:@[@"Documents/notes.txt"]] &&
                  [[NSData dataWithContentsOfFile:[partly stringByAppendingPathComponent:@"Documents/notes.txt"]] isEqualToData:secret],
                  @"an entry whose attributes could not be set is restored and reported");
        [WQMEncryptedBackup setAttributeFailureHookForTesting:nil];

        NSString *single = [scratch stringByAppendingPathComponent:@"single.txt"];
        WQMAssert([backup extractEntry:notesEntry toPath:single error:&error] &&
                  [[NSData dataWithContentsOfFile:single] isEqualToData:secret], @"one file can be decrypted on its own");
        WQMAssert(![backup extractEntry:notesEntry toPath:single error:NULL], @"and never over an existing file");

        // Keys: another device key, K from a wrap, a password wrap.
        error = nil;
        WQMAssert(![WQMEncryptedBackup openAtPath:path deviceKey:[WQMCrypto randomBytes:32 error:NULL] error:&error] &&
                  error.code == WQMEncryptedBackupErrorOtherKey, @"another device's key is told apart from damage");
        NSData *contentKey = backup.contentKey;
        WQMAssert([WQMEncryptedBackup openAtPath:path contentKey:contentKey error:NULL] != nil, @"K alone opens it");
        NSData *salt = [WQMCrypto randomBytes:16 error:NULL];
        NSData *passwordKey = [WQMCrypto pbkdf2WithPassword:[@"export password" dataUsingEncoding:NSUTF8StringEncoding]
                                                       salt:salt iterations:600000 length:32 error:NULL];
        NSDictionary *passwordWrap = [WQMEncryptedBackup wrapContentKey:contentKey backupID:backup.backupID kind:@"password"
                                                            wrappingKey:passwordKey fields:@{@"KDF": @"PBKDF2-SHA256", @"Salt": salt, @"Iterations": @600000}
                                                                  error:NULL];

        // A second backup of the same tree: never the same block names.
        NSString *second = [WQMEncryptedBackup writeFromDirectory:source parts:@[@"Documents"] summary:summary deviceKey:deviceKey
                                                       keyVersion:1 library:library staging:staging stats:nil progress:nil error:NULL];
        NSMutableSet *firstNames = [NSMutableSet new], *secondNames = [NSMutableSet new];
        for (NSString *block in blocks) [firstNames addObject:block.lastPathComponent];
        for (NSString *block in WQMBlocks(second)) [secondNames addObject:block.lastPathComponent];
        WQMAssert(secondNames.count == 3 && ![firstNames intersectsSet:secondNames], @"block identifiers are never reused");

        // Header tampering: a changed ID, or wraps carried over from another backup.
        NSString *copy = [scratch stringByAppendingPathComponent:@"copy"];
        [fm copyItemAtPath:path toPath:copy error:NULL];
        NSMutableDictionary *edited = [[NSPropertyListSerialization propertyListWithData:header options:0 format:NULL error:NULL] mutableCopy];
        edited[@"BackupID"] = NSUUID.UUID.UUIDString;
        [[NSPropertyListSerialization dataWithPropertyList:edited format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]
            writeToFile:[copy stringByAppendingPathComponent:@"header.plist"] atomically:YES];
        error = nil;
        WQMAssert(![WQMEncryptedBackup openAtPath:copy deviceKey:deviceKey error:&error] && error.code == WQMEncryptedBackupErrorDamaged,
                  @"a changed backup ID is refused");
        NSDictionary *secondHeader = [NSPropertyListSerialization propertyListWithData:
            [NSData dataWithContentsOfFile:[second stringByAppendingPathComponent:@"header.plist"]] options:0 format:NULL error:NULL];
        edited = [[NSPropertyListSerialization propertyListWithData:header options:0 format:NULL error:NULL] mutableCopy];
        edited[@"KeyWraps"] = secondHeader[@"KeyWraps"];
        [[NSPropertyListSerialization dataWithPropertyList:edited format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]
            writeToFile:[copy stringByAppendingPathComponent:@"header.plist"] atomically:YES];
        error = nil;
        WQMAssert(![WQMEncryptedBackup openAtPath:copy deviceKey:deviceKey error:&error] && error.code == WQMEncryptedBackupErrorDamaged,
                  @"key wraps from another backup are refused");
        [fm removeItemAtPath:copy error:NULL];

        // Block tampering, all caught by verification and named.
        NSString *bigBlock = nil, *notesBlock = nil;
        for (NSString *block in blocks) {
            if ([block.lastPathComponent isEqualToString:WQMEntry(entries, @"Documents/big.bin").blockID]) bigBlock = block;
            if ([block.lastPathComponent isEqualToString:notesEntry.blockID]) notesBlock = block;
        }
        NSData *bigSealed = [NSData dataWithContentsOfFile:bigBlock];
        NSMutableData *flipped = [bigSealed mutableCopy];
        ((uint8_t *)flipped.mutableBytes)[flipped.length / 2] ^= 1;
        [flipped writeToFile:bigBlock atomically:NO];
        error = nil;
        WQMAssert(![backup verifyWithProgress:nil error:&error] && [WQMDamagedPath(error) isEqualToString:@"Documents/big.bin"],
                  @"a changed byte in a block is found and named");
        NSData *notesSealed = [NSData dataWithContentsOfFile:notesBlock];
        [notesSealed writeToFile:bigBlock atomically:NO];
        error = nil;
        WQMAssert(![backup verifyWithProgress:nil error:&error] && WQMDamagedPath(error), @"a block swapped in from another file is refused");
        [fm removeItemAtPath:bigBlock error:NULL];
        error = nil;
        WQMAssert(![backup verifyWithProgress:nil error:&error] && [WQMDamagedPath(error) isEqualToString:@"Documents/big.bin"],
                  @"a missing block is found");
        [bigSealed writeToFile:bigBlock atomically:NO];
        WQMAssert([backup verifyWithProgress:nil error:NULL], @"put back, it verifies again");
        NSString *stray = [[bigBlock stringByDeletingLastPathComponent] stringByAppendingPathComponent:
                           [[bigBlock.lastPathComponent substringToIndex:2] stringByAppendingString:@"000000000000000000000000000000"]];
        [secret writeToFile:stray atomically:NO];
        WQMAssert(![backup verifyWithProgress:nil error:NULL], @"a block that is not listed is refused");
        [fm removeItemAtPath:stray error:NULL];

        // A new summary: new identifier, new fingerprint, still opens.
        NSData *fingerprint = backup.fingerprint;
        NSData *oldSummary = [NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:@"summary.enc"]];
        NSMutableDictionary *noted = [summary mutableCopy];
        noted[@"Note"] = @"before the update";
        WQMAssert([backup replaceSummary:noted error:NULL], @"the summary can be rewritten");
        NSData *newSummary = [NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:@"summary.enc"]];
        WQMAssert(![[oldSummary subdataWithRange:NSMakeRange(0, 16)] isEqualToData:[newSummary subdataWithRange:NSMakeRange(0, 16)]],
                  @"a rewritten summary gets a new identifier, so a new key");
        WQMAssert(![backup.fingerprint isEqualToData:fingerprint], @"the fingerprint follows the summary");
        WQMAssert([[WQMEncryptedBackup openAtPath:path deviceKey:deviceKey error:NULL].summary[@"Note"] isEqualToString:@"before the update"],
                  @"the new summary opens");

        // Only the password wrap left: the device key no longer opens it, the password does.
        WQMAssert([backup replaceKeyWraps:@[passwordWrap] error:NULL], @"key wraps can be replaced");
        error = nil;
        WQMAssert(![WQMEncryptedBackup openAtPath:path deviceKey:deviceKey error:&error] && error.code == WQMEncryptedBackupErrorOtherKey,
                  @"without a device wrap the device key does not open it");
        NSDictionary *storedWrap = [NSPropertyListSerialization propertyListWithData:
            [NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:@"header.plist"]] options:0 format:NULL error:NULL][@"KeyWraps"][0];
        NSData *again = [WQMCrypto pbkdf2WithPassword:[@"export password" dataUsingEncoding:NSUTF8StringEncoding]
                                                 salt:storedWrap[@"Salt"] iterations:[storedWrap[@"Iterations"] unsignedIntValue] length:32 error:NULL];
        NSData *unwrapped = [WQMEncryptedBackup unwrapContentKey:storedWrap backupID:backup.backupID wrappingKey:again error:NULL];
        WQMAssert([unwrapped isEqualToData:contentKey], @"the password wrap gives K back");
        NSData *wrongKey = [WQMCrypto pbkdf2WithPassword:[@"wrong password" dataUsingEncoding:NSUTF8StringEncoding]
                                                    salt:storedWrap[@"Salt"] iterations:600000 length:32 error:NULL];
        WQMAssert(![WQMEncryptedBackup unwrapContentKey:storedWrap backupID:backup.backupID wrappingKey:wrongKey error:NULL],
                  @"a wrong password gives nothing");

        // Cancelled midway: nothing in the library, nothing in staging.
        NSUInteger before = [fm contentsOfDirectoryAtPath:[library stringByAppendingPathComponent:@"_encrypted"] error:NULL].count;
        error = nil;
        WQMAssert(![WQMEncryptedBackup writeFromDirectory:source parts:@[@"Documents"] summary:summary deviceKey:deviceKey keyVersion:1
                                                  library:library staging:staging stats:nil progress:^BOOL(int64_t bytes) { return NO; } error:&error] &&
                  error.code == WQMEncryptedBackupErrorCancelled, @"a cancelled write reports cancellation");
        WQMAssert([fm contentsOfDirectoryAtPath:staging error:NULL].count == 0 &&
                  [fm contentsOfDirectoryAtPath:[library stringByAppendingPathComponent:@"_encrypted"] error:NULL].count == before,
                  @"and leaves nothing behind");

        // A container that does not read back is never published.
        __block NSString *broken = nil;
        [WQMEncryptedBackup setBeforeVerifyHookForTesting:^(NSString *container) {
            NSString *data = [container stringByAppendingPathComponent:@"data"];
            for (NSString *folder in [fm contentsOfDirectoryAtPath:data error:NULL]) {
                for (NSString *name in [fm contentsOfDirectoryAtPath:[data stringByAppendingPathComponent:folder] error:NULL]) {
                    if (broken) return;
                    broken = [[data stringByAppendingPathComponent:folder] stringByAppendingPathComponent:name];
                    NSMutableData *bytes = [[NSData dataWithContentsOfFile:broken] mutableCopy];
                    ((uint8_t *)bytes.mutableBytes)[bytes.length - 1] ^= 1;
                    [bytes writeToFile:broken atomically:NO];
                }
            }
        }];
        before = [fm contentsOfDirectoryAtPath:[library stringByAppendingPathComponent:@"_encrypted"] error:NULL].count;
        error = nil;
        WQMAssert(![WQMEncryptedBackup writeFromDirectory:source parts:@[@"Documents"] summary:summary deviceKey:deviceKey keyVersion:1
                                                  library:library staging:staging stats:nil progress:nil error:&error] &&
                  broken && error.code == WQMEncryptedBackupErrorDamaged,
                  @"a container that fails its read-back is refused");
        WQMAssert([fm contentsOfDirectoryAtPath:[library stringByAppendingPathComponent:@"_encrypted"] error:NULL].count == before &&
                  [fm contentsOfDirectoryAtPath:staging error:NULL].count == 0,
                  @"nothing is published and the half-written container is removed");
        [WQMEncryptedBackup setBeforeVerifyHookForTesting:nil];
        WQMEncryptedBackupStats *verified = [WQMEncryptedBackupStats new];
        WQMAssert([WQMEncryptedBackup writeFromDirectory:source parts:@[@"Documents"] summary:summary deviceKey:deviceKey keyVersion:1
                                                 library:library staging:staging stats:verified progress:nil error:NULL] &&
                  verified.verifySeconds > 0, @"a good container is read back before it is published");

        // Paths in the file table.
        for (NSString *bad in @[@"", @"/etc", @"../x", @"a/../b", @"a//b", @"a/./b", @"a/"]) {
            WQMAssert(![WQMEncryptedBackup isSafeRelativePath:bad], [@"refused path: " stringByAppendingString:bad]);
        }
        WQMAssert([WQMEncryptedBackup isSafeRelativePath:@"Documents/a b/c.txt"], @"ordinary paths are fine");

        // Names with composed characters (é, 한, が) come back byte for byte, and so does
        // where a link points: the content signature a restore is held to covers both.
        // -fileSystemRepresentation would store them decomposed, and the restore be refused.
        {
            NSString *named = [scratch stringByAppendingPathComponent:@"named"];
            NSString *documents = [named stringByAppendingPathComponent:@"Documents"];
            [fm createDirectoryAtPath:documents withIntermediateDirectories:YES attributes:nil error:NULL];
            const char *accented = "caf\xc3\xa9.txt", *korean = "\xed\x95\x9c\xea\xb8\x80", *kana = "\xe3\x81\x8c.txt";
            WQMWriteRaw(documents, accented, "one");
            char folder[PATH_MAX], target[PATH_MAX], link[PATH_MAX];
            snprintf(folder, sizeof(folder), "%s/%s", documents.fileSystemRepresentation, korean);
            mkdir(folder, 0755);
            WQMWriteRaw(@(folder), kana, "two");
            snprintf(target, sizeof(target), "%s/%s", korean, kana);
            snprintf(link, sizeof(link), "%s/link", documents.fileSystemRepresentation);
            symlink(target, link);
            NSArray<NSData *> *original = WQMStoredNames(documents);
            WQMAssert(original.count == 4, @"the named fixture is in place");
            BOOL exists = NO;
            NSString *signature = WQAppsSupportTreeContentSignature(documents, &exists, NULL);
            error = nil;
            NSString *container = [WQMEncryptedBackup writeFromDirectory:named parts:@[@"Documents"] summary:summary deviceKey:deviceKey keyVersion:1
                                                                 library:library staging:staging stats:nil progress:nil error:&error];
            WQMEncryptedBackup *opened = container ? [WQMEncryptedBackup openAtPath:container deviceKey:deviceKey error:&error] : nil;
            NSString *restoredNamed = [scratch stringByAppendingPathComponent:@"named-restored"];
            [fm createDirectoryAtPath:restoredNamed withIntermediateDirectories:YES attributes:nil error:NULL];
            WQMAssert(opened && [opened restoreToDirectory:restoredNamed progress:nil error:&error],
                      [NSString stringWithFormat:@"names with composed characters are written and restored (%@)", error]);
            NSString *restoredDocuments = [restoredNamed stringByAppendingPathComponent:@"Documents"];
            WQMAssert([WQMStoredNames(restoredDocuments) isEqualToArray:original], @"every name comes back with the bytes it had");
            char pointed[PATH_MAX] = {0};
            snprintf(link, sizeof(link), "%s/link", restoredDocuments.fileSystemRepresentation);
            ssize_t length = readlink(link, pointed, sizeof(pointed) - 1);
            WQMAssert(length == (ssize_t)strlen(target) && !memcmp(pointed, target, strlen(target)), @"a link points where it did, byte for byte");
            NSString *restoredSignature = WQAppsSupportTreeContentSignature(restoredDocuments, &exists, NULL);
            WQMAssert(signature && [restoredSignature isEqualToString:signature],
                      @"the restored tree has the content signature of the original, so a restore is not refused");
            // One file taken out alone keeps its name too.
            WQMEncryptedEntry *single = nil;
            for (WQMEncryptedEntry *entry in [opened entriesWithError:NULL]) {
                if (entry.type == WQMEncryptedEntryTypeFile && [entry.path.lastPathComponent hasPrefix:@"caf"]) single = entry;
            }
            NSString *alone = [scratch stringByAppendingPathComponent:@"named-alone"];
            [fm createDirectoryAtPath:alone withIntermediateDirectories:YES attributes:nil error:NULL];
            WQMAssert(single && [opened extractEntry:single toPath:[alone stringByAppendingPathComponent:single.path.lastPathComponent] error:NULL] &&
                      [WQMStoredNames(alone).firstObject isEqualToData:[NSData dataWithBytes:accented length:strlen(accented)]],
                      @"a single extracted file keeps the bytes of its name");
        }

        // A part that is not there is simply absent (above); one that cannot be looked at
        // stops the write instead of leaving a container without it.
        {
            NSString *odd = [scratch stringByAppendingPathComponent:@"odd"];
            WQMWrite([odd stringByAppendingPathComponent:@"Documents"], WQMPattern(8, 1));   // a file where a folder is expected
            NSUInteger published = [fm contentsOfDirectoryAtPath:[library stringByAppendingPathComponent:@"_encrypted"] error:NULL].count;
            error = nil;
            WQMAssert(![WQMEncryptedBackup writeFromDirectory:odd parts:@[@"Documents/Inbox"] summary:summary deviceKey:deviceKey keyVersion:1
                                                      library:library staging:staging stats:nil progress:nil error:&error] &&
                      error.code == WQMEncryptedBackupErrorIO, @"a part that cannot be looked at stops the write");
            WQMAssert([fm contentsOfDirectoryAtPath:[library stringByAppendingPathComponent:@"_encrypted"] error:NULL].count == published &&
                      [fm contentsOfDirectoryAtPath:staging error:NULL].count == 0, @"and nothing is published or left in staging");
        }

        // Switching the device key: the new wrap goes in beside the old one, which stays until it
        // is dropped; the backup opens with either meanwhile, and a header that cannot be
        // written leaves it as it was.
        {
            NSString *switched = [WQMEncryptedBackup writeFromDirectory:source parts:@[@"Documents"] summary:summary deviceKey:deviceKey keyVersion:1
                                                                library:library staging:staging stats:nil progress:nil error:NULL];
            NSData *newKey = [WQMCrypto randomBytes:32 error:NULL], *stranger = [WQMCrypto randomBytes:32 error:NULL];
            NSData *oldID = [WQMKeyStore keyIDForDeviceKey:deviceKey], *newID = [WQMKeyStore keyIDForDeviceKey:newKey];
            NSData *(^headerBytes)(void) = ^NSData *{ return [NSData dataWithContentsOfFile:[switched stringByAppendingPathComponent:@"header.plist"]]; };
            NSData *untouched = headerBytes();
            WQMAssert([WQMEncryptedBackup handOverContainerAtPath:switched fromDeviceKey:stranger toDeviceKey:newKey keyVersion:2 error:NULL] == WQMKeyHandoverNotOpened &&
                      [headerBytes() isEqualToData:untouched], @"a key that does not open the backup hands nothing over and changes nothing");
            chmod(switched.fileSystemRepresentation, 0555);
            error = nil;
            WQMAssert([WQMEncryptedBackup handOverContainerAtPath:switched fromDeviceKey:deviceKey toDeviceKey:newKey keyVersion:2 error:&error] == WQMKeyHandoverFailed &&
                      error && [headerBytes() isEqualToData:untouched], @"a header that cannot be written is reported, and the backup is as it was");
            chmod(switched.fileSystemRepresentation, 0755);
            WQMAssert([WQMEncryptedBackup openAtPath:switched deviceKey:deviceKey error:NULL] != nil, @"it still opens with the key in use");
            WQMAssert([WQMEncryptedBackup handOverContainerAtPath:switched fromDeviceKey:deviceKey toDeviceKey:newKey keyVersion:2 error:NULL] == WQMKeyHandoverAdded,
                      @"the new key's wrap is added");
            WQMAssert([WQMEncryptedBackup openAtPath:switched deviceKey:deviceKey error:NULL] && [WQMEncryptedBackup openAtPath:switched deviceKey:newKey error:NULL],
                      @"with both wraps the backup opens with either key");
            WQMAssert([[WQMEncryptedBackup deviceKeyIDsAtPath:switched] isEqualToArray:@[newID, oldID]] &&
                      [[WQMEncryptedBackup deviceKeyVersionsAtPath:switched] isEqualToArray:@[@2, @1]] &&
                      [[WQMEncryptedBackup deviceKeyIDAtPath:switched] isEqualToData:newID], @"the new wrap is listed first, the old one after it");
            WQMAssert([WQMEncryptedBackup handOverContainerAtPath:switched fromDeviceKey:deviceKey toDeviceKey:newKey keyVersion:2 error:NULL] == WQMKeyHandoverAlreadyThere,
                      @"handing over twice adds nothing");
            BOOL changed = NO;
            WQMAssert([WQMEncryptedBackup removeDeviceWrapsAtPath:switched where:^BOOL(NSDictionary *wrap) { return ![wrap[@"KeyID"] isEqual:newID]; } changed:&changed error:NULL] && changed,
                      @"the old key's wrap is dropped");
            error = nil;
            WQMAssert([WQMEncryptedBackup openAtPath:switched deviceKey:newKey error:NULL] &&
                      ![WQMEncryptedBackup openAtPath:switched deviceKey:deviceKey error:&error] && error.code == WQMEncryptedBackupErrorOtherKey,
                      @"after that only the new key opens it");
            WQMAssert([WQMEncryptedBackup removeDeviceWrapsAtPath:switched where:^BOOL(NSDictionary *wrap) { return YES; } changed:&changed error:NULL] && !changed &&
                      [WQMEncryptedBackup openAtPath:switched deviceKey:newKey error:NULL], @"the last device wrap is never dropped");
            // A wrap of the key in use that does not authenticate: that backup was not openable.
            NSMutableDictionary *header = [[NSPropertyListSerialization propertyListWithData:headerBytes() options:NSPropertyListMutableContainers format:NULL error:NULL] mutableCopy];
            NSMutableDictionary *wrap = [header[@"KeyWraps"][0] mutableCopy];
            NSMutableData *sealed = [wrap[@"Ciphertext"] mutableCopy];
            ((uint8_t *)sealed.mutableBytes)[0] ^= 1;
            wrap[@"Ciphertext"] = sealed;
            header[@"KeyWraps"] = @[wrap];
            [[NSPropertyListSerialization dataWithPropertyList:header format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]
                writeToFile:[switched stringByAppendingPathComponent:@"header.plist"] atomically:YES];
            WQMAssert([WQMEncryptedBackup handOverContainerAtPath:switched fromDeviceKey:newKey toDeviceKey:stranger keyVersion:3 error:NULL] == WQMKeyHandoverNotOpened,
                      @"a wrap that does not authenticate is not handed over");
        }

        // K is handed out as a copy; the one the backup works with goes with it.
        {
            NSString *any = [WQMEncryptedBackup writeFromDirectory:source parts:@[@"Documents"] summary:summary deviceKey:deviceKey keyVersion:1
                                                           library:library staging:staging stats:nil progress:nil error:NULL];
            NSData *handed = nil;
            @autoreleasepool {
                WQMEncryptedBackup *held = [WQMEncryptedBackup openAtPath:any deviceKey:deviceKey error:NULL];
                handed = held.contentKey;
                WQMAssert(handed.length == 32 && handed != held.contentKey && [handed isEqualToData:held.contentKey], @"K is handed out as a copy");
            }
            WQMAssert([WQMEncryptedBackup openAtPath:any contentKey:handed error:NULL] != nil, @"a copy handed out still opens the backup after it is gone");
        }

        // File-table rows of a package from elsewhere: a value of another kind where a number
        // belongs makes the row unusable, it does not stop the app.
        NSDictionary *folderRow = @{@"Path": @"folder", @"Type": @(WQMEncryptedEntryTypeDirectory), @"Mode": @0755, @"MTime": @1, @"MTimeNs": @2};
        WQMAssert([WQMEncryptedEntry entryWithDictionary:folderRow] != nil, @"a row with numbers where numbers belong is read");
        for (NSString *key in @[@"Size", @"MTime", @"MTimeNs", @"Mode", @"Protection"]) {
            for (id wrong in @[@"12", [NSData dataWithBytes:"x" length:1], @[@1]]) {
                NSMutableDictionary *row = [folderRow mutableCopy];
                row[key] = wrong;
                BOOL threw = NO;
                id made = nil;
                @try { made = [WQMEncryptedEntry entryWithDictionary:row]; } @catch (NSException *exception) { threw = YES; }
                WQMAssert(!threw && !made, [NSString stringWithFormat:@"a row whose %@ is a %@ is refused, not acted on", key, [wrong class]]);
            }
        }

        [fm removeItemAtPath:scratch error:NULL];
        if (gFailures == 0) fprintf(stdout, "WQMEncryptedBackupTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
