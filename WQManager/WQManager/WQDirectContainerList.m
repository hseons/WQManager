#import "WQDirectContainerList.h"
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

NSArray<NSString *> *WQDirectContainerList(NSString *root, BOOL (^cancelled)(void))
{
    int fd = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return nil;
    DIR *directory = fdopendir(fd);
    if (!directory) { int saved = errno; close(fd); errno = saved; return nil; }

    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    BOOL complete = YES;
    for (;;) {
        if (cancelled && cancelled()) { complete = NO; break; }
        errno = 0;
        struct dirent *item = readdir(directory);
        if (!item) { complete = errno == 0; break; }
        if (!strcmp(item->d_name, ".") || !strcmp(item->d_name, "..")) continue;
        struct stat st;
        if (fstatat(fd, item->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            if (errno == ENOENT) continue;  // Removed during enumeration.
            complete = NO;
            break;
        }
        if (!S_ISDIR(st.st_mode)) continue;
        NSString *name = [NSString stringWithUTF8String:item->d_name];
        if (!name) { complete = NO; break; }
        if (name.length != 36 || ![[NSUUID alloc] initWithUUIDString:name]) continue;
        [paths addObject:[root stringByAppendingPathComponent:name]];
    }
    int saved = errno;
    closedir(directory);
    if (!complete || (cancelled && cancelled())) { errno = saved; return nil; }
    [paths sortUsingSelector:@selector(compare:)];
    return paths;
}
