#import <Foundation/Foundation.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>
#import "WQBulkListing.h"

static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }
static void Write(NSString *root, NSString *path, NSUInteger bytes)
{
    NSString *target = [root stringByAppendingPathComponent:path];
    [NSFileManager.defaultManager createDirectoryAtPath:target.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSMutableData dataWithLength:bytes] writeToFile:target atomically:NO];
}

/// The total the system enumerator gave before (regular files only, links not
/// followed), walked with lstat as the reference.
static unsigned long long ReferenceTotal(NSString *root, unsigned long *entries)
{
    unsigned long long total = 0;
    NSDirectoryEnumerator *walker = [NSFileManager.defaultManager enumeratorAtPath:root];
    for (NSString *relative in walker) {
        (*entries)++;
        struct stat st;
        if (lstat([root stringByAppendingPathComponent:relative].fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode))
            total += (unsigned long long)st.st_size;
    }
    return total;
}

int main(void) { @autoreleasepool {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *root = [base stringByAppendingPathComponent:@"tree"];
    Write(root, @"Documents/一样.txt", 4);
    Write(root, @"Documents/été.txt", 33);
    Write(root, @"Library/Application Support/deep/a/b/c/d/e/f/g/leaf.bin", 12345);
    Write(root, @"Library/Caches/blob.bin", 70000);
    Write(root, @"tmp/zero.bin", 0);
    for (NSUInteger index = 0; index < 1200; index++)
        Write(root, [NSString stringWithFormat:@"Documents/many/file-%04lu.txt", (unsigned long)index], index);
    [manager createDirectoryAtPath:[root stringByAppendingPathComponent:@"Documents/empty"] withIntermediateDirectories:YES attributes:nil error:nil];
    link([root stringByAppendingPathComponent:@"Documents/一样.txt"].fileSystemRepresentation,
         [root stringByAppendingPathComponent:@"Documents/hard link.txt"].fileSystemRepresentation);
    [manager createSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"Documents/link"] withDestinationPath:@"一样.txt" error:nil];
    // A link to a large directory outside the tree must not be followed.
    Write(base, @"outside/big.bin", 1000000);
    [manager createSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"outside"] withDestinationPath:[base stringByAppendingPathComponent:@"outside"] error:nil];
    mkfifo([root stringByAppendingPathComponent:@"tmp/pipe"].fileSystemRepresentation, 0600);

    unsigned long referenceEntries = 0;
    unsigned long long reference = ReferenceTotal(root, &referenceEntries);
    int fd = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY);
    unsigned long long bytes = 0;
    unsigned long entries = 0;
    WQBulkMeasureOutcome outcome = WQBulkMeasure(fd, 0, 0, nil, &bytes, &entries);
    Check(outcome == WQBulkMeasureComplete, @"an ordinary tree is measured completely");
    Check(bytes == reference, [NSString stringWithFormat:@"total %llu matches the reference %llu", bytes, reference]);
    Check(entries == referenceEntries, [NSString stringWithFormat:@"%lu entries, reference %lu", entries, referenceEntries]);

    // The caller's descriptor is left where it was: measuring twice gives the same.
    unsigned long long again = 0;
    Check(WQBulkMeasure(fd, 0, 0, nil, &again, NULL) == WQBulkMeasureComplete && again == bytes,
          @"measuring the same descriptor twice gives the same total");

    unsigned long long partial = 0;
    Check(WQBulkMeasure(fd, 100, 0, nil, &partial, &entries) == WQBulkMeasureOverBudget && entries == 100 && partial < bytes,
          @"an entry budget stops early with a partial total");
    Check(WQBulkMeasure(fd, 0, 0, ^BOOL { return YES; }, &partial, NULL) == WQBulkMeasureStopped,
          @"a stop request ends the walk");

    // The one-by-one fallback gives the same total and entry count.
    WQBulkListForceFallbackForTesting = YES;
    unsigned long long fallbackBytes = 0;
    unsigned long fallbackEntries = 0;
    Check(WQBulkMeasure(fd, 0, 0, nil, &fallbackBytes, &fallbackEntries) == WQBulkMeasureComplete &&
          fallbackBytes == bytes && fallbackEntries == referenceEntries,
          [NSString stringWithFormat:@"the fallback measures %llu bytes in %lu entries like the bulk call", fallbackBytes, fallbackEntries]);
    WQBulkListForceFallbackForTesting = NO;

    __block NSUInteger listed = 0;
    __block BOOL sawDot = NO;
    Check(WQBulkList(fd, ^BOOL(const WQBulkEntry *entry) {
        listed++;
        if (entry->nameLength && entry->name[0] == '.' && (entry->nameLength == 1 || (entry->nameLength == 2 && entry->name[1] == '.'))) sawDot = YES;
        return YES;
    }) == 0, @"listing the root succeeds");
    Check(listed == 4 && !sawDot, [NSString stringWithFormat:@"the root lists its 4 entries (Documents, Library, tmp, the outside link) without . and .. (%lu)", (unsigned long)listed]);
    close(fd);

    // An unreadable subdirectory makes the result limited, not silently smaller.
    NSString *locked = [root stringByAppendingPathComponent:@"Library/locked"];
    Write(root, @"Library/locked/secret.bin", 999);
    chmod(locked.fileSystemRepresentation, 0);
    fd = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY);
    unsigned long long limitedBytes = 0;
    Check(WQBulkMeasure(fd, 0, 0, nil, &limitedBytes, NULL) == WQBulkMeasureLimited && limitedBytes == bytes,
          @"an unreadable subdirectory makes the measurement limited");
    close(fd);
    chmod(locked.fileSystemRepresentation, 0700);
    [manager removeItemAtPath:base error:nil];
} printf("WQ bulk listing tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
