//
//  WQMMoveCopyServiceTests.m
//  WQManager tests
//
//  Space Lens' move and copy (docs/SPACE_LENS_MOVE_COPY_PLAN.md): the names
//  "keep both" makes, which folders may take items, and real moves and copies
//  between two scratch "containers": clashes and their four answers, a running
//  app, cancelling, special files, and the staging folders a killed copy leaves.
//

#import <Foundation/Foundation.h>
#import "WQMMoveCopyService.h"
#import "WQMTrashStore.h"
#import "WQAccess.h"
#include <sys/stat.h>
#include <unistd.h>

static NSUInteger WQMFailures = 0;
static NSMutableDictionary<NSString *, NSString *> *WQMLabels;
static NSString *WQMRunningBundle = nil;

// WQAccess stand-ins: the real ones talk to the container manager.
BOOL wq_grant(NSString *path) { (void)path; return YES; }
void wq_drop_grant(NSString *path) { (void)path; }
BOOL wq_grant_acquire(NSString *path) { (void)path; return YES; }
void wq_grant_release(NSString *path) { (void)path; }
NSString *wq_container_label(NSString *path)
{
    for (NSString *root in WQMLabels) {
        if ([path isEqualToString:root] || [[@"/private" stringByAppendingString:root] isEqualToString:path]) return WQMLabels[root];
    }
    return nil;
}
int wq_process_id_for_bundle(NSString *bundleID)
{
    return WQMRunningBundle && [bundleID isEqualToString:WQMRunningBundle] ? 4242 : 0;
}
WQAppRunState wq_app_run_state(NSString *bundleID)
{
    if (!bundleID.length) return WQAppRunStateUnknown;
    return wq_process_id_for_bundle(bundleID) > 0 ? WQAppRunStateRunning : WQAppRunStateNotRunning;
}

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    WQMFailures += 1;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static NSFileManager *WQMFM(void) { return NSFileManager.defaultManager; }

static NSString *WQMWrite(NSString *directory, NSString *name, NSString *text)
{
    [WQMFM() createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path = [directory stringByAppendingPathComponent:name];
    [[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:NO];
    return path;
}

static NSString *WQMRead(NSString *path)
{
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

static BOOL WQMExists(NSString *path)
{
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0;
}

static ino_t WQMInode(NSString *path)
{
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 ? st.st_ino : 0;
}

/// A scratch "app container" with Documents, Library and tmp, and its endpoint.
static WQMMoveCopyEndpoint *WQMContainer(NSString *scratch, NSString *name, NSString *bundle)
{
    NSString *path = [scratch stringByAppendingPathComponent:name];
    for (NSString *folder in @[@"Documents", @"Library/Caches", @"tmp", @"SystemData"]) {
        [WQMFM() createDirectoryAtPath:[path stringByAppendingPathComponent:folder] withIntermediateDirectories:YES
                            attributes:nil error:NULL];
    }
    WQMLabels[path] = bundle;
    WQMSafeTrashContainer *container = [WQMSafeTrashContainer captureAtPath:path identifier:bundle
                                                    runningBundleIdentifiers:@[bundle]];
    return [[WQMMoveCopyEndpoint alloc] initWithContainer:container bundleIdentifier:bundle displayName:name];
}

static WQMMoveCopyRequest *WQMRequest(WQMMoveCopyMode mode, WQMMoveCopyEndpoint *source, NSString *level,
                                     NSArray<NSString *> *names, WQMMoveCopyEndpoint *destination, NSString *relative)
{
    NSArray<WQMSafeTrashItem *> *items = [WQMSafeTrashMover captureItemsNamed:names inLevel:level
                                                                    container:source.container];
    return [[WQMMoveCopyRequest alloc] initWithMode:mode source:source sourceLevel:level items:items
                                        destination:destination destinationRelative:relative];
}

static WQMMoveCopyResult *WQMRun(WQMMoveCopyRequest *request)
{
    return [WQMMoveCopyService runRequest:request progress:nil isCancelled:nil];
}

static NSUInteger WQMCount(NSArray<NSNumber *> *failures, WQMMoveCopyFailure failure)
{
    NSUInteger count = 0;
    for (NSNumber *value in failures) if (value.integerValue == failure) count++;
    return count;
}

static BOOL WQMNoStages(NSString *folder)
{
    for (NSString *name in [WQMFM() contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
        if ([name hasPrefix:@".wq-copy-stage-"]) return NO;
    }
    return YES;
}

static void WQMTestNames(void)
{
    BOOL (^none)(NSString *) = ^BOOL(NSString *candidate) { (void)candidate; return NO; };
    WQMAssert([WQMMoveCopyKeepBothName(@"a.txt", NO, none) isEqualToString:@"a 2.txt"], @"file gets ' 2' before the extension");
    NSSet *taken = [NSSet setWithObjects:@"a 2.txt", @"a 3.txt", nil];
    WQMAssert([WQMMoveCopyKeepBothName(@"a.txt", NO, ^BOOL(NSString *c) { return [taken containsObject:c]; })
               isEqualToString:@"a 4.txt"], @"taken numbers are passed over");
    WQMAssert([WQMMoveCopyKeepBothName(@"photo 2.jpg", NO, none) isEqualToString:@"photo 3.jpg"],
              @"a number already there goes on counting");
    WQMAssert([WQMMoveCopyKeepBothName(@"My.Folder", YES, none) isEqualToString:@"My.Folder 2"], @"folders keep their dots");
    WQMAssert([WQMMoveCopyKeepBothName(@".config", NO, none) isEqualToString:@".config 2"], @"leading dot is no extension");
    WQMAssert([WQMMoveCopyKeepBothName(@"plain", NO, none) isEqualToString:@"plain 2"], @"no extension");
    WQMAssert([WQMMoveCopyKeepBothName(@"trail.", NO, none) isEqualToString:@"trail. 2"], @"trailing dot is no extension");
    WQMAssert([WQMMoveCopyKeepBothName(@"照片.heic", NO, none) isEqualToString:@"照片 2.heic"], @"non-ASCII names");
    NSString *longName = [[@"" stringByPaddingToLength:251 withString:@"x" startingAtIndex:0] stringByAppendingString:@".txt"];
    NSString *longCopy = WQMMoveCopyKeepBothName(longName, NO, none);
    WQMAssert([longCopy lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 255 && [longCopy hasSuffix:@" 2.txt"],
              @"a long name is shortened to fit, keeping number and extension");

    NSSet *dirs = [NSSet setWithObject:@"A"];
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], dirs, YES, @"") ==
              WQMMoveCopyDestinationProblemContainerRoot, @"container top is refused");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], dirs, NO, @"SystemData/x") ==
              WQMMoveCopyDestinationProblemSystemData, @"SystemData is refused, also in another app");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], dirs, YES, @"Documents") ==
              WQMMoveCopyDestinationProblemSameFolder, @"the same folder is refused");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], dirs, NO, @"Documents") ==
              WQMMoveCopyDestinationProblemNone, @"the same path in another app is fine");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], dirs, YES, @"Documents/A") ==
              WQMMoveCopyDestinationProblemIntoItself, @"a folder into itself is refused");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents/", @[@"A"], dirs, YES, @"/Documents/A/b/") ==
              WQMMoveCopyDestinationProblemIntoItself, @"a folder into its subfolder is refused");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], dirs, YES, @"Documents/AB") ==
              WQMMoveCopyDestinationProblemNone, @"a sibling with a longer name is fine");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], [NSSet set], YES, @"Documents/A") ==
              WQMMoveCopyDestinationProblemNone, @"a file of that name is not a folder to go into");
    WQMAssert(WQMMoveCopyCheckDestination(@"", @[@"Documents"], [NSSet setWithObject:@"Documents"], YES, @"Library") ==
              WQMMoveCopyDestinationProblemNone, @"from the top into Library is fine");
    WQMAssert(WQMMoveCopyCheckDestination(@"Documents", @[@"A"], dirs, YES, @"Library/../Documents") ==
              WQMMoveCopyDestinationProblemInvalid, @"dot-dot is refused");

    WQMAssert(WQMMoveCopyFolderNameValid(@"新文件夹"), @"plain folder name");
    WQMAssert(!WQMMoveCopyFolderNameValid(@""), @"empty name");
    WQMAssert(!WQMMoveCopyFolderNameValid(@"   "), @"blank name");
    WQMAssert(!WQMMoveCopyFolderNameValid(@".hidden"), @"hidden name");
    WQMAssert(!WQMMoveCopyFolderNameValid(@"a/b"), @"slash");
    WQMAssert(!WQMMoveCopyFolderNameValid(@"a\nb"), @"control character");
    WQMAssert(!WQMMoveCopyFolderNameValid([@"" stringByPaddingToLength:256 withString:@"y" startingAtIndex:0]),
              @"longer than 255 bytes");
}

int main(void)
{
    @autoreleasepool {
        WQMLabels = [NSMutableDictionary new];
        WQMTestNames();

        NSString *scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"WQMoveCopyTests-%@", NSUUID.UUID.UUIDString]];
        setenv("WQM_TRASH_ROOT", [scratch stringByAppendingPathComponent:@"Trash"].UTF8String, 1);
        [WQMMoveCopyService setJournalRootForTesting:[scratch stringByAppendingPathComponent:@"Journal"]];
        WQMMoveCopyEndpoint *a = WQMContainer(scratch, @"AppA", @"com.fixture.a");
        WQMMoveCopyEndpoint *b = WQMContainer(scratch, @"AppB", @"com.fixture.b");
        WQMAssert(a && b, @"scratch containers captured");
        NSString *aDocs = [a pathForRelative:@"Documents"];
        NSString *bDocs = [b pathForRelative:@"Documents"];

        // 1. A move between two containers is a rename: the same inodes arrive.
        NSString *file = WQMWrite(aDocs, @"one.txt", @"one");
        WQMWrite([aDocs stringByAppendingPathComponent:@"Folder"], @"inside.txt", @"inside");
        ino_t fileInode = WQMInode(file);
        WQMMoveCopyRequest *request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"one.txt", @"Folder"], b, @"Documents");
        WQMAssert(request.destinationProblem == WQMMoveCopyDestinationProblemNone, @"another app's Documents is fine");
        WQMAssert([WQMMoveCopyService conflictsForRequest:request atSubpath:@""].count == 0, @"no clash yet");
        WQMMoveCopyResult *result = WQMRun(request);
        WQMAssert(result.transferred == 2 && result.failures.count == 0, @"both moved");
        WQMAssert(!WQMExists(file) && !WQMExists([aDocs stringByAppendingPathComponent:@"Folder"]), @"sources gone");
        WQMAssert(WQMInode([bDocs stringByAppendingPathComponent:@"one.txt"]) == fileInode, @"same inode: renamed");
        WQMAssert([WQMRead([bDocs stringByAppendingPathComponent:@"Folder/inside.txt"]) isEqualToString:@"inside"],
                  @"folder content arrived");
        WQMAssert([result failureSummaryForMode:WQMMoveCopyModeMove] == nil, @"no failure summary");

        // 2. A copy leaves the source, makes a separate file, and leaves no staging behind.
        file = WQMWrite(aDocs, @"two.txt", @"two");
        WQMWrite([aDocs stringByAppendingPathComponent:@"Tree/sub"], @"deep.txt", @"deep");
        NSString *pipe = [[aDocs stringByAppendingPathComponent:@"Tree"] stringByAppendingPathComponent:@"pipe"];
        mkfifo(pipe.fileSystemRepresentation, 0600);
        request = WQMRequest(WQMMoveCopyModeCopy, a, aDocs, @[@"two.txt", @"Tree"], b, @"Library");
        request.items[0].bytes = 3;
        result = WQMRun(request);
        WQMAssert(result.transferred == 2 && result.failures.count == 0, @"both copied");
        NSString *bLibrary = [b pathForRelative:@"Library"];
        WQMAssert(WQMExists(file) && [WQMRead([bLibrary stringByAppendingPathComponent:@"two.txt"]) isEqualToString:@"two"],
                  @"source kept, copy has the content");
        WQMAssert(WQMInode([bLibrary stringByAppendingPathComponent:@"two.txt"]) != WQMInode(file), @"a separate file");
        WQMAssert([WQMRead([bLibrary stringByAppendingPathComponent:@"Tree/sub/deep.txt"]) isEqualToString:@"deep"],
                  @"folder copied with its contents");
        WQMAssert(!WQMExists([bLibrary stringByAppendingPathComponent:@"Tree/pipe"]) && result.specialFilesLeftOut == 1,
                  @"the pipe is left out and counted");
        WQMAssert(WQMNoStages(bLibrary) && [WQMMoveCopyService pendingJournalPaths].count == 0,
                  @"no staging folder or record left");

        // 3. Clashes: found at the top and inside a folder that would merge.
        WQMWrite(aDocs, @"clash.txt", @"new");
        WQMWrite(bDocs, @"clash.txt", @"old");
        WQMWrite([aDocs stringByAppendingPathComponent:@"Merge"], @"x.txt", @"new x");
        WQMWrite([aDocs stringByAppendingPathComponent:@"Merge"], @"y.txt", @"y");
        WQMWrite([bDocs stringByAppendingPathComponent:@"Merge"], @"x.txt", @"old x");
        request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"clash.txt", @"Merge"], b, @"Documents");
        NSArray<WQMMoveCopyConflict *> *top = [WQMMoveCopyService conflictsForRequest:request atSubpath:@""];
        WQMAssert(top.count == 2, @"two clashes at the top");
        WQMMoveCopyConflict *mergeClash = nil;
        for (WQMMoveCopyConflict *conflict in top) if ([conflict.subpath isEqualToString:@"Merge"]) mergeClash = conflict;
        WQMAssert(mergeClash.canMerge, @"folder onto folder can merge");
        NSArray<WQMMoveCopyConflict *> *inner = [WQMMoveCopyService conflictsForRequest:request atSubpath:@"Merge"];
        WQMAssert(inner.count == 1 && [inner.firstObject.subpath isEqualToString:@"Merge/x.txt"] && !inner.firstObject.canMerge,
                  @"the clash inside the merged folder");

        // 3a. Unanswered: nothing is overwritten.
        result = WQMRun(request);
        WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureNameTaken) == 2 && result.transferred == 0,
                  @"clashes without an answer fail");
        WQMAssert([WQMRead([bDocs stringByAppendingPathComponent:@"clash.txt"]) isEqualToString:@"old"], @"old kept");

        // 3b. Keep both, and merge with the inner clash skipped.
        request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"clash.txt", @"Merge"], b, @"Documents");
        request.resolutions = @{@"clash.txt": @(WQMMoveCopyResolutionKeepBoth),
                                @"Merge": @(WQMMoveCopyResolutionMerge),
                                @"Merge/x.txt": @(WQMMoveCopyResolutionSkip)};
        result = WQMRun(request);
        WQMAssert(result.transferred == 2 && result.skipped == 1 && result.failures.count == 0,
                  @"kept both, merged y, skipped x");
        WQMAssert([WQMRead([bDocs stringByAppendingPathComponent:@"clash 2.txt"]) isEqualToString:@"new"] &&
                  [WQMRead([bDocs stringByAppendingPathComponent:@"clash.txt"]) isEqualToString:@"old"],
                  @"keep both: new one renamed, old one untouched");
        WQMAssert([WQMRead([bDocs stringByAppendingPathComponent:@"Merge/y.txt"]) isEqualToString:@"y"] &&
                  [WQMRead([bDocs stringByAppendingPathComponent:@"Merge/x.txt"]) isEqualToString:@"old x"],
                  @"merge put y in and left x alone");
        WQMAssert([WQMRead([aDocs stringByAppendingPathComponent:@"Merge/x.txt"]) isEqualToString:@"new x"] &&
                  result.foldersLeftInPlace == 1, @"the skipped item and its folder stay at the source");

        // 3c. Replace: the old item goes into the bin, the new one takes its place.
        request = WQMRequest(WQMMoveCopyModeMove, a, [aDocs stringByAppendingPathComponent:@"Merge"], @[@"x.txt"], b,
                             @"Documents/Merge");
        request.resolutions = @{@"x.txt": @(WQMMoveCopyResolutionReplace)};
        result = WQMRun(request);
        WQMAssert(result.transferred == 1 && result.replaced == 1 && result.trashSessionPath.length,
                  @"replaced through the bin");
        WQMAssert([WQMRead([bDocs stringByAppendingPathComponent:@"Merge/x.txt"]) isEqualToString:@"new x"],
                  @"the new one is in place");
        NSArray *binned = [WQMFM() contentsOfDirectoryAtPath:result.trashSessionPath error:NULL];
        WQMAssert([binned containsObject:@"item-0"], @"the old one is in the bin session");

        // 3d. A merged move whose folder empties removes the source folder.
        WQMWrite([aDocs stringByAppendingPathComponent:@"Merge2"], @"z.txt", @"z");
        [WQMFM() createDirectoryAtPath:[bDocs stringByAppendingPathComponent:@"Merge2"] withIntermediateDirectories:YES
                            attributes:nil error:NULL];
        request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"Merge2"], b, @"Documents");
        request.resolutions = @{@"Merge2": @(WQMMoveCopyResolutionMerge)};
        result = WQMRun(request);
        WQMAssert(result.transferred == 1 && result.foldersLeftInPlace == 0 &&
                  !WQMExists([aDocs stringByAppendingPathComponent:@"Merge2"]), @"emptied source folder removed");

        // 3e. Copy with merge leaves the source folder as it was.
        WQMWrite([aDocs stringByAppendingPathComponent:@"CopyMerge"], @"c.txt", @"c");
        [WQMFM() createDirectoryAtPath:[bDocs stringByAppendingPathComponent:@"CopyMerge"] withIntermediateDirectories:YES
                            attributes:nil error:NULL];
        request = WQMRequest(WQMMoveCopyModeCopy, a, aDocs, @[@"CopyMerge"], b, @"Documents");
        request.resolutions = @{@"CopyMerge": @(WQMMoveCopyResolutionMerge)};
        result = WQMRun(request);
        WQMAssert(result.transferred == 1 && WQMExists([aDocs stringByAppendingPathComponent:@"CopyMerge/c.txt"]) &&
                  WQMExists([bDocs stringByAppendingPathComponent:@"CopyMerge/c.txt"]), @"merged copy");

        // 4. A running destination app stops everything; so does a refused destination.
        file = WQMWrite(aDocs, @"run.txt", @"run");
        request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"run.txt"], b, @"Documents");
        WQMRunningBundle = @"com.fixture.b";
        result = WQMRun(request);
        WQMRunningBundle = nil;
        WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureAppRunning) == 1 && WQMExists(file),
                  @"running destination app refused");
        WQMRunningBundle = @"com.fixture.a";
        result = WQMRun(WQMRequest(WQMMoveCopyModeCopy, a, aDocs, @[@"run.txt"], b, @"Documents"));
        WQMRunningBundle = nil;
        WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureAppRunning) == 1 &&
                  !WQMExists([bDocs stringByAppendingPathComponent:@"run.txt"]), @"running source app refused for a copy");
        request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"run.txt"], a, @"Documents");
        WQMAssert(request.destinationProblem == WQMMoveCopyDestinationProblemSameFolder, @"same folder detected");
        result = WQMRun(request);
        WQMAssert(result.transferred == 0 && WQMExists(file), @"same folder never runs");
        result = WQMRun(WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"run.txt"], b, @""));
        WQMAssert(result.transferred == 0 && WQMExists(file), @"container top never runs");

        // 5. The item changed after it was confirmed.
        request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"run.txt"], b, @"Documents");
        [@"changed!" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        result = WQMRun(request);
        WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureItemChanged) == 1, @"changed item refused");

        // 5a. The folder it was in went after it was confirmed: changed, not a path problem.
        NSString *goneFolder = [aDocs stringByAppendingPathComponent:@"Gone"];
        WQMWrite(goneFolder, @"inside.txt", @"inside");
        request = WQMRequest(WQMMoveCopyModeMove, a, goneFolder, @[@"inside.txt"], b, @"Documents");
        [WQMFM() removeItemAtPath:goneFolder error:NULL];
        result = WQMRun(request);
        WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureItemChanged) == 1 &&
                  WQMCount(result.failures, WQMMoveCopyFailureUnsafePath) == 0, @"a vanished parent folder counts as changed");

        // 5b. A link in its place stays a path problem.
        NSString *linkedFolder = [aDocs stringByAppendingPathComponent:@"Linked"];
        WQMWrite(linkedFolder, @"inside.txt", @"inside");
        request = WQMRequest(WQMMoveCopyModeMove, a, linkedFolder, @[@"inside.txt"], b, @"Documents");
        NSString *elsewhere = [scratch stringByAppendingPathComponent:@"Elsewhere"];
        [WQMFM() moveItemAtPath:linkedFolder toPath:elsewhere error:NULL];
        [WQMFM() createSymbolicLinkAtPath:linkedFolder withDestinationPath:elsewhere error:NULL];
        result = WQMRun(request);
        WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureUnsafePath) == 1 &&
                  WQMExists([elsewhere stringByAppendingPathComponent:@"inside.txt"]), @"a folder turned into a link is refused as a path problem");
        [WQMFM() removeItemAtPath:linkedFolder error:NULL];

        // 5c. The clash at the destination is a folder the source is in: Documents/Nest/Y/Nest
        // into Documents, where Documents/Nest is. Never replaced or merged, only kept both or skipped.
        NSString *nest = [aDocs stringByAppendingPathComponent:@"Nest"];
        NSString *nestLevel = [nest stringByAppendingPathComponent:@"Y"];
        WQMWrite(nest, @"mine.txt", @"the user's own file");
        WQMWrite([nestLevel stringByAppendingPathComponent:@"Nest"], @"deep.txt", @"deep");
        request = WQMRequest(WQMMoveCopyModeMove, a, nestLevel, @[@"Nest"], a, @"Documents");
        WQMAssert(request.destinationProblem == WQMMoveCopyDestinationProblemNone, @"moving up into an ancestor is a valid destination");
        NSArray<WQMMoveCopyConflict *> *held = [WQMMoveCopyService conflictsForRequest:request atSubpath:@""];
        WQMAssert(held.count == 1 && held.firstObject.destinationHoldsSource && !held.firstObject.canReplace &&
                  !held.firstObject.canMerge, @"the clash holds the source: neither replace nor merge offered");
        for (NSNumber *answer in @[@(WQMMoveCopyResolutionReplace), @(WQMMoveCopyResolutionMerge)]) {
            request = WQMRequest(WQMMoveCopyModeMove, a, nestLevel, @[@"Nest"], a, @"Documents");
            request.resolutions = @{@"Nest": answer};
            result = WQMRun(request);
            WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureHoldsSource) == 1 && result.replaced == 0 &&
                      result.transferred == 0, [NSString stringWithFormat:@"answer %@ refused by the service", answer]);
            WQMAssert([WQMRead([nest stringByAppendingPathComponent:@"mine.txt"]) isEqualToString:@"the user's own file"] &&
                      [WQMRead([nestLevel stringByAppendingPathComponent:@"Nest/deep.txt"]) isEqualToString:@"deep"],
                      [NSString stringWithFormat:@"answer %@: the ancestor and the source stay where they are", answer]);
        }
        WQMAssert([[result failureSummaryForMode:WQMMoveCopyModeMove] length] > 0, @"the refusal has a summary line");
        request = WQMRequest(WQMMoveCopyModeCopy, a, nestLevel, @[@"Nest"], a, @"Documents");
        request.resolutions = @{@"Nest": @(WQMMoveCopyResolutionReplace)};
        result = WQMRun(request);
        WQMAssert(WQMCount(result.failures, WQMMoveCopyFailureHoldsSource) == 1 && result.replaced == 0 &&
                  WQMExists([nest stringByAppendingPathComponent:@"mine.txt"]), @"a copy is refused the same way");
        request = WQMRequest(WQMMoveCopyModeMove, a, nestLevel, @[@"Nest"], a, @"Documents");
        request.resolutions = @{@"Nest": @(WQMMoveCopyResolutionKeepBoth)};
        result = WQMRun(request);
        WQMAssert(result.transferred == 1 && result.failures.count == 0 &&
                  !WQMExists([nestLevel stringByAppendingPathComponent:@"Nest"]) &&
                  WQMExists([nest stringByAppendingPathComponent:@"mine.txt"]), @"keep both still works");
        // A clash that is only named like the source's folder, in another container, can be replaced.
        WQMWrite([bDocs stringByAppendingPathComponent:@"Nest"], @"other.txt", @"other app");
        WQMWrite([nestLevel stringByAppendingPathComponent:@"Nest"], @"again.txt", @"again");
        request = WQMRequest(WQMMoveCopyModeMove, a, nestLevel, @[@"Nest"], b, @"Documents");
        held = [WQMMoveCopyService conflictsForRequest:request atSubpath:@""];
        WQMAssert(held.count == 1 && !held.firstObject.destinationHoldsSource && held.firstObject.canReplace,
                  @"same name in another app is an ordinary clash");

        // 6. Cancelled before the first item: nothing happens.
        request = WQMRequest(WQMMoveCopyModeMove, a, aDocs, @[@"run.txt"], b, @"Documents");
        result = [WQMMoveCopyService runRequest:request progress:nil isCancelled:^BOOL { return YES; }];
        WQMAssert(result.cancelled && result.transferred == 0 && WQMExists(file), @"cancelled run moves nothing");

        // 6b. R1: cancelling before the first item or between items must never bin untouched replacements.
        for (NSNumber *modeBox in @[@(WQMMoveCopyModeMove), @(WQMMoveCopyModeCopy)]) {
            WQMMoveCopyMode mode = (WQMMoveCopyMode)modeBox.integerValue;
            NSString *tag = mode == WQMMoveCopyModeMove ? @"move" : @"copy";
            NSString *r1Src = [aDocs stringByAppendingPathComponent:[NSString stringWithFormat:@"R1Src-%@", tag]];
            NSString *r1DstRel = [NSString stringWithFormat:@"Documents/R1Dst-%@", tag];
            NSString *r1Dst = [b.container.path stringByAppendingPathComponent:r1DstRel];
            // Before first item
            WQMWrite(r1Src, @"first.txt", @"new-1");
            WQMWrite(r1Src, @"second.txt", @"new-2");
            WQMWrite(r1Dst, @"first.txt", @"old-1");
            WQMWrite(r1Dst, @"second.txt", @"old-2");
            request = WQMRequest(mode, a, r1Src, @[@"first.txt", @"second.txt"], b, r1DstRel);
            request.resolutions = @{@"first.txt": @(WQMMoveCopyResolutionReplace),
                                    @"second.txt": @(WQMMoveCopyResolutionReplace)};
            NSUInteger binBefore = [WQMTrashStore itemCount];
            result = [WQMMoveCopyService runRequest:request progress:nil isCancelled:^BOOL { return YES; }];
            WQMAssert(result.cancelled && result.transferred == 0 && result.replaced == 0 &&
                      result.trashSessionPaths.count == 0 && [WQMTrashStore itemCount] == binBefore &&
                      [WQMRead([r1Dst stringByAppendingPathComponent:@"first.txt"]) isEqualToString:@"old-1"] &&
                      [WQMRead([r1Dst stringByAppendingPathComponent:@"second.txt"]) isEqualToString:@"old-2"],
                      [NSString stringWithFormat:@"R1 (%@) cancel before first leaves destinations and bin untouched", tag]);

            // Between first and second item
            __block NSUInteger checks = 0;
            request = WQMRequest(mode, a, r1Src, @[@"first.txt", @"second.txt"], b, r1DstRel);
            request.resolutions = @{@"first.txt": @(WQMMoveCopyResolutionReplace),
                                    @"second.txt": @(WQMMoveCopyResolutionReplace)};
            result = [WQMMoveCopyService runRequest:request progress:nil isCancelled:^BOOL {
                checks += 1;
                return checks >= 2;
            }];
            WQMAssert(result.cancelled && result.transferred == 1 && result.replaced == 1 &&
                      [WQMTrashStore itemCount] == binBefore + 1 &&
                      [WQMRead([r1Dst stringByAppendingPathComponent:@"first.txt"]) isEqualToString:@"new-1"] &&
                      [WQMRead([r1Dst stringByAppendingPathComponent:@"second.txt"]) isEqualToString:@"old-2"],
                      [NSString stringWithFormat:@"R1 (%@) cancel between items only bins the processed item", tag]);
        }

        // 6c. R1: nested merge cancellation stops outer items and preserves untouched nested replacements.
        NSString *r1NestedSrc = [aDocs stringByAppendingPathComponent:@"R1NestedSrc"];
        NSString *r1NestedDstRel = @"Documents/R1NestedDst";
        NSString *r1NestedDst = [b.container.path stringByAppendingPathComponent:r1NestedDstRel];
        WQMWrite([r1NestedSrc stringByAppendingPathComponent:@"Dir"], @"a.txt", @"new-a");
        WQMWrite([r1NestedSrc stringByAppendingPathComponent:@"Dir"], @"b.txt", @"new-b");
        WQMWrite(r1NestedSrc, @"after.txt", @"new-after");
        WQMWrite([r1NestedDst stringByAppendingPathComponent:@"Dir"], @"a.txt", @"old-a");
        WQMWrite([r1NestedDst stringByAppendingPathComponent:@"Dir"], @"b.txt", @"old-b");
        WQMWrite(r1NestedDst, @"after.txt", @"old-after");
        request = WQMRequest(WQMMoveCopyModeCopy, a, r1NestedSrc, @[@"Dir", @"after.txt"], b, r1NestedDstRel);
        request.resolutions = @{@"Dir": @(WQMMoveCopyResolutionMerge),
                                @"Dir/a.txt": @(WQMMoveCopyResolutionReplace),
                                @"Dir/b.txt": @(WQMMoveCopyResolutionReplace),
                                @"after.txt": @(WQMMoveCopyResolutionReplace)};
        __block NSUInteger nestedChecks = 0;
        result = [WQMMoveCopyService runRequest:request progress:nil isCancelled:^BOOL {
            nestedChecks += 1;
            // 1: Dir, 2: Dir/a.txt, 3: cancel before Dir/b.txt
            return nestedChecks >= 3;
        }];
        WQMAssert(result.cancelled && result.transferred == 1 && result.replaced == 1 &&
                  [WQMRead([r1NestedDst stringByAppendingPathComponent:@"Dir/a.txt"]) isEqualToString:@"new-a"] &&
                  [WQMRead([r1NestedDst stringByAppendingPathComponent:@"Dir/b.txt"]) isEqualToString:@"old-b"] &&
                  [WQMRead([r1NestedDst stringByAppendingPathComponent:@"after.txt"]) isEqualToString:@"old-after"],
                  @"R1 nested merge cancel stops both child and outer replacements");

        // 6d. R1: if placing the new item fails after binning the old destination, the old destination is restored.
        NSString *r1FailSrc = [aDocs stringByAppendingPathComponent:@"R1FailSrc"];
        NSString *r1FailDstRel = @"Documents/R1FailDst";
        NSString *r1FailDst = [b.container.path stringByAppendingPathComponent:r1FailDstRel];
        WQMWrite(r1FailSrc, @"vanish.txt", @"new-content");
        WQMWrite(r1FailDst, @"vanish.txt", @"keep-old-content");
        request = WQMRequest(WQMMoveCopyModeMove, a, r1FailSrc, @[@"vanish.txt"], b, r1FailDstRel);
        request.resolutions = @{@"vanish.txt": @(WQMMoveCopyResolutionReplace)};
        // Source disappears after capture, so rename fails after the destination was binned.
        [WQMFM() removeItemAtPath:[r1FailSrc stringByAppendingPathComponent:@"vanish.txt"] error:NULL];
        NSUInteger binBeforeRollback = [WQMTrashStore itemCount];
        result = WQMRun(request);
        WQMAssert(result.transferred == 0 && result.replaced == 0 && result.failures.count == 1 &&
                  [WQMTrashStore itemCount] == binBeforeRollback &&
                  result.trashSessionPaths.count == 0 &&
                  [WQMRead([r1FailDst stringByAppendingPathComponent:@"vanish.txt"]) isEqualToString:@"keep-old-content"],
                  @"R1 failed placement restores the binned destination item back in place");

        // 6e. R2: explicit Skip wins even when the conflicting destination disappears before execution.
        for (NSNumber *modeBox in @[@(WQMMoveCopyModeMove), @(WQMMoveCopyModeCopy)]) {
            WQMMoveCopyMode mode = (WQMMoveCopyMode)modeBox.integerValue;
            NSString *tag = mode == WQMMoveCopyModeMove ? @"move" : @"copy";
            NSString *r2Src = [aDocs stringByAppendingPathComponent:[NSString stringWithFormat:@"R2Src-%@", tag]];
            NSString *r2DstRel = [NSString stringWithFormat:@"Documents/R2Dst-%@", tag];
            NSString *r2Dst = [b.container.path stringByAppendingPathComponent:r2DstRel];
            WQMWrite(r2Src, @"skip.txt", @"source-stay");
            WQMWrite(r2Dst, @"skip.txt", @"will-disappear");
            request = WQMRequest(mode, a, r2Src, @[@"skip.txt"], b, r2DstRel);
            request.resolutions = @{@"skip.txt": @(WQMMoveCopyResolutionSkip)};
            [WQMFM() removeItemAtPath:[r2Dst stringByAppendingPathComponent:@"skip.txt"] error:NULL];
            result = WQMRun(request);
            WQMAssert(result.transferred == 0 && result.skipped == 1 && result.failures.count == 0 &&
                      [WQMRead([r2Src stringByAppendingPathComponent:@"skip.txt"]) isEqualToString:@"source-stay"] &&
                      !WQMExists([r2Dst stringByAppendingPathComponent:@"skip.txt"]),
                      [NSString stringWithFormat:@"R2 (%@) explicit Skip still skips when destination disappeared", tag]);
        }
        // R2 inside a merged directory (e.g. "apply to remaining conflicts" sets Skip on child subpaths).
        NSString *r2MergeSrc = [aDocs stringByAppendingPathComponent:@"R2MergeSrc"];
        NSString *r2MergeDstRel = @"Documents/R2MergeDst";
        NSString *r2MergeDst = [b.container.path stringByAppendingPathComponent:r2MergeDstRel];
        WQMWrite([r2MergeSrc stringByAppendingPathComponent:@"Sub"], @"s1.txt", @"src-s1");
        WQMWrite([r2MergeSrc stringByAppendingPathComponent:@"Sub"], @"s2.txt", @"src-s2");
        WQMWrite([r2MergeDst stringByAppendingPathComponent:@"Sub"], @"s1.txt", @"dst-s1");
        WQMWrite([r2MergeDst stringByAppendingPathComponent:@"Sub"], @"s2.txt", @"dst-s2");
        request = WQMRequest(WQMMoveCopyModeMove, a, r2MergeSrc, @[@"Sub"], b, r2MergeDstRel);
        request.resolutions = @{@"Sub": @(WQMMoveCopyResolutionMerge),
                                @"Sub/s1.txt": @(WQMMoveCopyResolutionSkip),
                                @"Sub/s2.txt": @(WQMMoveCopyResolutionSkip)};
        [WQMFM() removeItemAtPath:[r2MergeDst stringByAppendingPathComponent:@"Sub/s1.txt"] error:NULL];
        [WQMFM() removeItemAtPath:[r2MergeDst stringByAppendingPathComponent:@"Sub/s2.txt"] error:NULL];
        result = WQMRun(request);
        WQMAssert(result.transferred == 0 && result.skipped == 2 && result.failures.count == 0 &&
                  WQMExists([r2MergeSrc stringByAppendingPathComponent:@"Sub/s1.txt"]) &&
                  WQMExists([r2MergeSrc stringByAppendingPathComponent:@"Sub/s2.txt"]) &&
                  !WQMExists([r2MergeDst stringByAppendingPathComponent:@"Sub/s1.txt"]) &&
                  !WQMExists([r2MergeDst stringByAppendingPathComponent:@"Sub/s2.txt"]),
                  @"R2 nested merged children with Skip do not transfer after target vanishes");

        // 6f. R7 helper: nested replacements across levels keep every trash session path.
        NSString *r7Src = [aDocs stringByAppendingPathComponent:@"R7MultiSrc"];
        NSString *r7DstRel = @"Documents/R7MultiDst";
        NSString *r7Dst = [b.container.path stringByAppendingPathComponent:r7DstRel];
        WQMWrite(r7Src, @"top.txt", @"new-top");
        WQMWrite([r7Src stringByAppendingPathComponent:@"Folder"], @"inner.txt", @"new-inner");
        WQMWrite(r7Dst, @"top.txt", @"old-top");
        WQMWrite([r7Dst stringByAppendingPathComponent:@"Folder"], @"inner.txt", @"old-inner");
        request = WQMRequest(WQMMoveCopyModeCopy, a, r7Src, @[@"top.txt", @"Folder"], b, r7DstRel);
        request.resolutions = @{@"top.txt": @(WQMMoveCopyResolutionReplace),
                                @"Folder": @(WQMMoveCopyResolutionMerge),
                                @"Folder/inner.txt": @(WQMMoveCopyResolutionReplace)};
        result = WQMRun(request);
        WQMAssert(result.replaced == 2 && result.trashSessionPaths.count == 2 &&
                  [result.trashSessionPath isEqualToString:result.trashSessionPaths.lastObject],
                  @"R7 multi-level replacements keep all trash session paths in order");

        // 7. A copy that does not fit is refused before anything starts.
        request = WQMRequest(WQMMoveCopyModeCopy, a, aDocs, @[@"run.txt"], b, @"Documents");
        request.items[0].bytes = ULLONG_MAX / 2;
        WQMAssert(![WQMMoveCopyService copyFits:request], @"huge copy does not fit");
        result = WQMRun(request);
        WQMAssert(result.insufficientSpace && result.transferred == 0, @"refused for space");

        // 8. Picking a destination: the top shows only the data folders; stages are hidden.
        NSArray *topFolders = [WQMMoveCopyService foldersInEndpoint:b relative:@""];
        WQMAssert([topFolders isEqualToArray:@[@"Documents", @"Library", @"tmp"]], @"top shows Documents, Library, tmp");
        [WQMFM() createDirectoryAtPath:[bDocs stringByAppendingPathComponent:@".wq-copy-stage-left"]
           withIntermediateDirectories:YES attributes:nil error:NULL];
        NSArray *docFolders = [WQMMoveCopyService foldersInEndpoint:b relative:@"Documents"];
        WQMAssert([docFolders containsObject:@"Merge"] && ![docFolders containsObject:@"clash.txt"] &&
                  ![docFolders containsObject:@".wq-copy-stage-left"], @"folders only, stages hidden");
        NSString *error = nil;
        WQMAssert([WQMMoveCopyService createFolderNamed:@"新建" inEndpoint:b relative:@"Documents" error:&error] &&
                  WQMExists([bDocs stringByAppendingPathComponent:@"新建"]), @"folder created");
        WQMAssert(![WQMMoveCopyService createFolderNamed:@"新建" inEndpoint:b relative:@"Documents" error:&error] &&
                  error.length, @"existing name refused with a reason");
        WQMAssert(![WQMMoveCopyService createFolderNamed:@"Top" inEndpoint:b relative:@"" error:&error],
                  @"no new folder at the container top");
        WQMAssert(![WQMMoveCopyService createFolderNamed:@".x" inEndpoint:b relative:@"Documents" error:&error],
                  @"hidden folder name refused");

        // 9. Next launch: a staging folder from a killed copy goes, after the identity check.
        NSString *journalRoot = [scratch stringByAppendingPathComponent:@"Journal"];
        [WQMFM() createDirectoryAtPath:journalRoot withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *stage = @".wq-copy-stage-killed";
        WQMWrite([[bDocs stringByAppendingPathComponent:stage] stringByAppendingPathComponent:@"New"], @"half.bin", @"half");
        [@{@"ContainerPath": b.container.path, @"ContainerDevice": @((unsigned long long)b.container.device),
           @"ContainerInode": @((unsigned long long)b.container.inode), @"Identifier": @"com.fixture.b",
           @"Folder": @"Documents", @"Stage": stage}
            writeToFile:[journalRoot stringByAppendingPathComponent:@"killed.plist"] atomically:YES];
        NSString *foreignStage = @".wq-copy-stage-foreign";
        [WQMFM() createDirectoryAtPath:[bDocs stringByAppendingPathComponent:foreignStage] withIntermediateDirectories:YES
                            attributes:nil error:NULL];
        [@{@"ContainerPath": b.container.path, @"ContainerDevice": @((unsigned long long)b.container.device),
           @"ContainerInode": @((unsigned long long)b.container.inode + 1), @"Identifier": @"com.fixture.b",
           @"Folder": @"Documents", @"Stage": foreignStage}
            writeToFile:[journalRoot stringByAppendingPathComponent:@"foreign.plist"] atomically:YES];
        NSString *fresh = [journalRoot stringByAppendingPathComponent:@"fresh.plist"];
        [@{@"Stage": @".wq-copy-stage-fresh"} writeToFile:fresh atomically:YES];
        [WQMFM() setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-60]}
                  ofItemAtPath:[journalRoot stringByAppendingPathComponent:@"killed.plist"] error:NULL];
        [WQMFM() setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-60]}
                  ofItemAtPath:[journalRoot stringByAppendingPathComponent:@"foreign.plist"] error:NULL];
        [WQMMoveCopyService cleanUpInterruptedCopiesRecordedBefore:[NSDate dateWithTimeIntervalSinceNow:-30]];
        WQMAssert(!WQMExists([bDocs stringByAppendingPathComponent:stage]), @"leftover stage removed");
        WQMAssert(WQMExists([bDocs stringByAppendingPathComponent:foreignStage]),
                  @"a stage recorded for another container is never touched");
        WQMAssert([[WQMMoveCopyService pendingJournalPaths] isEqualToArray:@[fresh]],
                  @"both old records done with; one written after the launch is left alone");

        [WQMFM() removeItemAtPath:scratch error:NULL];
        if (WQMFailures) {
            fprintf(stderr, "%lu move/copy checks failed\n", (unsigned long)WQMFailures);
            return 1;
        }
        printf("WQM move/copy tests passed\n");
    }
    return 0;
}
