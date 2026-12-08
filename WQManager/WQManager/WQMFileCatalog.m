#import "WQMFileCatalog.h"
#import "WQAccessSafety.h"
#import <CommonCrypto/CommonDigest.h>
#import <dirent.h>
#import <string.h>
#import <sys/attr.h>

// Object types of ATTR_CMN_OBJTYPE (enum vtype in <sys/vnode.h>, which the iOS
// SDK does not ship). The values are part of the getattrlist ABI.
enum { WQMCatalogTypeRegular = 1, WQMCatalogTypeDirectory = 2 };

@implementation WQMFileCatalogCancellation {
    BOOL _cancelled;
}
- (BOOL)isCancelled { @synchronized(self) { return _cancelled; } }
- (void)cancel { @synchronized(self) { _cancelled = YES; } }
@end
/// The metadata is kept as numbers; the identity dictionary and the date are
/// made when asked for. A catalog holds tens of thousands of entries and most
/// of them are never verified or shown, so building both up front for every
/// file was most of the cost of a scan. They are rebuilt on every read rather
/// than cached, so entries can be read from any thread.
@implementation WQMFileEntry {
    NSDictionary<NSString *, NSNumber *> *_identity;
    NSDate *_modifiedAt;
    BOOL _hasMetadata;
    dev_t _device;
    uint64_t _inode;
    off_t _size;
    struct timespec _modified;
    struct timespec _changed;
}
- (void)setIdentity:(NSDictionary<NSString *, NSNumber *> *)identity { _identity = [identity copy]; }
- (NSDictionary<NSString *, NSNumber *> *)identity
{
    if (_identity || !_hasMetadata) return _identity;
    return @{@"Device": @(_device), @"Inode": @(_inode), @"Size": @(_size),
        @"MTime": @(_modified.tv_sec), @"MTimeNS": @(_modified.tv_nsec),
        @"CTime": @(_changed.tv_sec), @"CTimeNS": @(_changed.tv_nsec)};
}
- (void)setModifiedAt:(NSDate *)modifiedAt { _modifiedAt = modifiedAt; }
- (NSDate *)modifiedAt
{
    if (_modifiedAt || !_hasMetadata) return _modifiedAt;
    return [NSDate dateWithTimeIntervalSince1970:_modified.tv_sec + _modified.tv_nsec / 1e9];
}
- (void)wq_setDevice:(dev_t)device inode:(uint64_t)inode size:(off_t)size
            modified:(struct timespec)modified changed:(struct timespec)changed
{
    _hasMetadata = YES;
    _device = device;
    _inode = inode;
    _size = size;
    _modified = modified;
    _changed = changed;
}
@end

static NSDictionary *WQMCatalogIdentity(const struct stat *st)
{
    return @{@"Device": @(st->st_dev), @"Inode": @(st->st_ino), @"Size": @(st->st_size),
        @"MTime": @(st->st_mtimespec.tv_sec), @"MTimeNS": @(st->st_mtimespec.tv_nsec),
        @"CTime": @(st->st_ctimespec.tv_sec), @"CTimeNS": @(st->st_ctimespec.tv_nsec)};
}

/// What one directory listing reports about an entry.
typedef struct {
    uint32_t error;
    fsobj_type_t type;
    dev_t device;
    uint64_t inode;
    off_t size;
    struct timespec modified;
    struct timespec changed;
    const char *name;
    size_t nameLength;
} WQMCatalogItem;

/// Reads one entry of a getattrlistbulk buffer. Only the attributes the file
/// system reports as returned are packed, in attribute-bit order, each on a
/// 4-byte boundary, so they are read in turn with memcpy.
static BOOL WQMCatalogReadItem(const char *record, WQMCatalogItem *item)
{
    memset(item, 0, sizeof(*item));
    const char *cursor = record + sizeof(uint32_t);
    attribute_set_t returned;
    memcpy(&returned, cursor, sizeof(returned));
    cursor += sizeof(returned);
    if (returned.commonattr & ATTR_CMN_ERROR) {
        memcpy(&item->error, cursor, sizeof(uint32_t));
        cursor += sizeof(uint32_t);
    }
    if (!(returned.commonattr & ATTR_CMN_NAME)) return NO;
    attrreference_t reference;
    memcpy(&reference, cursor, sizeof(reference));
    item->name = cursor + reference.attr_dataoffset;
    item->nameLength = reference.attr_length ? strnlen(item->name, reference.attr_length) : 0;
    cursor += sizeof(reference);
    if (item->error) return YES;
    if (!(returned.commonattr & ATTR_CMN_DEVID) || !(returned.commonattr & ATTR_CMN_OBJTYPE) ||
        !(returned.commonattr & ATTR_CMN_MODTIME) || !(returned.commonattr & ATTR_CMN_CHGTIME) ||
        !(returned.commonattr & ATTR_CMN_FILEID)) {
        item->error = EINVAL;
        return YES;
    }
    memcpy(&item->device, cursor, sizeof(dev_t));
    cursor += sizeof(dev_t);
    memcpy(&item->type, cursor, sizeof(fsobj_type_t));
    cursor += sizeof(fsobj_type_t);
    memcpy(&item->modified, cursor, sizeof(struct timespec));
    cursor += sizeof(struct timespec);
    memcpy(&item->changed, cursor, sizeof(struct timespec));
    cursor += sizeof(struct timespec);
    memcpy(&item->inode, cursor, sizeof(uint64_t));
    cursor += sizeof(uint64_t);
    if (item->type == WQMCatalogTypeRegular) {
        if (!(returned.fileattr & ATTR_FILE_DATALENGTH)) { item->error = EINVAL; return YES; }
        memcpy(&item->size, cursor, sizeof(off_t));
    }
    return YES;
}

/// Lists a directory with getattrlistbulk: the metadata of many entries per
/// call, instead of one fstatat per entry. Every subdirectory is still opened
/// without following links and checked to be the directory that was listed.
/// Subdirectories are walked after the listing of their parent ends.
static void WQMCatalogWalk(int fd, NSString *relative, NSMutableArray *files,
                          NSUInteger *visited, NSUInteger *skipped, BOOL *complete,
                          WQMFileCatalogCancellation *cancellation, NSUInteger depth)
{
    if (depth > 64) { *complete = NO; return; }
    struct attrlist request = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_ERROR | ATTR_CMN_DEVID |
                      ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_CHGTIME | ATTR_CMN_FILEID,
        .fileattr = ATTR_FILE_DATALENGTH,
    };
    static const size_t kBufferSize = 64 * 1024;
    char *buffer = malloc(kBufferSize);
    if (!buffer) { *complete = NO; return; }
    NSString *prefix = relative.length ? [relative stringByAppendingString:@"/"] : @"";
    NSMutableArray<NSArray *> *directories = [NSMutableArray new];
    BOOL stopped = NO;
    while (!stopped) {
        int count = getattrlistbulk(fd, &request, buffer, kBufferSize, 0);
        if (count < 0) { if (errno == EINTR) continue; *complete = NO; break; }
        if (count == 0) break;
        @autoreleasepool {
            const char *record = buffer;
            for (int index = 0; index < count; index++) {
                uint32_t length = 0;
                memcpy(&length, record, sizeof(length));
                WQMCatalogItem item;
                BOOL readable = length > 0 && WQMCatalogReadItem(record, &item);
                record += length;
                if (cancellation.cancelled || *visited >= 100000 || files.count >= 50000) {
                    *complete = NO; stopped = YES; break;
                }
                if (!readable) { *complete = NO; break; }
                if (!item.nameLength || (item.nameLength == 1 && item.name[0] == '.') ||
                    (item.nameLength == 2 && item.name[0] == '.' && item.name[1] == '.')) continue;
                (*visited)++;
                NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:item.name
                                                                                           length:item.nameLength];
                if (!name || item.error) { *complete = NO; (*skipped)++; continue; }
                if (item.type == WQMCatalogTypeDirectory) {
                    [directories addObject:@[name, [NSData dataWithBytes:item.name length:item.nameLength],
                                             @(item.device), @(item.inode)]];
                } else if (item.type == WQMCatalogTypeRegular) {
                    WQMFileEntry *file = [WQMFileEntry new];
                    file.relativePath = [prefix stringByAppendingString:name];
                    file.bytes = MAX(0, item.size);
                    [file wq_setDevice:item.device inode:item.inode size:item.size
                              modified:item.modified changed:item.changed];
                    [files addObject:file];
                } else { (*skipped)++; }
            }
        }
    }
    free(buffer);
    for (NSArray *directory in directories) {
        if (cancellation.cancelled || *visited >= 100000 || files.count >= 50000) { *complete = NO; return; }
        NSData *rawName = directory[1];
        char cName[rawName.length + 1];
        memcpy(cName, rawName.bytes, rawName.length);
        cName[rawName.length] = 0;
        int child = openat(fd, cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        struct stat opened;
        if (child < 0 || fstat(child, &opened) != 0 ||
            opened.st_dev != (dev_t)[directory[2] intValue] || (uint64_t)opened.st_ino != [directory[3] unsignedLongLongValue]) {
            if (child >= 0) close(child);
            *complete = NO; (*skipped)++; continue;
        }
        WQMCatalogWalk(child, [prefix stringByAppendingString:directory[0]], files, visited, skipped,
                       complete, cancellation, depth + 1);
        close(child);
    }
}

static NSData *WQMCatalogDigest(NSString *root, WQMFileEntry *entry, WQMFileCatalogCancellation *cancellation)
{
    NSString *path = [root stringByAppendingPathComponent:entry.relativePath];
    int parent = WQOpenDirectoryNoLinks(path.stringByDeletingLastPathComponent);
    if (parent < 0) return nil;
    int fd = WQOpenRegularAt(parent, path.lastPathComponent.fileSystemRepresentation, O_RDONLY, 0);
    close(parent);
    if (fd < 0) return nil;
    struct stat before, after;
    if (fstat(fd, &before) != 0 || ![WQMCatalogIdentity(&before) isEqual:entry.identity]) { close(fd); return nil; }
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[64 * 1024];
    BOOL ok = YES;
    unsigned long long readBytes = 0;
    for (;;) {
        if (cancellation.cancelled) { ok = NO; break; }
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) { ok = NO; break; }
        if (!count) break;
        readBytes += count;
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
    }
    if (fstat(fd, &after) != 0 || !WQSameObject(&before, &after) || before.st_size != after.st_size ||
        before.st_mtimespec.tv_sec != after.st_mtimespec.tv_sec || before.st_mtimespec.tv_nsec != after.st_mtimespec.tv_nsec ||
        before.st_ctimespec.tv_sec != after.st_ctimespec.tv_sec || before.st_ctimespec.tv_nsec != after.st_ctimespec.tv_nsec || readBytes != entry.bytes) ok = NO;
    close(fd);
    if (!ok) return nil;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

@implementation WQMFileCatalog
+ (instancetype)scanRoot:(NSString *)root cancellation:(WQMFileCatalogCancellation *)cancellation
{
    WQMFileCatalog *catalog = [self new];
    catalog.root = root;
    NSMutableArray *files = [NSMutableArray new];
    BOOL complete = YES;
    NSUInteger visited = 0, skipped = 0;
    int fd = WQOpenDirectoryNoLinks(root);
    if (fd < 0) complete = NO;
    else { WQMCatalogWalk(fd, @"", files, &visited, &skipped, &complete, cancellation, 0); close(fd); }
    catalog.files = [files sortedArrayUsingComparator:^NSComparisonResult(WQMFileEntry *a, WQMFileEntry *b) {
        return a.bytes == b.bytes ? [a.relativePath compare:b.relativePath] : a.bytes > b.bytes ? NSOrderedAscending : NSOrderedDescending;
    }];
    catalog.complete = complete && !cancellation.cancelled;
    catalog.skippedEntries = skipped;
    return catalog;
}
- (NSArray<WQMFileEntry *> *)filesMatching:(NSString *)query extension:(NSString *)extension
                            minimumBytes:(unsigned long long)minimumBytes limit:(NSUInteger)limit
{
    NSMutableArray *matched = [NSMutableArray new];
    NSString *suffix = [extension.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"."]];
    for (WQMFileEntry *file in self.files) {
        if (file.bytes < minimumBytes || (query.length && [file.relativePath rangeOfString:query options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location == NSNotFound) ||
            (suffix.length && ![file.relativePath.pathExtension.lowercaseString isEqualToString:suffix])) continue;
        if (matched.count >= limit) break;
        [matched addObject:file];
    }
    return matched;
}
+ (NSData *)digestForEntry:(WQMFileEntry *)entry root:(NSString *)root
              cancellation:(WQMFileCatalogCancellation *)cancellation
{
    return WQMCatalogDigest(root, entry, cancellation);
}
+ (BOOL)copyEntry:(WQMFileEntry *)entry root:(NSString *)root toURL:(NSURL *)destination
    cancellation:(WQMFileCatalogCancellation *)cancellation
{
    if (cancellation.cancelled || !destination.isFileURL || !entry.relativePath.length ||
        [entry.relativePath hasPrefix:@"/"]) return NO;
    NSArray<NSString *> *components = [entry.relativePath componentsSeparatedByString:@"/"];
    for (NSString *component in components) {
        if (!component.length || [component isEqualToString:@"."] || [component isEqualToString:@".."]) return NO;
    }
    NSString *sourcePath = [root stringByAppendingPathComponent:entry.relativePath];
    int parent = WQOpenDirectoryNoLinks(sourcePath.stringByDeletingLastPathComponent);
    if (parent < 0) return NO;
    int source = WQOpenRegularAt(parent, sourcePath.lastPathComponent.fileSystemRepresentation, O_RDONLY, 0);
    close(parent);
    if (source < 0) return NO;
    struct stat st;
    if (fstat(source, &st) != 0 || ![WQMCatalogIdentity(&st) isEqual:entry.identity]) {
        close(source);
        return NO;
    }

    int output = open(destination.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (output < 0) { close(source); return NO; }
    BOOL ok = YES;
    unsigned long long copied = 0;
    uint8_t buffer[64 * 1024];
    while (!cancellation.cancelled) {
        ssize_t count = read(source, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) ok = NO;
        if (count <= 0) break;
        if ((unsigned long long)count > entry.bytes - copied) { ok = NO; break; }
        ssize_t offset = 0;
        while (offset < count) {
            ssize_t written = write(output, buffer + offset, (size_t)(count - offset));
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) { ok = NO; break; }
            offset += written;
        }
        if (!ok) break;
        copied += (unsigned long long)count;
    }
    ok = ok && !cancellation.cancelled && copied == entry.bytes &&
        fstat(source, &st) == 0 && [WQMCatalogIdentity(&st) isEqual:entry.identity];
    if (close(output) != 0) ok = NO;
    close(source);
    if (!ok) (void)unlink(destination.fileSystemRepresentation);
    return ok;
}
+ (NSArray<NSDictionary *> *)compareOlder:(WQMFileCatalog *)older newer:(WQMFileCatalog *)newer
                                    exact:(BOOL)exact cancellation:(WQMFileCatalogCancellation *)cancellation
{
    if (!older.complete || !newer.complete) return nil;
    NSMutableDictionary *before = [NSMutableDictionary new], *after = [NSMutableDictionary new];
    for (WQMFileEntry *file in older.files) if (![file.relativePath isEqual:@"manifest.plist"]) before[file.relativePath] = file;
    for (WQMFileEntry *file in newer.files) if (![file.relativePath isEqual:@"manifest.plist"]) after[file.relativePath] = file;
    NSMutableSet *paths = [NSMutableSet setWithArray:before.allKeys];
    [paths addObjectsFromArray:after.allKeys];
    NSMutableArray *changes = [NSMutableArray new];
    for (NSString *path in [paths.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        if (cancellation.cancelled) return nil;
        WQMFileEntry *a = before[path], *b = after[path];
        NSString *kind = !a ? @"added" : !b ? @"removed" : nil;
        if (a && b) {
            BOOL changed = a.bytes != b.bytes;
            if (!changed && exact) {
                NSData *hashA = WQMCatalogDigest(older.root, a, cancellation);
                NSData *hashB = WQMCatalogDigest(newer.root, b, cancellation);
                if (!hashA || !hashB) return nil;
                changed = ![hashA isEqual:hashB];
            } else if (!changed) changed = ![a.modifiedAt isEqualToDate:b.modifiedAt];
            if (changed) kind = @"changed";
        }
        if (kind) [changes addObject:@{@"Path": path, @"Kind": kind, @"Before": @(a.bytes), @"After": @(b.bytes)}];
    }
    return changes;
}
@end
