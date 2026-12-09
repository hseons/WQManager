#import "WQMEncryptedBackup.h"
#import "WQMKeyStore.h"
#import "WQManager-Swift.h"
#import <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

NSErrorDomain const WQMEncryptedBackupErrorDomain = @"WQMEncryptedBackup";

static NSString *const kWQMHeaderFile = @"header.plist";
static NSString *const kWQMSummaryFile = @"summary.enc";
static NSString *const kWQMIndexFile = @"index.enc";
static NSString *const kWQMDataFolder = @"data";
static NSString *const kWQMCipher = @"AES-256-GCM-STREAM-1MiB";
static NSString *const kWQMWrapContext = @"WQManager backup key c1|";
static const NSUInteger kWQMMetadataIDLength = 16;

#pragma mark - Small helpers

static NSError *WQMEBError(WQMEncryptedBackupError code, NSString *path, NSError *underlying)
{
    NSMutableDictionary *info = [NSMutableDictionary new];
    if (path.length) info[NSFilePathErrorKey] = path;
    if (underlying) info[NSUnderlyingErrorKey] = underlying;
    return [NSError errorWithDomain:WQMEncryptedBackupErrorDomain code:code userInfo:info];
}

static NSError *WQMEBPosix(NSString *path)
{
    return WQMEBError(WQMEncryptedBackupErrorIO, path, [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]);
}

static NSData *WQMUTF8(NSString *string)
{
    return [string dataUsingEncoding:NSUTF8StringEncoding];
}

static NSString *WQMHexString(NSData *data)
{
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger index = 0; index < data.length; index++) [hex appendFormat:@"%02x", bytes[index]];
    return hex;
}

static BOOL WQMIsBlockID(NSString *blockID)
{
    if (blockID.length != 32) return NO;
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
    return [blockID rangeOfCharacterFromSet:hex.invertedSet].location == NSNotFound;
}

static NSData *WQMDerive(NSData *contentKey, NSString *label, NSData *identifier)
{
    NSMutableData *info = [WQMUTF8(label) mutableCopy];
    [info appendData:identifier];
    return [WQMCrypto hkdfWithKey:contentKey salt:NSData.data info:info length:32];
}

static BOOL WQMWriteAll(int fd, NSData *data)
{
    const uint8_t *bytes = data.bytes;
    NSUInteger left = data.length;
    while (left) {
        ssize_t wrote = write(fd, bytes, left);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) return NO;
        bytes += wrote;
        left -= (NSUInteger)wrote;
    }
    return YES;
}

/// Writes `data` next to `path`, flushes it, and renames it over `path`.
static BOOL WQMReplaceFile(NSString *path, NSData *data, NSError **error)
{
    NSString *temporary = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                           [NSString stringWithFormat:@".%@.tmp", NSUUID.UUID.UUIDString]];
    int fd = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    BOOL ok = fd >= 0 && WQMWriteAll(fd, data) && fsync(fd) == 0;
    if (fd >= 0) close(fd);
    if (ok) ok = rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
    if (!ok) {
        if (error) *error = WQMEBPosix(path);
        unlink(temporary.fileSystemRepresentation);
        return NO;
    }
    int directory = open(path.stringByDeletingLastPathComponent.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (directory >= 0) { (void)fsync(directory); close(directory); }
    return YES;
}

static NSData *WQMPlist(id object)
{
    return [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
}

static id WQMReadPlist(NSData *data)
{
    return data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
}

/// summary.enc and index.enc: a random 16-byte identifier, then the stream under a
/// key derived from it. A new identifier on every write: never the same key twice.
static NSData *WQMSealMetadata(id plist, NSString *label, NSData *contentKey, NSError **error)
{
    NSData *plain = WQMPlist(plist);
    NSData *identifier = [WQMCrypto randomBytes:kWQMMetadataIDLength error:error];
    if (!plain || !identifier) return nil;
    NSData *sealed = [WQMCrypto sealStream:plain key:WQMDerive(contentKey, label, identifier) error:error];
    if (!sealed) return nil;
    NSMutableData *out = [identifier mutableCopy];
    [out appendData:sealed];
    return out;
}

static id WQMOpenMetadata(NSString *path, NSString *label, NSData *contentKey, NSError **error)
{
    NSData *file = [NSData dataWithContentsOfFile:path];
    if (file.length <= kWQMMetadataIDLength) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, path.lastPathComponent, nil);
        return nil;
    }
    NSData *identifier = [file subdataWithRange:NSMakeRange(0, kWQMMetadataIDLength)];
    NSError *cryptoError = nil;
    NSData *plain = [WQMCrypto openStream:[file subdataWithRange:NSMakeRange(kWQMMetadataIDLength, file.length - kWQMMetadataIDLength)]
                                      key:WQMDerive(contentKey, label, identifier) error:&cryptoError];
    id plist = WQMReadPlist(plain);
    if (!plist) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, path.lastPathComponent, cryptoError);
        return nil;
    }
    return plist;
}

#pragma mark - Extended attributes and other metadata

static NSDictionary<NSString *, NSData *> *WQMReadXattrs(int fd)
{
    ssize_t size = flistxattr(fd, NULL, 0, 0);
    if (size <= 0) return @{};
    NSMutableData *names = [NSMutableData dataWithLength:(NSUInteger)size];
    size = flistxattr(fd, names.mutableBytes, names.length, 0);
    if (size <= 0) return @{};
    NSMutableDictionary *result = [NSMutableDictionary new];
    const char *cursor = names.bytes, *end = cursor + size;
    while (cursor < end) {
        ssize_t length = fgetxattr(fd, cursor, NULL, 0, 0, 0);
        if (length >= 0) {
            NSMutableData *value = [NSMutableData dataWithLength:(NSUInteger)length];
            if (fgetxattr(fd, cursor, value.mutableBytes, value.length, 0, 0) == length) result[@(cursor)] = value;
        }
        cursor += strlen(cursor) + 1;
    }
    return result;
}

static void WQMApplyAttributes(int fd, WQMEncryptedEntry *entry)
{
    for (NSString *name in entry.extendedAttributes) {
        NSData *value = entry.extendedAttributes[name];
        (void)fsetxattr(fd, name.UTF8String, value.bytes, value.length, 0, 0);
    }
    if (entry.protectionClass > 0) (void)fcntl(fd, F_SETPROTECTIONCLASS, (int)entry.protectionClass);
    (void)fchmod(fd, entry.mode & 07777);
    struct timespec times[2] = {{0, UTIME_OMIT}, {(time_t)entry.modifiedSeconds, entry.modifiedNanoseconds}};
    (void)futimens(fd, times);
}

#pragma mark - Entry

static NSString *const kWQMEntryPath = @"Path";
static NSString *const kWQMEntryType = @"Type";
static NSString *const kWQMEntrySize = @"Size";
static NSString *const kWQMEntrySeconds = @"MTime";
static NSString *const kWQMEntryNanoseconds = @"MTimeNs";
static NSString *const kWQMEntryMode = @"Mode";
static NSString *const kWQMEntryLink = @"Link";
static NSString *const kWQMEntryXattrs = @"XAttrs";
static NSString *const kWQMEntryProtection = @"Protection";
static NSString *const kWQMEntryBlock = @"Block";
static NSString *const kWQMEntryDigest = @"SHA256";

@implementation WQMEncryptedEntry

- (instancetype)init
{
    self = [super init];
    _extendedAttributes = @{};
    _protectionClass = -1;
    return self;
}

- (NSDictionary *)dictionary
{
    NSMutableDictionary *row = [@{kWQMEntryPath: self.path, kWQMEntryType: @(self.type), kWQMEntrySize: @(self.size),
                                  kWQMEntrySeconds: @(self.modifiedSeconds), kWQMEntryNanoseconds: @(self.modifiedNanoseconds),
                                  kWQMEntryMode: @(self.mode), kWQMEntryProtection: @(self.protectionClass)} mutableCopy];
    if (self.extendedAttributes.count) row[kWQMEntryXattrs] = self.extendedAttributes;
    if (self.linkTarget) row[kWQMEntryLink] = self.linkTarget;
    if (self.blockID) row[kWQMEntryBlock] = self.blockID;
    if (self.sha256) row[kWQMEntryDigest] = self.sha256;
    return row;
}

+ (instancetype)entryWithDictionary:(NSDictionary *)row
{
    if (![row isKindOfClass:NSDictionary.class] || ![row[kWQMEntryPath] isKindOfClass:NSString.class] ||
        ![row[kWQMEntryType] isKindOfClass:NSNumber.class]) return nil;
    WQMEncryptedEntry *entry = [WQMEncryptedEntry new];
    entry.path = row[kWQMEntryPath];
    entry.type = [row[kWQMEntryType] integerValue];
    entry.size = [row[kWQMEntrySize] unsignedLongLongValue];
    entry.modifiedSeconds = [row[kWQMEntrySeconds] longLongValue];
    entry.modifiedNanoseconds = [row[kWQMEntryNanoseconds] longValue];
    entry.mode = (unsigned short)[row[kWQMEntryMode] unsignedIntValue];
    entry.protectionClass = row[kWQMEntryProtection] ? [row[kWQMEntryProtection] integerValue] : -1;
    NSDictionary *xattrs = row[kWQMEntryXattrs];
    if (xattrs && ![xattrs isKindOfClass:NSDictionary.class]) return nil;
    for (id name in xattrs) {
        if (![name isKindOfClass:NSString.class] || ![xattrs[name] isKindOfClass:NSData.class]) return nil;
    }
    entry.extendedAttributes = xattrs ?: @{};
    entry.linkTarget = [row[kWQMEntryLink] isKindOfClass:NSString.class] ? row[kWQMEntryLink] : nil;
    entry.blockID = [row[kWQMEntryBlock] isKindOfClass:NSString.class] ? row[kWQMEntryBlock] : nil;
    entry.sha256 = [row[kWQMEntryDigest] isKindOfClass:NSData.class] ? row[kWQMEntryDigest] : nil;
    switch (entry.type) {
        case WQMEncryptedEntryTypeFile:
            if (!WQMIsBlockID(entry.blockID) || entry.sha256.length != 32) return nil;
            break;
        case WQMEncryptedEntryTypeLink:
            if (!entry.linkTarget.length) return nil;
            break;
        case WQMEncryptedEntryTypeDirectory:
            break;
        default:
            return nil;
    }
    return entry;
}

@end

#pragma mark - Backup

@interface WQMEncryptedBackup ()
@property (nonatomic, copy, readwrite) NSString *path;
@property (nonatomic, copy, readwrite) NSString *backupID;
@property (nonatomic, copy, readwrite) NSDictionary *summary;
@property (nonatomic, copy, readwrite) NSData *contentKey;
@property (nonatomic, copy) NSDictionary *header;
@end

@implementation WQMEncryptedBackup

+ (NSString *)libraryFolderName
{
    return @"_encrypted";
}

+ (BOOL)isSafeRelativePath:(NSString *)path
{
    if (!path.length || [path hasPrefix:@"/"] || [path hasSuffix:@"/"] || [path rangeOfString:@"//"].location != NSNotFound ||
        [path rangeOfString:@"\0"].location != NSNotFound) return NO;
    for (NSString *component in [path componentsSeparatedByString:@"/"]) {
        if (!component.length || [component isEqualToString:@"."] || [component isEqualToString:@".."]) return NO;
    }
    return YES;
}

+ (NSDictionary *)headerAtPath:(NSString *)path
{
    NSDictionary *header = WQMReadPlist([NSData dataWithContentsOfFile:[path stringByAppendingPathComponent:kWQMHeaderFile]]);
    if (![header isKindOfClass:NSDictionary.class] || ![header[@"Container"] isEqual:@1] ||
        ![header[@"Cipher"] isEqual:kWQMCipher] || ![header[@"BackupID"] isKindOfClass:NSString.class] ||
        ![header[@"KeyWraps"] isKindOfClass:NSArray.class]) return nil;
    return header;
}

+ (BOOL)isContainerAtPath:(NSString *)path
{
    return [self headerAtPath:path] != nil;
}

+ (NSDictionary *)deviceWrapIn:(NSDictionary *)header
{
    for (NSDictionary *wrap in header[@"KeyWraps"]) {
        if ([wrap isKindOfClass:NSDictionary.class] && [wrap[@"Kind"] isEqual:@"device"]) return wrap;
    }
    return nil;
}

+ (NSData *)deviceKeyIDAtPath:(NSString *)path
{
    NSData *keyID = [self deviceWrapIn:[self headerAtPath:path]][@"KeyID"];
    return [keyID isKindOfClass:NSData.class] ? keyID : nil;
}

+ (NSData *)wrapContext:(NSString *)backupID kind:(NSString *)kind
{
    return WQMUTF8([NSString stringWithFormat:@"%@%@|%@", kWQMWrapContext, backupID, kind]);
}

+ (NSDictionary *)wrapContentKey:(NSData *)contentKey backupID:(NSString *)backupID kind:(NSString *)kind
                     wrappingKey:(NSData *)wrappingKey fields:(NSDictionary *)fields error:(NSError **)error
{
    NSData *sealed = [WQMCrypto seal:contentKey key:wrappingKey authenticating:[self wrapContext:backupID kind:kind] error:error];
    if (!sealed) return nil;
    NSMutableDictionary *wrap = [fields mutableCopy] ?: [NSMutableDictionary new];
    wrap[@"Kind"] = kind;
    wrap[@"Nonce"] = [sealed subdataWithRange:NSMakeRange(0, 12)];
    wrap[@"Ciphertext"] = [sealed subdataWithRange:NSMakeRange(12, sealed.length - 12)];
    return wrap;
}

+ (NSData *)unwrapContentKey:(NSDictionary *)wrap backupID:(NSString *)backupID wrappingKey:(NSData *)wrappingKey
                       error:(NSError **)error
{
    NSData *nonce = wrap[@"Nonce"], *ciphertext = wrap[@"Ciphertext"];
    NSString *kind = wrap[@"Kind"];
    if (![nonce isKindOfClass:NSData.class] || nonce.length != 12 || ![ciphertext isKindOfClass:NSData.class] ||
        ![kind isKindOfClass:NSString.class]) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, kWQMHeaderFile, nil);
        return nil;
    }
    NSMutableData *sealed = [nonce mutableCopy];
    [sealed appendData:ciphertext];
    NSError *cryptoError = nil;
    NSData *key = [WQMCrypto open:sealed key:wrappingKey authenticating:[self wrapContext:backupID kind:kind] error:&cryptoError];
    if (key.length != 32) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, kWQMHeaderFile, cryptoError);
        return nil;
    }
    return key;
}

+ (instancetype)openAtPath:(NSString *)path deviceKey:(NSData *)deviceKey error:(NSError **)error
{
    NSDictionary *header = [self headerAtPath:path];
    NSDictionary *wrap = [self deviceWrapIn:header];
    if (!wrap) {
        if (error) *error = WQMEBError(header ? WQMEncryptedBackupErrorOtherKey : WQMEncryptedBackupErrorFormat, path, nil);
        return nil;
    }
    if (![wrap[@"KeyID"] isEqual:[WQMKeyStore keyIDForDeviceKey:deviceKey]]) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorOtherKey, path, nil);
        return nil;
    }
    NSData *contentKey = [self unwrapContentKey:wrap backupID:header[@"BackupID"] wrappingKey:deviceKey error:error];
    return contentKey ? [self openAtPath:path header:header contentKey:contentKey error:error] : nil;
}

+ (instancetype)openAtPath:(NSString *)path contentKey:(NSData *)contentKey error:(NSError **)error
{
    NSDictionary *header = [self headerAtPath:path];
    if (!header) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorFormat, path, nil);
        return nil;
    }
    return [self openAtPath:path header:header contentKey:contentKey error:error];
}

+ (instancetype)openAtPath:(NSString *)path header:(NSDictionary *)header contentKey:(NSData *)contentKey error:(NSError **)error
{
    NSDictionary *summary = WQMOpenMetadata([path stringByAppendingPathComponent:kWQMSummaryFile], @"summary:", contentKey, error);
    if (![summary isKindOfClass:NSDictionary.class]) {
        if (summary && error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, kWQMSummaryFile, nil);
        return nil;
    }
    WQMEncryptedBackup *backup = [WQMEncryptedBackup new];
    backup.path = path;
    backup.header = header;
    backup.backupID = header[@"BackupID"];
    backup.summary = summary;
    backup.contentKey = contentKey;
    return backup;
}

#pragma mark Writing

/// Adds `relative` (and everything under it) to `entries`, encrypting regular files
/// into `container`/data.
+ (BOOL)addPath:(NSString *)relative source:(NSString *)source container:(NSString *)container
     contentKey:(NSData *)contentKey entries:(NSMutableArray<NSDictionary *> *)entries
       progress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    NSString *full = [source stringByAppendingPathComponent:relative];
    struct stat info;
    if (lstat(full.fileSystemRepresentation, &info) != 0) {
        if (error) *error = WQMEBPosix(relative);
        return NO;
    }
    WQMEncryptedEntry *entry = [WQMEncryptedEntry new];
    entry.path = relative;
    entry.mode = info.st_mode & 07777;
    entry.modifiedSeconds = info.st_mtimespec.tv_sec;
    entry.modifiedNanoseconds = info.st_mtimespec.tv_nsec;

    if (S_ISLNK(info.st_mode)) {
        char target[PATH_MAX + 1];
        ssize_t length = readlink(full.fileSystemRepresentation, target, PATH_MAX);
        if (length <= 0) {
            if (error) *error = WQMEBPosix(relative);
            return NO;
        }
        target[length] = 0;
        entry.type = WQMEncryptedEntryTypeLink;
        entry.linkTarget = @(target);
        [entries addObject:entry.dictionary];
        return YES;
    }
    if (!S_ISDIR(info.st_mode) && !S_ISREG(info.st_mode)) return YES;   // sockets, pipes: nothing to keep

    int fd = open(full.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (S_ISDIR(info.st_mode) ? O_DIRECTORY : 0));
    if (fd < 0) {
        if (error) *error = WQMEBPosix(relative);
        return NO;
    }
    entry.extendedAttributes = WQMReadXattrs(fd);
    int protection = fcntl(fd, F_GETPROTECTIONCLASS);
    entry.protectionClass = protection > 0 ? protection : -1;

    if (S_ISDIR(info.st_mode)) {
        close(fd);
        entry.type = WQMEncryptedEntryTypeDirectory;
        [entries addObject:entry.dictionary];
        NSArray *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:full error:NULL]
                          sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *name in names) {
            if (![self addPath:[relative stringByAppendingPathComponent:name] source:source container:container
                    contentKey:contentKey entries:entries progress:progress error:error]) return NO;
        }
        return YES;
    }

    // A regular file: one data block under a fresh identifier and its own key.
    NSData *identifier = [WQMCrypto randomBytes:16 error:error];
    if (!identifier) { close(fd); return NO; }
    NSString *blockID = WQMHexString(identifier);
    NSString *folder = [[container stringByAppendingPathComponent:kWQMDataFolder] stringByAppendingPathComponent:[blockID substringToIndex:2]];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *blockPath = [folder stringByAppendingPathComponent:blockID];
    int out = open(blockPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (out < 0) {
        close(fd);
        if (error) *error = WQMEBPosix(relative);
        return NO;
    }
    NSData *digest = nil;
    NSError *cryptoError = nil;
    NSNumber *length = [WQMCrypto encryptStreamFrom:fd to:out key:WQMDerive(contentKey, @"file:", WQMUTF8(blockID))
                                             digest:&digest progress:progress error:&cryptoError];
    close(fd);
    BOOL closed = close(out) == 0;
    if (!length || !closed) {
        BOOL cancelled = [cryptoError.userInfo[NSDebugDescriptionErrorKey] isEqual:@"cancelled"];
        if (error) *error = WQMEBError(cancelled ? WQMEncryptedBackupErrorCancelled : WQMEncryptedBackupErrorIO, relative, cryptoError);
        return NO;
    }
    entry.type = WQMEncryptedEntryTypeFile;
    entry.size = length.unsignedLongLongValue;
    entry.blockID = blockID;
    entry.sha256 = digest;
    [entries addObject:entry.dictionary];
    return YES;
}

+ (NSString *)writeFromDirectory:(NSString *)source parts:(NSArray<NSString *> *)parts summary:(NSDictionary *)summary
                       deviceKey:(NSData *)deviceKey keyVersion:(NSUInteger)keyVersion library:(NSString *)library
                         staging:(NSString *)staging progress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *backupID = NSUUID.UUID.UUIDString;
    NSString *container = [staging stringByAppendingPathComponent:[@"Encrypt-" stringByAppendingString:backupID]];
    if (![manager createDirectoryAtPath:[container stringByAppendingPathComponent:kWQMDataFolder]
            withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    NSMutableData *contentKey = [[WQMCrypto randomBytes:32 error:error] mutableCopy];
    BOOL ok = contentKey != nil;
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray new];
    for (NSString *part in [parts sortedArrayUsingSelector:@selector(compare:)]) {
        if (!ok) break;
        if (![self isSafeRelativePath:part]) {
            if (error) *error = WQMEBError(WQMEncryptedBackupErrorUnsafePath, part, nil);
            ok = NO;
            break;
        }
        struct stat info;
        if (lstat([source stringByAppendingPathComponent:part].fileSystemRepresentation, &info) != 0) continue;
        ok = [self addPath:part source:source container:container contentKey:contentKey entries:entries
                  progress:progress error:error];
    }
    NSData *index = ok ? WQMSealMetadata(@{@"Version": @1, @"Entries": entries}, @"index:", contentKey, error) : nil;
    NSData *sealedSummary = index ? WQMSealMetadata(summary, @"summary:", contentKey, error) : nil;
    NSDictionary *wrap = sealedSummary ? [self wrapContentKey:contentKey backupID:backupID kind:@"device" wrappingKey:deviceKey
        fields:@{@"KeyVersion": @(keyVersion), @"KeyID": [WQMKeyStore keyIDForDeviceKey:deviceKey]} error:error] : nil;
    NSDictionary *header = @{@"Container": @1, @"BackupID": backupID, @"Cipher": kWQMCipher, @"KeyWraps": wrap ? @[wrap] : @[]};
    ok = wrap &&
        WQMReplaceFile([container stringByAppendingPathComponent:kWQMIndexFile], index, error) &&
        WQMReplaceFile([container stringByAppendingPathComponent:kWQMSummaryFile], sealedSummary, error) &&
        WQMReplaceFile([container stringByAppendingPathComponent:kWQMHeaderFile], WQMPlist(header), error);
    if (contentKey) [contentKey resetBytesInRange:NSMakeRange(0, contentKey.length)];
    NSString *folder = [library stringByAppendingPathComponent:self.libraryFolderName];
    NSString *final = [folder stringByAppendingPathComponent:backupID];
    if (ok && ![manager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) ok = NO;
    if (ok && rename(container.fileSystemRepresentation, final.fileSystemRepresentation) != 0) {
        if (error) *error = WQMEBPosix(final);
        ok = NO;
    }
    if (!ok) {
        [manager removeItemAtPath:container error:NULL];
        return nil;
    }
    int directory = open(folder.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (directory >= 0) { (void)fsync(directory); close(directory); }
    return final;
}

#pragma mark Reading

- (NSArray<WQMEncryptedEntry *> *)entriesWithError:(NSError **)error
{
    NSDictionary *index = WQMOpenMetadata([self.path stringByAppendingPathComponent:kWQMIndexFile], @"index:", self.contentKey, error);
    NSArray *rows = [index isKindOfClass:NSDictionary.class] ? index[@"Entries"] : nil;
    if (![rows isKindOfClass:NSArray.class]) {
        if (index && error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, kWQMIndexFile, nil);
        return nil;
    }
    NSMutableArray<WQMEncryptedEntry *> *entries = [NSMutableArray new];
    NSMutableSet<NSString *> *paths = [NSMutableSet new], *blocks = [NSMutableSet new], *links = [NSMutableSet new];
    for (NSDictionary *row in rows) {
        WQMEncryptedEntry *entry = [WQMEncryptedEntry entryWithDictionary:row];
        if (!entry) {
            if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, kWQMIndexFile, nil);
            return nil;
        }
        if (![WQMEncryptedBackup isSafeRelativePath:entry.path] || [paths containsObject:entry.path] ||
            (entry.blockID && [blocks containsObject:entry.blockID])) {
            if (error) *error = WQMEBError(WQMEncryptedBackupErrorUnsafePath, entry.path, nil);
            return nil;
        }
        [paths addObject:entry.path];
        if (entry.blockID) [blocks addObject:entry.blockID];
        if (entry.type == WQMEncryptedEntryTypeLink) [links addObject:entry.path];
        [entries addObject:entry];
    }
    // Nothing may be written through a link the backup itself makes.
    for (WQMEncryptedEntry *entry in entries) {
        NSString *parent = entry.path.stringByDeletingLastPathComponent;
        while (parent.length) {
            if ([links containsObject:parent]) {
                if (error) *error = WQMEBError(WQMEncryptedBackupErrorUnsafePath, entry.path, nil);
                return nil;
            }
            parent = parent.stringByDeletingLastPathComponent;
        }
    }
    return entries;
}

- (NSString *)blockPath:(NSString *)blockID
{
    return [[[self.path stringByAppendingPathComponent:kWQMDataFolder] stringByAppendingPathComponent:[blockID substringToIndex:2]]
            stringByAppendingPathComponent:blockID];
}

/// Decrypts one block to `output` (-1: check only) and holds it to the file table.
- (BOOL)decryptEntry:(WQMEncryptedEntry *)entry to:(int)output progress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    int input = open([self blockPath:entry.blockID].fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (input < 0) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, entry.path, nil);
        return NO;
    }
    NSData *digest = nil;
    NSError *cryptoError = nil;
    NSNumber *length = [WQMCrypto decryptStreamFrom:input to:output key:WQMDerive(self.contentKey, @"file:", WQMUTF8(entry.blockID))
                                             digest:&digest progress:progress error:&cryptoError];
    close(input);
    if (!length) {
        BOOL cancelled = [cryptoError.userInfo[NSDebugDescriptionErrorKey] isEqual:@"cancelled"];
        if (error) *error = WQMEBError(cancelled ? WQMEncryptedBackupErrorCancelled : WQMEncryptedBackupErrorDamaged, entry.path, cryptoError);
        return NO;
    }
    if (length.unsignedLongLongValue != entry.size || ![digest isEqualToData:entry.sha256]) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, entry.path, nil);
        return NO;
    }
    return YES;
}

- (BOOL)extractEntry:(WQMEncryptedEntry *)entry toPath:(NSString *)destination error:(NSError **)error
{
    if (entry.type != WQMEncryptedEntryTypeFile) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorFormat, entry.path, nil);
        return NO;
    }
    int output = open(destination.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (output < 0) {
        if (error) *error = WQMEBPosix(destination);
        return NO;
    }
    BOOL ok = [self decryptEntry:entry to:output progress:nil error:error];
    if (ok) WQMApplyAttributes(output, entry);
    if (close(output) != 0 && ok) {
        if (error) *error = WQMEBPosix(destination);
        ok = NO;
    }
    if (!ok) unlink(destination.fileSystemRepresentation);
    return ok;
}

- (BOOL)restoreToDirectory:(NSString *)destination progress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    NSArray<WQMEncryptedEntry *> *entries = [self entriesWithError:error];
    if (!entries) return NO;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray *existing = [manager contentsOfDirectoryAtPath:destination error:NULL];
    if (!existing || existing.count) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorIO, destination, nil);
        return NO;
    }
    NSArray<WQMEncryptedEntry *> *sorted = [entries sortedArrayUsingComparator:^NSComparisonResult(WQMEncryptedEntry *a, WQMEncryptedEntry *b) {
        return [a.path compare:b.path];
    }];
    // Folders first, then files, links last: nothing is written through a link.
    for (WQMEncryptedEntry *entry in sorted) {
        if (entry.type != WQMEncryptedEntryTypeDirectory) continue;
        if (![manager createDirectoryAtPath:[destination stringByAppendingPathComponent:entry.path]
                withIntermediateDirectories:YES attributes:nil error:NULL]) {
            if (error) *error = WQMEBPosix(entry.path);
            return NO;
        }
    }
    for (WQMEncryptedEntry *entry in sorted) {
        if (entry.type != WQMEncryptedEntryTypeFile) continue;
        NSString *target = [destination stringByAppendingPathComponent:entry.path];
        [manager createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
        int output = open(target.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (output < 0) {
            if (error) *error = WQMEBPosix(entry.path);
            return NO;
        }
        BOOL ok = [self decryptEntry:entry to:output progress:progress error:error];
        if (ok) WQMApplyAttributes(output, entry);
        if (close(output) != 0) ok = NO;
        if (!ok) return NO;
    }
    for (WQMEncryptedEntry *entry in sorted) {
        if (entry.type != WQMEncryptedEntryTypeLink) continue;
        NSString *target = [destination stringByAppendingPathComponent:entry.path];
        [manager createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
        if (symlink(entry.linkTarget.fileSystemRepresentation, target.fileSystemRepresentation) != 0) {
            if (error) *error = WQMEBPosix(entry.path);
            return NO;
        }
        struct timespec times[2] = {{0, UTIME_OMIT}, {(time_t)entry.modifiedSeconds, entry.modifiedNanoseconds}};
        (void)utimensat(AT_FDCWD, target.fileSystemRepresentation, times, AT_SYMLINK_NOFOLLOW);
    }
    // Folder attributes last, deepest first: writing inside changes a folder's time.
    for (WQMEncryptedEntry *entry in sorted.reverseObjectEnumerator) {
        if (entry.type != WQMEncryptedEntryTypeDirectory) continue;
        int fd = open([destination stringByAppendingPathComponent:entry.path].fileSystemRepresentation,
                      O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;
        WQMApplyAttributes(fd, entry);
        close(fd);
    }
    return YES;
}

- (BOOL)verifyWithProgress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    NSArray<WQMEncryptedEntry *> *entries = [self entriesWithError:error];
    if (!entries) return NO;
    NSMutableSet<NSString *> *listed = [NSMutableSet new];
    for (WQMEncryptedEntry *entry in entries) {
        if (entry.blockID) [listed addObject:entry.blockID];
    }
    // Every block on disk must be listed, in its own subfolder.
    NSString *data = [self.path stringByAppendingPathComponent:kWQMDataFolder];
    for (NSString *folder in [NSFileManager.defaultManager contentsOfDirectoryAtPath:data error:NULL] ?: @[]) {
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[data stringByAppendingPathComponent:folder] error:NULL] ?: @[]) {
            if (![listed containsObject:name] || ![[name substringToIndex:MIN((NSUInteger)2, name.length)] isEqualToString:folder]) {
                if (error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, [kWQMDataFolder stringByAppendingPathComponent:name], nil);
                return NO;
            }
        }
    }
    for (WQMEncryptedEntry *entry in entries) {
        if (entry.type != WQMEncryptedEntryTypeFile) continue;
        if (![self decryptEntry:entry to:-1 progress:progress error:error]) return NO;
    }
    return YES;
}

#pragma mark Changing

- (BOOL)replaceSummary:(NSDictionary *)summary error:(NSError **)error
{
    NSData *sealed = WQMSealMetadata(summary, @"summary:", self.contentKey, error);
    if (!sealed || !WQMReplaceFile([self.path stringByAppendingPathComponent:kWQMSummaryFile], sealed, error)) return NO;
    self.summary = summary;
    return YES;
}

- (BOOL)replaceKeyWraps:(NSArray<NSDictionary *> *)wraps error:(NSError **)error
{
    if (!wraps.count) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorFormat, kWQMHeaderFile, nil);
        return NO;
    }
    NSMutableDictionary *header = [self.header mutableCopy];
    header[@"KeyWraps"] = wraps;
    if (!WQMReplaceFile([self.path stringByAppendingPathComponent:kWQMHeaderFile], WQMPlist(header), error)) return NO;
    self.header = header;
    return YES;
}

- (NSData *)fingerprint
{
    NSMutableData *both = [[NSData dataWithContentsOfFile:[self.path stringByAppendingPathComponent:kWQMHeaderFile]] mutableCopy];
    NSData *summary = [NSData dataWithContentsOfFile:[self.path stringByAppendingPathComponent:kWQMSummaryFile]];
    if (!both || !summary) return nil;
    [both appendData:summary];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(both.bytes, (CC_LONG)both.length, digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

@end
