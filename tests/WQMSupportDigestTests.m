#import <Foundation/Foundation.h>
#import "WQAppsSupport.h"
#import "WQMFileCopy.h"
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

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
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
        [fm removeItemAtPath:special error:nil];
    }

    if (gFailures) {
        fprintf(stderr, "%lu support digest test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM support digest tests passed\n");
    return 0;
}
