#import <Foundation/Foundation.h>
// Failure before Foundation can supply an error callback. Only this test
// translation unit sees the substituted file manager, never other threads.
@interface DigestFileManager : NSFileManager
@property (class, nonatomic, readonly) DigestFileManager *defaultManager;
@end
static BOOL failEnumeration;
@implementation DigestFileManager
+ (DigestFileManager *)defaultManager { return [self new]; }
- (NSDirectoryEnumerator<NSURL *> *)enumeratorAtURL:(NSURL *)url includingPropertiesForKeys:(NSArray<NSURLResourceKey> *)keys
    options:(NSDirectoryEnumerationOptions)options errorHandler:(BOOL (^)(NSURL *, NSError *))handler
{
    if (failEnumeration) return nil;
    return [super enumeratorAtURL:url includingPropertiesForKeys:keys options:options errorHandler:handler];
}
@end
#define NSFileManager DigestFileManager
#import "WQAppsSupport.h"
#undef NSFileManager
#import "WQMFileCopy.h"
#import "legacy/WQAppsSupport_v0.6.2.h"
#import <unistd.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static void CheckLargeContentHash(NSFileManager *fm)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"wqm-large-hash-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    WQMAssert([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil],
              @"large hash fixture should be created");
    NSString *file = [root stringByAppendingPathComponent:@"a.bin"];
    NSMutableData *data = [NSMutableData dataWithLength:256 * 1024 + 37];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger i = 0; i < data.length; i++) bytes[i] = (uint8_t)(i * 31 + 7);
    WQMAssert([data writeToFile:file atomically:NO], @"multi-chunk fixture should be written");

    __block unsigned long long consumed = 0;
    __block NSUInteger calls = 0, largest = 0, last = 0;
    BOOL exists = NO;
    NSString *error = nil;
    NSString *hash = WQAppsSupportTreeContentSignaturePaced(root, &exists, ^(unsigned long long count) {
        consumed += count;
        calls++;
        largest = MAX(largest, (NSUInteger)count);
        last = (NSUInteger)count;
    }, &error);
    WQMAssert(exists && hash.length == CC_SHA256_DIGEST_LENGTH * 2, error ?: @"large hash should succeed");
    WQMAssert(consumed == data.length, @"content hashing consumes every byte, including the tail");
    // Byte counts alone also pass with an accidental sizeof(pointer) read.
    WQMAssert(calls == 5 && largest == 64 * 1024 && last == 37,
              @"content reads use the real 64 KiB capacity, not sizeof a buffer pointer");
    WQMAssert([hash isEqualToString:WQAppsSupportLegacy062_TreeContentSignature(root, NULL, NULL)],
              @"multi-chunk content hashes remain compatible with existing backups");

    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    consumed = 0;
    WQMAssert(WQAppsSupportTreeContentSignatureCancellable(root, NULL, ^(unsigned long long count) {
        consumed += count;
        [progress cancel];
    }, progress, NULL) == nil && consumed == 64 * 1024,
              @"a multi-chunk hash still stops at cancellation");

    // The error is created inside a per-entry pool. It must survive that pool
    // before being written through the caller's autoreleasing error pointer.
    NSString *vanishing = [root stringByAppendingPathComponent:@"z-gone.bin"];
    for (NSUInteger run = 0; run < 3; run++) {
        WQMAssert([data writeToFile:vanishing atomically:NO], @"vanishing fixture should be written");
        __block BOOL removed = NO;
        error = nil;
        hash = WQAppsSupportTreeContentSignaturePaced(root, NULL, ^(unsigned long long count) {
            (void)count;
            if (!removed) {
                removed = YES;
                [fm removeItemAtPath:vanishing error:nil];
            }
        }, &error);
        WQMAssert(hash == nil && [error containsString:@"z-gone.bin"],
                  @"a per-entry error survives draining its autorelease pool");
    }
    [fm removeItemAtPath:root error:nil];
}

static void CheckRepeatedDirectoryWalks(NSFileManager *fm)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"wqm-many-paths-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSData *payload = [@"payload" dataUsingEncoding:NSUTF8StringEncoding];
    for (NSUInteger folder = 0; folder < 16; folder++) {
        @autoreleasepool {
            NSString *directory = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"d%02lu", (unsigned long)folder]];
            WQMAssert([fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil],
                      @"directory walk fixture should be created");
            for (NSUInteger file = 0; file < 32; file++) {
                NSString *path = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"项目-%02lu.txt", (unsigned long)file]];
                WQMAssert([payload writeToFile:path atomically:NO], @"directory walk file should be written");
            }
        }
    }
    NSString *legacyHash = WQAppsSupportLegacy062_TreeContentSignature(root, NULL, NULL);
    for (NSUInteger run = 0; run < 4; run++) {
        @autoreleasepool {
            NSString *error = nil, *identity = nil, *shape = nil;
            unsigned long long total = 0;
            NSArray<NSString *> *paths = WQAppsSupportCompleteTreePaths(root, nil, &error);
            WQMAssert(paths.count == 16 + 512 && [paths isEqualToArray:[paths sortedArrayUsingSelector:@selector(compare:)]],
                      @"repeated enumeration retains every path in the same sorted order");
            WQMAssert(WQAppsSupportTreeDigests(root, NULL, &identity, &shape, &total, &error) && total == 512 * payload.length,
                      error ?: @"repeated metadata hashing retains the correct byte count");
            WQMAssert([identity isEqualToString:WQAppsSupportTreeSignature(root, YES, NULL, &error)] &&
                      [shape isEqualToString:WQAppsSupportTreeSignature(root, NO, NULL, &error)],
                      @"per-entry pools do not alter metadata signatures");
            WQMAssert([WQAppsSupportTreeContentSignature(root, NULL, &error) isEqualToString:legacyHash],
                      error ?: @"repeated content hashing is compatible with existing backups");
            WQMAssert(WQMAppsSupportTreeSize(root) == total, @"pooled size enumeration keeps the total");
        }
    }
    [fm removeItemAtPath:root error:nil];
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        CheckLargeContentHash(fm);
        CheckRepeatedDirectoryWalks(fm);
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                          [@"wqm-digest-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        NSString *sub = [root stringByAppendingPathComponent:@"sub"];
        NSString *empty = [root stringByAppendingPathComponent:@"empty"];
        WQMAssert([fm createDirectoryAtPath:sub withIntermediateDirectories:YES attributes:nil error:nil],
                  @"fixture directory should be created");
        WQMAssert([fm createDirectoryAtPath:empty withIntermediateDirectories:NO attributes:nil error:nil],
                  @"empty directory should be created");

        NSData *alpha = [@"alpha" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *beta = [@"beta-beta" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *han = [@"中文内容" dataUsingEncoding:NSUTF8StringEncoding];
        NSString *fileA = [root stringByAppendingPathComponent:@"a.txt"];
        NSString *fileB = [sub stringByAppendingPathComponent:@"b.txt"];
        NSString *fileC = [root stringByAppendingPathComponent:@"中文.txt"];
        [alpha writeToFile:fileA atomically:YES];
        [beta writeToFile:fileB atomically:YES];
        [han writeToFile:fileC atomically:YES];
        chmod(fileA.fileSystemRepresentation, 0640);
        WQMAssert([fm createSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"link"]
                                   withDestinationPath:@"a.txt" error:nil],
                  @"fixture symlink should be created");

        NSString *error = nil;
        BOOL exists = NO;
        failEnumeration = YES;
        WQMAssert(!WQAppsSupportTreeContentSignature(root, NULL, &error) && error.length,
                  @"a nil enumerator must not produce the digest of an empty directory");
        error = nil;
        WQMAssert(!WQAppsSupportTreeDigests(root, NULL, NULL, NULL, NULL, &error) && error.length,
                  @"a nil enumerator must fail metadata verification too");
        failEnumeration = NO;
        error = nil;
        WQMAssert([WQAppsSupportCompleteTreePaths(empty, nil, &error) isEqual:@[]] && !error,
                  @"an actual empty directory is still readable");
        NSString *legacyIdentity = WQAppsSupportTreeSignature(root, YES, &exists, &error);
        WQMAssert(legacyIdentity.length > 0 && exists, error ?: @"legacy identity should succeed");
        NSString *legacyShape = WQAppsSupportTreeSignature(root, NO, &exists, &error);
        WQMAssert(legacyShape.length > 0 && exists, error ?: @"legacy shape should succeed");

        NSString *identity = nil;
        NSString *shape = nil;
        unsigned long long total = 0;
        error = nil;
        exists = NO;
        BOOL merged = WQAppsSupportTreeDigests(root, &exists, &identity, &shape, &total, &error);
        WQMAssert(merged && exists, error ?: @"merged digests should succeed");
        WQMAssert([identity isEqualToString:legacyIdentity],
                  @"merged identity must match the legacy identity digest");
        WQMAssert([shape isEqualToString:legacyShape],
                  @"merged shape must match the legacy shape digest");
        unsigned long long expected = (unsigned long long)(alpha.length + beta.length + han.length);
        WQMAssert(total == expected, @"merged byte count must match the regular-file bytes");

        NSString *missing = [root stringByAppendingPathComponent:@"missing"];
        exists = YES;
        NSString *missingIdentity = nil;
        NSString *missingShape = nil;
        unsigned long long missingTotal = 99;
        WQMAssert(WQAppsSupportTreeDigests(missing, &exists, &missingIdentity, &missingShape,
                                           &missingTotal, NULL),
                  @"a missing tree is reported, not treated as an error");
        WQMAssert(!exists, @"a missing tree should report exists=NO");
        WQMAssert([missingIdentity isEqualToString:@"<missing>"] &&
                  [missingShape isEqualToString:@"<missing>"],
                  @"a missing tree should yield placeholder digests");
        WQMAssert(missingTotal == 0, @"a missing tree should have no bytes");

        exists = NO;
        error = nil;
        WQMAssert(WQAppsSupportTreeDigests(fileA, &exists, NULL, NULL, NULL, &error) == NO,
                  @"a regular file is not a tree");
        WQMAssert(error.length > 0, @"a non-directory root should set an error");

        if (geteuid() != 0) {
            chmod(sub.fileSystemRepresentation, 0000);
            error = nil;
            WQMAssert(WQAppsSupportTreeContentSignature(root, &exists, &error) == nil && error.length,
                      @"an unreadable descendant prevents a successful content digest");
            chmod(sub.fileSystemRepresentation, 0755);
        }

        NSProgress *inspection = [NSProgress discreteProgressWithTotalUnitCount:1];
        NSString *cancelled = WQAppsSupportTreeContentSignatureCancellable(root, &exists,
            ^(unsigned long long bytes) { [inspection cancel]; }, inspection, NULL);
        WQMAssert(cancelled == nil, @"a cancelled scan returns no usable digest");

        NSString *fingerprintPath = [root stringByAppendingPathComponent:@"fingerprint.txt"];
        [@"one" writeToFile:fingerprintPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *first = WQAppsSupportFileFingerprint(fingerprintPath);
        WQMAssert(first.length > 0, @"a file fingerprint should be produced");
        WQMAssert([first isEqualToString:WQAppsSupportFileFingerprint(fingerprintPath)],
                  @"a file fingerprint should be stable while the file is unchanged");
        [@"two" writeToFile:fingerprintPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSString *second = WQAppsSupportFileFingerprint(fingerprintPath);
        WQMAssert(second.length > 0 && ![first isEqualToString:second],
                  @"rewriting a file must change its fingerprint");
        WQMAssert(WQAppsSupportFileFingerprint(missing) == nil,
                  @"a missing file has no fingerprint");

        [fm removeItemAtPath:root error:nil];

        // Sockets and named pipes are left out of listings, digests, signatures and
        // copies alike (WQMFileCopy.h): a tree with them reads as the tree without.
        // A short folder: a socket path must fit in 104 bytes.
        NSString *special = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"wqs-%d", getpid()]];
        NSString *plain = [special stringByAppendingPathComponent:@"plain"];
        NSString *mixed = [special stringByAppendingPathComponent:@"mixed"];
        for (NSString *tree in @[plain, mixed]) {
            [fm createDirectoryAtPath:[tree stringByAppendingPathComponent:@"d"] withIntermediateDirectories:YES attributes:nil error:nil];
            [@"same" writeToFile:[tree stringByAppendingPathComponent:@"d/f.txt"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
            NSDate *when = [NSDate dateWithTimeIntervalSince1970:1700000000];
            [fm setAttributes:@{NSFileModificationDate: when} ofItemAtPath:[tree stringByAppendingPathComponent:@"d/f.txt"] error:nil];
        }
        NSString *pipePath = [mixed stringByAppendingPathComponent:@"d/p"];
        NSString *socketPath = [mixed stringByAppendingPathComponent:@"s"];
        WQMAssert(mkfifo(pipePath.fileSystemRepresentation, 0600) == 0, @"a named pipe is made");
        int unixSocket = socket(AF_UNIX, SOCK_STREAM, 0);
        struct sockaddr_un address = {0};
        address.sun_family = AF_UNIX;
        strlcpy(address.sun_path, socketPath.fileSystemRepresentation, sizeof(address.sun_path));
        WQMAssert(bind(unixSocket, (struct sockaddr *)&address, sizeof(address)) == 0, @"a socket file is made");
        close(unixSocket);
        WQMAssert(WQMIsSpecialFileAtPath(pipePath) && WQMIsSpecialFileAtPath(socketPath) &&
                  !WQMIsSpecialFileAtPath([mixed stringByAppendingPathComponent:@"d/f.txt"]), @"special files are told apart");
        NSArray *listed = WQAppsSupportCompleteTreePaths(mixed, nil, NULL);
        WQMAssert([listed isEqualToArray:@[@"d", @"d/f.txt"]], [NSString stringWithFormat:@"listings leave special files out: %@", listed]);
        BOOL plainExists = NO, mixedExists = NO;
        NSString *plainSignature = WQAppsSupportTreeContentSignature(plain, &plainExists, NULL);
        NSString *mixedSignature = WQAppsSupportTreeContentSignature(mixed, &mixedExists, NULL);
        WQMAssert(plainSignature && [plainSignature isEqualToString:mixedSignature],
                  @"content signatures leave special files out");
        NSString *plainShape = nil, *mixedShape = nil;
        WQAppsSupportTreeDigests(plain, NULL, NULL, &plainShape, NULL, NULL);
        WQAppsSupportTreeDigests(mixed, NULL, NULL, &mixedShape, NULL, NULL);
        WQMAssert(plainShape && [plainShape isEqualToString:mixedShape], @"shape digests leave special files out");
        NSString *copied = [special stringByAppendingPathComponent:@"copied"];
        NSError *copyError = nil;
        WQMAssert([WQMCopyingFileManager() copyItemAtPath:mixed toPath:copied error:&copyError],
                  [NSString stringWithFormat:@"a tree with special files copies: %@", copyError]);
        WQMAssert([fm fileExistsAtPath:[copied stringByAppendingPathComponent:@"d/f.txt"]] &&
                  ![fm fileExistsAtPath:[copied stringByAppendingPathComponent:@"d/p"]] &&
                  ![fm fileExistsAtPath:[copied stringByAppendingPathComponent:@"s"]],
                  @"the copy has the files and leaves the special ones out");
        WQMAssert(![NSFileManager.defaultManager copyItemAtPath:mixed toPath:[special stringByAppendingPathComponent:@"plain-copy"] error:NULL],
                  @"(a plain copy fails on them, which is why backups use this one)");
        // WQMExactPath: an entry made through it keeps the bytes of a name with composed
        // characters, which -fileSystemRepresentation stores decomposed; a tree copied
        // entry by entry under exact names has the content signature of its source.
        {
            NSString *names = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"names-" stringByAppendingString:NSUUID.UUID.UUIDString]];
            NSString *from = [names stringByAppendingPathComponent:@"from"], *exact = [names stringByAppendingPathComponent:@"exact"];
            NSString *rewritten = [names stringByAppendingPathComponent:@"rewritten"];
            for (NSString *each in @[from, exact, rewritten]) [fm createDirectoryAtPath:each withIntermediateDirectories:YES attributes:nil error:nil];
            const char *stored[] = {"caf\xc3\xa9.txt", "\xed\x95\x9c\xea\xb8\x80.txt", "\xe3\x81\x8c.txt", "\xe4\xb8\xad\xe6\x96\x87.txt", "plain.txt"};
            for (NSUInteger index = 0; index < 5; index++) {
                char path[PATH_MAX];
                snprintf(path, sizeof(path), "%s/%s", from.fileSystemRepresentation, stored[index]);
                FILE *file = fopen(path, "w");
                if (file) { fputs("x", file); fclose(file); }
            }
            NSArray<NSString *> *listed = [fm contentsOfDirectoryAtPath:from error:nil];
            WQMAssert(listed.count == 5, @"the named files are listed");
            for (NSString *name in listed) {
                // as wq_copy_contents_impl and wq_copy_entry install a copy: made aside, renamed into place
                for (NSString *into in @[exact, rewritten]) {
                    NSString *aside = [into stringByAppendingPathComponent:@".aside"];
                    [fm copyItemAtPath:[from stringByAppendingPathComponent:name] toPath:aside error:nil];
                    NSString *destination = [into stringByAppendingPathComponent:name];
                    rename(aside.fileSystemRepresentation, into == exact ? WQMExactPath(destination) : destination.fileSystemRepresentation);
                }
            }
            NSArray<NSString *> *source = WQAppsSupportCompleteTreePaths(from, nil, NULL);
            WQMAssert([WQAppsSupportCompleteTreePaths(exact, nil, NULL) isEqualToArray:source], @"entries installed under exact names are listed as their source is");
            BOOL there = NO;
            NSString *signature = WQAppsSupportTreeContentSignature(from, &there, NULL);
            WQMAssert(signature && [WQAppsSupportTreeContentSignature(exact, &there, NULL) isEqualToString:signature],
                      @"and the copy has the content signature of its source");
            // Why it matters: through -fileSystemRepresentation the same copy is another tree.
            WQMAssert(![WQAppsSupportCompleteTreePaths(rewritten, nil, NULL) isEqualToArray:source] &&
                      ![WQAppsSupportTreeContentSignature(rewritten, &there, NULL) isEqualToString:signature],
                      @"through -fileSystemRepresentation the names are rewritten and the signature differs (this is what WQMExactPath avoids)");
            [fm removeItemAtPath:names error:nil];
        }

        [fm removeItemAtPath:special error:nil];
    }

    if (gFailures) {
        fprintf(stderr, "%lu support digest test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM support digest tests passed\n");
    return 0;
}
