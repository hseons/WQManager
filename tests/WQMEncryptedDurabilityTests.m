// Encrypted backups when things go wrong, and what they keep (docs/BACKUP_ENCRYPTION_PLAN.md
// §12.5 item 7, S4b-4).
//
// 1. Killed while writing: a child process (this same binary, --write-child) writes a
//    container and is killed with SIGKILL at a random moment, again and again. After each
//    kill the library holds either a whole container that opens and verifies, or nothing:
//    never a part of one. Leftovers stay in the staging area, which launch housekeeping clears.
// 2. Fidelity: the same tree goes through an encrypted round trip and through a clone (what
//    unencrypted backups do); each kind of metadata is compared and printed as a table.
#import <Foundation/Foundation.h>
#import "WQMEncryptedBackup.h"
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <unistd.h>

extern char **environ;

static NSUInteger gFailures = 0;
static void Check(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static NSData *Key(void)
{
    uint8_t bytes[32];
    for (int index = 0; index < 32; index++) bytes[index] = (uint8_t)(index * 7 + 3);
    return [NSData dataWithBytes:bytes length:32];
}

static NSData *Pattern(NSUInteger length, uint8_t seed)
{
    NSMutableData *data = [NSMutableData dataWithLength:length];
    for (NSUInteger index = 0; index < length; index++) ((uint8_t *)data.mutableBytes)[index] = (uint8_t)(index * 31 + seed);
    return data;
}

static void Put(NSString *path, NSData *data)
{
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path atomically:NO];
}

static NSString *Write(NSString *source, NSString *library, NSString *staging)
{
    NSDictionary *summary = @{@"BundleID": @"com.example.app", @"Parts": @[@"Documents", @"Library"]};
    return [WQMEncryptedBackup writeFromDirectory:source parts:@[@"Documents", @"Library"] summary:summary
                                        deviceKey:Key() keyVersion:1 library:library staging:staging
                                            stats:nil progress:nil error:NULL];
}

/// What the library's _encrypted folder holds: names not starting with a dot.
static NSArray<NSString *> *Published(NSString *library)
{
    NSString *folder = [library stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
    NSMutableArray *names = [NSMutableArray new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
        if (![name hasPrefix:@"."]) [names addObject:[folder stringByAppendingPathComponent:name]];
    }
    return names;
}

static pid_t Spawn(NSString *mode, NSArray<NSString *> *arguments)
{
    char path[PATH_MAX];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) != 0) return -1;
    NSMutableArray<NSString *> *all = [NSMutableArray arrayWithObjects:@(path), mode, nil];
    [all addObjectsFromArray:arguments];
    char **argv = calloc(all.count + 1, sizeof(char *));
    for (NSUInteger index = 0; index < all.count; index++) argv[index] = strdup(all[index].fileSystemRepresentation);
    pid_t pid = -1;
    if (posix_spawn(&pid, path, NULL, NULL, argv, environ) != 0) pid = -1;
    for (NSUInteger index = 0; index < all.count; index++) free(argv[index]);
    free(argv);
    return pid;
}

#pragma mark Fidelity

typedef NS_ENUM(NSInteger, Kept) { KeptYes, KeptNo, KeptNotApplicable };

static NSString *KeptText(Kept kept)
{
    return kept == KeptYes ? @"kept" : kept == KeptNo ? @"LOST" : @"n/a";
}

static Kept CompareTree(NSString *source, NSString *copy, NSString *aspect)
{
    NSString *notes = @"Documents/notes.txt", *alias = @"Documents/notes-hardlink.txt";
    struct stat a = {0}, b = {0};
    if ([aspect isEqual:@"content"]) {
        NSArray *paths = @[notes, @"Documents/big.bin", @"Library/Preferences/settings.plist", @"Documents/empty.txt"];
        for (NSString *relative in paths) {
            NSData *one = [NSData dataWithContentsOfFile:[source stringByAppendingPathComponent:relative]];
            NSData *two = [NSData dataWithContentsOfFile:[copy stringByAppendingPathComponent:relative]];
            if (!two || ![one isEqualToData:two]) return KeptNo;
        }
        return KeptYes;
    }
    lstat([source stringByAppendingPathComponent:notes].fileSystemRepresentation, &a);
    if (lstat([copy stringByAppendingPathComponent:notes].fileSystemRepresentation, &b) != 0) return KeptNo;
    if ([aspect isEqual:@"permissions"]) return (a.st_mode & 07777) == (b.st_mode & 07777) ? KeptYes : KeptNo;
    if ([aspect isEqual:@"modification time"]) {
        return a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec ? KeptYes : KeptNo;
    }
    if ([aspect isEqual:@"creation time"]) return a.st_birthtimespec.tv_sec == b.st_birthtimespec.tv_sec ? KeptYes : KeptNo;
    if ([aspect isEqual:@"file flags (hidden)"]) return (b.st_flags & UF_HIDDEN) ? KeptYes : KeptNo;
    if ([aspect isEqual:@"extended attributes"]) {
        char value[16] = {0};
        ssize_t length = getxattr([copy stringByAppendingPathComponent:notes].fileSystemRepresentation, "com.example.tag", value, sizeof(value), 0, 0);
        return length == 4 && memcmp(value, "kept", 4) == 0 ? KeptYes : KeptNo;
    }
    if ([aspect isEqual:@"hard links"]) {
        struct stat c = {0};
        if (lstat([copy stringByAppendingPathComponent:alias].fileSystemRepresentation, &c) != 0) return KeptNo;
        return c.st_ino == b.st_ino ? KeptYes : KeptNo;   // still one file with two names
    }
    if ([aspect isEqual:@"symbolic links"]) {
        NSString *target = [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:
                            [copy stringByAppendingPathComponent:@"Documents/link"] error:NULL];
        return [target isEqual:@"notes.txt"] ? KeptYes : KeptNo;
    }
    if ([aspect isEqual:@"empty folders"]) {
        BOOL folder = NO;
        return [NSFileManager.defaultManager fileExistsAtPath:[copy stringByAppendingPathComponent:@"Documents/empty-folder"]
                                                  isDirectory:&folder] && folder ? KeptYes : KeptNo;
    }
    if ([aspect isEqual:@"folder modification time"]) {
        lstat([source stringByAppendingPathComponent:@"Documents/sub"].fileSystemRepresentation, &a);
        lstat([copy stringByAppendingPathComponent:@"Documents/sub"].fileSystemRepresentation, &b);
        return a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec ? KeptYes : KeptNo;
    }
    return KeptNotApplicable;
}

static void Fidelity(NSString *scratch)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *source = [scratch stringByAppendingPathComponent:@"fidelity-source"];
    NSString *notes = [source stringByAppendingPathComponent:@"Documents/notes.txt"];
    Put(notes, [@"notes of 示例 App" dataUsingEncoding:NSUTF8StringEncoding]);
    Put([source stringByAppendingPathComponent:@"Documents/big.bin"], Pattern(3 * (1 << 20) + 11, 4));
    Put([source stringByAppendingPathComponent:@"Documents/empty.txt"], NSData.data);
    Put([source stringByAppendingPathComponent:@"Library/Preferences/settings.plist"], Pattern(900, 2));
    Put([source stringByAppendingPathComponent:@"Documents/sub/inner.txt"], Pattern(10, 1));
    [fm createDirectoryAtPath:[source stringByAppendingPathComponent:@"Documents/empty-folder"] withIntermediateDirectories:YES attributes:nil error:NULL];
    setxattr(notes.fileSystemRepresentation, "com.example.tag", "kept", 4, 0, 0);
    chmod(notes.fileSystemRepresentation, 0640);
    link(notes.fileSystemRepresentation, [source stringByAppendingPathComponent:@"Documents/notes-hardlink.txt"].fileSystemRepresentation);
    symlink("notes.txt", [source stringByAppendingPathComponent:@"Documents/link"].fileSystemRepresentation);
    [fm setAttributes:@{NSFileCreationDate: [NSDate dateWithTimeIntervalSince1970:1500000000]} ofItemAtPath:notes error:NULL];
    struct timespec times[2] = {{0, UTIME_OMIT}, {1700000000, 123456789}};
    utimensat(AT_FDCWD, notes.fileSystemRepresentation, times, 0);
    chflags(notes.fileSystemRepresentation, UF_HIDDEN);
    struct timespec folderTimes[2] = {{0, UTIME_OMIT}, {1690000000, 0}};
    utimensat(AT_FDCWD, [source stringByAppendingPathComponent:@"Documents/sub"].fileSystemRepresentation, folderTimes, 0);

    // Unencrypted backups clone (copyItemAtPath on APFS).
    NSString *clone = [scratch stringByAppendingPathComponent:@"fidelity-clone"];
    Check([fm copyItemAtPath:source toPath:clone error:NULL], @"the clone is made");
    // Encrypted: write, then restore everything.
    NSString *library = [scratch stringByAppendingPathComponent:@"fidelity-library"];
    NSString *staging = [scratch stringByAppendingPathComponent:@"fidelity-staging"];
    [fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *container = Write(source, library, staging);
    WQMEncryptedBackup *opened = container ? [WQMEncryptedBackup openAtPath:container deviceKey:Key() error:NULL] : nil;
    NSString *restored = [scratch stringByAppendingPathComponent:@"fidelity-restored"];
    [fm createDirectoryAtPath:restored withIntermediateDirectories:YES attributes:nil error:NULL];
    NSArray<NSString *> *failures = nil;
    Check(opened && [opened restoreToDirectory:restored progress:nil attributeFailures:&failures error:NULL],
          @"the encrypted round trip completes");

    NSArray<NSString *> *aspects = @[@"content", @"permissions", @"modification time", @"extended attributes",
                                     @"symbolic links", @"empty folders", @"folder modification time",
                                     @"hard links", @"file flags (hidden)", @"creation time"];
    printf("FIDELITY %-26s %-8s %-8s\n", "aspect", "clone", "encrypted");
    for (NSString *aspect in aspects) {
        Kept cloned = CompareTree(source, clone, aspect), sealed = CompareTree(source, restored, aspect);
        printf("FIDELITY %-26s %-8s %-8s\n", aspect.UTF8String, KeptText(cloned).UTF8String, KeptText(sealed).UTF8String);
        // What the file table records (§6.3) must come back; hard links are reported, not required.
        if ([@[@"content", @"permissions", @"modification time", @"extended attributes", @"symbolic links",
               @"empty folders", @"folder modification time", @"file flags (hidden)", @"creation time"] containsObject:aspect]) {
            Check(sealed == KeptYes, [NSString stringWithFormat:@"the encrypted round trip keeps %@", aspect]);
        }
    }
    // A hard link comes back as a second, separate file with the same content.
    NSData *one = [NSData dataWithContentsOfFile:[restored stringByAppendingPathComponent:@"Documents/notes.txt"]];
    NSData *two = [NSData dataWithContentsOfFile:[restored stringByAppendingPathComponent:@"Documents/notes-hardlink.txt"]];
    Check(one && [one isEqualToData:two], @"both names of a hard link come back with the same content");
    Check(failures.count == 0, [NSString stringWithFormat:@"no attribute failed to be set: %@", failures]);
    chflags(notes.fileSystemRepresentation, 0);
    chflags([clone stringByAppendingPathComponent:@"Documents/notes.txt"].fileSystemRepresentation, 0);
}

#pragma mark Killed while writing

static void KilledWhileWriting(NSString *scratch)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *source = [scratch stringByAppendingPathComponent:@"kill-source"];
    // Many files of mixed sizes, so a kill can land in the walk, a block, the metadata,
    // the read-back or the rename.
    for (NSUInteger index = 0; index < 120; index++) {
        NSString *folder = index % 2 ? @"Documents" : @"Library/Application Support";
        Put([source stringByAppendingPathComponent:[NSString stringWithFormat:@"%@/f%03lu.bin", folder, (unsigned long)index]],
            Pattern(index % 7 == 0 ? 900000 : 20000 + index * 311, (uint8_t)index));
    }
    NSString *library = [scratch stringByAppendingPathComponent:@"kill-library"];
    NSString *staging = [scratch stringByAppendingPathComponent:@"kill-staging"];
    [fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:NULL];

    // How long a whole write takes here, to spread the kills over it.
    NSDate *start = NSDate.date;
    pid_t pid = Spawn(@"--write-child", @[source, library, staging]);
    int status = 0;
    Check(pid > 0 && waitpid(pid, &status, 0) == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0,
          @"a child writes a whole container");
    NSTimeInterval whole = MAX(-start.timeIntervalSinceNow, 0.05);
    NSArray<NSString *> *published = Published(library);
    Check(published.count == 1 && [[WQMEncryptedBackup openAtPath:published.firstObject deviceKey:Key() error:NULL]
                                       verifyWithProgress:nil error:NULL], @"an uninterrupted write publishes one container that verifies");
    for (NSString *path in published) [fm removeItemAtPath:path error:NULL];

    NSUInteger trials = 24, whole_ = 0, none = 0;
    for (NSUInteger trial = 0; trial < trials; trial++) {
        pid = Spawn(@"--write-child", @[source, library, staging]);
        // Spread over the whole write, a little past it too.
        useconds_t delay = (useconds_t)(whole * 1.1 * 1e6 * arc4random_uniform(1000) / 1000.0);
        usleep(delay);
        kill(pid, SIGKILL);
        waitpid(pid, &status, 0);
        published = Published(library);
        Check(published.count <= 1, @"at most one container per write");
        for (NSString *path in published) {
            NSError *error = nil;
            WQMEncryptedBackup *opened = [WQMEncryptedBackup openAtPath:path deviceKey:Key() error:&error];
            Check(opened && [opened verifyWithProgress:nil error:&error],
                  [NSString stringWithFormat:@"a published container after a kill at %.0f ms opens and verifies (%@)", delay / 1000.0, error]);
            whole_++;
            [fm removeItemAtPath:path error:NULL];
        }
        if (!published.count) none++;
        // Nothing but containers in the library: leftovers belong to staging.
        NSString *folder = [library stringByAppendingPathComponent:WQMEncryptedBackup.libraryFolderName];
        for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
            Check(![name hasPrefix:@"."] || [name isEqual:@".DS_Store"], [NSString stringWithFormat:@"no half-written container in the library (%@)", name]);
        }
        [fm removeItemAtPath:staging error:NULL];
        [fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    printf("KILLED %lu times over a %.0f ms write: %lu left a whole container, %lu left nothing, none left part of one\n",
           (unsigned long)trials, whole * 1000, (unsigned long)whole_, (unsigned long)none);
    Check(whole_ + none == trials, @"every kill left a whole container or nothing");
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc == 5 && strcmp(argv[1], "--write-child") == 0) {
            return Write(@(argv[2]), @(argv[3]), @(argv[4])) ? 0 : 1;
        }
        NSString *scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [NSFileManager.defaultManager createDirectoryAtPath:scratch withIntermediateDirectories:YES attributes:nil error:NULL];
        Fidelity(scratch);
        KilledWhileWriting(scratch);
        [NSFileManager.defaultManager removeItemAtPath:scratch error:NULL];
        if (gFailures == 0) fprintf(stdout, "WQMEncryptedDurabilityTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
