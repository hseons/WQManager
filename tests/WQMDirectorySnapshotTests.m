#import <Foundation/Foundation.h>
#import "WQMDirectorySnapshot.h"
#import "WQMFileCatalog.h"

static NSUInteger failures;
static void Check(BOOL ok, NSString *message) {
    if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); }
}
static void WriteBytes(NSString *root, NSString *path, NSUInteger length) {
    NSString *target = [root stringByAppendingPathComponent:path];
    [NSFileManager.defaultManager createDirectoryAtPath:target.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSMutableData dataWithLength:length] writeToFile:target atomically:YES];
}
static WQMDirectorySnapshot *Capture(NSString *root, NSString *identifier) {
    return [WQMDirectorySnapshot captureRoot:root bundleIdentifier:identifier
                             containerDevice:7 containerInode:11
                               cancellation:[WQMFileCatalogCancellation new]];
}
static NSDictionary *DictRowForPath(NSArray<NSDictionary *> *rows, NSString *path) {
    for (NSDictionary *row in rows) { if ([row[@"Path"] isEqual:path]) return row; }
    return nil;
}
static NSArray *ArrayRowForPath(NSArray<NSArray *> *rows, NSString *path) {
    for (NSArray *row in rows) { if ([row[0] isEqual:path]) return row; }
    return nil;
}
int main(void) { @autoreleasepool {
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *root = [base stringByAppendingPathComponent:@"app"];
    WriteBytes(root, @"Documents/keep.txt", 1000);
    WriteBytes(root, @"Documents/sub/big.bin", 2000);
    WriteBytes(root, @"Documents/表情🙂.bin", 10);
    WriteBytes(root, @"Library/cache.dat", 500);
    WriteBytes(root, @"root.txt", 10);
    WQMDirectorySnapshot *older = Capture(root, @"com.example.app");
    Check(older.isComplete, @"ordinary trees capture completely");
    Check(older.totalBytes == 3520 && older.fileCount == 5, @"total bytes and file count cover the tree");
    Check(older.directories.count == 4, @"the root plus every parent directory is indexed");
    Check([(NSNumber *)ArrayRowForPath(older.directories, @"Documents")[1] unsignedLongLongValue] == 3010, @"directory bytes sum child files");
    Check(!older.truncatedFiles && !older.truncatedDirectories, @"small trees are not truncated");

    WriteBytes(root, @"Documents/keep.txt", 1500);
    WriteBytes(root, @"Documents/sub/big.bin", 3000);
    WriteBytes(root, @"Documents/new.bin", 300);
    [NSFileManager.defaultManager removeItemAtPath:[root stringByAppendingPathComponent:@"Library/cache.dat"] error:nil];
    WQMDirectorySnapshot *newer = Capture(root, @"com.example.app");
    NSDictionary *comparison = [WQMDirectorySnapshot compareOlder:older newer:newer];
    Check(comparison != nil, @"complete snapshots with the same identity compare");
    Check([comparison[@"TotalDelta"] longLongValue] == 1300, @"total delta follows the captured trees");
    NSArray<NSDictionary *> *directories = comparison[@"Directories"];
    Check(directories.count == 4, @"changed directories only, largest change first");
    Check([directories[0][@"Path"] isEqual:@"Documents"] && [directories[0][@"Delta"] longLongValue] == 1800,
          @"directory deltas are aggregated and sorted by magnitude");
    Check([DictRowForPath(directories, @"Library")[@"Delta"] longLongValue] == -500, @"shrinking directories keep a negative delta");
    Check(![DictRowForPath(directories, @"Library")[@"ExistsAfter"] boolValue],
          @"a removed folder aggregate is not a jump target");
    Check([DictRowForPath(directories, @"Documents")[@"FilesAfter"] unsignedIntegerValue] == 4,
          @"file counts accompany directory deltas");
    Check([comparison[@"FilesComplete"] boolValue], @"file changes are complete for untruncated acquisitions");
    Check([comparison[@"AddedCount"] integerValue] == 1
          && [[comparison[@"Added"][0][@"Path"] lastPathComponent] isEqual:@"new.bin"],
          @"added files are reported");
    Check([comparison[@"RemovedCount"] integerValue] == 1
          && [[comparison[@"Removed"][0][@"Path"] lastPathComponent] isEqual:@"cache.dat"],
          @"removed files are reported");
    Check([comparison[@"ResizedCount"] integerValue] == 2, @"resized files are reported");
    Check([comparison[@"Directories"] count] <= 500, @"directory rows are bounded");

    WQMDirectorySnapshot *moved = [[WQMDirectorySnapshot alloc] init];
    moved.bundleIdentifier = newer.bundleIdentifier;
    moved.capturedAt = newer.capturedAt;
    moved.complete = YES;
    moved.containerDevice = 8;
    moved.containerInode = 11;
    moved.directories = newer.directories;
    moved.files = newer.files;
    moved.totalBytes = newer.totalBytes;
    Check([WQMDirectorySnapshot compareOlder:older newer:moved] == nil, @"a different container device breaks the series");
    moved.containerDevice = 0;
    Check([WQMDirectorySnapshot compareOlder:older newer:moved] == nil, @"unknown container identity never compares");

    WQMDirectorySnapshot *otherApp = [[WQMDirectorySnapshot alloc] init];
    otherApp.bundleIdentifier = @"com.example.other";
    otherApp.capturedAt = newer.capturedAt;
    otherApp.complete = YES;
    otherApp.containerDevice = 7;
    otherApp.containerInode = 11;
    otherApp.directories = newer.directories;
    otherApp.files = newer.files;
    otherApp.totalBytes = newer.totalBytes;
    Check([WQMDirectorySnapshot compareOlder:older newer:otherApp] == nil,
          @"snapshots from different apps never compare");
    WQMDirectorySnapshot *partial = Capture([base stringByAppendingPathComponent:@"missing"], @"com.example.app");
    Check(partial != nil && !partial.isComplete, @"an unreadable root is captured as incomplete");
    Check([WQMDirectorySnapshot compareOlder:older newer:partial] == nil, @"incomplete acquisitions never yield a conclusion");

    NSString *cappedRoot = [base stringByAppendingPathComponent:@"capped"];
    WriteBytes(cappedRoot, @"Main/big.bin", 4000);
    WriteBytes(cappedRoot, @"Small/old.bin", 10);
    WQMDirectorySnapshot *truncatedOlder = Capture(cappedRoot, @"com.example.capped");
    WriteBytes(cappedRoot, @"Main/big.bin", 5000);
    WriteBytes(cappedRoot, @"New/small.bin", 20);
    [WQMDirectorySnapshot setEntryLimitsForTesting:2 directories:2];
    WQMDirectorySnapshot *truncated = Capture(cappedRoot, @"com.example.capped");
    [WQMDirectorySnapshot resetEntryLimits];
    Check(truncated.truncatedFiles && truncated.files.count == 2, @"file rows respect the entry cap");
    Check(truncated.truncatedDirectories && truncated.directories.count == 2, @"directory rows respect the entry cap");
    NSDictionary *truncatedComparison = [WQMDirectorySnapshot compareOlder:truncatedOlder newer:truncated];
    Check(truncatedComparison && ![truncatedComparison[@"DirectoriesComplete"] boolValue] &&
          [truncatedComparison[@"TotalDelta"] longLongValue] == 1020,
          @"a truncated folder index preserves exact totals and identifies partial folder coverage");
    NSArray *truncatedRows = truncatedComparison[@"Directories"];
    Check([DictRowForPath(truncatedRows, @"Main")[@"Delta"] longLongValue] == 1000 &&
          !DictRowForPath(truncatedRows, @"Small"), @"compare known folders without reporting false removal");
    NSDictionary *reverseComparison = [WQMDirectorySnapshot compareOlder:truncated newer:truncatedOlder];
    Check([reverseComparison[@"TotalDelta"] longLongValue] == -1020 &&
          !DictRowForPath(reverseComparison[@"Directories"], @"Small"), @"an omitted folder never becomes a false addition");

    WQMDirectorySnapshot *beforeEmptyFile = Capture(cappedRoot, @"com.example.capped");
    WriteBytes(cappedRoot, @"Main/empty.bin", 0);
    NSDictionary *unchangedBytes = [WQMDirectorySnapshot compareOlder:beforeEmptyFile newer:Capture(cappedRoot, @"com.example.capped")];
    NSDictionary *countChange = DictRowForPath(unchangedBytes[@"Directories"], @"Main");
    Check(countChange && [countChange[@"Delta"] longLongValue] == 0 &&
          [countChange[@"FilesAfter"] unsignedIntegerValue] == 2, @"zero-byte additions change the folder file count");

    WQMFileCatalogCancellation *cancelled = [WQMFileCatalogCancellation new];
    [cancelled cancel];
    Check([WQMDirectorySnapshot captureRoot:root bundleIdentifier:@"com.example.app"
                            containerDevice:7 containerInode:11 cancellation:cancelled] == nil,
          @"cancelled acquisition stores nothing");

    NSString *store = [base stringByAppendingPathComponent:@"store"];
    [WQMDirectorySnapshotStore setStorageDirectoryForTesting:store];
    dispatch_apply(8, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t index) {
        WQMDirectorySnapshot *snapshot = Capture(root, @"com.example.app");
        snapshot.capturedAt = [NSDate dateWithTimeIntervalSinceReferenceDate:index];
        BOOL saved = [WQMDirectorySnapshotStore saveSnapshot:snapshot];
        @synchronized (NSFileManager.defaultManager) { Check(saved, @"complete snapshots persist"); }
    });
    NSArray<WQMDirectorySnapshot *> *stored = [WQMDirectorySnapshotStore snapshotsForBundleIdentifier:@"com.example.app"];
    Check(stored.count == 6 && stored.firstObject.capturedAt.timeIntervalSinceReferenceDate == 2 &&
          stored.lastObject.capturedAt.timeIntervalSinceReferenceDate == 7,
          @"overlapping saves retain the newest six records in chronological order");
    Check([WQMDirectorySnapshotStore latestForBundleIdentifier:@"com.example.app"].fileCount == 5,
          @"a persisted snapshot round-trips its metadata");
    Check([ArrayRowForPath([WQMDirectorySnapshotStore latestForBundleIdentifier:@"com.example.app"].directories, @"Documents")[0]
           isEqual:@"Documents"], @"persisted directory rows keep their paths");
    NSArray *persistedDocuments = ArrayRowForPath(
        [WQMDirectorySnapshotStore latestForBundleIdentifier:@"com.example.app"].directories, @"Documents");
    Check([(NSNumber *)persistedDocuments[1] unsignedLongLongValue] == 4810
          && [(NSNumber *)persistedDocuments[2] unsignedIntegerValue] == 4,
          @"persisted rows keep directory aggregation intact");

    Check([WQMDirectorySnapshotStore saveSnapshot:truncated], @"a complete walk with a capped index persists");
    WQMDirectorySnapshot *retained = [WQMDirectorySnapshotStore latestForBundleIdentifier:@"com.example.capped"];
    Check(retained.truncatedDirectories && retained.totalBytes == 5030, @"capped snapshots round-trip totals and coverage");

    NSString *bundlePath = [store stringByAppendingPathComponent:@"com.example.app.plist"];
    NSArray *validRecords = [NSArray arrayWithContentsOfURL:[NSURL fileURLWithPath:bundlePath] error:nil];
    NSMutableDictionary *badRecord = [validRecords.firstObject mutableCopy];
    badRecord[@"TotalBytes"] = @{};
    NSMutableDictionary *wrongApp = [validRecords.lastObject mutableCopy];
    wrongApp[@"BundleIdentifier"] = @"com.example.other";
    [@[badRecord, validRecords[1], wrongApp] writeToURL:[NSURL fileURLWithPath:bundlePath] error:nil];
    Check([WQMDirectorySnapshotStore snapshotsForBundleIdentifier:@"com.example.app"].count == 1,
          @"malformed numbers and mismatched apps are skipped without losing neighboring records");

    WQMDirectorySnapshot *empty = [[WQMDirectorySnapshot alloc] init];
    empty.bundleIdentifier = @"com.example.incomplete";
    Check(![WQMDirectorySnapshotStore saveSnapshot:empty], @"incomplete or empty snapshots are not persisted");
    Check([WQMDirectorySnapshotStore snapshotsForBundleIdentifier:@"com.example.incomplete"].count == 0,
          @"refused snapshots leave no file behind");

    [WQMDirectorySnapshotStore setLimitsForTesting:6 maxApps:2];
    [WQMDirectorySnapshotStore saveSnapshot:Capture(root, @"com.example.b")];
    [WQMDirectorySnapshotStore saveSnapshot:Capture(root, @"com.example.c")];
    NSArray<NSString *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:store error:nil];
    NSUInteger plists = 0;
    for (NSString *name in files) { if ([[name pathExtension] isEqual:@"plist"]) plists++; }
    Check(plists == 2, @"the store keeps only the configured number of apps");
    Check([[NSFileManager.defaultManager contentsOfDirectoryAtPath:store error:nil] containsObject:@"com.example.c.plist"],
          @"the most recent app survives pruning");

    [@"not a property list" writeToFile:bundlePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Check([WQMDirectorySnapshotStore snapshotsForBundleIdentifier:@"com.example.app"].count == 0,
          @"a damaged store file reads as empty instead of crashing");
    [WQMDirectorySnapshotStore removeSnapshotsForBundleIdentifier:@"com.example.app"];
    Check(![NSFileManager.defaultManager fileExistsAtPath:bundlePath], @"explicit removal deletes the app's snapshots");

    WQMDirectorySnapshot *fullBeforeCap = Capture(root, @"com.example.app");
    WriteBytes(root, @"Documents/keep.txt", 2500);
    [WQMDirectorySnapshot setEntryLimitsForTesting:2 directories:3000];
    WQMDirectorySnapshot *cappedFiles = Capture(root, @"com.example.app");
    [WQMDirectorySnapshot resetEntryLimits];
    NSDictionary *cappedComparison = [WQMDirectorySnapshot compareOlder:fullBeforeCap newer:cappedFiles];
    Check(cappedComparison != nil, @"a capped file list still yields folder deltas");
    Check(![cappedComparison[@"FilesComplete"] boolValue],
          @"a capped file list marks file changes incomplete");
    Check([DictRowForPath(cappedComparison[@"Directories"], @"Documents")[@"Delta"] longLongValue] == 1000,
          @"folder aggregates use every file even when the file list is capped");

    [WQMDirectorySnapshotStore resetLimits];
    [NSFileManager.defaultManager removeItemAtPath:base error:nil];
} printf("WQM directory snapshot tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
