//
//  WQMTrashStoreTests.m
//  WQManager tests
//
//  The Space Lens bin must list what it holds, put items back where they came
//  from, and never invent a destination it does not know.
//

#import <Foundation/Foundation.h>
#import "WQMTrashStore.h"
#import "WQMSharedInbox.h"
#include <sys/stat.h>
#include <unistd.h>

static NSUInteger WQMFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    WQMFailures += 1;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static NSString *WQMMakeTempRoot(void)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"WQTrashTests-%@", NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtPath:root
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:NULL];
    return root;
}

static NSString *WQMWriteFile(NSString *directory, NSString *name, NSUInteger bytes)
{
    [NSFileManager.defaultManager createDirectoryAtPath:directory
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:NULL];
    NSString *path = [directory stringByAppendingPathComponent:name];
    NSMutableData *data = [NSMutableData dataWithLength:bytes];
    [data writeToFile:path atomically:YES];
    return path;
}

int main(void)
{
    @autoreleasepool {
        NSString *scratch = WQMMakeTempRoot();
        setenv("WQM_TRASH_ROOT", [scratch stringByAppendingPathComponent:@"Trash"].UTF8String, 1);

        NSString *container = [scratch stringByAppendingPathComponent:@"Container"];
        NSString *level = [container stringByAppendingPathComponent:@"Documents/WeChat Files"];
        WQMWriteFile(level, @"chat.db", 4096);

        NSString *session = [WQMTrashStore createSessionForLevel:level];
        WQMAssert(session.length > 0, @"session path");
        WQMAssert([[NSFileManager defaultManager] fileExistsAtPath:session], @"session directory exists");

        // Move one file and one folder into the bin and record them.
        NSString *movedFile = [session stringByAppendingPathComponent:@"chat.db"];
        WQMAssert([[NSFileManager defaultManager] moveItemAtPath:[level stringByAppendingPathComponent:@"chat.db"]
                                                         toPath:movedFile
                                                          error:NULL], @"move file into bin");
        NSString *movedFolder = [session stringByAppendingPathComponent:@"video"];
        [NSFileManager.defaultManager createDirectoryAtPath:[movedFolder stringByAppendingPathComponent:@"clips"]
                                withIntermediateDirectories:YES attributes:nil error:NULL];
        [[NSMutableData dataWithLength:2048] writeToFile:[movedFolder stringByAppendingPathComponent:@"clips/a.mp4"]
                                       atomically:YES];

        [WQMTrashStore recordSession:session
                              source:level
                               items:@[@{@"Name": @"chat.db", @"Bytes": @4096, @"Directory": @NO},
                                       @{@"Name": @"video", @"Bytes": @2048, @"Directory": @YES}]];

        NSArray<WQMTrashSession *> *sessions = [WQMTrashStore sessions];
        WQMAssert(sessions.count == 1, @"one session listed");
        WQMTrashSession *listed = sessions.firstObject;
        WQMAssert(listed.items.count == 2, @"two items listed");
        WQMAssert(listed.totalBytes == 6144, @"total bytes add up");
        WQMAssert([listed.sourcePath isEqualToString:level], @"source path remembered");
        WQMAssert([listed.items.firstObject.name isEqualToString:@"chat.db"], @"manifest order kept");
        WQMAssert(listed.items.lastObject.directory, @"directory flag kept");

        WQMTrashItem *file = listed.items.firstObject;
        WQMAssert([file.originalPath isEqualToString:[level stringByAppendingPathComponent:@"chat.db"]],
                  @"original path reconstructed");

        NSString *crossSession = [WQMTrashStore createSessionForLevel:@"cross-app"];
        NSString *storedName = @"001-cross-app-copy.jpg";
        NSString *crossPath = [crossSession stringByAppendingPathComponent:storedName];
        WQMWriteFile(crossSession, storedName, 3072);
        NSString *crossOriginal = [container stringByAppendingPathComponent:@"Documents/copy.jpg"];
        [WQMTrashStore recordSession:crossSession source:@"重复文件清理" items:@[@{
            @"Name": storedName, @"DisplayName": @"copy.jpg", @"OriginalPath": crossOriginal,
            @"BundleID": @"example.fixture", @"Container": container,
            @"ContainerDevice": @11, @"ContainerInode": @22,
            @"Bytes": @3072, @"Directory": @NO,
        }]];
        BOOL sawCross = NO;
        for (WQMTrashSession *candidate in [WQMTrashStore sessions]) {
            if (![candidate.name containsString:@"cross-app"]) continue;
            sawCross = YES;
            WQMTrashItem *item = candidate.items.firstObject;
            WQMAssert([item.name isEqualToString:@"copy.jpg"], @"display name is separate from stored name");
            WQMAssert([item.path isEqualToString:crossPath], @"stored path uses unique name");
            WQMAssert([item.originalPath isEqualToString:crossOriginal], @"explicit original path is kept");
            WQMAssert([item.bundleIdentifier isEqualToString:@"example.fixture"], @"bundle id is kept");
            WQMAssert([item.containerPath isEqualToString:container], @"container path is kept");
            WQMAssert(item.containerDevice == 11 && item.containerInode == 22, @"container identity is kept");
        }
        WQMAssert(sawCross, @"cross-app trash session listed");

        NSError *error = nil;
        WQMAssert([WQMTrashStore restoreItem:file error:&error], @"restore succeeds");
        WQMAssert([[NSFileManager defaultManager] fileExistsAtPath:file.originalPath], @"file back home");
        WQMAssert(![[NSFileManager defaultManager] fileExistsAtPath:file.path], @"file left the bin");

        // Restoring onto an existing file must fail instead of overwriting.
        NSError *conflict = nil;
        WQMAssert(![WQMTrashStore restoreItem:file error:&conflict], @"restore refuses to overwrite");
        WQMAssert(conflict != nil, @"conflict error reported");

        // Sessions without a manifest still list, but cannot be restored.
        NSString *legacy = [scratch stringByAppendingPathComponent:@"Trash/legacy-session"];
        WQMWriteFile(legacy, @"orphan.bin", 1024);
        BOOL sawLegacy = NO;
        for (WQMTrashSession *candidate in [WQMTrashStore sessions]) {
            if ([candidate.name isEqualToString:@"legacy-session"]) {
                sawLegacy = YES;
                WQMAssert(candidate.items.count == 1, @"legacy session lists its content");
                WQMAssert(candidate.items.firstObject.originalPath == nil, @"legacy item has no destination");
            }
        }
        WQMAssert(sawLegacy, @"legacy session is listed");

        // Simulate an interruption after only one of two planned moves.
        // A file named manifest.plist must remain data, not become bin metadata.
        NSString *reserved = WQMWriteFile(level, @"manifest.plist", 512);
        NSString *pending = WQMWriteFile(level, @"pending.txt", 256);
        NSArray *planned = @[
            @{@"Name": @"item-0", @"DisplayName": @"manifest.plist", @"OriginalPath": reserved,
              @"Bytes": @512, @"Directory": @NO},
            @{@"Name": @"item-1", @"DisplayName": @"pending.txt", @"OriginalPath": pending,
              @"Bytes": @256, @"Directory": @NO},
        ];
        NSString *prepared = [WQMTrashStore prepareSessionForLevel:@"interrupted" source:level items:planned];
        WQMAssert(prepared.length > 0, @"prepared the recovery manifest before moving items");
        WQMAssert([WQMTrashStore sessions].count == 3, @"an empty prepared session is hidden");
        NSFileManager *manager = NSFileManager.defaultManager;
        NSString *destination = [prepared stringByAppendingPathComponent:@"item-0"];
        WQMAssert([manager moveItemAtPath:reserved toPath:destination error:NULL], @"only the first planned move completed");
        WQMTrashSession *interrupted = nil;
        for (WQMTrashSession *candidate in [WQMTrashStore sessions]) {
            if ([candidate.path isEqualToString:prepared]) interrupted = candidate;
        }
        WQMAssert(interrupted.items.count == 1, @"only the moved item appears after interruption");
        WQMTrashItem *recoverable = interrupted.items.firstObject;
        WQMAssert([recoverable.name isEqualToString:@"manifest.plist"], @"original display name survives");
        WQMAssert([recoverable.originalPath isEqualToString:reserved], @"original location survives");
        WQMAssert([manager fileExistsAtPath:pending], @"the item that did not move is still at source");
        [WQMTrashStore discardEmptySessionAtPath:prepared];
        WQMAssert([manager fileExistsAtPath:destination], @"empty-session cleanup preserves actual files");
        WQMAssert([WQMTrashStore restoreItem:recoverable error:NULL], @"the completed move can be restored");

        NSString *blocked = [WQMTrashStore createSessionForLevel:@"blocked"];
        [manager createDirectoryAtPath:[blocked stringByAppendingPathComponent:@"manifest.plist"]
           withIntermediateDirectories:NO attributes:nil error:NULL];
        WQMAssert(![WQMTrashStore recordSession:blocked source:level items:planned],
                  @"failure to save recovery metadata is reported");
        NSString *unavailableRoot = WQMWriteFile(scratch, @"not-a-directory", 1);
        setenv("WQM_TRASH_ROOT", unavailableRoot.UTF8String, 1);
        WQMAssert([WQMTrashStore prepareSessionForLevel:@"unavailable" source:level items:planned] == nil,
                  @"preparation returns no session when the bin is unavailable");
        WQMAssert([manager fileExistsAtPath:pending], @"failed preparation leaves source data alone");
        setenv("WQM_TRASH_ROOT", [scratch stringByAppendingPathComponent:@"Trash"].UTF8String, 1);

        WQMTrashItem *remaining = listed.items.lastObject;
        WQMAssert([WQMTrashStore removeItem:remaining], @"removal reports success");
        WQMAssert(![[NSFileManager defaultManager] fileExistsAtPath:remaining.path], @"item removed from bin");

        // A manifest name that is a path is not an item: it could point outside the bin.
        NSString *outside = WQMWriteFile(scratch, @"outside-the-bin", 1);
        NSString *hostile = [WQMTrashStore createSessionForLevel:@"hostile"];
        WQMWriteFile(hostile, @"item-0", 1);
        NSDictionary *hostileManifest = @{@"Source": level, @"Created": NSDate.date, @"Items": @[
            @{@"Name": @"../../outside-the-bin", @"Bytes": @1, @"Directory": @NO},
            @{@"Name": @"..", @"Bytes": @1, @"Directory": @YES},
            @{@"Name": @"item-0", @"Bytes": @1, @"Directory": @NO},
        ]};
        WQMAssert([hostileManifest writeToFile:[hostile stringByAppendingPathComponent:@"manifest.plist"] atomically:YES],
                  @"hostile manifest written");
        WQMTrashSession *hostileSession = nil;
        for (WQMTrashSession *candidate in [WQMTrashStore sessions]) {
            if ([candidate.path isEqualToString:hostile]) hostileSession = candidate;
        }
        WQMAssert(hostileSession.items.count == 1 && [hostileSession.items.firstObject.path hasPrefix:hostile],
                  @"only the plain name is listed from a hostile manifest");
        for (WQMTrashItem *item in hostileSession.items) [WQMTrashStore removeItem:item];
        WQMAssert([[NSFileManager defaultManager] fileExistsAtPath:outside], @"nothing outside the bin is deleted");

        WQMAssert(WQMTrashStore.totalBytes == 4096, @"legacy and cross-app bytes still counted");
        WQMAssert([WQMTrashStore emptyAll], @"emptying reports success");
        WQMAssert([WQMTrashStore sessions].count == 0, @"bin emptied");
        WQMAssert([WQMTrashStore totalBytes] == 0, @"no bytes left");

        // The App Group comes from the signature: the first entitled group
        // whose container exists, and the default only when none can be read.
        BOOL (^onlyCustom)(NSString *) = ^BOOL(NSString *group) { return [group isEqualToString:@"group.custom.build"]; };
        WQMAssert([WQMSharedAppGroupChoose(@[@"group.missing", @"group.custom.build"], onlyCustom) isEqualToString:@"group.custom.build"],
                  @"the first entitled group with a container is chosen");
        WQMAssert([WQMSharedAppGroupChoose(@[@7, @"", @"group.missing"], onlyCustom) isEqualToString:@"group.mumu.wqmanager"],
                  @"no usable entitled group falls back to the default");
        WQMAssert([WQMSharedAppGroupChoose(nil, onlyCustom) isEqualToString:@"group.mumu.wqmanager"] &&
                  [WQMSharedAppGroupChoose(@"group.custom.build", onlyCustom) isEqualToString:@"group.mumu.wqmanager"],
                  @"unreadable or malformed entitlements fall back to the default");

        // A bin kept in the old place moves into the new one, without replacing anything.
        NSString *legacyBin = [scratch stringByAppendingPathComponent:@"LegacyBin"];
        NSString *groupBin = [scratch stringByAppendingPathComponent:@"GroupBin"];
        WQMWriteFile([legacyBin stringByAppendingPathComponent:@"session-a"], @"item-0", 16);
        WQMWriteFile([legacyBin stringByAppendingPathComponent:@"session-b"], @"item-0", 16);
        WQMWriteFile([groupBin stringByAppendingPathComponent:@"session-a"], @"kept", 8);
        [WQMTrashStore adoptSessionsFromLegacyRoot:legacyBin intoRoot:groupBin];
        NSFileManager *bins = NSFileManager.defaultManager;
        WQMAssert([bins fileExistsAtPath:[groupBin stringByAppendingPathComponent:@"session-a/kept"]],
                  @"a session already in the bin is not replaced");
        WQMAssert([bins fileExistsAtPath:[groupBin stringByAppendingPathComponent:@"session-a-2/item-0"]] &&
                  [bins fileExistsAtPath:[groupBin stringByAppendingPathComponent:@"session-b/item-0"]],
                  @"legacy sessions move into the bin");
        WQMAssert(![bins fileExistsAtPath:legacyBin], @"the emptied legacy bin is removed");

        // Restores that carry the container's identity must match it, open the
        // destination folder below it without links, and never rebuild folders.
        NSString *box = [scratch stringByAppendingPathComponent:@"Box"];
        NSString *boxLevel = [box stringByAppendingPathComponent:@"Documents/Inbox"];
        [manager createDirectoryAtPath:boxLevel withIntermediateDirectories:YES attributes:nil error:NULL];
        struct stat boxStat;
        stat(box.fileSystemRepresentation, &boxStat);
        NSString *(^binItem)(NSString *, NSString *, NSDictionary *) =
            ^NSString *(NSString *label, NSString *original, NSDictionary *extra) {
            NSString *bin = [WQMTrashStore createSessionForLevel:label];
            WQMWriteFile(bin, @"item-0", 128);
            NSMutableDictionary *row = [@{@"Name": @"item-0", @"DisplayName": original.lastPathComponent,
                                          @"OriginalPath": original, @"Bytes": @128, @"Directory": @NO} mutableCopy];
            [row addEntriesFromDictionary:extra];
            [WQMTrashStore recordSession:bin source:label items:@[row]];
            return bin;
        };
        WQMTrashItem *(^itemIn)(NSString *) = ^WQMTrashItem *(NSString *bin) {
            for (WQMTrashSession *candidate in [WQMTrashStore sessions]) {
                if ([candidate.path isEqualToString:bin]) return candidate.items.firstObject;
            }
            return nil;
        };
        NSDictionary *identity = @{@"Container": box, @"BundleID": @"com.fixture.box",
                                   @"ContainerDevice": @((unsigned long long)boxStat.st_dev),
                                   @"ContainerInode": @((unsigned long long)boxStat.st_ino),
                                   @"Owners": @[@"com.fixture.box"]};

        NSString *home = [boxLevel stringByAppendingPathComponent:@"note.txt"];
        WQMTrashItem *verified = itemIn(binItem(@"verified", home, identity));
        WQMAssert([verified.owners isEqual:@[@"com.fixture.box"]], @"owners are read back");
        WQMAssert(itemIn(binItem(@"no-owners", home, @{})).owners == nil, @"records without owners report nil");
        NSError *restoreError = nil;
        WQMAssert([WQMTrashStore restoreItem:verified error:&restoreError], @"identity-checked restore succeeds");
        WQMAssert([manager fileExistsAtPath:home], @"identity-checked restore put the file back");

        NSMutableDictionary *wrong = [identity mutableCopy];
        wrong[@"ContainerInode"] = @((unsigned long long)boxStat.st_ino + 1);
        NSString *other = [boxLevel stringByAppendingPathComponent:@"other.txt"];
        WQMTrashItem *mismatch = itemIn(binItem(@"mismatch", other, wrong));
        restoreError = nil;
        WQMAssert(![WQMTrashStore restoreItem:mismatch error:&restoreError], @"container mismatch is refused");
        WQMAssert(restoreError.code == WQMTrashRestoreErrorContainerChanged, @"container mismatch error code");
        WQMAssert([manager fileExistsAtPath:mismatch.path] && ![manager fileExistsAtPath:other],
                  @"refused restore leaves the item in the bin");

        NSString *goneFolder = [box stringByAppendingPathComponent:@"Documents/Deleted/old.txt"];
        WQMTrashItem *orphaned = itemIn(binItem(@"gone-folder", goneFolder, identity));
        restoreError = nil;
        WQMAssert(![WQMTrashStore restoreItem:orphaned error:&restoreError], @"missing folder is refused");
        WQMAssert(restoreError.code == WQMTrashRestoreErrorDestinationFolderUnavailable, @"missing folder error code");
        WQMAssert(![manager fileExistsAtPath:[box stringByAppendingPathComponent:@"Documents/Deleted"]],
                  @"a deleted folder is not recreated");

        NSString *elsewhere = [scratch stringByAppendingPathComponent:@"Elsewhere"];
        [manager createDirectoryAtPath:elsewhere withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *linked = [box stringByAppendingPathComponent:@"Documents/Linked"];
        symlink(elsewhere.fileSystemRepresentation, linked.fileSystemRepresentation);
        WQMTrashItem *throughLink = itemIn(binItem(@"link", [linked stringByAppendingPathComponent:@"x.txt"], identity));
        restoreError = nil;
        WQMAssert(![WQMTrashStore restoreItem:throughLink error:&restoreError], @"link in the destination is refused");
        WQMAssert(restoreError.code == WQMTrashRestoreErrorDestinationFolderUnavailable, @"link error code");
        WQMAssert(![manager fileExistsAtPath:[elsewhere stringByAppendingPathComponent:@"x.txt"]],
                  @"nothing written through the link");

        WQMTrashItem *outsideBox = itemIn(binItem(@"outside", [elsewhere stringByAppendingPathComponent:@"y.txt"], identity));
        restoreError = nil;
        WQMAssert(![WQMTrashStore restoreItem:outsideBox error:&restoreError], @"destination outside the container is refused");
        WQMAssert(restoreError.code == WQMTrashRestoreErrorDestinationFolderUnavailable, @"outside error code");

        NSString *legacyGone = [scratch stringByAppendingPathComponent:@"NoSuchFolder/z.txt"];
        WQMTrashItem *legacyItem = itemIn(binItem(@"legacy-gone", legacyGone, @{}));
        restoreError = nil;
        WQMAssert(![WQMTrashStore restoreItem:legacyItem error:&restoreError], @"legacy restore into a missing folder fails");
        WQMAssert(![manager fileExistsAtPath:[scratch stringByAppendingPathComponent:@"NoSuchFolder"]],
                  @"legacy restore no longer recreates folders");

        [[NSFileManager defaultManager] removeItemAtPath:scratch error:NULL];
    }
    if (WQMFailures == 0) {
        fprintf(stdout, "WQM trash tests passed\n");
        return 0;
    }
    fprintf(stderr, "%lu trash checks failed\n", (unsigned long)WQMFailures);
    return 1;
}
