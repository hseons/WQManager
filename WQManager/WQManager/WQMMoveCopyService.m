//
//  WQMMoveCopyService.m
//  WQManager
//

#import "WQMMoveCopyService.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQMAppModel.h"
#import "WQMBackupStorage.h"
#import "WQMContainerAccess.h"
#import "WQMFileCopy.h"
#import "WQMLanguageManager.h"
#import "WQMTrashStore.h"
#include <dirent.h>
#include <fcntl.h>
#include <fts.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kWQMMoveCopyStagePrefix = @".wq-copy-stage-";
static const unsigned long long kWQMMoveCopySpaceMargin = 100ULL * 1024 * 1024;

#pragma mark - Pure helpers

static BOOL WQMMoveCopyPlainLeaf(NSString *name)
{
    return name.length && ![name isEqualToString:@"."] && ![name isEqualToString:@".."] &&
        [name rangeOfString:@"/"].location == NSNotFound && [name rangeOfString:@"\0"].location == NSNotFound;
}

NSString *WQMMoveCopyKeepBothName(NSString *name, BOOL directory, BOOL (^taken)(NSString *candidate))
{
    NSString *stem = name, *extension = @"";
    if (!directory) {
        NSRange dot = [name rangeOfString:@"." options:NSBackwardsSearch];
        // A leading dot is part of the name; a trailing one is no extension.
        if (dot.location != NSNotFound && dot.location > 0 && dot.location + 1 < name.length) {
            stem = [name substringToIndex:dot.location];
            extension = [name substringFromIndex:dot.location + 1];
        }
    }
    // "photo 2" goes on as "photo 3", not "photo 2 2".
    NSUInteger number = 2;
    NSRange space = [stem rangeOfString:@" " options:NSBackwardsSearch];
    if (space.location != NSNotFound && space.location > 0 && space.location + 1 < stem.length) {
        NSString *tail = [stem substringFromIndex:space.location + 1];
        NSCharacterSet *nonDigits = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
        if (tail.length <= 6 && [tail rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
            stem = [stem substringToIndex:space.location];
            number = (NSUInteger)tail.integerValue + 1;
        }
    }
    for (NSUInteger attempt = 0; attempt < 10000; attempt++, number++) {
        NSString *suffix = [NSString stringWithFormat:@" %lu", (unsigned long)number];
        NSString *tailPart = extension.length ? [suffix stringByAppendingFormat:@".%@", extension] : suffix;
        NSString *base = stem;
        // A name is at most 255 bytes: shorten the stem, never the number or extension.
        while (base.length && [[base stringByAppendingString:tailPart] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 255) {
            NSRange last = [base rangeOfComposedCharacterSequenceAtIndex:base.length - 1];
            base = [base substringToIndex:last.location];
        }
        NSString *candidate = [base stringByAppendingString:tailPart];
        if (!taken || !taken(candidate)) return candidate;
    }
    return [NSString stringWithFormat:@"%@ %@", stem, NSUUID.UUID.UUIDString];
}

/// "a/b" from "/a/b/" and the like; nil when a part is empty, "." or "..".
static NSString *WQMMoveCopyNormalizedRelative(NSString *relative)
{
    if (!relative) return nil;
    NSString *trimmed = [relative stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    if (!trimmed.length) return @"";
    for (NSString *part in [trimmed componentsSeparatedByString:@"/"]) {
        if (!WQMMoveCopyPlainLeaf(part)) return nil;
    }
    return trimmed;
}

WQMMoveCopyDestinationProblem
WQMMoveCopyCheckDestination(NSString *sourceRelative, NSArray<NSString *> *names, NSSet<NSString *> *directories,
                            BOOL sameContainer, NSString *destinationRelative)
{
    NSString *destination = WQMMoveCopyNormalizedRelative(destinationRelative);
    NSString *source = WQMMoveCopyNormalizedRelative(sourceRelative);
    if (!destination || !source) return WQMMoveCopyDestinationProblemInvalid;
    if (!destination.length) return WQMMoveCopyDestinationProblemContainerRoot;
    if ([[destination componentsSeparatedByString:@"/"].firstObject isEqualToString:@"SystemData"]) {
        return WQMMoveCopyDestinationProblemSystemData;
    }
    if (!sameContainer) return WQMMoveCopyDestinationProblemNone;
    if ([destination isEqualToString:source]) return WQMMoveCopyDestinationProblemSameFolder;
    for (NSString *name in names) {
        if (![directories containsObject:name] || !WQMMoveCopyPlainLeaf(name)) continue;
        NSString *folder = source.length ? [source stringByAppendingPathComponent:name] : name;
        if ([destination isEqualToString:folder] || [destination hasPrefix:[folder stringByAppendingString:@"/"]]) {
            return WQMMoveCopyDestinationProblemIntoItself;
        }
    }
    return WQMMoveCopyDestinationProblemNone;
}

BOOL WQMMoveCopyFolderNameValid(NSString *name)
{
    if (!WQMMoveCopyPlainLeaf(name) || [name hasPrefix:@"."]) return NO;
    if (![name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return NO;
    if ([name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    return [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 255;
}

#pragma mark - File system helpers

// Folders in our own sandbox (the Debug UI fixtures, test scratch) need no grant.
static BOOL WQMMoveCopyNeedsGrant(NSString *path)
{
    return WQRelativePathInside(NSTemporaryDirectory(), path) == nil;
}

/// The entries of an open folder: name, whether a folder, whether a special
/// file. Links count as neither. Nil when it cannot be read.
static NSArray<NSDictionary<NSString *, id> *> *WQMMoveCopyList(int directory)
{
    int copy = dup(directory);
    if (copy < 0) return nil;
    DIR *dir = fdopendir(copy);
    if (!dir) { close(copy); return nil; }
    rewinddir(dir);
    NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray new];
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        if (!name.length) continue;
        struct stat st;
        if (fstatat(directory, entry->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) continue;
        BOOL special = S_ISSOCK(st.st_mode) || S_ISFIFO(st.st_mode) || S_ISCHR(st.st_mode) || S_ISBLK(st.st_mode);
        [entries addObject:@{@"name": name, @"directory": @(S_ISDIR(st.st_mode)), @"special": @(special)}];
    }
    closedir(dir);
    return entries;
}

static BOOL WQMMoveCopyEntryAt(int directory, NSString *name, struct stat *st)
{
    return fstatat(directory, name.fileSystemRepresentation, st, AT_SYMLINK_NOFOLLOW) == 0;
}

/// Walks a tree without following links; `visit` gets each entry's path and stat.
static void WQMMoveCopyWalk(NSString *root, void (^visit)(FTSENT *entry))
{
    char *paths[] = {(char *)root.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) return;
    FTSENT *entry;
    while ((entry = fts_read(fts))) {
        if (entry->fts_info == FTS_DP) continue;
        visit(entry);
    }
    fts_close(fts);
}

static unsigned long long WQMMoveCopyTreeBytes(NSString *path)
{
    __block unsigned long long bytes = 0;
    WQMMoveCopyWalk(path, ^(FTSENT *entry) {
        if (entry->fts_statp && S_ISREG(entry->fts_statp->st_mode)) bytes += (unsigned long long)entry->fts_statp->st_size;
    });
    return bytes;
}

static NSUInteger WQMMoveCopySpecialFiles(NSString *path)
{
    __block NSUInteger count = 0;
    WQMMoveCopyWalk(path, ^(FTSENT *entry) {
        mode_t mode = entry->fts_statp ? entry->fts_statp->st_mode : 0;
        if (S_ISSOCK(mode) || S_ISFIFO(mode) || S_ISCHR(mode) || S_ISBLK(mode)) count++;
    });
    return count;
}

/// Gives every regular file of the copy the protection class of its source.
/// The copy methods keep it (V3); this only catches a change in that.
static void WQMMoveCopyMatchProtection(NSString *source, NSString *copy)
{
    NSUInteger prefix = source.length;
    WQMMoveCopyWalk(source, ^(FTSENT *entry) {
        if (!entry->fts_statp || !S_ISREG(entry->fts_statp->st_mode)) return;
        NSString *path = [NSString stringWithUTF8String:entry->fts_path];
        if (path.length < prefix) return;
        NSString *target = [copy stringByAppendingString:[path substringFromIndex:prefix]];
        int from = open(entry->fts_path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (from < 0) return;
        int wanted = fcntl(from, F_GETPROTECTIONCLASS);
        close(from);
        if (wanted <= 0) return;
        int to = open(target.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (to < 0) return;
        if (fcntl(to, F_GETPROTECTIONCLASS) != wanted) (void)fcntl(to, F_SETPROTECTIONCLASS, wanted);
        close(to);
    });
}

/// Flushes every file and folder of a finished copy before it is renamed into place.
static BOOL WQMMoveCopySyncTree(NSString *path)
{
    __block BOOL ok = YES;
    WQMMoveCopyWalk(path, ^(FTSENT *entry) {
        if (!entry->fts_statp) return;
        mode_t mode = entry->fts_statp->st_mode;
        if (!S_ISREG(mode) && !S_ISDIR(mode)) return;
        int fd = open(entry->fts_path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) { ok = NO; return; }
        if (fsync(fd) != 0) ok = NO;
        close(fd);
    });
    return ok;
}

static BOOL WQMMoveCopySameDirectory(NSString *path, int fd)
{
    struct stat byPath, byDescriptor;
    return lstat(path.fileSystemRepresentation, &byPath) == 0 && fstat(fd, &byDescriptor) == 0 &&
        S_ISDIR(byPath.st_mode) && WQSameObject(&byPath, &byDescriptor);
}

static WQMMoveCopyFailure WQMMoveCopyFailureForOutcome(WQMSafeTrashOutcome outcome)
{
    switch (outcome) {
        case WQMSafeTrashOutcomeAppRunning: return WQMMoveCopyFailureAppRunning;
        case WQMSafeTrashOutcomeAppStateUnknown: return WQMMoveCopyFailureAppStateUnknown;
        case WQMSafeTrashOutcomeContainerChanged: return WQMMoveCopyFailureContainerChanged;
        case WQMSafeTrashOutcomeUnsafePath: return WQMMoveCopyFailureUnsafePath;
        case WQMSafeTrashOutcomeItemChanged: return WQMMoveCopyFailureItemChanged;
        case WQMSafeTrashOutcomeCrossDevice: return WQMMoveCopyFailureCrossDevice;
        case WQMSafeTrashOutcomeNameTaken: return WQMMoveCopyFailureNameTaken;
        case WQMSafeTrashOutcomeMoved:
        case WQMSafeTrashOutcomeFailed: return WQMMoveCopyFailureFailed;
    }
    return WQMMoveCopyFailureFailed;
}

#pragma mark - Endpoint

@implementation WQMMoveCopyEndpoint

+ (instancetype)endpointForApp:(WQMAppModel *)app
{
    if (!app.accessAvailable || !app.identityKnown || !app.bundleIdentifier.length || !app.containerPath.length) return nil;
    // The Debug UI fixture has no container-manager identifier to check.
    NSString *identifier = WQMAppContainerIsUIFixture(app) ? nil : app.bundleIdentifier;
    WQMSafeTrashContainer *container = [[WQMSafeTrashContainer alloc] initWithPath:app.containerPath
                                                                            device:app.containerDevice
                                                                             inode:app.containerInode
                                                                        identifier:identifier
                                                          runningBundleIdentifiers:@[app.bundleIdentifier]];
    return [[self alloc] initWithContainer:container bundleIdentifier:app.bundleIdentifier
                               displayName:app.displayName.length ? app.displayName : app.bundleIdentifier];
}

- (instancetype)initWithContainer:(WQMSafeTrashContainer *)container
                 bundleIdentifier:(NSString *)bundleIdentifier
                      displayName:(NSString *)displayName
{
    if ((self = [super init])) {
        _container = container;
        _bundleIdentifier = [bundleIdentifier copy];
        _displayName = [displayName copy];
    }
    return self;
}

- (BOOL)isSameContainerAs:(WQMMoveCopyEndpoint *)other
{
    return other && self.container.device == other.container.device && self.container.inode == other.container.inode;
}

- (NSString *)pathForRelative:(NSString *)relative
{
    return relative.length ? [self.container.path stringByAppendingPathComponent:relative] : self.container.path;
}

@end

#pragma mark - Conflict

@implementation WQMMoveCopyConflict

- (instancetype)initWithSubpath:(NSString *)subpath
              sourceIsDirectory:(BOOL)sourceIsDirectory
         destinationIsDirectory:(BOOL)destinationIsDirectory
         destinationHoldsSource:(BOOL)destinationHoldsSource
{
    if ((self = [super init])) {
        _subpath = [subpath copy];
        _sourceIsDirectory = sourceIsDirectory;
        _destinationIsDirectory = destinationIsDirectory;
        _destinationHoldsSource = destinationHoldsSource;
    }
    return self;
}

- (BOOL)canReplace { return !self.destinationHoldsSource; }
- (BOOL)canMerge { return self.sourceIsDirectory && self.destinationIsDirectory && !self.destinationHoldsSource; }

@end

#pragma mark - Request

@implementation WQMMoveCopyRequest

- (instancetype)initWithMode:(WQMMoveCopyMode)mode
                      source:(WQMMoveCopyEndpoint *)source
                 sourceLevel:(NSString *)sourceLevel
                       items:(NSArray<WQMSafeTrashItem *> *)items
                 destination:(WQMMoveCopyEndpoint *)destination
         destinationRelative:(NSString *)destinationRelative
{
    if ((self = [super init])) {
        _mode = mode;
        _source = source;
        _sourceLevel = [sourceLevel copy];
        _items = [items copy];
        _destination = destination;
        _destinationRelative = [WQMMoveCopyNormalizedRelative(destinationRelative) ?: destinationRelative copy];
        _resolutions = @{};
    }
    return self;
}

- (NSString *)sourceRelative
{
    return WQRelativePathInside(self.source.container.path, self.sourceLevel);
}

- (WQMMoveCopyDestinationProblem)destinationProblem
{
    NSString *sourceRelative = self.sourceRelative;
    if (!sourceRelative) return WQMMoveCopyDestinationProblemInvalid;
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    NSMutableSet<NSString *> *directories = [NSMutableSet new];
    for (WQMSafeTrashItem *item in self.items) {
        [names addObject:item.displayName];
        if (item.directory) [directories addObject:item.displayName];
    }
    return WQMMoveCopyCheckDestination(sourceRelative, names, directories,
                                       [self.source isSameContainerAs:self.destination], self.destinationRelative);
}

- (unsigned long long)totalBytes
{
    unsigned long long total = 0;
    for (WQMSafeTrashItem *item in self.items) total += item.bytes;
    return total;
}

@end

#pragma mark - Result

@implementation WQMMoveCopyResult

- (instancetype)init
{
    if ((self = [super init])) {
        _failures = @[];
        _trashSessionPaths = @[];
    }
    return self;
}

- (NSString *)failureSummaryForMode:(WQMMoveCopyMode)mode
{
    NSUInteger counts[WQMMoveCopyFailureFailed + 1] = {0};
    for (NSNumber *failure in self.failures) {
        NSInteger value = failure.integerValue;
        if (value < 0 || value > WQMMoveCopyFailureFailed) value = WQMMoveCopyFailureFailed;
        counts[value] += 1;
    }
    BOOL move = mode == WQMMoveCopyModeMove;
    NSUInteger *tally = counts;
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    void (^add)(WQMMoveCopyFailure, NSString *, NSString *, NSString *, NSString *) =
        ^(WQMMoveCopyFailure failure, NSString *moveKey, NSString *moveText, NSString *copyKey, NSString *copyText) {
        if (!tally[failure]) return;
        NSString *format = move ? WQML(moveKey, moveText) : WQML(copyKey, copyText);
        [lines addObject:[NSString stringWithFormat:format, (unsigned long)tally[failure]]];
    };
    add(WQMMoveCopyFailureAppRunning,
        @"MOVE_OUTCOME_RUNNING", @"%lu 项未移动：来源或目标 App 正在运行。请先在多任务界面完全关闭它，再重试。",
        @"COPY_OUTCOME_RUNNING", @"%lu 项未复制：来源或目标 App 正在运行。请先在多任务界面完全关闭它，再重试。");
    add(WQMMoveCopyFailureAppStateUnknown,
        @"MOVE_OUTCOME_UNKNOWN", @"%lu 项未移动：无法确认来源或目标 App 是否已关闭。",
        @"COPY_OUTCOME_UNKNOWN", @"%lu 项未复制：无法确认来源或目标 App 是否已关闭。");
    add(WQMMoveCopyFailureContainerChanged,
        @"MOVE_OUTCOME_CONTAINER", @"%lu 项未移动：来源或目标 App 的容器已被替换或无法访问。请返回刷新后重试。",
        @"COPY_OUTCOME_CONTAINER", @"%lu 项未复制：来源或目标 App 的容器已被替换或无法访问。请返回刷新后重试。");
    add(WQMMoveCopyFailureUnsafePath,
        @"MOVE_OUTCOME_PATH", @"%lu 项未移动：路径不在容器内，或途经的文件夹是链接。",
        @"COPY_OUTCOME_PATH", @"%lu 项未复制：路径不在容器内，或途经的文件夹是链接。");
    add(WQMMoveCopyFailureItemChanged,
        @"MOVE_OUTCOME_CHANGED", @"%lu 项未移动：确认之后它已被修改、替换或删除。请刷新后重试。",
        @"COPY_OUTCOME_CHANGED", @"%lu 项未复制：确认之后它已被修改、替换或删除。请刷新后重试。");
    add(WQMMoveCopyFailureCrossDevice,
        @"MOVE_OUTCOME_VOLUME", @"%lu 项未移动：两个 App 的容器不在同一个磁盘卷上，{APP} 不会改用复制再删除。",
        @"COPY_OUTCOME_VOLUME", @"%lu 项未复制：两个 App 的容器不在同一个磁盘卷上。");
    add(WQMMoveCopyFailureNameTaken,
        @"MOVE_OUTCOME_NAME_TAKEN", @"%lu 项未移动：目标处出现了同名项目，没有覆盖它。",
        @"COPY_OUTCOME_NAME_TAKEN", @"%lu 项未复制：目标处出现了同名项目，没有覆盖它。");
    add(WQMMoveCopyFailureReplaceFailed,
        @"MOVE_OUTCOME_REPLACE", @"%lu 项未移动：目标处原来的项目没能移入回收站，所以没有替换。",
        @"COPY_OUTCOME_REPLACE", @"%lu 项未复制：目标处原来的项目没能移入回收站，所以没有替换。");
    add(WQMMoveCopyFailureHoldsSource,
        @"MOVE_OUTCOME_HOLDS_SOURCE", @"%lu 项未移动：目标处的同名项目就是它自己或它所在的文件夹，不能替换或合并。",
        @"COPY_OUTCOME_HOLDS_SOURCE", @"%lu 项未复制：目标处的同名项目就是它自己或它所在的文件夹，不能替换或合并。");
    add(WQMMoveCopyFailureReplaceRollbackFailed,
        @"MOVE_OUTCOME_REPLACE_ROLLBACK", @"%lu 项未完成替换，且旧项目没能自动放回原位。原项目已保存在空间透镜回收站中，请前往还原。",
        @"COPY_OUTCOME_REPLACE_ROLLBACK", @"%lu 项未完成替换，且旧项目没能自动放回原位。原项目已保存在空间透镜回收站中，请前往还原。");
    add(WQMMoveCopyFailureCopyFailed,
        @"MOVE_OUTCOME_COPY", @"%lu 项未移动：读取或写入失败，目标处没有留下改动。",
        @"COPY_OUTCOME_COPY", @"%lu 项未复制：读取来源或写入目标失败，目标处没有留下改动。");
    add(WQMMoveCopyFailureFailed,
        @"MOVE_OUTCOME_FAILED", @"%lu 项移动失败，原位置没有改动。",
        @"COPY_OUTCOME_FAILED", @"%lu 项复制失败，目标处没有留下改动。");
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

@end

#pragma mark - Service

static NSString *gJournalRootForTesting;

/// One run: the request, its borrowed containers and what has happened so far.
@interface WQMMoveCopyRun : NSObject
@property (nonatomic, strong) WQMMoveCopyRequest *request;
@property (nonatomic, strong) WQMMoveCopyResult *result;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *failures;
@property (nonatomic, strong) NSMutableArray<NSString *> *trashSessionPaths;
@property (nonatomic, copy) BOOL (^isCancelled)(void);
@property (nonatomic, copy) void (^progress)(NSUInteger done, NSUInteger total, NSString *name);
@property (nonatomic) NSUInteger topDone;
/// The folders the items are in (WQMMoveCopySourceFolders).
@property (nonatomic, copy) NSSet<NSString *> *sourceFolders;
@end

@implementation WQMMoveCopyRun
@end

@implementation WQMMoveCopyService

#pragma mark Journal of copies in flight

+ (void)setJournalRootForTesting:(NSString *)root
{
    gJournalRootForTesting = [root copy];
}

+ (NSString *)journalRoot
{
    if (gJournalRootForTesting.length) return gJournalRootForTesting;
    return [WQMBackupStorage.supportRoot stringByAppendingPathComponent:@"MoveCopy"];
}

+ (NSArray<NSString *> *)pendingJournalPaths
{
    NSString *root = [self journalRoot];
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:NULL] ?: @[]) {
        if ([name hasSuffix:@".plist"]) [paths addObject:[root stringByAppendingPathComponent:name]];
    }
    return [paths sortedArrayUsingSelector:@selector(compare:)];
}

/// Written before the staging folder exists, removed once it is gone again.
+ (nullable NSString *)recordStage:(NSString *)stage
                          inFolder:(NSString *)folderRelative
                       ofContainer:(WQMSafeTrashContainer *)container
{
    NSString *root = [self journalRoot];
    if (![NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES
                                                  attributes:nil error:NULL]) return nil;
    NSString *path = [root stringByAppendingPathComponent:[stage stringByAppendingPathExtension:@"plist"]];
    NSDictionary *record = @{
        @"ContainerPath": container.path,
        @"ContainerDevice": @((unsigned long long)container.device),
        @"ContainerInode": @((unsigned long long)container.inode),
        @"Identifier": container.identifier ?: @"",
        @"Folder": folderRelative ?: @"",
        @"Stage": stage,
    };
    return [record writeToFile:path atomically:YES] ? path : nil;
}

+ (void)cleanUpInterruptedCopiesRecordedBefore:(NSDate *)cutoff
{
    for (NSString *journal in [self pendingJournalPaths]) {
        NSDate *written = [NSFileManager.defaultManager attributesOfItemAtPath:journal error:NULL].fileModificationDate;
        if (!written || [written compare:cutoff] != NSOrderedAscending) continue;
        NSDictionary *record = [NSDictionary dictionaryWithContentsOfFile:journal];
        NSString *containerPath = record[@"ContainerPath"], *folder = record[@"Folder"], *stage = record[@"Stage"];
        NSString *identifier = record[@"Identifier"];
        if (![containerPath isKindOfClass:NSString.class] || ![folder isKindOfClass:NSString.class] ||
            ![stage isKindOfClass:NSString.class] || ![stage hasPrefix:kWQMMoveCopyStagePrefix] ||
            !WQMMoveCopyPlainLeaf(stage) || !WQMMoveCopyNormalizedRelative(folder)) {
            [NSFileManager.defaultManager removeItemAtPath:journal error:NULL];
            continue;
        }
        if (WQMMoveCopyNeedsGrant(containerPath)) wq_grant(containerPath);
        int root = WQOpenDirectoryNoLinks(containerPath);
        if (root < 0) {
            // Not allowed in right now: try again next launch. Gone: so is the stage.
            if (errno != EPERM && errno != EACCES) [NSFileManager.defaultManager removeItemAtPath:journal error:NULL];
            continue;
        }
        struct stat st;
        BOOL same = fstat(root, &st) == 0 && st.st_dev == (dev_t)[record[@"ContainerDevice"] unsignedLongLongValue] &&
            st.st_ino == (ino_t)[record[@"ContainerInode"] unsignedLongLongValue];
        if (same && [identifier isKindOfClass:NSString.class] && identifier.length) {
            same = [wq_container_label(containerPath) isEqualToString:identifier];
        }
        if (!same) {
            // Another container now has that path; the one written to is gone with its stage.
            close(root);
            [NSFileManager.defaultManager removeItemAtPath:journal error:NULL];
            continue;
        }
        int parent = WQOpenDirectoryBelow(root, WQMMoveCopyNormalizedRelative(folder));
        close(root);
        BOOL cleaned = YES;
        if (parent >= 0) {
            struct stat stageStat;
            if (WQMMoveCopyEntryAt(parent, stage, &stageStat)) {
                NSString *stagePath = [[containerPath stringByAppendingPathComponent:folder] stringByAppendingPathComponent:stage];
                cleaned = S_ISDIR(stageStat.st_mode) && WQMMoveCopySameDirectory(stagePath.stringByDeletingLastPathComponent, parent) &&
                    [NSFileManager.defaultManager removeItemAtPath:stagePath error:NULL];
                if (cleaned) WQSyncDirectory(parent);
            }
            close(parent);
        }
        if (cleaned) [NSFileManager.defaultManager removeItemAtPath:journal error:NULL];
    }
}

#pragma mark Containers

+ (BOOL)borrow:(WQMSafeTrashContainer *)container
{
    return !WQMMoveCopyNeedsGrant(container.path) || wq_grant_acquire(container.path);
}

+ (void)giveBack:(WQMSafeTrashContainer *)container
{
    if (WQMMoveCopyNeedsGrant(container.path)) wq_grant_release(container.path);
}

/// `relative` below the verified container, open; -1 otherwise.
+ (int)openFolder:(NSString *)relative inContainer:(WQMSafeTrashContainer *)container
{
    WQMSafeTrashOutcome ignored = WQMSafeTrashOutcomeMoved;
    int root = [WQMSafeTrashMover openVerifiedContainer:container outcome:&ignored];
    if (root < 0) return -1;
    NSString *normalized = WQMMoveCopyNormalizedRelative(relative);
    int folder = normalized ? WQOpenDirectoryBelow(root, normalized) : -1;
    int openError = normalized ? errno : EINVAL;
    close(root);
    errno = openError;   // for callers that tell a vanished folder from a path problem
    return folder;
}

/// Whether the destination is still the container chosen and its app may be written to.
+ (BOOL)destinationReady:(WQMMoveCopyRun *)run failure:(WQMMoveCopyFailure *)failure
{
    WQMMoveCopyRequest *request = run.request;
    switch ([WQMSafeTrashMover containerAppsState:request.destination.container
                              appsConfirmedClosed:request.destinationAppConfirmedClosed]) {
        case WQMSafeTrashAppsRunning: *failure = WQMMoveCopyFailureAppRunning; return NO;
        case WQMSafeTrashAppsUnknown: *failure = WQMMoveCopyFailureAppStateUnknown; return NO;
        case WQMSafeTrashAppsClosed: break;
    }
    WQMSafeTrashOutcome outcome = WQMSafeTrashOutcomeMoved;
    int root = [WQMSafeTrashMover openVerifiedContainer:request.destination.container outcome:&outcome];
    if (root < 0) { *failure = WQMMoveCopyFailureContainerChanged; return NO; }
    close(root);
    return YES;
}

#pragma mark Conflicts

static NSString *WQMMoveCopyIdentity(const struct stat *st)
{
    return [NSString stringWithFormat:@"%lld:%llu", (long long)st->st_dev, (unsigned long long)st->st_ino];
}

/// Whether the destination's item `st` is one of the items or a folder they are in. By
/// identity, not by name: case and Unicode forms can differ between two spellings.
static BOOL WQMMoveCopyHoldsSource(NSSet<NSString *> *sourceFolders, NSArray<WQMSafeTrashItem *> *items,
                                   const struct stat *st)
{
    if ([sourceFolders containsObject:WQMMoveCopyIdentity(st)]) return YES;
    for (WQMSafeTrashItem *item in items) if ([item matchesStat:st]) return YES;
    return NO;
}

/// Every folder from the container's top folder down to the one the items are in, as
/// identities; nil when one of them cannot be opened, with `failure` saying why: gone
/// (changed since confirmed) or a path problem (a link on the way, say).
+ (nullable NSSet<NSString *> *)sourceFoldersForRequest:(WQMMoveCopyRequest *)request
                                                failure:(WQMMoveCopyFailure *)failure
{
    if (failure) *failure = WQMMoveCopyFailureUnsafePath;
    NSString *relative = request.sourceRelative;
    if (!relative) return nil;
    NSMutableSet<NSString *> *folders = [NSMutableSet new];
    NSString *prefix = @"";
    for (NSString *part in [relative componentsSeparatedByString:@"/"]) {
        if (!part.length) continue;
        prefix = prefix.length ? [prefix stringByAppendingPathComponent:part] : part;
        int folder = [self openFolder:prefix inContainer:request.source.container];
        if (folder < 0) {
            if (failure && errno == ENOENT) *failure = WQMMoveCopyFailureItemChanged;
            return nil;
        }
        struct stat st;
        BOOL known = fstat(folder, &st) == 0;
        close(folder);
        if (!known) return nil;
        [folders addObject:WQMMoveCopyIdentity(&st)];
    }
    return folders;
}

+ (NSArray<WQMMoveCopyConflict *> *)conflictsForRequest:(WQMMoveCopyRequest *)request atSubpath:(NSString *)subpath
{
    NSString *normalized = WQMMoveCopyNormalizedRelative(subpath);
    NSString *sourceRelative = request.sourceRelative;
    if (!normalized || !sourceRelative) return nil;
    NSString *destinationFolder = normalized.length
        ? (request.destinationRelative.length ? [request.destinationRelative stringByAppendingPathComponent:normalized] : normalized)
        : request.destinationRelative;
    NSSet<NSString *> *sourceFolders = [self sourceFoldersForRequest:request failure:NULL];
    if (!sourceFolders) return nil;
    int destination = [self openFolder:destinationFolder inContainer:request.destination.container];
    if (destination < 0) return nil;

    NSMutableArray<NSDictionary<NSString *, id> *> *sources = [NSMutableArray new];
    if (!normalized.length) {
        for (WQMSafeTrashItem *item in request.items) {
            if (!item.captured) continue;
            [sources addObject:@{@"name": item.displayName, @"directory": @(item.directory), @"special": @NO}];
        }
    } else {
        NSString *sourceFolder = sourceRelative.length ? [sourceRelative stringByAppendingPathComponent:normalized] : normalized;
        int source = [self openFolder:sourceFolder inContainer:request.source.container];
        NSArray *listed = source >= 0 ? WQMMoveCopyList(source) : nil;
        if (source >= 0) close(source);
        if (!listed) { close(destination); return nil; }
        [sources addObjectsFromArray:listed];
    }

    NSMutableArray<WQMMoveCopyConflict *> *conflicts = [NSMutableArray new];
    for (NSDictionary<NSString *, id> *entry in sources) {
        // A copy leaves special files out, so they never clash.
        if (request.mode == WQMMoveCopyModeCopy && [entry[@"special"] boolValue]) continue;
        NSString *name = entry[@"name"];
        struct stat st;
        if (!WQMMoveCopyEntryAt(destination, name, &st)) continue;
        [conflicts addObject:[[WQMMoveCopyConflict alloc]
            initWithSubpath:normalized.length ? [normalized stringByAppendingPathComponent:name] : name
          sourceIsDirectory:[entry[@"directory"] boolValue]
     destinationIsDirectory:S_ISDIR(st.st_mode)
     destinationHoldsSource:WQMMoveCopyHoldsSource(sourceFolders, request.items, &st)]];
    }
    close(destination);
    return conflicts;
}

#pragma mark Space

+ (NSNumber *)availableBytesForRequest:(WQMMoveCopyRequest *)request
{
    struct statfs fs;
    if (statfs(request.destination.container.path.fileSystemRepresentation, &fs) != 0) return nil;
    return @((unsigned long long)fs.f_bavail * (unsigned long long)fs.f_bsize);
}

+ (BOOL)copyFits:(WQMMoveCopyRequest *)request
{
    NSNumber *available = [self availableBytesForRequest:request];
    if (!available) return NO;
    return request.totalBytes + kWQMMoveCopySpaceMargin <= available.unsignedLongLongValue;
}

#pragma mark Running

+ (WQMMoveCopyResult *)runRequest:(WQMMoveCopyRequest *)request
                         progress:(void (^)(NSUInteger, NSUInteger, NSString *))progress
                      isCancelled:(BOOL (^)(void))isCancelled
{
    WQMMoveCopyRun *run = [WQMMoveCopyRun new];
    run.request = request;
    run.result = [WQMMoveCopyResult new];
    run.failures = [NSMutableArray new];
    run.trashSessionPaths = [NSMutableArray new];
    run.progress = progress;
    run.isCancelled = isCancelled;

    void (^failAll)(WQMMoveCopyFailure) = ^(WQMMoveCopyFailure failure) {
        for (NSUInteger i = 0; i < request.items.count; i++) [run.failures addObject:@(failure)];
        run.result.failures = run.failures;
    };
    if (request.destinationProblem != WQMMoveCopyDestinationProblemNone) {
        failAll(WQMMoveCopyFailureUnsafePath);
        return run.result;
    }
    if (request.mode == WQMMoveCopyModeCopy && ![self copyFits:request]) {
        run.result.insufficientSpace = YES;
        return run.result;
    }
    // Held for the whole run, so no other work can drop either grant midway.
    if (![self borrow:request.source.container]) {
        failAll(WQMMoveCopyFailureContainerChanged);
        return run.result;
    }
    if (![self borrow:request.destination.container]) {
        [self giveBack:request.source.container];
        failAll(WQMMoveCopyFailureContainerChanged);
        return run.result;
    }
    // Known before anything goes into the bin: a clash that is the source or holds it is
    // never replaced or merged (WQMMoveCopyFailureHoldsSource).
    WQMMoveCopyFailure sourceFailure = WQMMoveCopyFailureUnsafePath;
    run.sourceFolders = [self sourceFoldersForRequest:request failure:&sourceFailure];
    int destination = run.sourceFolders
        ? [self openFolder:request.destinationRelative inContainer:request.destination.container] : -1;
    if (!run.sourceFolders) {
        failAll(sourceFailure);
    } else if (destination < 0) {
        failAll(WQMMoveCopyFailureContainerChanged);
    } else {
        [self processItems:request.items
                   subpath:@""
          destinationFolder:destination
       destinationRelative:request.destinationRelative
                       run:run];
        WQSyncDirectory(destination);
        close(destination);
    }
    [self giveBack:request.destination.container];
    [self giveBack:request.source.container];
    run.result.failures = run.failures;
    run.result.trashSessionPaths = run.trashSessionPaths;
    run.result.trashSessionPath = run.trashSessionPaths.lastObject;
    return run.result;
}

/// One folder level: the items in it go into `destination`.
+ (void)processItems:(NSArray<WQMSafeTrashItem *> *)items
              subpath:(NSString *)subpath
    destinationFolder:(int)destination
  destinationRelative:(NSString *)destinationRelative
                  run:(WQMMoveCopyRun *)run
{
    WQMMoveCopyRequest *request = run.request;
    BOOL top = subpath.length == 0;
    NSString *destinationPath = [request.destination pathForRelative:destinationRelative];
    NSString *levelSession = nil;
    NSMutableArray<NSDictionary *> *levelPlanned = [NSMutableArray new];

    for (WQMSafeTrashItem *item in items) {
        if (run.isCancelled && run.isCancelled()) { run.result.cancelled = YES; return; }
        NSString *name = item.displayName;
        NSString *key = top ? name : [subpath stringByAppendingPathComponent:name];
        if (run.progress) run.progress(run.topDone, request.items.count, key);

        NSNumber *answer = request.resolutions[key];
        // An explicit "Skip" always wins, even if the clashing item disappeared meanwhile.
        if (answer && answer.integerValue == WQMMoveCopyResolutionSkip) {
            run.result.skipped += 1;
            if (top) run.topDone += 1;
            continue;
        }
        if (!item.captured) {
            [run.failures addObject:@(WQMMoveCopyFailureItemChanged)];
            if (top) run.topDone += 1;
            continue;
        }

        struct stat existing;
        BOOL clash = WQMMoveCopyEntryAt(destination, name, &existing);
        if (!clash) {
            [self transferItem:item name:name into:destination destinationPath:destinationPath
                destinationRelative:destinationRelative keepBoth:NO run:run];
        } else if (!answer) {
            [run.failures addObject:@(WQMMoveCopyFailureNameTaken)];
        } else if ((answer.integerValue == WQMMoveCopyResolutionReplace || answer.integerValue == WQMMoveCopyResolutionMerge) &&
                   WQMMoveCopyHoldsSource(run.sourceFolders, request.items, &existing)) {
            // Checked here as well as on the conflict page: never on the user's answer alone.
            [run.failures addObject:@(WQMMoveCopyFailureHoldsSource)];
        } else {
            switch ((WQMMoveCopyResolution)answer.integerValue) {
                case WQMMoveCopyResolutionSkip:
                    run.result.skipped += 1;
                    break;
                case WQMMoveCopyResolutionKeepBoth:
                    [self transferItem:item name:name into:destination destinationPath:destinationPath
                   destinationRelative:destinationRelative keepBoth:YES run:run];
                    break;
                case WQMMoveCopyResolutionMerge:
                    if (item.directory && S_ISDIR(existing.st_mode)) {
                        [self mergeItem:item key:key into:destination destinationRelative:destinationRelative run:run];
                        if (run.result.cancelled) return;
                    } else {
                        [run.failures addObject:@(WQMMoveCopyFailureNameTaken)];
                    }
                    break;
                case WQMMoveCopyResolutionReplace: {
                    WQMMoveCopyFailure readyFailure = WQMMoveCopyFailureFailed;
                    if (![self destinationReady:run failure:&readyFailure]) {
                        [run.failures addObject:@(readyFailure)];
                        break;
                    }
                    WQMTrashItem *binned = [self binItemNamed:name inFolder:destinationPath
                                                      session:&levelSession planned:levelPlanned run:run];
                    if (!binned) {
                        [run.failures addObject:@(WQMMoveCopyFailureReplaceFailed)];
                        break;
                    }
                    if ([self transferItem:item name:name into:destination destinationPath:destinationPath
                       destinationRelative:destinationRelative keepBoth:NO run:run]) {
                        run.result.replaced += 1;
                        if (levelSession.length && ![run.trashSessionPaths containsObject:levelSession]) {
                            [run.trashSessionPaths addObject:levelSession];
                        }
                    } else if ([WQMTrashStore restoreItem:binned error:NULL]) {
                        // Old destination is back in place; discard tracking if the session directory went away.
                        if (levelSession.length && ![NSFileManager.defaultManager fileExistsAtPath:levelSession]) {
                            [run.trashSessionPaths removeObject:levelSession];
                            levelSession = nil;
                            [levelPlanned removeAllObjects];
                        }
                    } else {
                        run.result.replaced += 1;
                        if (levelSession.length && ![run.trashSessionPaths containsObject:levelSession]) {
                            [run.trashSessionPaths addObject:levelSession];
                        }
                        [run.failures addObject:@(WQMMoveCopyFailureReplaceRollbackFailed)];
                    }
                    break;
                }
            }
        }
        if (top) run.topDone += 1;
    }
}

/// Moves one destination item `name` in `folder` into this level's bin session (creating the
/// session lazily on first use). Returns a restorable WQMTrashItem when moved, or nil.
+ (nullable WQMTrashItem *)binItemNamed:(NSString *)name
                               inFolder:(NSString *)folder
                                session:(NSString * _Nullable * _Nonnull)sessionInOut
                                planned:(NSMutableArray<NSDictionary *> *)planned
                                    run:(WQMMoveCopyRun *)run
{
    WQMSafeTrashContainer *container = run.request.destination.container;
    NSArray<WQMSafeTrashItem *> *items = [WQMSafeTrashMover captureItemsNamed:@[name] inLevel:folder container:container];
    WQMSafeTrashItem *oldItem = items.firstObject;
    if (!oldItem || !oldItem.captured) return nil;
    oldItem.bytes = WQMMoveCopyTreeBytes(oldItem.originalPath);
    NSDictionary *entry = [oldItem manifestEntryForContainer:container];

    NSString *session = *sessionInOut;
    BOOL createdHere = NO;
    if (!session.length) {
        session = [WQMTrashStore prepareSessionForLevel:folder source:folder items:@[entry]];
        if (!session.length) return nil;
        *sessionInOut = session;
        [planned removeAllObjects];
        [planned addObject:entry];
        createdHere = YES;
    } else {
        NSMutableArray<NSDictionary *> *updated = [planned mutableCopy];
        [updated addObject:entry];
        if (![WQMTrashStore recordSession:session source:folder items:updated]) return nil;
        [planned addObject:entry];
    }

    NSArray<NSNumber *> *outcomes = [WQMSafeTrashMover moveItems:@[oldItem] fromContainer:container intoSession:session
                                              appsConfirmedClosed:run.request.destinationAppConfirmedClosed];
    if (outcomes.firstObject.integerValue != WQMSafeTrashOutcomeMoved) {
        if (createdHere) {
            [WQMTrashStore discardEmptySessionAtPath:session];
            *sessionInOut = nil;
            [planned removeAllObjects];
        } else {
            [planned removeLastObject];
            [WQMTrashStore recordSession:session source:folder items:planned];
        }
        return nil;
    }

    WQMTrashItem *restorable = [WQMTrashItem new];
    restorable.name = oldItem.displayName;
    restorable.path = [session stringByAppendingPathComponent:oldItem.storedName];
    restorable.originalPath = oldItem.originalPath;
    restorable.bytes = oldItem.bytes;
    restorable.directory = oldItem.directory;
    restorable.bundleIdentifier = container.identifier;
    restorable.containerPath = container.path;
    restorable.containerDevice = container.device;
    restorable.containerInode = container.inode;
    return restorable;
}

+ (BOOL)transferItem:(WQMSafeTrashItem *)item
                name:(NSString *)name
                into:(int)destination
     destinationPath:(NSString *)destinationPath
 destinationRelative:(NSString *)destinationRelative
            keepBoth:(BOOL)keepBoth
                 run:(WQMMoveCopyRun *)run
{
    WQMMoveCopyFailure failure = WQMMoveCopyFailureFailed;
    if (![self destinationReady:run failure:&failure]) { [run.failures addObject:@(failure)]; return NO; }
    unsigned long long bytes = item.bytes ?: WQMMoveCopyTreeBytes(item.originalPath);
    // "Keep both" looks for a free name now, and again if one is taken meanwhile.
    for (int attempt = 0; attempt < 5; attempt++) {
        NSString *finalName = keepBoth ? WQMMoveCopyKeepBothName(name, item.directory, ^BOOL(NSString *candidate) {
            struct stat st;
            return WQMMoveCopyEntryAt(destination, candidate, &st);
        }) : name;
        WQMMoveCopyFailure outcome;
        if (run.request.mode == WQMMoveCopyModeMove) {
            WQMSafeTrashOutcome moved = [WQMSafeTrashMover renameItem:item fromContainer:run.request.source.container
                                                       intoDirectory:destination name:finalName
                                                 appsConfirmedClosed:run.request.sourceAppConfirmedClosed];
            if (moved == WQMSafeTrashOutcomeMoved) {
                run.result.transferred += 1;
                run.result.bytes += bytes;
                return YES;
            }
            outcome = WQMMoveCopyFailureForOutcome(moved);
        } else {
            outcome = [self copyItem:item name:finalName into:destination destinationPath:destinationPath
                 destinationRelative:destinationRelative run:run];
            if (outcome == (WQMMoveCopyFailure)-1) {
                run.result.transferred += 1;
                run.result.bytes += bytes;
                return YES;
            }
        }
        if (!(keepBoth && outcome == WQMMoveCopyFailureNameTaken)) {
            [run.failures addObject:@(outcome)];
            return NO;
        }
    }
    [run.failures addObject:@(WQMMoveCopyFailureNameTaken)];
    return NO;
}

/// -1 when the copy is in place, a failure otherwise.
+ (WQMMoveCopyFailure)copyItem:(WQMSafeTrashItem *)item
                          name:(NSString *)name
                          into:(int)destination
               destinationPath:(NSString *)destinationPath
           destinationRelative:(NSString *)destinationRelative
                           run:(WQMMoveCopyRun *)run
{
    WQMSafeTrashOutcome checked = WQMSafeTrashOutcomeMoved;
    int parent = [WQMSafeTrashMover openParentOfItem:item fromContainer:run.request.source.container
                                appsConfirmedClosed:run.request.sourceAppConfirmedClosed outcome:&checked];
    if (parent < 0) return WQMMoveCopyFailureForOutcome(checked);

    NSString *stage = [kWQMMoveCopyStagePrefix stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *journal = [self recordStage:stage inFolder:destinationRelative ofContainer:run.request.destination.container];
    if (!journal) { close(parent); return WQMMoveCopyFailureCopyFailed; }
    if (mkdirat(destination, stage.fileSystemRepresentation, 0700) != 0) {
        close(parent);
        [NSFileManager.defaultManager removeItemAtPath:journal error:NULL];
        return WQMMoveCopyFailureCopyFailed;
    }
    int stageFD = openat(destination, stage.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    NSString *stagePath = [destinationPath stringByAppendingPathComponent:stage];
    NSString *copyPath = [stagePath stringByAppendingPathComponent:@"New"];
    NSString *source = item.originalPath;

    WQMMoveCopyFailure failure = (WQMMoveCopyFailure)-1;
    NSUInteger special = WQMMoveCopySpecialFiles(source);
    BOOL ok = stageFD >= 0 && WQMMoveCopySameDirectory(source.stringByDeletingLastPathComponent, parent) &&
        WQMMoveCopySameDirectory(destinationPath, destination) &&
        [WQMCopyingFileManager() copyItemAtPath:source toPath:copyPath error:NULL];
    // The source must still be where it was checked: a swap while copying makes the copy suspect.
    if (ok) ok = WQMMoveCopySameDirectory(source.stringByDeletingLastPathComponent, parent);
    if (ok) {
        WQMMoveCopyMatchProtection(source, copyPath);
        ok = WQMMoveCopySyncTree(copyPath) && fsync(stageFD) == 0;
    }
    if (!ok) failure = WQMMoveCopyFailureCopyFailed;
    if (ok) {
        // Exactly the name asked for, never over something already there.
        if (renameatx_np(stageFD, "New", destination, WQMExactPath(name), RENAME_EXCL) != 0) {
            failure = errno == EEXIST ? WQMMoveCopyFailureNameTaken : WQMMoveCopyFailureCopyFailed;
        } else {
            run.result.specialFilesLeftOut += special;
            WQSyncDirectory(destination);
        }
    }
    close(parent);
    // Whatever is left in the stage is an unfinished copy; the stage goes too.
    BOOL cleaned = YES;
    if (stageFD >= 0) {
        struct stat st;
        if (fstatat(stageFD, "New", &st, AT_SYMLINK_NOFOLLOW) == 0) {
            cleaned = [NSFileManager.defaultManager removeItemAtPath:copyPath error:NULL];
        }
        close(stageFD);
    }
    if (cleaned) cleaned = unlinkat(destination, stage.fileSystemRepresentation, AT_REMOVEDIR) == 0;
    if (cleaned) {
        WQSyncDirectory(destination);
        [NSFileManager.defaultManager removeItemAtPath:journal error:NULL];
    }
    return failure;
}

/// Folder onto folder: what is inside goes into the existing folder, one by one.
+ (void)mergeItem:(WQMSafeTrashItem *)item
              key:(NSString *)key
             into:(int)destination
destinationRelative:(NSString *)destinationRelative
              run:(WQMMoveCopyRun *)run
{
    WQMMoveCopyFailure failure = WQMMoveCopyFailureFailed;
    if (![self destinationReady:run failure:&failure]) { [run.failures addObject:@(failure)]; return; }
    WQMSafeTrashOutcome checked = WQMSafeTrashOutcomeMoved;
    int parent = [WQMSafeTrashMover openParentOfItem:item fromContainer:run.request.source.container
                                appsConfirmedClosed:run.request.sourceAppConfirmedClosed outcome:&checked];
    if (parent < 0) { [run.failures addObject:@(WQMMoveCopyFailureForOutcome(checked))]; return; }
    int sourceFolder = WQOpenDirectoryBelow(parent, item.displayName);
    int target = WQOpenDirectoryBelow(destination, item.displayName);
    NSArray<NSDictionary<NSString *, id> *> *entries = sourceFolder >= 0 ? WQMMoveCopyList(sourceFolder) : nil;
    if (sourceFolder >= 0) close(sourceFolder);
    if (target < 0 || !entries) {
        if (target >= 0) close(target);
        close(parent);
        [run.failures addObject:@(WQMMoveCopyFailureUnsafePath)];
        return;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSDictionary<NSString *, id> *entry in entries) {
        // A copy leaves special files out; they stay where they are.
        if (run.request.mode == WQMMoveCopyModeCopy && [entry[@"special"] boolValue]) {
            run.result.specialFilesLeftOut += 1;
            continue;
        }
        [names addObject:entry[@"name"]];
    }
    [names sortUsingSelector:@selector(compare:)];
    NSArray<WQMSafeTrashItem *> *children = [WQMSafeTrashMover captureItemsNamed:names inLevel:item.originalPath
                                                                       container:run.request.source.container];
    NSString *childRelative = destinationRelative.length
        ? [destinationRelative stringByAppendingPathComponent:item.displayName] : item.displayName;
    [self processItems:children subpath:key destinationFolder:target destinationRelative:childRelative run:run];
    WQSyncDirectory(target);
    close(target);
    // A moved folder that is empty now goes; one that kept something stays.
    if (run.request.mode == WQMMoveCopyModeMove) {
        if (unlinkat(parent, item.displayName.fileSystemRepresentation, AT_REMOVEDIR) == 0) {
            WQSyncDirectory(parent);
        } else {
            run.result.foldersLeftInPlace += 1;
        }
    }
    close(parent);
}

#pragma mark Picking a destination

+ (NSArray<NSString *> *)foldersInEndpoint:(WQMMoveCopyEndpoint *)endpoint relative:(NSString *)relative
{
    NSString *normalized = WQMMoveCopyNormalizedRelative(relative);
    if (!normalized) return nil;
    int folder = [self openFolder:normalized inContainer:endpoint.container];
    if (folder < 0) return nil;
    NSArray<NSDictionary<NSString *, id> *> *entries = WQMMoveCopyList(folder);
    close(folder);
    if (!entries) return nil;
    NSMutableArray<NSString *> *folders = [NSMutableArray new];
    for (NSDictionary<NSString *, id> *entry in entries) {
        NSString *name = entry[@"name"];
        if (![entry[@"directory"] boolValue] || [name hasPrefix:kWQMMoveCopyStagePrefix]) continue;
        // At the top only the folders an app keeps its data in.
        if (!normalized.length && ![@[@"Documents", @"Library", @"tmp"] containsObject:name]) continue;
        [folders addObject:name];
    }
    [folders sortUsingSelector:@selector(localizedStandardCompare:)];
    return folders;
}

+ (BOOL)createFolderNamed:(NSString *)name
               inEndpoint:(WQMMoveCopyEndpoint *)endpoint
                 relative:(NSString *)relative
                    error:(NSString **)error
{
    NSString *normalized = WQMMoveCopyNormalizedRelative(relative);
    if (!WQMMoveCopyFolderNameValid(name)) {
        if (error) *error = WQML(@"MOVE_FOLDER_NAME_INVALID", @"文件夹名称不能为空，不能以「.」开头，也不能含有「/」。");
        return NO;
    }
    if (!normalized.length || [[normalized componentsSeparatedByString:@"/"].firstObject isEqualToString:@"SystemData"]) {
        if (error) *error = WQML(@"MOVE_FOLDER_NOT_HERE", @"这里不能新建文件夹。");
        return NO;
    }
    // An empty folder harms nothing, but not while the app is seen running.
    if ([WQMSafeTrashMover containerAppsState:endpoint.container] == WQMSafeTrashAppsRunning) {
        if (error) *error = [NSString stringWithFormat:WQML(@"MOVE_FOLDER_APP_RUNNING", @"%@ 正在运行。请先在多任务界面完全关闭它。"),
                             endpoint.displayName];
        return NO;
    }
    int folder = [self openFolder:normalized inContainer:endpoint.container];
    if (folder < 0) {
        if (error) *error = WQML(@"MOVE_FOLDER_UNAVAILABLE", @"无法打开这个文件夹。请返回刷新后重试。");
        return NO;
    }
    BOOL made = mkdirat(folder, WQMExactPath(name), 0755) == 0;
    int err = errno;
    if (made) WQSyncDirectory(folder);
    close(folder);
    if (!made && error) {
        *error = err == EEXIST ? WQML(@"MOVE_FOLDER_EXISTS", @"这里已经有同名的项目。")
                               : [NSString stringWithFormat:WQML(@"MOVE_FOLDER_FAILED", @"无法新建文件夹（%s）。"), strerror(err)];
    }
    return made;
}

@end
