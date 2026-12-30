#import "WQMMigrationArchive.h"
#import "WQAppsSupport.h"
#import "WQAccessSafety.h"
#import "WQMLanguageManager.h"
#import <AppleArchive/AppleArchive.h>
#import <errno.h>
#import <limits.h>

static const NSUInteger WQMMigrationEntryLimit = 500000;
enum { WQMMigrationChunkSize = 64 * 1024 };
static NSString *const WQMMigrationBackupMarkerPath = @".wqbackup-export";
static NSString *const WQMMigrationBackupMarkerPlain = @"WQBackupExport/1 plain\n";
static NSString *const WQMMigrationBackupMarkerSealed = @"WQBackupExport/1 sealed\n";

static NSError *WQMMigrationArchiveError(NSString *message)
{
    return [NSError errorWithDomain:@"WQMMigrationArchive" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

static BOOL WQMMigrationValidEntry(NSString *path)
{
    if (!path.length || path.length >= PATH_MAX || [path containsString:@"\\"] ||
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    if (parts.count > 128) return NO;
    for (NSString *part in parts) {
        if (!part.length || [part isEqualToString:@"."] || [part isEqualToString:@".."]) return NO;
    }
    return YES;
}

static NSString *WQMMigrationDigest(int fd, NSProgress *progress)
{
    if (lseek(fd, 0, SEEK_SET) < 0) return nil;
    CC_SHA256_CTX hash;
    CC_SHA256_Init(&hash);
    uint8_t buffer[WQMMigrationChunkSize];
    for (;;) {
        if (progress.cancelled) return nil;
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) return nil;
        if (!count) break;
        CC_SHA256_Update(&hash, buffer, (CC_LONG)count);
    }
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &hash);
    NSMutableString *hex = [NSMutableString stringWithCapacity:sizeof(bytes) * 2];
    for (NSUInteger index = 0; index < sizeof(bytes); index++) [hex appendFormat:@"%02x", bytes[index]];
    return hex;
}

static BOOL WQMMigrationWriteEntry(AAArchiveStream stream, NSString *root, NSString *path, uint64_t *budget,
                                   NSProgress *progress)
{
    if (!WQMMigrationValidEntry(path)) return NO;
    NSString *source = [root stringByAppendingPathComponent:path];
    int parent = WQOpenDirectoryNoLinks(source.stringByDeletingLastPathComponent);
    if (parent < 0) return NO;
    struct stat info = {0};
    BOOL ok = fstatat(parent, source.lastPathComponent.fileSystemRepresentation, &info, AT_SYMLINK_NOFOLLOW) == 0;
    BOOL file = ok && S_ISREG(info.st_mode);
    BOOL directory = ok && S_ISDIR(info.st_mode);
    BOOL link = ok && S_ISLNK(info.st_mode);
    ok = ok && (file || directory || link) && !(info.st_mode & 07000);
    char target[PATH_MAX] = {0};
    ssize_t targetLength = -1;
    if (ok && link) {
        targetLength = readlinkat(parent, source.lastPathComponent.fileSystemRepresentation, target, sizeof(target) - 1);
        ok = targetLength > 0 && targetLength < (ssize_t)sizeof(target) - 1;
    }
    int fd = -1;
    if (ok && file) {
        fd = openat(parent, source.lastPathComponent.fileSystemRepresentation,
                    O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        struct stat opened = {0};
        ok = fd >= 0 && fstat(fd, &opened) == 0 && S_ISREG(opened.st_mode) && !(opened.st_mode & 07000) &&
            opened.st_dev == info.st_dev && opened.st_ino == info.st_ino;
        if (ok) info = opened;
    }
    close(parent);
    if (!ok) { if (fd >= 0) close(fd); return NO; }
    uint64_t remaining = file ? (uint64_t)info.st_size : 0;
    uint64_t headerAllowance = 64 + [path lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (link) headerAllowance += 64 + (uint64_t)targetLength;
    if (remaining > *budget || headerAllowance > *budget - remaining) ok = NO;
    if (ok) *budget -= remaining + headerAllowance;
    uint64_t type = file ? AA_ENTRY_TYPE_REG : (directory ? AA_ENTRY_TYPE_DIR : AA_ENTRY_TYPE_LNK);
    AAHeader header = ok ? AAHeaderCreate() : NULL;
    ok = header && AAHeaderAppendFieldUInt(header, AA_FIELD_TYP, type) >= 0 &&
        AAHeaderAppendFieldCString(header, AA_FIELD_PAT, path.fileSystemRepresentation) >= 0 &&
        AAHeaderAppendFieldUInt(header, AA_FIELD_MOD, info.st_mode & 0777) >= 0 &&
        (!file || AAHeaderAppendFieldBlob(header, AA_FIELD_DAT, remaining) >= 0) &&
        (!link || AAHeaderAppendFieldString(header, AA_FIELD_LNK, target, (size_t)targetLength) >= 0) &&
        AAArchiveStreamWriteHeader(stream, header) == 0;
    AAHeaderDestroy(header);
    uint8_t buffer[WQMMigrationChunkSize];
    while (ok && remaining && !progress.cancelled) {
        ssize_t count = read(fd, buffer, (size_t)MIN(remaining, sizeof(buffer)));
        if (count < 0 && errno == EINTR) continue;
        ok = count > 0 && AAArchiveStreamWriteBlob(stream, AA_FIELD_DAT, buffer, (size_t)count) == 0;
        if (ok) remaining -= (uint64_t)count;
    }
    if (ok && file) {
        struct stat last = {0};
        ok = fstat(fd, &last) == 0 && last.st_size == info.st_size &&
            last.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec && last.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec;
    }
    if (fd >= 0) close(fd);
    return ok && !remaining && !progress.cancelled;
}

static BOOL WQMMigrationWriteBackupMarker(AAArchiveStream stream, BOOL sealed, uint64_t *budget,
                                          NSProgress *progress)
{
    NSData *data = [(sealed ? WQMMigrationBackupMarkerSealed : WQMMigrationBackupMarkerPlain)
                    dataUsingEncoding:NSUTF8StringEncoding];
    uint64_t remaining = (uint64_t)data.length;
    uint64_t headerAllowance = 64 + [WQMMigrationBackupMarkerPath lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (remaining > *budget || headerAllowance > *budget - remaining) return NO;
    *budget -= remaining + headerAllowance;
    AAHeader header = AAHeaderCreate();
    BOOL ok = header &&
        AAHeaderAppendFieldUInt(header, AA_FIELD_TYP, AA_ENTRY_TYPE_REG) >= 0 &&
        AAHeaderAppendFieldCString(header, AA_FIELD_PAT, WQMMigrationBackupMarkerPath.fileSystemRepresentation) >= 0 &&
        AAHeaderAppendFieldUInt(header, AA_FIELD_MOD, 0600) >= 0 &&
        AAHeaderAppendFieldBlob(header, AA_FIELD_DAT, remaining) >= 0 &&
        AAArchiveStreamWriteHeader(stream, header) == 0;
    AAHeaderDestroy(header);
    return ok && !progress.cancelled &&
        AAArchiveStreamWriteBlob(stream, AA_FIELD_DAT, data.bytes, data.length) == 0;
}

static BOOL WQMMigrationWriteBytes(int fd, const uint8_t *bytes, size_t length)
{
    while (length) {
        ssize_t count = write(fd, bytes, length);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return NO;
        bytes += count;
        length -= (size_t)count;
    }
    return YES;
}

static BOOL WQMMigrationReadEntry(AAArchiveStream stream, AAHeader header, NSString *root,
                                 NSMutableDictionary<NSString *, NSNumber *> *directories,
                                 NSMutableDictionary<NSString *, NSString *> *links,
                                 uint64_t *budget, NSProgress *progress, BOOL allowBackupMarker)
{
    uint64_t type = 0;
    uint64_t mode = 0;
    uint64_t size = 0;
    uint64_t offset = 0;
    char name[PATH_MAX] = {0};
    size_t nameLength = 0;
    char target[PATH_MAX] = {0};
    size_t targetLength = 0;
    if (AAHeaderGetFieldUIntWithKey(header, AA_FIELD_TYP, &type) != 1 ||
        AAHeaderGetFieldUIntWithKey(header, AA_FIELD_MOD, &mode) != 1 || mode > 0777 ||
        AAHeaderGetFieldStringWithKey(header, AA_FIELD_PAT, sizeof(name), name, &nameLength) != 1 ||
        !nameLength || nameLength >= sizeof(name) || memchr(name, 0, nameLength)) return NO;
    BOOL file = type == AA_ENTRY_TYPE_REG;
    BOOL directory = type == AA_ENTRY_TYPE_DIR;
    BOOL link = type == AA_ENTRY_TYPE_LNK;
    // Accept exactly the fields produced by this format. This excludes ACL and extended attribute entries.
    if (AAHeaderGetFieldCount(header) != (directory ? 3 : 4) ||
        (!file && !directory && !link) ||
        (file && AAHeaderGetFieldBlobWithKey(header, AA_FIELD_DAT, &size, &offset) != 1) ||
        (link && (AAHeaderGetFieldStringWithKey(header, AA_FIELD_LNK, sizeof(target), target, &targetLength) != 1 ||
                  !targetLength || targetLength >= sizeof(target) || memchr(target, 0, targetLength))) ||
        size > *budget) return NO;
    NSString *relative = [[NSString alloc] initWithBytes:name length:nameLength encoding:NSUTF8StringEncoding];
    if (!relative || !WQMMigrationValidEntry(relative)) return NO;
    NSString *parent = relative.stringByDeletingLastPathComponent;
    if (parent.length && directories[parent] == nil) return NO;
    if (allowBackupMarker && [relative isEqualToString:WQMMigrationBackupMarkerPath]) {
        if (!file || parent.length || size > 128) return NO;
        *budget -= size;
        uint8_t discard[128];
        while (size && !progress.cancelled) {
            size_t length = (size_t)MIN(size, sizeof(discard));
            if (AAArchiveStreamReadBlob(stream, AA_FIELD_DAT, discard, length) != 0) return NO;
            size -= length;
        }
        return !size && !progress.cancelled;
    }
    NSString *path = [root stringByAppendingPathComponent:relative];
    if (directory) {
        if (mkdir(path.fileSystemRepresentation, 0700) != 0) return NO;
        directories[relative] = @(mode);
        return YES;
    }
    if (link) {
        NSString *linkTarget = [[NSString alloc] initWithBytes:target length:targetLength encoding:NSUTF8StringEncoding];
        if (!linkTarget || links[relative] != nil) return NO;
        links[relative] = linkTarget;
        return YES;
    }
    *budget -= size;
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    BOOL ok = YES;
    uint8_t buffer[WQMMigrationChunkSize];
    while (ok && size && !progress.cancelled) {
        size_t length = (size_t)MIN(size, sizeof(buffer));
        ok = AAArchiveStreamReadBlob(stream, AA_FIELD_DAT, buffer, length) == 0 &&
            WQMMigrationWriteBytes(fd, buffer, length);
        size -= length;
    }
    if (ok && !size && !progress.cancelled) ok = fchmod(fd, (mode_t)mode) == 0;
    return close(fd) == 0 && ok && !size && !progress.cancelled;
}

static NSString *WQMMigrationPack(NSURL *package, NSURL *file, NSString *backupMarker, NSProgress *cancellation,
                                  NSError **error)
{
    NSString *scanError = nil;
    NSArray<NSString *> *paths = WQAppsSupportCompleteTreePaths(package.path, cancellation, &scanError);
    if (backupMarker && [paths containsObject:WQMMigrationBackupMarkerPath]) paths = nil;
    NSUInteger entryCount = paths.count + (backupMarker ? 1 : 0);
    uint64_t freeBytes = WQMAppsSupportVolumeAvailableBytes(file.URLByDeletingLastPathComponent.path);
    uint64_t budget = freeBytes > WQM_MIN_FREE_SPACE ? freeBytes - WQM_MIN_FREE_SPACE : 0;
    int fd = budget && paths.count && entryCount <= WQMMigrationEntryLimit
        ? open(file.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600) : -1;
    AAByteStream bytes = fd >= 0 ? AAFileStreamOpenWithFD(fd, 0) : NULL;
    AAArchiveStream archive = bytes ? AAEncodeArchiveOutputStreamOpen(bytes, NULL, NULL, 0, 1) : NULL;
    BOOL ok = archive != NULL;
    if (ok && backupMarker) {
        ok = WQMMigrationWriteBackupMarker(archive, [backupMarker isEqualToString:WQMMigrationBackupMarkerSealed],
                                           &budget, cancellation);
    }
    for (NSString *path in paths) {
        if (!ok || cancellation.cancelled) break;
        @autoreleasepool { ok = WQMMigrationWriteEntry(archive, package.path, path, &budget, cancellation); }
    }
    if (archive && AAArchiveStreamClose(archive) != 0) ok = NO;
    if (bytes && AAByteStreamClose(bytes) != 0) ok = NO;
    NSString *digest = ok ? WQMMigrationDigest(fd, cancellation) : nil;
    if (fd >= 0) {
        close(fd);
        if (!digest) [NSFileManager.defaultManager removeItemAtURL:file error:nil];
    }
    if (!digest && error) *error = WQMMigrationArchiveError(scanError ?:
        WQML(@"MIGRATION_PACK_ERROR", @"无法打包备份。请检查剩余空间，或确认备份只包含普通文件和目录。"));
    return digest;
}

static BOOL WQMMigrationUnpack(NSURL *file, NSString *digest, NSURL *package, NSProgress *cancellation,
                               BOOL allowBackupMarker, NSError **error)
{
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    struct stat info = {0};
    BOOL regular = fd >= 0 && fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0;
    if (!regular || (digest && ![WQMMigrationDigest(fd, cancellation) isEqualToString:digest]) ||
        lseek(fd, 0, SEEK_SET) < 0) {
        if (fd >= 0) close(fd);
        if (error) *error = WQMMigrationArchiveError(digest ?
            WQML(@"MIGRATION_DIGEST_ERROR", @"文件校验失败。请从发送设备重新获取迁移码。") :
            WQML(@"MIGRATION_UNPACK_ERROR", @"备份包损坏、含有不支持的文件，或设备剩余空间不足。"));
        return NO;
    }
    uint64_t freeBytes = WQMAppsSupportVolumeAvailableBytes(package.URLByDeletingLastPathComponent.path);
    uint64_t budget = freeBytes > WQM_MIN_FREE_SPACE ? MIN((uint64_t)info.st_size, freeBytes - WQM_MIN_FREE_SPACE) : 0;
    BOOL created = budget && mkdir(package.fileSystemRepresentation, 0700) == 0;
    AAByteStream bytes = created ? AAFileStreamOpenWithFD(fd, 0) : NULL;
    AAArchiveStream archive = bytes ? AADecodeArchiveInputStreamOpen(bytes, NULL, NULL, 0, 1) : NULL;
    BOOL ok = archive != NULL;
    AAHeader header = NULL;
    NSUInteger entries = 0;
    NSMutableDictionary<NSString *, NSNumber *> *directories = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSString *> *links = [NSMutableDictionary new];
    while (ok && !cancellation.cancelled) {
        int state = AAArchiveStreamReadHeader(archive, &header);
        if (state == 0) break;
        @autoreleasepool {
            ok = state == 1 && ++entries <= WQMMigrationEntryLimit &&
                WQMMigrationReadEntry(archive, header, package.path, directories, links, &budget,
                                      cancellation, allowBackupMarker);
        }
    }
    AAHeaderDestroy(header);
    if (archive && AAArchiveStreamClose(archive) != 0) ok = NO;
    if (bytes && AAByteStreamClose(bytes) != 0) ok = NO;
    close(fd);
    ok = ok && entries && !cancellation.cancelled;
    for (NSString *relative in [links.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (!ok) break;
        NSString *path = [package.path stringByAppendingPathComponent:relative];
        ok = symlink(links[relative].fileSystemRepresentation, path.fileSystemRepresentation) == 0;
    }
    // Apply directory permissions after all children have been created.
    for (NSString *path in [[directories.allKeys sortedArrayUsingSelector:@selector(compare:)] reverseObjectEnumerator]) {
        if (!ok) break;
        NSString *directory = [package.path stringByAppendingPathComponent:path];
        ok = chmod(directory.fileSystemRepresentation, (mode_t)directories[path].unsignedIntValue) == 0;
    }
    if (!ok && created) [NSFileManager.defaultManager removeItemAtURL:package error:nil];
    if (!ok && error) *error = WQMMigrationArchiveError(WQML(@"MIGRATION_UNPACK_ERROR", @"备份包损坏、含有不支持的文件，或设备剩余空间不足。"));
    return ok;
}

@implementation WQMMigrationArchive

+ (NSString *)packDirectory:(NSURL *)package toFile:(NSURL *)file cancellation:(NSProgress *)cancellation
                      error:(NSError **)error
{
    return WQMMigrationPack(package, file, nil, cancellation, error);
}

+ (BOOL)unpackFile:(NSURL *)file expectedDigest:(NSString *)digest toNewDirectory:(NSURL *)package
      cancellation:(NSProgress *)cancellation error:(NSError **)error
{
    return WQMMigrationUnpack(file, digest, package, cancellation, NO, error);
}

+ (NSString *)packBackupDirectory:(NSURL *)package sealed:(BOOL)sealed toFile:(NSURL *)file
                     cancellation:(NSProgress *)cancellation error:(NSError **)error
{
    return WQMMigrationPack(package, file, sealed ? WQMMigrationBackupMarkerSealed : WQMMigrationBackupMarkerPlain,
                            cancellation, error);
}

+ (NSNumber *)backupExportSealedAtFile:(NSURL *)file
{
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    struct stat info = {0};
    if (fd < 0 || fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0) {
        if (fd >= 0) close(fd);
        return nil;
    }
    AAByteStream bytes = AAFileStreamOpenWithFD(fd, 0);
    AAArchiveStream archive = bytes ? AADecodeArchiveInputStreamOpen(bytes, NULL, NULL, 0, 1) : NULL;
    AAHeader header = NULL;
    NSNumber *result = nil;
    BOOL ok = archive && AAArchiveStreamReadHeader(archive, &header) == 1;
    uint64_t type = 0, mode = 0, size = 0, offset = 0;
    char name[PATH_MAX] = {0};
    size_t nameLength = 0;
    char content[129] = {0};
    if (ok) {
        ok = AAHeaderGetFieldCount(header) == 4 &&
            AAHeaderGetFieldUIntWithKey(header, AA_FIELD_TYP, &type) == 1 && type == AA_ENTRY_TYPE_REG &&
            AAHeaderGetFieldUIntWithKey(header, AA_FIELD_MOD, &mode) == 1 &&
            AAHeaderGetFieldStringWithKey(header, AA_FIELD_PAT, sizeof(name), name, &nameLength) == 1 &&
            AAHeaderGetFieldBlobWithKey(header, AA_FIELD_DAT, &size, &offset) == 1 && size <= 128 &&
            nameLength == WQMMigrationBackupMarkerPath.length &&
            !memcmp(name, WQMMigrationBackupMarkerPath.UTF8String, nameLength) &&
            AAArchiveStreamReadBlob(archive, AA_FIELD_DAT, content, (size_t)size) == 0;
        if (ok) {
            NSString *marker = [[NSString alloc] initWithBytes:content length:(NSUInteger)size encoding:NSUTF8StringEncoding];
            if ([marker isEqualToString:WQMMigrationBackupMarkerSealed]) result = @YES;
            else if ([marker isEqualToString:WQMMigrationBackupMarkerPlain]) result = @NO;
        }
    }
    AAHeaderDestroy(header);
    if (archive) AAArchiveStreamClose(archive);
    if (bytes) AAByteStreamClose(bytes);
    close(fd);
    return result;
}

+ (BOOL)unpackBackupFile:(NSURL *)file toNewDirectory:(NSURL *)package cancellation:(NSProgress *)cancellation
                   error:(NSError **)error
{
    if (![self backupExportSealedAtFile:file]) {
        if (error) *error = WQMMigrationArchiveError(WQML(@"MIGRATION_UNPACK_ERROR", @"备份包损坏、含有不支持的文件，或设备剩余空间不足。"));
        return NO;
    }
    return WQMMigrationUnpack(file, nil, package, cancellation, YES, error);
}

@end
