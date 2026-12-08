//
//  WQMSafeTrashMoverTests.m
//  WQManager tests
//
//  Moving to the recycle bin must act on exactly what the user confirmed, in
//  exactly the container they chose, and refuse everything else without
//  touching the source.
//

#import <Foundation/Foundation.h>
#import "WQMSafeTrashMover.h"
#import "WQAccess.h"
#include <sys/stat.h>
#include <unistd.h>

static NSUInteger WQMFailures = 0;
static NSString *WQMLabel = @"com.fixture.app";
static NSString *WQMRunningBundle = nil;

// WQAccess stand-ins: the real ones talk to the container manager.
BOOL wq_grant(NSString *path) { (void)path; return YES; }
void wq_drop_grant(NSString *path) { (void)path; }
NSString *wq_container_label(NSString *path) { (void)path; return WQMLabel; }
int wq_process_id_for_bundle(NSString *bundleID)
{
    return WQMRunningBundle && [bundleID isEqualToString:WQMRunningBundle] ? 4242 : 0;
}
// YES stands for a system where the running-app query cannot be asked.
static BOOL WQMLookupUnavailable = NO;
WQAppRunState wq_app_run_state(NSString *bundleID)
{
    if (WQMLookupUnavailable || !bundleID.length) return WQAppRunStateUnknown;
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

static BOOL WQMExists(NSString *path)
{
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0;
}

static WQMSafeTrashContainer *WQMCapture(NSString *path, NSArray<NSString *> *running)
{
    return [WQMSafeTrashContainer captureAtPath:path identifier:@"com.fixture.app" runningBundleIdentifiers:running];
}

static NSString *WQMSession(NSString *scratch, NSString *name)
{
    NSString *session = [scratch stringByAppendingPathComponent:[@"Trash/" stringByAppendingString:name]];
    [WQMFM() createDirectoryAtPath:session withIntermediateDirectories:YES attributes:nil error:NULL];
    return session;
}

static NSInteger WQMOutcome(NSArray<NSNumber *> *outcomes, NSUInteger index)
{
    return index < outcomes.count ? outcomes[index].integerValue : -1;
}

int main(void)
{
    @autoreleasepool {
        NSString *scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"WQSafeTrashTests-%@", NSUUID.UUID.UUIDString]];
        NSString *container = [scratch stringByAppendingPathComponent:@"Container"];
        NSString *level = [container stringByAppendingPathComponent:@"Documents/Cache"];

        // 1. The ordinary case: a file and a folder move, nothing is copied.
        NSString *file = WQMWrite(level, @"a.db", @"alpha");
        WQMWrite([level stringByAppendingPathComponent:@"folder"], @"inside.txt", @"inside");
        WQMSafeTrashContainer *box = WQMCapture(container, @[@"com.fixture.app"]);
        WQMAssert(box != nil, @"container identity captured");
        struct stat cst;
        lstat(container.fileSystemRepresentation, &cst);
        WQMAssert(box.device == cst.st_dev && box.inode == cst.st_ino, @"captured device and inode");
        struct stat fst;
        lstat(file.fileSystemRepresentation, &fst);
        NSArray<WQMSafeTrashItem *> *items = [WQMSafeTrashMover captureItemsNamed:@[@"a.db", @"folder"]
                                                                          inLevel:level container:box];
        WQMAssert(items.count == 2 && items[0].captured && items[1].captured, @"both items captured");
        WQMAssert(!items[0].directory && items[1].directory, @"directory flag captured");
        WQMAssert([items[0].storedName isEqualToString:@"item-0"] && [items[1].storedName isEqualToString:@"item-1"],
                  @"stored names are numbered in order");
        items[0].bytes = 5;
        NSDictionary *entry = [items[0] manifestEntryForContainer:box];
        WQMAssert([entry[@"Container"] isEqualToString:container], @"manifest keeps container path");
        WQMAssert([entry[@"ContainerDevice"] unsignedLongLongValue] == (unsigned long long)cst.st_dev &&
                  [entry[@"ContainerInode"] unsignedLongLongValue] == (unsigned long long)cst.st_ino,
                  @"manifest keeps container identity");
        WQMAssert([entry[@"BundleID"] isEqualToString:@"com.fixture.app"], @"manifest keeps identifier");
        WQMAssert([entry[@"Owners"] isEqual:@[@"com.fixture.app"]], @"manifest keeps owners");
        WQMAssert([entry[@"OriginalPath"] isEqualToString:file] && [entry[@"Bytes"] isEqual:@5],
                  @"manifest keeps path and size");
        NSString *session = WQMSession(scratch, @"ok");
        NSArray<NSNumber *> *outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:session];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeMoved &&
                  WQMOutcome(outcomes, 1) == WQMSafeTrashOutcomeMoved, @"both items moved");
        WQMAssert(!WQMExists(file) && !WQMExists([level stringByAppendingPathComponent:@"folder"]),
                  @"sources are gone");
        struct stat moved;
        lstat([session stringByAppendingPathComponent:@"item-0"].fileSystemRepresentation, &moved);
        WQMAssert(moved.st_ino == fst.st_ino, @"the very same inode reached the bin (renamed, not copied)");
        WQMAssert(WQMExists([session stringByAppendingPathComponent:@"item-1/inside.txt"]), @"folder content moved");
        WQMAssert([WQMSafeTrashMover failureSummaryForOutcomes:outcomes] == nil, @"no failure summary when all moved");

        // 2. A running app blocks the move.
        file = WQMWrite(level, @"b.db", @"bravo");
        items = [WQMSafeTrashMover captureItemsNamed:@[@"b.db"] inLevel:level container:box];
        WQMRunningBundle = @"com.fixture.app";
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"running")];
        WQMRunningBundle = nil;
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeAppRunning, @"running app is refused");
        WQMAssert(WQMExists(file), @"source untouched when app runs");
        NSString *summary = [WQMSafeTrashMover failureSummaryForOutcomes:outcomes];
        WQMAssert([summary containsString:@"1"], @"summary reports the count");

        // 2b. Not being able to tell whether the app runs blocks the move too.
        WQMLookupUnavailable = YES;
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"unknown")];
        WQMAssert([WQMSafeTrashMover containerAppsState:box] == WQMSafeTrashAppsUnknown, @"unanswered query reads as unknown");
        WQMLookupUnavailable = NO;
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeAppStateUnknown, @"unknown app state is refused");
        WQMAssert(WQMExists(file), @"source untouched when the app state is unknown");
        NSString *unknownSummary = [WQMSafeTrashMover failureSummaryForOutcomes:outcomes];
        WQMAssert(unknownSummary.length && ![unknownSummary isEqualToString:summary],
                  @"unknown app state has its own summary line");

        // 2c. The user's word that the app is closed lets an unknown state through;
        // it never overrides an app seen running.
        WQMAssert([WQMSafeTrashMover containerAppsState:box appsConfirmedClosed:YES] == WQMSafeTrashAppsClosed,
                  @"a confirmed close reads as closed when the query is not answered");
        WQMRunningBundle = @"com.fixture.app";
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"confirmed-running")
                            appsConfirmedClosed:YES];
        WQMRunningBundle = nil;
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeAppRunning && WQMExists(file),
                  @"a running app is refused even when the user said it was closed");

        // 2d. A container nobody is known to use is not taken as closed.
        WQMSafeTrashContainer *unclaimed = WQMCapture(container, @[]);
        WQMAssert([WQMSafeTrashMover containerAppsState:unclaimed] == WQMSafeTrashAppsUnknown,
                  @"no known apps reads as unknown, not as closed");
        WQMAssert([WQMSafeTrashMover containerAppsState:unclaimed appsConfirmedClosed:YES] == WQMSafeTrashAppsClosed,
                  @"no known apps with the user's word reads as closed");
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:unclaimed intoSession:WQMSession(scratch, @"unclaimed")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeAppStateUnknown && WQMExists(file),
                  @"an unclaimed container moves nothing without the user's word");

        // 3. A different container identifier is refused.
        WQMLabel = @"com.fixture.other";
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"label")];
        WQMLabel = @"com.fixture.app";
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeContainerChanged, @"identifier mismatch is refused");
        WQMAssert(WQMExists(file), @"source untouched on identifier mismatch");

        // 4. The container directory replaced at the same path is refused.
        NSString *aside = [scratch stringByAppendingPathComponent:@"ContainerOld"];
        WQMAssert([WQMFM() moveItemAtPath:container toPath:aside error:NULL], @"set the original container aside");
        WQMWrite(level, @"b.db", @"impostor");
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"swap")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeContainerChanged, @"replaced container is refused");
        WQMAssert(WQMExists([level stringByAppendingPathComponent:@"b.db"]), @"impostor file untouched");
        [WQMFM() removeItemAtPath:container error:NULL];
        WQMAssert([WQMFM() moveItemAtPath:aside toPath:container error:NULL], @"put the original container back");

        // 5. A folder on the way replaced by a link is refused, even though the
        // link leads to a file with the same name inside the container.
        NSString *real = [container stringByAppendingPathComponent:@"Documents/Real"];
        WQMWrite(real, @"b.db", @"elsewhere");
        NSString *levelAside = [container stringByAppendingPathComponent:@"Documents/CacheOld"];
        WQMAssert([WQMFM() moveItemAtPath:level toPath:levelAside error:NULL], @"set the level aside");
        WQMAssert(symlink(real.fileSystemRepresentation, level.fileSystemRepresentation) == 0, @"level is now a link");
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"link")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeUnsafePath, @"link in the path is refused");
        WQMAssert(WQMExists([real stringByAppendingPathComponent:@"b.db"]), @"link target untouched");
        unlink(level.fileSystemRepresentation);
        WQMAssert([WQMFM() moveItemAtPath:levelAside toPath:level error:NULL], @"restore the level");

        // 6. The item itself changed after confirmation. Each check is exercised
        // alone: the modification time is put back so only size or inode differ.
        struct stat before;
        lstat(file.fileSystemRepresentation, &before);
        struct timespec keep[2] = {before.st_atimespec, before.st_mtimespec};
        WQMWrite(level, @"b.db", @"bravo, but longer now");   // rewritten in place: new size
        utimensat(AT_FDCWD, file.fileSystemRepresentation, keep, AT_SYMLINK_NOFOLLOW);
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"edit")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeItemChanged, @"resized file with old mtime is refused");
        items = [WQMSafeTrashMover captureItemsNamed:@[@"b.db"] inLevel:level container:box];
        lstat(file.fileSystemRepresentation, &before);
        keep[0] = before.st_atimespec; keep[1] = before.st_mtimespec;
        WQMWrite(level, @"b.db", @"BRAVO, BUT LONGER NOW");   // same size, same inode, new content
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"touch")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeItemChanged, @"rewritten file with new mtime is refused");
        items = [WQMSafeTrashMover captureItemsNamed:@[@"b.db"] inLevel:level container:box];
        lstat(file.fileSystemRepresentation, &before);
        keep[0] = before.st_atimespec; keep[1] = before.st_mtimespec;
        [WQMFM() removeItemAtPath:file error:NULL];
        WQMWrite(level, @"b.db", @"BRAVO, BUT LONGER NOW");   // same size, name and mtime, new inode
        utimensat(AT_FDCWD, file.fileSystemRepresentation, keep, AT_SYMLINK_NOFOLLOW);
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"replace")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeItemChanged, @"replaced file is refused");
        // A folder swapped for a file of the same inode cannot happen, but a
        // folder replaced by a new folder must be refused like a file.
        NSString *dir = [level stringByAppendingPathComponent:@"dir"];
        [WQMFM() createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        NSArray<WQMSafeTrashItem *> *dirItems = [WQMSafeTrashMover captureItemsNamed:@[@"dir"] inLevel:level container:box];
        [WQMFM() removeItemAtPath:dir error:NULL];
        [WQMFM() createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        outcomes = [WQMSafeTrashMover moveItems:dirItems fromContainer:box intoSession:WQMSession(scratch, @"dirswap")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeItemChanged, @"replaced folder is refused");
        WQMAssert(WQMExists(dir), @"replacement folder untouched");
        items = [WQMSafeTrashMover captureItemsNamed:@[@"b.db"] inLevel:level container:box];
        [WQMFM() removeItemAtPath:file error:NULL];
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"gone")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeItemChanged, @"deleted file reports changed");

        // 7. Names that are not a single entry, and levels outside the container,
        // are never captured and so never move.
        NSString *outside = [scratch stringByAppendingPathComponent:@"Outside"];
        NSString *outsideFile = WQMWrite(outside, @"c.db", @"charlie");
        items = [WQMSafeTrashMover captureItemsNamed:@[@"c.db"] inLevel:outside container:box];
        WQMAssert(items.count == 1 && !items[0].captured, @"item outside the container is not captured");
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:WQMSession(scratch, @"outside")];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeItemChanged, @"uncaptured item never moves");
        WQMAssert(WQMExists(outsideFile), @"outside file untouched");
        items = [WQMSafeTrashMover captureItemsNamed:@[@"..", @"a/b", @"."] inLevel:level container:box];
        WQMAssert(items.count == 3 && !items[0].captured && !items[1].captured && !items[2].captured,
                  @"dot, dot-dot and nested names are rejected");

        // 8. An occupied slot in the session is never overwritten.
        file = WQMWrite(level, @"d.db", @"delta");
        items = [WQMSafeTrashMover captureItemsNamed:@[@"d.db"] inLevel:level container:box];
        NSString *occupied = WQMSession(scratch, @"occupied");
        NSString *existing = WQMWrite(occupied, @"item-0", @"already here");
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:occupied];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeFailed, @"occupied slot fails");
        WQMAssert(WQMExists(file), @"source untouched when slot is occupied");
        WQMAssert([[NSString stringWithContentsOfFile:existing encoding:NSUTF8StringEncoding error:NULL]
                   isEqualToString:@"already here"], @"existing bin entry not overwritten");

        // 9. A session that cannot be opened (or is a link) moves nothing.
        NSString *linkedSession = [scratch stringByAppendingPathComponent:@"Trash/linked"];
        symlink(occupied.fileSystemRepresentation, linkedSession.fileSystemRepresentation);
        outcomes = [WQMSafeTrashMover moveItems:items fromContainer:box intoSession:linkedSession];
        WQMAssert(WQMOutcome(outcomes, 0) == WQMSafeTrashOutcomeFailed, @"linked session is refused");
        WQMAssert(WQMExists(file), @"source untouched for a linked session");

        // 10. Only the listed apps are checked; a missing container cannot be captured.
        WQMRunningBundle = @"com.fixture.unrelated";
        WQMAssert([WQMSafeTrashMover containerAppsState:box] == WQMSafeTrashAppsClosed, @"unrelated running app is ignored");
        WQMRunningBundle = nil;
        WQMAssert(WQMCapture([scratch stringByAppendingPathComponent:@"Missing"], @[]) == nil,
                  @"missing container is not captured");

        [WQMFM() removeItemAtPath:scratch error:NULL];
    }
    if (WQMFailures == 0) {
        fprintf(stdout, "WQM safe trash mover tests passed\n");
        return 0;
    }
    fprintf(stderr, "%lu safe trash mover checks failed\n", (unsigned long)WQMFailures);
    return 1;
}
