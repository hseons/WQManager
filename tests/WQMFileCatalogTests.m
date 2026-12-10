#import <Foundation/Foundation.h>
#import <dirent.h>
#import <sys/stat.h>
#import "WQMFileCatalog.h"
#import "WQBulkListing.h"
static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }
static void Write(NSString *root, NSString *path, NSString *text) {
    NSString *target = [root stringByAppendingPathComponent:path];
    [NSFileManager.defaultManager createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:target atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

/// The walk as it was before bulk listing (readdir + lstat), kept here as the
/// reference the catalog must still agree with entry by entry.
static void ReferenceWalk(NSString *root, NSString *relative, NSMutableDictionary *files, NSUInteger *skipped)
{
    NSString *dir = relative.length ? [root stringByAppendingPathComponent:relative] : root;
    DIR *directory = opendir(dir.fileSystemRepresentation);
    if (!directory) return;
    struct dirent *entry;
    while ((entry = readdir(directory))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->d_name length:strlen(entry->d_name)];
        NSString *path = relative.length ? [relative stringByAppendingPathComponent:name] : name;
        struct stat st;
        if (lstat([root stringByAppendingPathComponent:path].fileSystemRepresentation, &st) != 0) { (*skipped)++; continue; }
        if (S_ISDIR(st.st_mode)) ReferenceWalk(root, path, files, skipped);
        else if (S_ISREG(st.st_mode)) {
            files[path] = @{@"Bytes": @(st.st_size),
                @"Identity": @{@"Device": @(st.st_dev), @"Inode": @(st.st_ino), @"Size": @(st.st_size),
                    @"MTime": @(st.st_mtimespec.tv_sec), @"MTimeNS": @(st.st_mtimespec.tv_nsec),
                    @"CTime": @(st.st_ctimespec.tv_sec), @"CTimeNS": @(st.st_ctimespec.tv_nsec)},
                @"Modified": [NSDate dateWithTimeIntervalSince1970:st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9]};
        } else (*skipped)++;
    }
    closedir(directory);
}

/// The bulk listing must report what the reference walk reports: the same
/// files, sizes, identities and dates, and the same number of skipped items.
static void CheckAgreesWithReference(NSString *base)
{
    NSString *root = [base stringByAppendingPathComponent:@"tree"];
    NSFileManager *manager = NSFileManager.defaultManager;
    Write(root, @"Documents/一样.txt", @"same");
    Write(root, @"Documents/e\u0301t\u00e9.txt", @"accented, decomposed and composed");
    Write(root, @"Documents/emoji 📦 name.dat", @"x");
    Write(root, @"Library/Application Support/deep/a/b/c/d/e/f/g/leaf.bin", @"deep");
    Write(root, @"Library/Caches/blob.bin", [@"" stringByPaddingToLength:70000 withString:@"z" startingAtIndex:0]);
    Write(root, @"tmp/zero.bin", @"");
    for (NSUInteger index = 0; index < 1500; index++)
        Write(root, [NSString stringWithFormat:@"Documents/many/file-%04lu.txt", (unsigned long)index],
              [NSString stringWithFormat:@"%lu", (unsigned long)index]);
    [manager createDirectoryAtPath:[root stringByAppendingPathComponent:@"Documents/empty"] withIntermediateDirectories:YES attributes:nil error:nil];
    link([root stringByAppendingPathComponent:@"Documents/一样.txt"].fileSystemRepresentation,
         [root stringByAppendingPathComponent:@"Documents/hard link.txt"].fileSystemRepresentation);
    [manager createSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"Documents/link"] withDestinationPath:@"一样.txt" error:nil];
    [manager createSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"dirlink"] withDestinationPath:@"Library" error:nil];
    mkfifo([root stringByAppendingPathComponent:@"tmp/pipe"].fileSystemRepresentation, 0600);

    NSMutableDictionary *expected = [NSMutableDictionary new];
    NSUInteger expectedSkipped = 0;
    ReferenceWalk(root, @"", expected, &expectedSkipped);
    WQMFileCatalog *catalog = [WQMFileCatalog scanRoot:root cancellation:[WQMFileCatalogCancellation new]];
    Check(catalog.complete, @"bulk listing: an ordinary tree enumerates completely");
    Check(catalog.files.count == expected.count,
          [NSString stringWithFormat:@"bulk listing: %lu files, reference %lu", (unsigned long)catalog.files.count, (unsigned long)expected.count]);
    Check(catalog.skippedEntries == expectedSkipped,
          [NSString stringWithFormat:@"bulk listing: %lu skipped, reference %lu", (unsigned long)catalog.skippedEntries, (unsigned long)expectedSkipped]);
    NSUInteger mismatched = 0;
    for (WQMFileEntry *file in catalog.files) {
        NSDictionary *reference = expected[file.relativePath];
        if (!reference || file.bytes != [reference[@"Bytes"] unsignedLongLongValue] ||
            ![file.identity isEqual:reference[@"Identity"]] || ![file.modifiedAt isEqualToDate:reference[@"Modified"]]) {
            if (mismatched++ < 3) fprintf(stderr, "  mismatch: %s\n", file.relativePath.UTF8String);
        }
    }
    Check(mismatched == 0, @"bulk listing: every file matches the reference path, size, identity and date");
    for (NSUInteger index = 1; index < catalog.files.count; index++) {
        WQMFileEntry *a = catalog.files[index - 1], *b = catalog.files[index];
        if (a.bytes < b.bytes || (a.bytes == b.bytes && [a.relativePath compare:b.relativePath] == NSOrderedDescending)) {
            Check(NO, @"bulk listing: files stay largest first, then by path"); break;
        }
    }
    WQMFileCatalogCancellation *cancelled = [WQMFileCatalogCancellation new];
    [cancelled cancel];
    WQMFileCatalog *stopped = [WQMFileCatalog scanRoot:root cancellation:cancelled];
    Check(!stopped.complete && stopped.files.count == 0, @"bulk listing: a cancelled scan is incomplete and empty");
    Check(catalog.incompleteReason == nil, @"a complete catalog has no incomplete reason");
    Check([stopped.incompleteReason isEqualToString:@"cancelled"], @"a cancelled catalog says it was cancelled");
    NSString *locked = [root stringByAppendingPathComponent:@"Library/locked"];
    Write(root, @"Library/locked/secret.bin", @"secret");
    chmod(locked.fileSystemRepresentation, 0);
    WQMFileCatalog *partial = [WQMFileCatalog scanRoot:root cancellation:[WQMFileCatalogCancellation new]];
    chmod(locked.fileSystemRepresentation, 0700);
    Check(!partial.complete && [partial.incompleteReason hasPrefix:@"a folder could not be opened"],
          [NSString stringWithFormat:@"an unreadable folder is named as the reason (%@)", partial.incompleteReason]);
    WQMFileCatalog *linked = [WQMFileCatalog scanRoot:[root stringByAppendingPathComponent:@"dirlink"] cancellation:[WQMFileCatalogCancellation new]];
    Check(!linked.complete && [linked.incompleteReason hasPrefix:@"the folder could not be opened"],
          [NSString stringWithFormat:@"a linked root is named as the reason (%@)", linked.incompleteReason]);
}

int main(void) { @autoreleasepool {
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *left = [base stringByAppendingPathComponent:@"left"], *right = [base stringByAppendingPathComponent:@"right"];
    Write(left, @"Documents/一样.txt", @"same"); Write(right, @"Documents/一样.txt", @"same");
    Write(left, @"Library/config.json", @"AAAA"); Write(right, @"Library/config.json", @"BBBB");
    Write(left, @"Documents/removed.mp4", @"video fixture"); Write(right, @"Documents/added.txt", @"new");
    NSDate *fixedDate = [NSDate dateWithTimeIntervalSince1970:1000];
    for (NSString *root in @[left, right]) for (NSString *path in @[@"Documents/一样.txt", @"Library/config.json"])
        [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate:fixedDate} ofItemAtPath:[root stringByAppendingPathComponent:path] error:nil];
    [NSFileManager.defaultManager createSymbolicLinkAtPath:[left stringByAppendingPathComponent:@"outside"] withDestinationPath:base error:nil];
    WQMFileCatalogCancellation *token = [WQMFileCatalogCancellation new];
    WQMFileCatalog *a = [WQMFileCatalog scanRoot:left cancellation:token], *b = [WQMFileCatalog scanRoot:right cancellation:token];
    Check(a.complete && b.complete, @"ordinary trees enumerate completely");
    Check(a.files.count == 3 && a.skippedEntries == 1, @"links are not followed or indexed as files");
    Check([a filesMatching:@"一样" extension:@"txt" minimumBytes:0 limit:1000].count == 1, @"unicode and extension filter work together");
    Check([a filesMatching:@"" extension:@"" minimumBytes:10 limit:1000].count == 1, @"minimum size filter works");
    NSArray *metadata = [WQMFileCatalog compareOlder:a newer:b exact:NO cancellation:token];
    Check(metadata.count == 2, @"metadata does not pretend equal-size, equal-time rewrites are detected");
    NSArray *exact = [WQMFileCatalog compareOlder:a newer:b exact:YES cancellation:token];
    Check(exact.count == 3, @"exact comparison detects same-size rewritten content");
    Check([exact[0][@"Kind"] isEqual:@"added"] && [exact[1][@"Kind"] isEqual:@"removed"], @"comparison direction is older to newer");
    Write(right, @"Library/config.json", @"CCCC");
    Check([WQMFileCatalog compareOlder:a newer:b exact:YES cancellation:token] == nil, @"a file replaced after indexing invalidates exact comparison");
    [token cancel];
    Check([WQMFileCatalog compareOlder:a newer:b exact:YES cancellation:token] == nil, @"cancellation has no complete result");
    Check(![WQMFileCatalog scanRoot:[left stringByAppendingPathComponent:@"outside"] cancellation:[WQMFileCatalogCancellation new]].complete, @"symlink roots are rejected");
    a.complete = NO;
    Check([WQMFileCatalog compareOlder:a newer:b exact:NO cancellation:[WQMFileCatalogCancellation new]] == nil, @"partial catalog never produces a complete comparison");
    CheckAgreesWithReference(base);
    // The readdir + fstatat fallback, used for a folder that refuses the bulk call,
    // must describe the same tree the same way.
    WQBulkListForceFallbackForTesting = YES;
    CheckAgreesWithReference(base);
    WQBulkListForceFallbackForTesting = NO;
    [NSFileManager.defaultManager removeItemAtPath:base error:nil];
} printf("WQM file catalog tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
