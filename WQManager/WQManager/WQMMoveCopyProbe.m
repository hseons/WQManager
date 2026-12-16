#import "WQMMoveCopyProbe.h"
#import "WQMPerf.h"

#if !WQM_PERF_ENABLED

void WQMMoveCopyProbeRunIfRequested(void) {}

#else

#import <CommonCrypto/CommonDigest.h>
#import <copyfile.h>
#import <fcntl.h>
#import <sys/attr.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <sys/xattr.h>
#import <unistd.h>
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMContainerAccess.h"
#import "WQMFileCopy.h"

static NSString *const kProbeSourceFolder = @"WQM-MoveCopyProbe-src";
static NSString *const kProbeXattr = @"com.wqmanager.probe";

#define PROBE(...) WQMPerfNote(@"mcprobe." __VA_ARGS__)

#pragma mark - Shared helpers

static NSString *const kProbeFolder = @"WQM-MoveCopyProbe";
static NSString *const kProbeManifest = @"manifest.plist";

static NSString *ProbeErr(int err)
{
    return [NSString stringWithFormat:@"errno %d (%s)", err, strerror(err)];
}

static NSString *ProbeClassName(int value)
{
    switch (value) {
        case 1: return @"A"; case 2: return @"B"; case 3: return @"C"; case 4: return @"D";
        case 6: return @"F"; case 7: return @"none"; default: return [NSString stringWithFormat:@"%d", value];
    }
}

static int ProbeOpen(NSString *path, int flags)
{
    return open(path.fileSystemRepresentation, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
}

/// The first 8 bytes of the SHA-256, as hex.
static NSString *ProbeSHA256(int fd)
{
    if (lseek(fd, 0, SEEK_SET) != 0) return nil;
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    NSMutableData *buffer = [NSMutableData dataWithLength:256 * 1024];
    for (;;) {
        ssize_t got = read(fd, buffer.mutableBytes, buffer.length);
        if (got < 0) { if (errno == EINTR) continue; return nil; }
        if (got == 0) break;
        CC_SHA256_Update(&context, buffer.bytes, (CC_LONG)got);
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < 8; i++) [text appendFormat:@"%02x", digest[i]];
    return text;
}

static NSString *ProbeHashOf(NSString *path)
{
    int fd = ProbeOpen(path, O_RDONLY);
    if (fd < 0) return nil;
    NSString *hash = ProbeSHA256(fd);
    close(fd);
    return hash;
}

/// Checks every file the writer listed in `root`/manifest.plist: the content
/// is the same, one byte can be appended, the file can be deleted. Then adds a
/// file to a folder the writer moved in, and removes `root` altogether.
static void ProbeVerifyFolder(NSString *root, void (^log)(NSString *line))
{
    NSArray<NSDictionary *> *manifest =
        [NSArray arrayWithContentsOfFile:[root stringByAppendingPathComponent:kProbeManifest]];
    if (!manifest) { log([NSString stringWithFormat:@"verify: no manifest at %@", root]); return; }
    log([NSString stringWithFormat:@"verify: %lu files in %@, own uid %u", (unsigned long)manifest.count, root, getuid()]);
    NSUInteger readOK = 0, writeOK = 0, deleteOK = 0;
    for (NSDictionary *entry in manifest) {
        NSString *relative = entry[@"path"];
        NSString *path = [root stringByAppendingPathComponent:relative];
        NSString *hash = ProbeHashOf(path);
        int readErr = hash ? 0 : errno;
        BOOL same = [hash isEqualToString:entry[@"sha"]];
        int fd = ProbeOpen(path, O_WRONLY | O_APPEND);
        int writeErr = 0;
        if (fd < 0 || write(fd, "x", 1) != 1) writeErr = errno ?: EIO;
        if (fd >= 0) close(fd);
        int removeErr = unlink(path.fileSystemRepresentation) == 0 ? 0 : errno;
        if (same) readOK++;
        if (!writeErr) writeOK++;
        if (!removeErr) deleteOK++;
        log([NSString stringWithFormat:@"verify %@: read %@, write %@, delete %@, class at write %@", relative,
             hash ? (same ? @"ok" : @"DIFFERENT") : ProbeErr(readErr), writeErr ? ProbeErr(writeErr) : @"ok",
             removeErr ? ProbeErr(removeErr) : @"ok", ProbeClassName([entry[@"class"] intValue])]);
    }
    // A folder the writer made: can the owner add to it and remove it?
    NSString *added = [root stringByAppendingPathComponent:@"moved-again/tree-move/sub/added-by-owner.txt"];
    BOOL addOK = [@"owner" writeToFile:added atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSError *error = nil;
    BOOL removed = [NSFileManager.defaultManager removeItemAtPath:root error:&error];
    log([NSString stringWithFormat:@"verify.summary read %lu/%lu, write %lu, delete %lu, add to moved folder %d, remove all %@",
         (unsigned long)readOK, (unsigned long)manifest.count, (unsigned long)writeOK, (unsigned long)deleteOK,
         addOK, removed ? @"ok" : error.localizedDescription]);
}

#pragma mark - Facts about one item

/// Whether APFS says the file may share blocks with another one (a clone).
static NSString *ProbeCloneFlag(int fd)
{
    struct attrlist request = {0};
    request.bitmapcount = ATTR_BIT_MAP_COUNT;
    request.commonattr = ATTR_CMN_RETURNED_ATTRS;
    request.forkattr = ATTR_CMNEXT_EXT_FLAGS;
    struct __attribute__((packed)) { uint32_t length; attribute_set_t returned; uint64_t flags; } buffer;
    memset(&buffer, 0, sizeof(buffer));
    if (fgetattrlist(fd, &request, &buffer, sizeof(buffer), FSOPT_ATTR_CMN_EXTENDED) != 0) return ProbeErr(errno);
    if (!(buffer.returned.forkattr & ATTR_CMNEXT_EXT_FLAGS)) return @"n/a";
    return (buffer.flags & EF_MAY_SHARE_BLOCKS) ? @"shared" : @"own";
}

/// One line: kind, inode, owner, mode, size, mtime, protection class, xattr, clone, hash.
static NSString *ProbeDescribe(NSString *path)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return [@"missing: " stringByAppendingString:ProbeErr(errno)];
    BOOL directory = S_ISDIR(st.st_mode);
    int fd = ProbeOpen(path, O_RDONLY | (directory ? O_DIRECTORY : 0));
    if (fd < 0) {
        return [NSString stringWithFormat:@"%@ ino %llu uid %u mode %o, open failed: %@", directory ? @"dir" : @"file",
                (unsigned long long)st.st_ino, st.st_uid, st.st_mode & 07777, ProbeErr(errno)];
    }
    int protection = fcntl(fd, F_GETPROTECTIONCLASS);
    NSString *protectionText = protection < 0 ? ProbeErr(errno) : ProbeClassName(protection);
    char value[64] = {0};
    ssize_t valueLength = fgetxattr(fd, kProbeXattr.UTF8String, value, sizeof(value) - 1, 0, 0);
    NSString *xattr = valueLength >= 0 ? [NSString stringWithUTF8String:value] : @"-";
    NSString *line = [NSString stringWithFormat:@"%@ ino %llu uid %u gid %u mode %o size %lld mtime %ld class %@ xattr %@",
                      directory ? @"dir" : @"file", (unsigned long long)st.st_ino, st.st_uid, st.st_gid,
                      st.st_mode & 07777, (long long)st.st_size, (long)st.st_mtimespec.tv_sec, protectionText, xattr];
    if (!directory) {
        line = [line stringByAppendingFormat:@" blocks %@ sha %@", ProbeCloneFlag(fd), ProbeSHA256(fd) ?: ProbeErr(errno)];
    }
    close(fd);
    return line;
}

static int ProbeClassOf(NSString *path)
{
    int fd = ProbeOpen(path, O_RDONLY);
    if (fd < 0) fd = ProbeOpen(path, O_RDONLY | O_DIRECTORY);
    if (fd < 0) return -1;
    int value = fcntl(fd, F_GETPROTECTIONCLASS);
    close(fd);
    return value;
}

static unsigned long long ProbeFreeBytes(NSString *path)
{
    struct statfs fs;
    if (statfs(path.fileSystemRepresentation, &fs) != 0) return 0;
    return (unsigned long long)fs.f_bavail * fs.f_bsize;
}

static NSString *ProbeVolume(NSString *path)
{
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) return ProbeErr(errno);
    struct statfs fs;
    NSString *mount = statfs(path.fileSystemRepresentation, &fs) == 0 ? @(fs.f_mntonname) : @"?";
    return [NSString stringWithFormat:@"dev %d mount %@", st.st_dev, mount];
}

#pragma mark - Building the sources

/// A file of `bytes` pseudo-random bytes, then the given protection class
/// (0 keeps the default), mode, mtime and probe xattr.
static BOOL ProbeMakeFile(NSString *path, size_t bytes, int protection, mode_t mode, NSString *tag)
{
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0) { PROBE(@"setup.fail %@: create %@", path.lastPathComponent, ProbeErr(errno)); return NO; }
    if (protection > 0 && fcntl(fd, F_SETPROTECTIONCLASS, protection) != 0) {
        PROBE(@"setup.fail %@: set class %@: %@", path.lastPathComponent, ProbeClassName(protection), ProbeErr(errno));
    }
    static char chunk[256 * 1024];
    size_t left = bytes;
    BOOL ok = YES;
    while (left && ok) {
        size_t piece = MIN(left, sizeof(chunk));
        arc4random_buf(chunk, piece);
        ok = write(fd, chunk, piece) == (ssize_t)piece;
        left -= piece;
    }
    if (ok) ok = fchmod(fd, mode) == 0;
    if (ok) ok = fsetxattr(fd, kProbeXattr.UTF8String, tag.UTF8String, strlen(tag.UTF8String), 0, 0) == 0;
    // A fixed time in the past, so a copy that resets it shows.
    struct timeval times[2] = {{1700000000, 0}, {1700000000, 0}};
    if (ok) ok = futimes(fd, times) == 0;
    if (ok) ok = fsync(fd) == 0;
    if (!ok) PROBE(@"setup.fail %@: %@", path.lastPathComponent, ProbeErr(errno));
    close(fd);
    return ok;
}

static BOOL ProbeMakeDirectory(NSString *path)
{
    int fd = WQCreateDirectoriesNoLinksMode(path, 0755);
    if (fd < 0) { PROBE(@"setup.fail mkdir %@: %@", path, ProbeErr(errno)); return NO; }
    close(fd);
    return YES;
}

/// A folder with a nested folder and two files (classes B and C).
static BOOL ProbeMakeTree(NSString *path, NSString *tag)
{
    return ProbeMakeDirectory([path stringByAppendingPathComponent:@"sub"]) &&
        ProbeMakeFile([path stringByAppendingPathComponent:@"top.bin"], 32 * 1024, 2, 0644, tag) &&
        ProbeMakeFile([path stringByAppendingPathComponent:@"sub/inner.bin"], 32 * 1024, 3, 0600, tag);
}

static void ProbeDescribeTree(NSString *label, NSString *path)
{
    PROBE(@"%@ %@", label, ProbeDescribe(path));
    NSDirectoryEnumerator *walk = [NSFileManager.defaultManager enumeratorAtPath:path];
    for (NSString *relative in walk) {
        PROBE(@"%@   %@: %@", label, relative, ProbeDescribe([path stringByAppendingPathComponent:relative]));
    }
}

#pragma mark - Moves

/// renameatx_np between two directories opened without following links.
static int ProbeRename(NSString *fromDirectory, NSString *fromName, NSString *toDirectory, NSString *toName, unsigned flags)
{
    int from = WQOpenDirectoryNoLinks(fromDirectory);
    if (from < 0) return errno ?: EIO;
    int to = WQOpenDirectoryNoLinks(toDirectory);
    if (to < 0) { int err = errno; close(from); return err ?: EIO; }
    int result = renameatx_np(from, fromName.fileSystemRepresentation, to, toName.fileSystemRepresentation, flags);
    int err = result == 0 ? 0 : errno;
    if (result == 0) { WQSyncDirectory(from); WQSyncDirectory(to); }
    close(from); close(to);
    return err;
}

static void ProbeMove(NSString *label, NSString *fromDirectory, NSString *name, NSString *toDirectory)
{
    NSString *before = ProbeDescribe([fromDirectory stringByAppendingPathComponent:name]);
    WQM_PERF_BEGIN(t);
    int err = ProbeRename(fromDirectory, name, toDirectory, name, RENAME_EXCL);
    WQM_PERF_END(t, @"mcprobe.move", @"%@ %@: %@", label, name, err ? ProbeErr(err) : @"ok");
    PROBE(@"move.before %@ %@: %@", label, name, before);
    PROBE(@"move.after  %@ %@: %@", label, name, ProbeDescribe([toDirectory stringByAppendingPathComponent:name]));
}

#pragma mark - Peers

/// The app with that bundle id from the last scan, waiting up to two minutes
/// for the launch scan to record it.
static WQMAppModel *ProbeFindApp(NSString *bundleIdentifier)
{
    if (!bundleIdentifier.length) return nil;
    for (int attempt = 0; attempt < 24; attempt++) {
        for (WQMAppModel *app in [WQMAppCache load].apps) {
            if ([app.bundleIdentifier isEqualToString:bundleIdentifier] && app.containerPath.length) return app;
        }
        sleep(5);
    }
    return nil;
}

/// Borrows the container's grant after checking its identity. Returns the
/// container path, or nil. The caller releases with wq_grant_release.
static NSString *ProbeBorrow(NSString *role, NSString *bundleIdentifier)
{
    WQMAppModel *app = ProbeFindApp(bundleIdentifier);
    if (!app) { PROBE(@"%@ %@: not in the scan results", role, bundleIdentifier); return nil; }
    WQAppRunState state = wq_app_run_state(bundleIdentifier);
    PROBE(@"%@ %@: container %@ access %d identity %d run-state %ld", role, bundleIdentifier, app.containerPath,
          app.accessAvailable, app.identityKnown, (long)state);
    if (state == WQAppRunStateRunning) { PROBE(@"%@ is running: stopping", role); return nil; }
    int fd = WQMBorrowAppContainer(app);
    if (fd < 0) { PROBE(@"%@ borrow failed: %@", role, ProbeErr(errno)); return nil; }
    close(fd);
    return app.containerPath;
}

static NSString *ProbeOwnDocuments(void)
{
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

#pragma mark - Write

/// `peerContainer` is borrowed by the caller, who also releases it.
static void ProbeWrite(NSString *peerContainer, NSString *peerFolder, NSString *thirdID)
{
    NSString *own = [ProbeOwnDocuments() stringByAppendingPathComponent:kProbeSourceFolder];
    NSString *peer = [peerContainer stringByAppendingPathComponent:[peerFolder stringByAppendingPathComponent:kProbeFolder]];
    NSString *thirdContainer = thirdID.length ? ProbeBorrow(@"third", thirdID) : nil;
    NSString *third = thirdContainer ? [thirdContainer stringByAppendingPathComponent:[@"tmp" stringByAppendingPathComponent:kProbeFolder]] : nil;

    if ([NSFileManager.defaultManager fileExistsAtPath:own] || [NSFileManager.defaultManager fileExistsAtPath:peer]) {
        PROBE(@"leftovers from an earlier run: run clean first");
        if (thirdContainer) wq_grant_release(thirdContainer);
        return;
    }

    // V7 and the volumes: classes of existing folders, where everything lives.
    PROBE(@"volume own %@", ProbeVolume(ProbeOwnDocuments()));
    PROBE(@"volume peer %@", ProbeVolume(peerContainer));
    if (thirdContainer) PROBE(@"volume third %@", ProbeVolume(thirdContainer));
    for (NSString *part in @[@"Documents", @"Library", @"Library/Caches", @"tmp"]) {
        PROBE(@"class own %@ = %@", part, ProbeClassName(ProbeClassOf([ProbeOwnDocuments().stringByDeletingLastPathComponent stringByAppendingPathComponent:part])));
        PROBE(@"class peer %@ = %@", part, ProbeClassName(ProbeClassOf([peerContainer stringByAppendingPathComponent:part])));
    }

    // Sources, in our own container.
    BOOL ok = ProbeMakeDirectory(own);
    NSArray<NSNumber *> *classes = @[@1, @2, @3, @4];
    for (NSNumber *value in classes) {
        NSString *name = [NSString stringWithFormat:@"class%@.bin", ProbeClassName(value.intValue)];
        ok = ok && ProbeMakeFile([own stringByAppendingPathComponent:name], 64 * 1024, value.intValue, 0640, @"src");
    }
    ok = ok && ProbeMakeTree([own stringByAppendingPathComponent:@"tree-move"], @"src");
    ok = ok && ProbeMakeTree([own stringByAppendingPathComponent:@"tree-copy"], @"src");
    ok = ok && ProbeMakeTree([own stringByAppendingPathComponent:@"tree-self"], @"src");
    ok = ok && ProbeMakeFile([own stringByAppendingPathComponent:@"move.bin"], 64 * 1024, 2, 0640, @"src");
    ok = ok && ProbeMakeFile([own stringByAppendingPathComponent:@"clash.bin"], 4 * 1024, 3, 0644, @"new");
    ok = ok && ProbeMakeFile([own stringByAppendingPathComponent:@"big.bin"], 64 * 1024 * 1024, 3, 0644, @"src");
    // V7: what we create in the peer's container gets by default.
    ok = ok && ProbeMakeDirectory(peer);
    for (NSString *folder in @[@"moved", @"moved-again", @"copied-fm", @"copied-clone", @"copied-plain", @"clash"]) {
        ok = ok && ProbeMakeDirectory([peer stringByAppendingPathComponent:folder]);
    }
    if (!ok) { PROBE(@"setup failed: stopping"); goto done; }
    PROBE(@"class new folder in peer = %@", ProbeClassName(ProbeClassOf(peer)));
    {
        NSString *fresh = [peer stringByAppendingPathComponent:@"fresh.bin"];
        int fd = open(fresh.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
        if (fd >= 0) { (void)write(fd, "fresh", 5); fsync(fd); close(fd); }
        PROBE(@"new file in peer: %@", fd >= 0 ? ProbeDescribe(fresh) : ProbeErr(errno));
    }

    // V1 and V5: moves into the peer, then within the peer.
    ProbeMove(@"own->peer", own, @"move.bin", [peer stringByAppendingPathComponent:@"moved"]);
    ProbeMove(@"own->peer", own, @"tree-move", [peer stringByAppendingPathComponent:@"moved"]);
    ProbeDescribeTree(@"move.tree", [peer stringByAppendingPathComponent:@"moved/tree-move"]);
    ProbeMove(@"peer->peer", [peer stringByAppendingPathComponent:@"moved"], @"tree-move",
              [peer stringByAppendingPathComponent:@"moved-again"]);
    if (third) {
        // Both ends reached only through grants.
        ok = ProbeMakeDirectory(third);
        PROBE(@"third folder %@", ok ? @"made" : @"failed");
        if (ok) {
            ProbeMove(@"peer->third", [peer stringByAppendingPathComponent:@"moved"], @"move.bin", third);
            ProbeMove(@"third->peer", third, @"move.bin", [peer stringByAppendingPathComponent:@"moved"]);
        }
    }

    // V8: a folder into its own subfolder.
    {
        int err = ProbeRename(own, @"tree-self", [own stringByAppendingPathComponent:@"tree-self/sub"], @"tree-self", RENAME_EXCL);
        PROBE(@"move.into-self: %@", err ? ProbeErr(err) : @"ok (unexpected)");
    }

    // V6: a name that is already taken.
    {
        NSString *clash = [peer stringByAppendingPathComponent:@"clash"];
        ProbeMakeFile([clash stringByAppendingPathComponent:@"clash.bin"], 4 * 1024, 3, 0644, @"old");
        NSString *oldHash = ProbeHashOf([clash stringByAppendingPathComponent:@"clash.bin"]);
        NSString *newHash = ProbeHashOf([own stringByAppendingPathComponent:@"clash.bin"]);
        int err = ProbeRename(own, @"clash.bin", clash, @"clash.bin", RENAME_EXCL);
        PROBE(@"clash.excl: %@; target unchanged %d, source still there %d", err ? ProbeErr(err) : @"ok (unexpected)",
              [ProbeHashOf([clash stringByAppendingPathComponent:@"clash.bin"]) isEqualToString:oldHash],
              [ProbeHashOf([own stringByAppendingPathComponent:@"clash.bin"]) isEqualToString:newHash]);
        err = ProbeRename(own, @"clash.bin", clash, @"clash.bin", RENAME_SWAP);
        PROBE(@"clash.swap: %@; target now new %d, source now old %d", err ? ProbeErr(err) : @"ok",
              [ProbeHashOf([clash stringByAppendingPathComponent:@"clash.bin"]) isEqualToString:newHash],
              [ProbeHashOf([own stringByAppendingPathComponent:@"clash.bin"]) isEqualToString:oldHash]);
    }

    // V3, V4, V5: three ways to copy.
    for (NSNumber *value in classes) {
        NSString *name = [NSString stringWithFormat:@"class%@.bin", ProbeClassName(value.intValue)];
        NSString *source = [own stringByAppendingPathComponent:name];
        NSString *targets[3] = {@"copied-fm", @"copied-clone", @"copied-plain"};
        for (int way = 0; way < 3; way++) {
            NSString *target = [[peer stringByAppendingPathComponent:targets[way]] stringByAppendingPathComponent:name];
            NSError *error = nil;
            BOOL copied = NO;
            WQM_PERF_BEGIN(t);
            if (way == 0) copied = [WQMCopyingFileManager() copyItemAtPath:source toPath:target error:&error];
            else if (way == 1) copied = copyfile(source.fileSystemRepresentation, target.fileSystemRepresentation, NULL,
                                                 COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW) == 0;
            else copied = copyfile(source.fileSystemRepresentation, target.fileSystemRepresentation, NULL,
                                   COPYFILE_ALL | COPYFILE_NOFOLLOW) == 0;
            int err = errno;
            WQM_PERF_END(t, @"mcprobe.copy", @"%@ %@: %@", targets[way], name,
                         copied ? @"ok" : (error.localizedDescription ?: ProbeErr(err)));
            PROBE(@"copy.result %@ %@ (source class %@): %@", targets[way], name, ProbeClassName(value.intValue),
                  ProbeDescribe(target));
        }
    }
    {
        NSString *tree = [[peer stringByAppendingPathComponent:@"copied-fm"] stringByAppendingPathComponent:@"tree-copy"];
        NSError *error = nil;
        WQM_PERF_BEGIN(t);
        BOOL copied = [WQMCopyingFileManager() copyItemAtPath:[own stringByAppendingPathComponent:@"tree-copy"] toPath:tree error:&error];
        WQM_PERF_END(t, @"mcprobe.copy", @"copied-fm tree-copy: %@", copied ? @"ok" : error.localizedDescription);
        ProbeDescribeTree(@"copy.tree", tree);
    }
    {
        // V4 on a 64 MB file: time and free space.
        NSString *big = [own stringByAppendingPathComponent:@"big.bin"];
        NSString *ways[2] = {@"copied-fm", @"copied-plain"};
        for (int way = 0; way < 2; way++) {
            NSString *target = [[peer stringByAppendingPathComponent:ways[way]] stringByAppendingPathComponent:@"big.bin"];
            unsigned long long before = ProbeFreeBytes(peer);
            NSError *error = nil;
            WQM_PERF_BEGIN(t);
            BOOL copied = way == 0
                ? [WQMCopyingFileManager() copyItemAtPath:big toPath:target error:&error]
                : copyfile(big.fileSystemRepresentation, target.fileSystemRepresentation, NULL, COPYFILE_ALL | COPYFILE_NOFOLLOW) == 0;
            WQM_PERF_END(t, @"mcprobe.copy", @"%@ big.bin 64 MB: %@", ways[way], copied ? @"ok" : (error.localizedDescription ?: ProbeErr(errno)));
            unsigned long long after = ProbeFreeBytes(peer);
            PROBE(@"copy.big %@ free space change %lld KB: %@", ways[way], ((long long)before - (long long)after) / 1024,
                  ProbeDescribe(target));
        }
    }

    // What the peer checks on its own: every file under the probe folder.
    {
        NSMutableArray<NSDictionary *> *manifest = [NSMutableArray new];
        NSDirectoryEnumerator *walk = [NSFileManager.defaultManager enumeratorAtPath:peer];
        for (NSString *relative in walk) {
            NSString *path = [peer stringByAppendingPathComponent:relative];
            struct stat st;
            if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) continue;
            [manifest addObject:@{@"path": relative, @"sha": ProbeHashOf(path) ?: @"", @"class": @(ProbeClassOf(path))}];
        }
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:manifest format:NSPropertyListXMLFormat_v1_0
                                                                 options:0 error:nil];
        BOOL written = [data writeToFile:[peer stringByAppendingPathComponent:kProbeManifest] atomically:YES];
        PROBE(@"manifest %lu files %@", (unsigned long)manifest.count, written ? @"written" : @"FAILED");
    }

done:
    if (thirdContainer) wq_grant_release(thirdContainer);
}

#pragma mark - Verify (runs in the peer)

static void ProbeVerify(void)
{
    ProbeVerifyFolder([ProbeOwnDocuments() stringByAppendingPathComponent:kProbeFolder], ^(NSString *line) {
        PROBE(@"%@", line);
    });
}

#pragma mark - Clean

static void ProbeRemove(NSString *label, NSString *path)
{
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) { PROBE(@"clean %@: nothing there", label); return; }
    NSError *error = nil;
    BOOL removed = [NSFileManager.defaultManager removeItemAtPath:path error:&error];
    PROBE(@"clean %@: %@", label, removed ? @"removed" : error.localizedDescription);
}

static void ProbeClean(NSString *peerID, NSString *thirdID)
{
    ProbeRemove(@"own source", [ProbeOwnDocuments() stringByAppendingPathComponent:kProbeSourceFolder]);
    ProbeRemove(@"own probe", [ProbeOwnDocuments() stringByAppendingPathComponent:kProbeFolder]);
    NSString *peerContainer = peerID.length ? ProbeBorrow(@"peer", peerID) : nil;
    if (peerContainer) {
        ProbeRemove(@"peer", [peerContainer stringByAppendingPathComponent:[@"Documents" stringByAppendingPathComponent:kProbeFolder]]);
        wq_grant_release(peerContainer);
    }
    NSString *thirdContainer = thirdID.length ? ProbeBorrow(@"third", thirdID) : nil;
    if (thirdContainer) {
        ProbeRemove(@"third", [thirdContainer stringByAppendingPathComponent:[@"tmp" stringByAppendingPathComponent:kProbeFolder]]);
        wq_grant_release(thirdContainer);
    }
}

static void ProbeWritePeer(NSString *peerID, NSString *thirdID)
{
    NSString *container = ProbeBorrow(@"peer", peerID);
    if (!container) return;
    ProbeWrite(container, @"Documents", thirdID);
    wq_grant_release(container);
}

void WQMMoveCopyProbeRunIfRequested(void)
{
    NSString *marker = [ProbeOwnDocuments() stringByAppendingPathComponent:@"run-movecopy-probe"];
    NSData *data = [NSData dataWithContentsOfFile:marker];
    if (!data) return;
    // Removed first: a crash inside a check must not make every launch repeat it.
    [NSFileManager.defaultManager removeItemAtPath:marker error:nil];
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSString *mode = [request isKindOfClass:NSDictionary.class] ? request[@"mode"] : nil;
    NSString *peer = [request isKindOfClass:NSDictionary.class] ? request[@"peer"] : nil;
    NSString *third = [request isKindOfClass:NSDictionary.class] ? request[@"third"] : nil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        WQM_PERF_BEGIN(t);
        PROBE(@"start mode %@ peer %@ third %@ self %@ uid %u", mode, peer, third,
              NSBundle.mainBundle.bundleIdentifier, getuid());
        if ([mode isEqualToString:@"write"]) ProbeWritePeer(peer, third);
        else if ([mode isEqualToString:@"verify"]) ProbeVerify();
        else if ([mode isEqualToString:@"clean"]) ProbeClean(peer, third);
        else PROBE(@"unknown request %@", request);
        WQM_PERF_END(t, @"mcprobe.done", @"mode %@", mode);
    });
}

#endif
