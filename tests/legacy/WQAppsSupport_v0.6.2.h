// WQAppsSupport.h exactly as WQManager v0.6.2 shipped it (git show v0.6.2:WQManager/WQManager/WQAppsSupport.h),
// every name prefixed so it can sit beside the current header: the legacy-backup tests hash
// fixture backups the way that version did and check the current code accepts them.
#pragma clang diagnostic ignored "-Wnullability-completeness"
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <stdint.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

NS_ASSUME_NONNULL_BEGIN

// Portable, side-effect-free validation shared by the Apps implementation and
// its macOS fixture tests. Filesystem agreement is checked by WQApps.m.
// A backup or restore refuses to start when the volume is nearly full. The
// threshold is deliberately small: APFS clones make the logical size a poor
// predictor of the bytes actually consumed.
#define WQM_LEGACY062_MIN_FREE_SPACE (256ULL * 1024ULL * 1024ULL)

static inline unsigned long long WQMAppsSupportLegacy062_VolumeAvailableBytes(NSString * _Nullable path)
{
    if (!path.length) return 0;
    NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
    NSNumber *capacity = nil;
    if ([url getResourceValue:&capacity
                       forKey:NSURLVolumeAvailableCapacityForImportantUsageKey
                        error:nil] &&
        [capacity isKindOfClass:NSNumber.class]) {
        return capacity.unsignedLongLongValue;
    }
    struct statfs info = {0};
    if (statfs(path.fileSystemRepresentation, &info) == 0) {
        return (unsigned long long)info.f_bavail * (unsigned long long)info.f_bsize;
    }
    return 0;
}

static inline unsigned long long WQMAppsSupportLegacy062_TreeSize(NSString * _Nullable path)
{
    if (!path.length) return 0;
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) return 0;
    if (!isDirectory) {
        NSDictionary *attributes = [fm attributesOfItemAtPath:path error:nil];
        return [attributes[NSFileSize] unsignedLongLongValue];
    }
    unsigned long long total = 0;
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:path];
    for (NSString *relative in enumerator) {
        (void)relative;
        NSDictionary *attributes = [enumerator fileAttributes];
        if ([attributes[NSFileType] isEqual:NSFileTypeRegular]) {
            total += [attributes[NSFileSize] unsignedLongLongValue];
        }
    }
    return total;
}

static inline BOOL WQAppsSupportLegacy062_IsBool(id _Nullable value)
{
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static inline BOOL WQAppsSupportLegacy062_BundleIDValid(NSString * _Nullable bundleID)
{
    if (![bundleID isKindOfClass:NSString.class] || bundleID.length < 3 || bundleID.length > 255) return NO;
    if ([bundleID hasPrefix:@"."] || [bundleID hasSuffix:@"."] || [bundleID containsString:@".."]) return NO;
    static NSCharacterSet *bad;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [[NSCharacterSet characterSetWithCharactersInString:
                @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"] invertedSet];
    });
    return [bundleID containsString:@"."] && [bundleID rangeOfCharacterFromSet:bad].location == NSNotFound;
}

static inline BOOL WQAppsSupportLegacy062_IsInteger(id _Nullable value)
{
    if (![value isKindOfClass:NSNumber.class]) return NO;
    if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    const char *type = [(NSNumber *)value objCType];
    return strcmp(type, @encode(char)) == 0 || strcmp(type, @encode(unsigned char)) == 0 ||
           strcmp(type, @encode(short)) == 0 || strcmp(type, @encode(unsigned short)) == 0 ||
           strcmp(type, @encode(int)) == 0 || strcmp(type, @encode(unsigned int)) == 0 ||
           strcmp(type, @encode(long)) == 0 || strcmp(type, @encode(unsigned long)) == 0 ||
           strcmp(type, @encode(long long)) == 0 || strcmp(type, @encode(unsigned long long)) == 0;
}

static inline BOOL WQAppsSupportLegacy062_ManifestFailure(NSString * _Nullable * _Nullable errorOut, NSString *message)
{
    if (errorOut) *errorOut = message;
    return NO;
}

static inline BOOL WQAppsSupportLegacy062_ManifestFields(NSDictionary * _Nullable manifest, NSString * _Nullable bundleID,
                                        NSArray<NSString *> * _Nullable * _Nullable partsOut,
                                        NSString * _Nullable * _Nullable errorOut)
{
    if (![manifest isKindOfClass:NSDictionary.class]) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest is not a dictionary");
    }
    if (!WQAppsSupportLegacy062_IsBool(manifest[@"Complete"]) || ![manifest[@"Complete"] boolValue]) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest is not marked complete");
    }
    if (!WQAppsSupportLegacy062_IsInteger(manifest[@"Format"]) || [manifest[@"Format"] unsignedIntegerValue] != 1) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest format is unsupported");
    }
    if (![manifest[@"BundleID"] isKindOfClass:NSString.class] ||
        ![(NSString *)manifest[@"BundleID"] length] ||
        ![(NSString *)manifest[@"BundleID"] isEqualToString:bundleID]) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest belongs to another app");
    }
    if (![manifest[@"Created"] isKindOfClass:NSDate.class]) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest has no valid creation timestamp");
    }
    id reason = manifest[@"Reason"];
    if (reason && ![reason isKindOfClass:NSString.class]) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest reason is malformed");
    }
    id sequence = manifest[@"Sequence"];
    if (sequence && (!WQAppsSupportLegacy062_IsInteger(sequence) || [sequence compare:@1] == NSOrderedAscending)) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest sequence is malformed");
    }
    NSArray *parts = manifest[@"Parts"];
    if (![parts isKindOfClass:NSArray.class]) {
        return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest parts are malformed");
    }
    NSSet *allowed = [NSSet setWithObjects:@"Documents", @"Library", nil];
    NSMutableSet *seen = [NSMutableSet setWithCapacity:parts.count];
    for (id part in parts) {
        if (![part isKindOfClass:NSString.class] || ![allowed containsObject:part] || [seen containsObject:part]) {
            return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest contains an invalid or duplicate part");
        }
        [seen addObject:part];
    }
    NSMutableArray *canonical = [NSMutableArray arrayWithCapacity:seen.count];
    for (NSString *part in @[@"Documents", @"Library"])
        if ([seen containsObject:part]) [canonical addObject:part];
    id hashes = manifest[@"PartHashes"];
    if (hashes) {
        if (![hashes isKindOfClass:NSDictionary.class]) {
            return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest hashes are malformed");
        }
        NSDictionary *partHashes = hashes;
        if (![[NSSet setWithArray:partHashes.allKeys] isEqualToSet:seen]) {
            return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest hashes do not match its parts");
        }
        for (id key in partHashes) {
            id hash = partHashes[key];
            if (![key isKindOfClass:NSString.class] || ![allowed containsObject:key] ||
                ![hash isKindOfClass:NSString.class] || ![hash length]) {
                return WQAppsSupportLegacy062_ManifestFailure(errorOut, @"The backup manifest has an invalid part hash");
            }
        }
    }
    if (partsOut) *partsOut = canonical;
    return YES;
}

static inline void WQAppsSupportLegacy062_HashU64(CC_SHA256_CTX *ctx, uint64_t value)
{
    uint8_t bytes[8];
    for (NSUInteger i = 0; i < 8; i++) bytes[i] = (uint8_t)(value >> (56 - 8 * i));
    CC_SHA256_Update(ctx, bytes, (CC_LONG)sizeof(bytes));
}

static inline void WQAppsSupportLegacy062_HashBlob(CC_SHA256_CTX *ctx, const void * _Nullable bytes, NSUInteger length)
{
    WQAppsSupportLegacy062_HashU64(ctx, (uint64_t)length);
    if (length) CC_SHA256_Update(ctx, bytes, (CC_LONG)length);
}

// Deterministic SHA-256 over length-prefixed tree metadata. `includeIdentity`
// adds inode/mtime/ctime for source-stability checks; the shape variant omits
// them and is suitable for comparing a source with its copy. A digest keeps
// memory bounded and makes filenames containing delimiters unambiguous.
static inline NSString * _Nullable WQAppsSupportLegacy062_TreeSignature(NSString *path, BOOL includeIdentity,
                                                   BOOL * _Nullable exists,
                                                   NSString * _Nullable * _Nullable errorOut)
{
    struct stat rootStat;
    if (lstat(path.fileSystemRepresentation, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            return @"<missing>";
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return nil;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return nil;
    }
    NSError *listError = nil;
    if (![NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:&listError]) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return nil;
    }
    if (exists) *exists = YES;

    NSMutableArray<NSString *> *relativePaths = [NSMutableArray new];
    for (NSString *relative in [NSFileManager.defaultManager enumeratorAtPath:path])
        [relativePaths addObject:relative];
    [relativePaths sortUsingSelector:@selector(compare:)];

    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    for (NSString *relative in relativePaths) {
        NSString *item = [path stringByAppendingPathComponent:relative];
        struct stat itemStat;
        if (lstat(item.fileSystemRepresentation, &itemStat) != 0) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", relative];
            return nil;
        }
        unsigned type = (unsigned)(itemStat.st_mode & S_IFMT);
        const char *name = relative.UTF8String;
        NSUInteger nameLength = name ? strlen(name) : 0;
        if (!name) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot encode %@", relative];
            return nil;
        }
        uint8_t tag = includeIdentity ? 'I' : 'S';
        CC_SHA256_Update(&ctx, &tag, 1);
        WQAppsSupportLegacy062_HashBlob(&ctx, name, nameLength);
        WQAppsSupportLegacy062_HashU64(&ctx, type);
        WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)(itemStat.st_mode & 07777));
        if (includeIdentity) {
            WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_ino);
            WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_size);
            WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_mtimespec.tv_sec);
            WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_mtimespec.tv_nsec);
            WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_ctimespec.tv_sec);
            WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_ctimespec.tv_nsec);
        } else if (type == S_IFREG) {
            WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_size);
        } else if (type == S_IFLNK) {
            char target[PATH_MAX];
            ssize_t length = readlink(item.fileSystemRepresentation, target, sizeof(target) - 1);
            if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                return nil;
            }
            WQAppsSupportLegacy062_HashBlob(&ctx, target, (NSUInteger)length);
        }
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

// Unlike enumeratorAtPath:, reports directories that could not be enumerated.
static inline NSArray<NSString *> * _Nullable WQAppsSupportLegacy062_CompleteTreePaths(
    NSString *path, NSProgress * _Nullable progress, NSString * _Nullable * _Nullable errorOut)
{
    NSURL *root = [NSURL fileURLWithPath:path isDirectory:YES];
    __block NSError *scanError = nil;
    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
        enumeratorAtURL:root includingPropertiesForKeys:@[] options:0
        errorHandler:^BOOL(NSURL * _Nonnull url, NSError * _Nonnull error) {
            scanError = error;
            return NO;
        }];
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSURL *item in enumerator) {
        if (progress.cancelled) return nil;
        NSArray<NSString *> *components = item.pathComponents;
        NSUInteger depth = enumerator.level;
        if (!depth || depth >= components.count) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot enumerate %@", path.lastPathComponent];
            return nil;
        }
        NSRange relative = NSMakeRange(components.count - depth, depth);
        [paths addObject:[[components subarrayWithRange:relative] componentsJoinedByString:@"/"]];
    }
    if (!enumerator || scanError) {
        if (errorOut) *errorOut = scanError.localizedDescription ?: [NSString stringWithFormat:@"Cannot enumerate %@", path.lastPathComponent];
        return nil;
    }
    [paths sortUsingSelector:@selector(compare:)];
    return paths;
}

// One traversal that produces the identity signature, the shape signature and
// the total regular-file bytes. Byte-identical to calling
// WQAppsSupportLegacy062_TreeSignature(path, YES) and WQAppsSupportLegacy062_TreeSignature(path, NO)
// back to back, and to summing WQMBackupTreeSize over the same tree. Callers
// that need all three should use this instead of walking the tree repeatedly.
static inline BOOL WQAppsSupportLegacy062_TreeDigests(NSString *path, BOOL * _Nullable exists,
                                            NSString * _Nullable * _Nullable identityOut,
                                            NSString * _Nullable * _Nullable shapeOut,
                                            unsigned long long * _Nullable totalBytesOut,
                                            NSString * _Nullable * _Nullable errorOut)
{
    struct stat rootStat;
    if (lstat(path.fileSystemRepresentation, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            if (identityOut) *identityOut = @"<missing>";
            if (shapeOut) *shapeOut = @"<missing>";
            if (totalBytesOut) *totalBytesOut = 0;
            return YES;
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return NO;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return NO;
    }
    NSError *listError = nil;
    if (![NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:&listError]) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return NO;
    }
    if (exists) *exists = YES;

    NSArray<NSString *> *relativePaths = WQAppsSupportLegacy062_CompleteTreePaths(path, nil, errorOut);
    if (!relativePaths) return NO;

    CC_SHA256_CTX identityCtx, shapeCtx;
    CC_SHA256_Init(&identityCtx);
    CC_SHA256_Init(&shapeCtx);
    unsigned long long total = 0;
    for (NSString *relative in relativePaths) {
        NSString *item = [path stringByAppendingPathComponent:relative];
        struct stat itemStat;
        if (lstat(item.fileSystemRepresentation, &itemStat) != 0) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", relative];
            return NO;
        }
        uint64_t itemType = (uint64_t)(itemStat.st_mode & S_IFMT);
        const char *name = relative.UTF8String;
        NSUInteger nameLength = name ? strlen(name) : 0;
        if (!name) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot encode %@", relative];
            return NO;
        }

        uint8_t identityTag = 'I';
        CC_SHA256_Update(&identityCtx, &identityTag, 1);
        WQAppsSupportLegacy062_HashBlob(&identityCtx, name, nameLength);
        WQAppsSupportLegacy062_HashU64(&identityCtx, itemType);
        WQAppsSupportLegacy062_HashU64(&identityCtx, (uint64_t)(itemStat.st_mode & 07777));
        WQAppsSupportLegacy062_HashU64(&identityCtx, (uint64_t)itemStat.st_ino);
        WQAppsSupportLegacy062_HashU64(&identityCtx, (uint64_t)itemStat.st_size);
        WQAppsSupportLegacy062_HashU64(&identityCtx, (uint64_t)itemStat.st_mtimespec.tv_sec);
        WQAppsSupportLegacy062_HashU64(&identityCtx, (uint64_t)itemStat.st_mtimespec.tv_nsec);
        WQAppsSupportLegacy062_HashU64(&identityCtx, (uint64_t)itemStat.st_ctimespec.tv_sec);
        WQAppsSupportLegacy062_HashU64(&identityCtx, (uint64_t)itemStat.st_ctimespec.tv_nsec);

        uint8_t shapeTag = 'S';
        CC_SHA256_Update(&shapeCtx, &shapeTag, 1);
        WQAppsSupportLegacy062_HashBlob(&shapeCtx, name, nameLength);
        WQAppsSupportLegacy062_HashU64(&shapeCtx, itemType);
        WQAppsSupportLegacy062_HashU64(&shapeCtx, (uint64_t)(itemStat.st_mode & 07777));
        if (itemType == S_IFREG) {
            WQAppsSupportLegacy062_HashU64(&shapeCtx, (uint64_t)itemStat.st_size);
            total += (unsigned long long)itemStat.st_size;
        } else if (itemType == S_IFLNK) {
            char target[PATH_MAX];
            ssize_t length = readlink(item.fileSystemRepresentation, target, sizeof(target) - 1);
            if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                return NO;
            }
            WQAppsSupportLegacy062_HashBlob(&shapeCtx, target, (NSUInteger)length);
        }
    }

    unsigned char identityDigest[CC_SHA256_DIGEST_LENGTH];
    unsigned char shapeDigest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(identityDigest, &identityCtx);
    CC_SHA256_Final(shapeDigest, &shapeCtx);
    NSMutableString *identityHex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    NSMutableString *shapeHex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [identityHex appendFormat:@"%02x", identityDigest[i]];
        [shapeHex appendFormat:@"%02x", shapeDigest[i]];
    }
    if (identityOut) *identityOut = identityHex;
    if (shapeOut) *shapeOut = shapeHex;
    if (totalBytesOut) *totalBytesOut = total;
    return YES;
}

// Stable identity for a small regular file (the backup manifest): size, mtime,
// inode and the SHA-256 of its bytes. Comparing two fingerprints detects a
// manifest that was replaced between "verified" and "trusted".
static inline NSString * _Nullable WQAppsSupportLegacy062_FileFingerprint(NSString *path)
{
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return [NSString stringWithFormat:@"%llu:%lld:%ld:%llu:%@",
            (unsigned long long)st.st_size,
            (long long)st.st_mtimespec.tv_sec,
            (long)st.st_mtimespec.tv_nsec,
            (unsigned long long)st.st_ino,
            hex];
}

// Content-level digest for backup verification: metadata plus every regular
// file's bytes. Reading is streamed; a file that changes while it is hashed
// fails with an error rather than producing a torn digest.
// Content digest with an optional pacing hook: `consumeBytes` is called after
// each chunk is read, before the next read starts.
static inline NSString * _Nullable WQAppsSupportLegacy062_TreeContentSignatureCancellable(
    NSString *path, BOOL * _Nullable exists, void (^ _Nullable consumeBytes)(unsigned long long bytes),
    NSProgress * _Nullable progress, NSString * _Nullable * _Nullable errorOut)
{
    if (progress.cancelled) return nil;
    struct stat rootStat;
    if (lstat(path.fileSystemRepresentation, &rootStat) != 0) {
        if (errno == ENOENT) {
            if (exists) *exists = NO;
            return @"<missing>";
        }
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", path.lastPathComponent];
        return nil;
    }
    if (!S_ISDIR(rootStat.st_mode)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ is not a directory", path.lastPathComponent];
        return nil;
    }
    NSError *listError = nil;
    if (![NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:&listError]) {
        if (errorOut) *errorOut = listError.localizedDescription ?: [NSString stringWithFormat:@"Cannot read %@", path.lastPathComponent];
        return nil;
    }
    if (exists) *exists = YES;

    NSArray<NSString *> *relativePaths = WQAppsSupportLegacy062_CompleteTreePaths(path, progress, errorOut);
    if (!relativePaths) return nil;

    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint8_t buffer[65536];
    for (NSString *relative in relativePaths) {
        if (progress.cancelled) return nil;
        NSString *item = [path stringByAppendingPathComponent:relative];
        struct stat itemStat;
        if (lstat(item.fileSystemRepresentation, &itemStat) != 0) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect %@", relative];
            return nil;
        }
        const char *name = relative.UTF8String;
        if (!name) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot encode %@", relative];
            return nil;
        }
        uint8_t tag = 'C';
        CC_SHA256_Update(&ctx, &tag, 1);
        WQAppsSupportLegacy062_HashBlob(&ctx, name, strlen(name));
        WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)(itemStat.st_mode & S_IFMT));
        WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)(itemStat.st_mode & 07777));
        WQAppsSupportLegacy062_HashU64(&ctx, (uint64_t)itemStat.st_size);
        if (S_ISREG(itemStat.st_mode)) {
            int fd = open(item.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
            if (fd < 0) {
                if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot read %@", relative];
                return nil;
            }
            struct stat after;
            BOOL ok = fstat(fd, &after) == 0 && S_ISREG(after.st_mode) &&
                after.st_dev == itemStat.st_dev && after.st_ino == itemStat.st_ino;
            for (;;) {
                if (progress.cancelled) { close(fd); return nil; }
                if (!ok) break;
                ssize_t n = read(fd, buffer, sizeof(buffer));
                if (n < 0) {
                    if (errno == EINTR) continue;
                    ok = NO;
                    break;
                }
                if (n == 0) break;
                CC_SHA256_Update(&ctx, buffer, (CC_LONG)n);
                if (consumeBytes) consumeBytes((unsigned long long)n);
            }
            struct stat finalStat;
            if (ok && (fstat(fd, &finalStat) != 0 ||
                       finalStat.st_size != itemStat.st_size ||
                       finalStat.st_mtimespec.tv_sec != itemStat.st_mtimespec.tv_sec ||
                       finalStat.st_mtimespec.tv_nsec != itemStat.st_mtimespec.tv_nsec ||
                       finalStat.st_ctimespec.tv_sec != itemStat.st_ctimespec.tv_sec ||
                       finalStat.st_ctimespec.tv_nsec != itemStat.st_ctimespec.tv_nsec)) ok = NO;
            int err = errno;
            close(fd);
            if (!ok) {
                if (errorOut) *errorOut = [NSString stringWithFormat:@"%@ changed while it was read", relative];
                errno = err;
                return nil;
            }
        } else if (S_ISLNK(itemStat.st_mode)) {
            char target[PATH_MAX];
            ssize_t length = readlink(item.fileSystemRepresentation, target, sizeof(target) - 1);
            if (length < 0 || length >= (ssize_t)sizeof(target) - 1) {
                if (errorOut) *errorOut = [NSString stringWithFormat:@"Cannot inspect link %@", relative];
                return nil;
            }
            WQAppsSupportLegacy062_HashBlob(&ctx, target, (NSUInteger)length);
        }
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static inline NSString * _Nullable WQAppsSupportLegacy062_TreeContentSignaturePaced(
    NSString *path, BOOL * _Nullable exists, void (^ _Nullable consumeBytes)(unsigned long long bytes),
    NSString * _Nullable * _Nullable errorOut)
{
    return WQAppsSupportLegacy062_TreeContentSignatureCancellable(path, exists, consumeBytes, nil, errorOut);
}

static inline NSString * _Nullable WQAppsSupportLegacy062_TreeContentSignature(NSString *path, BOOL * _Nullable exists,
                                                                   NSString * _Nullable * _Nullable errorOut)
{
    return WQAppsSupportLegacy062_TreeContentSignaturePaced(path, exists, nil, errorOut);
}


static inline NSUInteger WQAppsSupportLegacy062_BackupSequence(NSString * _Nullable name)
{
    if (![name isKindOfClass:NSString.class] || !name.length) return 0;
    if ([name hasSuffix:@")"]) {
        NSRange open = [name rangeOfString:@" (" options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location + 3 < name.length) {
            NSString *digits = [name substringWithRange:NSMakeRange(open.location + 2, name.length - open.location - 3)];
            NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
            if (digits.length && [digits rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
                NSUInteger sequence = digits.integerValue;
                if (sequence > 0) return sequence;
            }
        }
    }
    return 1;
}

static inline NSComparisonResult WQAppsSupportLegacy062_CompareBackupMetadata(NSDate *dateA, NSUInteger sequenceA, NSString *nameA,
                                                              NSDate *dateB, NSUInteger sequenceB, NSString *nameB)
{
    NSComparisonResult dateOrder = [dateA compare:dateB];
    if (dateOrder != NSOrderedSame) return dateOrder;
    if (sequenceA < sequenceB) return NSOrderedAscending;
    if (sequenceA > sequenceB) return NSOrderedDescending;
    return [nameA compare:nameB options:NSNumericSearch];
}

typedef NS_ENUM(NSInteger, WQAppsSupportLegacy062_JournalState) {
    WQAppsSupportLegacy062_JournalMissing,
    WQAppsSupportLegacy062_JournalActive,
    WQAppsSupportLegacy062_JournalCommitted,
    WQAppsSupportLegacy062_JournalUnknown,
};

static inline WQAppsSupportLegacy062_JournalState WQAppsSupportLegacy062_JournalStateForDictionary(NSDictionary * _Nullable journal)
{
    if (![journal isKindOfClass:NSDictionary.class]) return WQAppsSupportLegacy062_JournalMissing;
    id state = journal[@"State"];
    if (![state isKindOfClass:NSString.class]) return WQAppsSupportLegacy062_JournalUnknown;
    if ([state isEqualToString:@"Active"]) return WQAppsSupportLegacy062_JournalActive;
    if ([state isEqualToString:@"Committed"]) return WQAppsSupportLegacy062_JournalCommitted;
    return WQAppsSupportLegacy062_JournalUnknown;
}

// A new restore may start only when no recovery is pending. A committed
// journal is safe to clean up and replace; an Active or unknown journal must
// be recovered or explicitly discarded first.
static inline BOOL WQAppsSupportLegacy062_JournalAllowsNewRestore(WQAppsSupportLegacy062_JournalState state,
                                                       NSString * _Nullable * _Nullable error)
{
    if (state == WQAppsSupportLegacy062_JournalActive) {
        if (error) *error = @"An interrupted restore is still active. Recover or discard it before starting another restore";
        return NO;
    }
    if (state == WQAppsSupportLegacy062_JournalUnknown) {
        if (error) *error = @"The existing restore recovery journal has an unknown state";
        return NO;
    }
    return YES;
}

NS_ASSUME_NONNULL_END
