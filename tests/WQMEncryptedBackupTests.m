#import <Foundation/Foundation.h>
#import "WQMEncryptedBackup.h"
#import "WQMKeyStore.h"
#import "WQManager-Swift.h"
#include <sys/stat.h>
#include <sys/xattr.h>

static NSUInteger gFailures = 0;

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

        [fm removeItemAtPath:scratch error:NULL];
        if (gFailures == 0) fprintf(stdout, "WQMEncryptedBackupTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
