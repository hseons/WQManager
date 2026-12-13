#import "WQMEncryptedBackup.h"
#import "WQMKeyStore.h"
#import "WQMFileCopy.h"
#import "WQManager-Swift.h"
#import <CommonCrypto/CommonDigest.h>
#include <TargetConditionals.h>
#include <dirent.h>
#include <mach/mach_time.h>
#import <Security/Security.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <sys/attr.h>
#include <unistd.h>

NSErrorDomain const WQMEncryptedBackupErrorDomain = @"WQMEncryptedBackup";

static NSString *const kWQMHeaderFile = @"header.plist";
static NSString *const kWQMSummaryFile = @"summary.enc";
static NSString *const kWQMIndexFile = @"index.enc";
static NSString *const kWQMDataFolder = @"data";
static NSString *const kWQMCipher = @"AES-256-GCM-STREAM-1MiB";
static NSString *const kWQMWrapContext = @"WQManager backup key c1|";
static void (^gWQMBeforeVerifyHook)(NSString *);
static BOOL (^gWQMAttributeFailureHook)(NSString *);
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

/// A new file in protection class C (until first unlock). What goes into a container is
/// already our own AES-GCM ciphertext; class B, which a CompleteUnlessOpen folder would
/// hand down, costs about 40 ms per new file on a device (docs/BACKUP_ENCRYPTION_PLAN.md
/// §12.5). Where classes are not supported (macOS tests), a plain open.
static int WQMCreateClassC(NSString *path)
{
#if TARGET_OS_IPHONE
    const int classC = 3;   // NSFileProtectionCompleteUntilFirstUserAuthentication
    int fd = open_dprotected_np(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                                classC, 0, 0600);
    if (fd >= 0 || errno == EEXIST) return fd;
#endif
    return open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
}

/// Flushed to the storage itself, not only to the drive's cache, where supported.
static BOOL WQMFullSync(int fd)
{
    return fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0;
}

/// Writes `data` next to `path`, flushes it, and renames it over `path`.
static BOOL WQMReplaceFile(NSString *path, NSData *data, NSError **error)
{
    NSString *temporary = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                           [NSString stringWithFormat:@".%@.tmp", NSUUID.UUID.UUIDString]];
    int fd = WQMCreateClassC(temporary);
    BOOL ok = fd >= 0 && WQMWriteAll(fd, data) && WQMFullSync(fd);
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

/// Makes `relative` under `root`, with any folder above it that is missing, each under
/// exactly the name the file table gives (WQMExactPath). `made` remembers what is there.
static BOOL WQMMakeDirectories(NSString *root, NSString *relative, NSMutableSet<NSString *> *made)
{
    if (!relative.length || [made containsObject:relative]) return YES;
    NSString *path = root, *done = @"";
    for (NSString *component in [relative componentsSeparatedByString:@"/"]) {
        path = [path stringByAppendingPathComponent:component];
        done = done.length ? [NSString stringWithFormat:@"%@/%@", done, component] : component;
        if ([made containsObject:done]) continue;
        if (mkdir(WQMExactPath(path), 0755) != 0 && errno != EEXIST) return NO;
        [made addObject:done];
    }
    return YES;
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

/// Sets what the file table recorded; NO when any of it could not be set (each is
/// still tried).
/// User flags worth keeping. Immutable and append-only are left out: with them the copy
/// in staging could not be written or removed.
static const unsigned int kWQMKeptFlags = UF_NODUMP | UF_HIDDEN | UF_OPAQUE;

static BOOL WQMApplyAttributes(int fd, WQMEncryptedEntry *entry)
{
    BOOL ok = YES;
    for (NSString *name in entry.extendedAttributes) {
        NSData *value = entry.extendedAttributes[name];
        if (fsetxattr(fd, name.UTF8String, value.bytes, value.length, 0, 0) != 0) ok = NO;
    }
    if (entry.protectionClass > 0 && fcntl(fd, F_SETPROTECTIONCLASS, (int)entry.protectionClass) != 0) ok = NO;
    if (fchmod(fd, entry.mode & 07777) != 0) ok = NO;
    struct timespec times[2] = {{0, UTIME_OMIT}, {(time_t)entry.modifiedSeconds, entry.modifiedNanoseconds}};
    if (futimens(fd, times) != 0) ok = NO;
    // After the modification time: setting that earlier than the creation time moves the
    // creation time with it.
    if (entry.createdSeconds > 0) {
        struct attrlist list = {0};
        list.bitmapcount = ATTR_BIT_MAP_COUNT;
        list.commonattr = ATTR_CMN_CRTIME;
        struct timespec created = {(time_t)entry.createdSeconds, entry.createdNanoseconds};
        if (fsetattrlist(fd, &list, &created, sizeof(created), 0) != 0) ok = NO;
    }
    // Last: a flag can change what may still be done to the file.
    if (entry.flags & kWQMKeptFlags) {
        struct stat now;
        if (fstat(fd, &now) != 0 || fchflags(fd, (now.st_flags & ~kWQMKeptFlags) | (entry.flags & kWQMKeptFlags)) != 0) ok = NO;
    }
    if (gWQMAttributeFailureHook && gWQMAttributeFailureHook(entry.path)) ok = NO;
    return ok;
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
static NSString *const kWQMEntryFlags = @"Flags";
static NSString *const kWQMEntryCreated = @"BTime";
static NSString *const kWQMEntryCreatedNanoseconds = @"BTimeNs";

@implementation WQMEncryptedBackupStats
@end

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
    // Only when there is something: older readers ignore unknown keys, older containers lack them.
    if (self.flags) row[kWQMEntryFlags] = @(self.flags);
    if (self.createdSeconds > 0) {
        row[kWQMEntryCreated] = @(self.createdSeconds);
        row[kWQMEntryCreatedNanoseconds] = @(self.createdNanoseconds);
    }
    return row;
}

+ (instancetype)entryWithDictionary:(NSDictionary *)row
{
    if (![row isKindOfClass:NSDictionary.class] || ![row[kWQMEntryPath] isKindOfClass:NSString.class] ||
        ![row[kWQMEntryType] isKindOfClass:NSNumber.class]) return nil;
    // A package from elsewhere may hold anything here: a value that is not a number would be
    // sent a number's message below.
    for (NSString *key in @[kWQMEntrySize, kWQMEntrySeconds, kWQMEntryNanoseconds, kWQMEntryMode, kWQMEntryProtection]) {
        if (row[key] && ![row[key] isKindOfClass:NSNumber.class]) return nil;
    }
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
    entry.flags = [row[kWQMEntryFlags] isKindOfClass:NSNumber.class] ? [row[kWQMEntryFlags] unsignedIntValue] & kWQMKeptFlags : 0;
    entry.createdSeconds = [row[kWQMEntryCreated] isKindOfClass:NSNumber.class] ? [row[kWQMEntryCreated] longLongValue] : 0;
    entry.createdNanoseconds = [row[kWQMEntryCreatedNanoseconds] isKindOfClass:NSNumber.class] ? [row[kWQMEntryCreatedNanoseconds] longValue] : 0;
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

/// One regular file waiting to be encrypted: where it is and the row it becomes.
@interface WQMPendingFile : NSObject
@property (nonatomic, copy) NSString *relative;
@property (nonatomic) NSUInteger row;
@property (nonatomic) struct stat info;
@end
@implementation WQMPendingFile
@end

#pragma mark - Backup

@interface WQMEncryptedBackup ()
@property (nonatomic, copy, readwrite) NSString *path;
@property (nonatomic, copy, readwrite) NSString *backupID;
@property (nonatomic, copy, readwrite) NSDictionary *summary;
@property (nonatomic, copy, readwrite) NSData *contentKey;   // stored wipeable, see the accessors
@property (nonatomic, copy) NSDictionary *header;
@end

@implementation WQMEncryptedBackup
@synthesize contentKey = _contentKey;

// K is held once, in memory this object wipes when it goes (§10.2); what -contentKey
// hands out is a copy for the caller to use and let go.
- (void)setContentKey:(NSData *)contentKey
{
    _contentKey = [contentKey mutableCopy];
}

- (NSData *)contentKey
{
    return [_contentKey copy];
}

- (void)dealloc
{
    NSMutableData *held = (NSMutableData *)_contentKey;
    if ([held isKindOfClass:NSMutableData.class]) [held resetBytesInRange:NSMakeRange(0, held.length)];
}

+ (NSString *)libraryFolderName
{
    return @"_encrypted";
}

+ (void)setAttributeFailureHookForTesting:(BOOL (^)(NSString *))hook
{
    gWQMAttributeFailureHook = [hook copy];
}

+ (void)setBeforeVerifyHookForTesting:(void (^)(NSString *))hook
{
    gWQMBeforeVerifyHook = [hook copy];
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
    // The BackupID becomes a folder name in the library: only the UUID this app writes, so a
    // header from elsewhere cannot name another place ("../…").
    NSString *backupID = header[@"BackupID"];
    if (![[[NSUUID alloc] initWithUUIDString:backupID].UUIDString isEqualToString:backupID]) return nil;
    return header;
}

+ (BOOL)isContainerAtPath:(NSString *)path
{
    return [self headerAtPath:path] != nil;
}

/// The device wrap sealed with the key `keyID` names; the first device wrap when it is nil.
/// There are two while the key is being switched (-handOverContainerAtPath:…).
+ (NSDictionary *)deviceWrapIn:(NSDictionary *)header keyID:(NSData *)keyID
{
    for (NSDictionary *wrap in header[@"KeyWraps"]) {
        if (![wrap isKindOfClass:NSDictionary.class] || ![wrap[@"Kind"] isEqual:@"device"]) continue;
        if (!keyID || [wrap[@"KeyID"] isEqual:keyID]) return wrap;
    }
    return nil;
}

+ (NSData *)deviceKeyIDAtPath:(NSString *)path
{
    return [self deviceKeyIDsAtPath:path].firstObject;
}

+ (NSArray<NSData *> *)deviceKeyIDsAtPath:(NSString *)path
{
    NSMutableArray<NSData *> *identifiers = [NSMutableArray new];
    for (NSDictionary *wrap in [self headerAtPath:path][@"KeyWraps"]) {
        if (![wrap isKindOfClass:NSDictionary.class] || ![wrap[@"Kind"] isEqual:@"device"]) continue;
        if ([wrap[@"KeyID"] isKindOfClass:NSData.class]) [identifiers addObject:wrap[@"KeyID"]];
    }
    return identifiers;
}

+ (NSArray<NSNumber *> *)deviceKeyVersionsAtPath:(NSString *)path
{
    NSMutableArray<NSNumber *> *versions = [NSMutableArray new];
    for (NSDictionary *wrap in [self headerAtPath:path][@"KeyWraps"]) {
        if (![wrap isKindOfClass:NSDictionary.class] || ![wrap[@"Kind"] isEqual:@"device"]) continue;
        [versions addObject:[wrap[@"KeyVersion"] isKindOfClass:NSNumber.class] ? wrap[@"KeyVersion"] : @0];
    }
    return versions;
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
    // The wrap of this very key: while the key is being switched there is one of each.
    NSDictionary *wrap = header ? [self deviceWrapIn:header keyID:[WQMKeyStore keyIDForDeviceKey:deviceKey]] : nil;
    if (!wrap) {
        if (error) *error = WQMEBError(header ? WQMEncryptedBackupErrorOtherKey : WQMEncryptedBackupErrorFormat, path, nil);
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

#pragma mark Switching the device key

+ (WQMKeyHandover)handOverContainerAtPath:(NSString *)path fromDeviceKey:(NSData *)oldKey toDeviceKey:(NSData *)newKey
                               keyVersion:(NSUInteger)keyVersion error:(NSError **)error
{
    NSDictionary *header = [self headerAtPath:path];
    if (!header) {
        // It was a container when it was listed: unreadable now is not "nothing to hand over".
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorIO, path, nil);
        return WQMKeyHandoverFailed;
    }
    NSData *newID = [WQMKeyStore keyIDForDeviceKey:newKey];
    if ([self deviceWrapIn:header keyID:newID]) return WQMKeyHandoverAlreadyThere;
    NSDictionary *old = [self deviceWrapIn:header keyID:[WQMKeyStore keyIDForDeviceKey:oldKey]];
    NSData *contentKey = old ? [self unwrapContentKey:old backupID:header[@"BackupID"] wrappingKey:oldKey error:NULL] : nil;
    // Another key's, or a wrap that does not authenticate: the old key never opened this one.
    if (!contentKey) return WQMKeyHandoverNotOpened;
    NSDictionary *wrap = [self wrapContentKey:contentKey backupID:header[@"BackupID"] kind:@"device" wrappingKey:newKey
                                       fields:@{@"KeyVersion": @(keyVersion), @"KeyID": newID} error:error];
    if (!wrap) return WQMKeyHandoverFailed;
    // The new one first (it is "the" device wrap to whoever asks for one); the old one stays.
    NSMutableArray *wraps = [NSMutableArray arrayWithObject:wrap];
    [wraps addObjectsFromArray:header[@"KeyWraps"]];
    NSMutableDictionary *rewritten = [header mutableCopy];
    rewritten[@"KeyWraps"] = wraps;
    return WQMReplaceFile([path stringByAppendingPathComponent:kWQMHeaderFile], WQMPlist(rewritten), error)
        ? WQMKeyHandoverAdded : WQMKeyHandoverFailed;
}

+ (BOOL)removeDeviceWrapsAtPath:(NSString *)path where:(BOOL (^)(NSDictionary *))superseded
                        changed:(BOOL *)changed error:(NSError **)error
{
    if (changed) *changed = NO;
    NSDictionary *header = [self headerAtPath:path];
    if (!header) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorFormat, path, nil);
        return NO;
    }
    NSArray *wraps = header[@"KeyWraps"];
    NSMutableArray *kept = [NSMutableArray new];
    BOOL deviceKept = NO;
    for (NSDictionary *wrap in wraps) {
        BOOL device = [wrap isKindOfClass:NSDictionary.class] && [wrap[@"Kind"] isEqual:@"device"];
        if (device && superseded(wrap)) continue;
        deviceKept = deviceKept || device;
        [kept addObject:wrap];
    }
    // Never the last device wrap, and nothing to write when nothing goes.
    if (!deviceKept || kept.count == wraps.count) return YES;
    NSMutableDictionary *rewritten = [header mutableCopy];
    rewritten[@"KeyWraps"] = kept;
    if (!WQMReplaceFile([path stringByAppendingPathComponent:kWQMHeaderFile], WQMPlist(rewritten), error)) return NO;
    if (changed) *changed = YES;
    return YES;
}

#pragma mark Writing

static double WQMSeconds(uint64_t start)
{
    static mach_timebase_info_data_t timebase;
    if (!timebase.denom) mach_timebase_info(&timebase);
    return (double)(mach_absolute_time() - start) * timebase.numer / timebase.denom / 1e9;
}

/// Lists `relative` and everything under it in path order. Folders and links are
/// finished rows; files are left for the encryption pass.
+ (BOOL)walkPath:(NSString *)relative source:(NSString *)source rows:(NSMutableArray *)rows
           files:(NSMutableArray<WQMPendingFile *> *)files error:(NSError **)error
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
    entry.flags = info.st_flags & kWQMKeptFlags;
    entry.createdSeconds = info.st_birthtimespec.tv_sec;
    entry.createdNanoseconds = info.st_birthtimespec.tv_nsec;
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
        [rows addObject:entry.dictionary];
        return YES;
    }
    if (S_ISREG(info.st_mode)) {
        WQMPendingFile *file = [WQMPendingFile new];
        file.relative = relative;
        file.row = rows.count;
        file.info = info;
        [files addObject:file];
        [rows addObject:NSNull.null];
        return YES;
    }
    if (!S_ISDIR(info.st_mode)) return YES;   // sockets, pipes: nothing to keep
    int fd = open(full.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) {
        if (error) *error = WQMEBPosix(relative);
        return NO;
    }
    entry.extendedAttributes = WQMReadXattrs(fd);
    int protection = fcntl(fd, F_GETPROTECTIONCLASS);
    entry.protectionClass = protection > 0 ? protection : -1;
    close(fd);
    entry.type = WQMEncryptedEntryTypeDirectory;
    [rows addObject:entry.dictionary];
    // A folder that cannot be listed is an error: taken as empty, the backup would be
    // written, checked against its own file table and published without what is in it.
    NSError *listError = nil;
    NSArray *listed = [NSFileManager.defaultManager contentsOfDirectoryAtPath:full error:&listError];
    if (!listed) {
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorIO, relative, listError);
        return NO;
    }
    NSArray *names = [listed sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *name in names) {
        if (![self walkPath:[relative stringByAppendingPathComponent:name] source:source rows:rows files:files error:error]) return NO;
    }
    return YES;
}

/// One regular file into one data block under a fresh identifier and its own key.
+ (NSDictionary *)encryptFile:(WQMPendingFile *)file source:(NSString *)source data:(NSString *)data
                   contentKey:(NSData *)contentKey progress:(BOOL (^)(int64_t))progress
                        stats:(WQMEncryptedBackupStats *)stats error:(NSError **)error
{
    uint64_t start = mach_absolute_time();
    int fd = open([source stringByAppendingPathComponent:file.relative].fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        if (error) *error = WQMEBPosix(file.relative);
        return nil;
    }
    WQMEncryptedEntry *entry = [WQMEncryptedEntry new];
    entry.path = file.relative;
    entry.mode = file.info.st_mode & 07777;
    entry.modifiedSeconds = file.info.st_mtimespec.tv_sec;
    entry.modifiedNanoseconds = file.info.st_mtimespec.tv_nsec;
    entry.flags = file.info.st_flags & kWQMKeptFlags;
    entry.createdSeconds = file.info.st_birthtimespec.tv_sec;
    entry.createdNanoseconds = file.info.st_birthtimespec.tv_nsec;
    entry.extendedAttributes = WQMReadXattrs(fd);
    int protection = fcntl(fd, F_GETPROTECTIONCLASS);
    entry.protectionClass = protection > 0 ? protection : -1;
    uint8_t random[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(random), random) != errSecSuccess) {
        close(fd);
        if (error) *error = WQMEBError(WQMEncryptedBackupErrorIO, file.relative, nil);
        return nil;
    }
    NSString *blockID = WQMHexString([NSData dataWithBytes:random length:sizeof(random)]);
    double opened = WQMSeconds(start);
    start = mach_absolute_time();
    NSString *blockPath = [[data stringByAppendingPathComponent:[blockID substringToIndex:2]] stringByAppendingPathComponent:blockID];
    int out = WQMCreateClassC(blockPath);
    if (out < 0) {
        close(fd);
        if (error) *error = WQMEBPosix(file.relative);
        return nil;
    }
    double created = WQMSeconds(start);
    start = mach_absolute_time();
    NSData *digest = nil;
    NSError *cryptoError = nil;
    NSNumber *length = [WQMCrypto encryptStreamFrom:fd to:out key:WQMDerive(contentKey, @"file:", WQMUTF8(blockID))
                                             digest:&digest progress:progress error:&cryptoError];
    close(fd);
    // On the storage before the plaintext copy can go (§12.5); the metadata written
    // last is fully flushed, which takes these with it.
    BOOL synced = !length || fsync(out) == 0;
    BOOL closed = close(out) == 0 && synced;   // closed whether or not the sync worked
    double encrypted = WQMSeconds(start);
    if (!length || !closed) {
        BOOL cancelled = [cryptoError.userInfo[NSDebugDescriptionErrorKey] isEqual:@"cancelled"];
        if (error) *error = WQMEBError(cancelled ? WQMEncryptedBackupErrorCancelled : WQMEncryptedBackupErrorIO, file.relative, cryptoError);
        return nil;
    }
    entry.type = WQMEncryptedEntryTypeFile;
    entry.size = length.unsignedLongLongValue;
    entry.blockID = blockID;
    entry.sha256 = digest;
    @synchronized (stats) {
        stats.files += 1;
        stats.bytes += entry.size;
        stats.openSeconds += opened;
        stats.createSeconds += created;
        stats.encryptSeconds += encrypted;
    }
    return entry.dictionary;
}

+ (NSString *)writeFromDirectory:(NSString *)source parts:(NSArray<NSString *> *)parts summary:(NSDictionary *)summary
                       deviceKey:(NSData *)deviceKey keyVersion:(NSUInteger)keyVersion library:(NSString *)library
                         staging:(NSString *)staging stats:(WQMEncryptedBackupStats *)givenStats
                        progress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    NSString *folder = [library stringByAppendingPathComponent:self.libraryFolderName];
    return [self writeFromDirectory:source parts:parts summary:summary wrapKind:@"device" wrappingKey:deviceKey
                         wrapFields:@{@"KeyVersion": @(keyVersion), @"KeyID": [WQMKeyStore keyIDForDeviceKey:deviceKey]}
                        destination:^NSString *(NSString *backupID) { return [folder stringByAppendingPathComponent:backupID]; }
                            staging:staging stats:givenStats progress:progress error:error];
}

+ (NSString *)writeFromDirectory:(NSString *)source parts:(NSArray<NSString *> *)parts summary:(NSDictionary *)summary
                        wrapKind:(NSString *)wrapKind wrappingKey:(NSData *)wrappingKey wrapFields:(NSDictionary *)wrapFields
                     destination:(NSString *(^)(NSString *backupID))destination
                         staging:(NSString *)staging stats:(WQMEncryptedBackupStats *)givenStats
                        progress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    uint64_t wallStart = mach_absolute_time();
    WQMEncryptedBackupStats *stats = givenStats ?: [WQMEncryptedBackupStats new];
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *backupID = NSUUID.UUID.UUIDString;
    NSString *container = [staging stringByAppendingPathComponent:[@"Encrypt-" stringByAppendingString:backupID]];
    NSString *data = [container stringByAppendingPathComponent:kWQMDataFolder];
    if (![manager createDirectoryAtPath:data withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    // All 256 block folders up front, not one check per file.
    for (unsigned folder = 0; folder < 256; folder++) {
        mkdir([data stringByAppendingPathComponent:[NSString stringWithFormat:@"%02x", folder]].fileSystemRepresentation, 0700);
    }
    NSMutableData *contentKey = [[WQMCrypto randomBytes:32 error:error] mutableCopy];
    BOOL ok = contentKey != nil;

    uint64_t walkStart = mach_absolute_time();
    NSMutableArray *rows = [NSMutableArray new];
    NSMutableArray<WQMPendingFile *> *files = [NSMutableArray new];
    for (NSString *part in [parts sortedArrayUsingSelector:@selector(compare:)]) {
        if (!ok) break;
        if (![self isSafeRelativePath:part]) {
            if (error) *error = WQMEBError(WQMEncryptedBackupErrorUnsafePath, part, nil);
            ok = NO;
            break;
        }
        struct stat info;
        if (lstat([source stringByAppendingPathComponent:part].fileSystemRepresentation, &info) != 0) {
            if (errno == ENOENT) continue;   // the app has no such folder: simply absent
            if (error) *error = WQMEBPosix(part);
            ok = NO;
            break;
        }
        ok = [self walkPath:part source:source rows:rows files:files error:error];
    }
    stats.walkSeconds = WQMSeconds(walkStart);

    // Files in parallel, each worker taking every width-th file; rows keep path order.
    // Progress (pacing) is called by one worker at a time.
    NSUInteger width = MIN((NSUInteger)4, MAX((NSUInteger)1, NSProcessInfo.processInfo.activeProcessorCount));
    stats.width = width;
    __block BOOL failed = !ok;
    __block NSError *firstError = nil;
    NSObject *progressLock = [NSObject new];
    BOOL (^serialProgress)(int64_t) = progress ? ^BOOL(int64_t bytes) {
        if (failed) return NO;
        @synchronized (progressLock) {
            uint64_t paced = mach_absolute_time();
            BOOL go = progress(bytes);
            double waited = WQMSeconds(paced);
            @synchronized (stats) { stats.progressSeconds += waited; }
            return go;
        }
    } : ^BOOL(int64_t bytes) { return !failed; };
    uint64_t encryptStart = mach_absolute_time();
    if (ok && files.count) {
        dispatch_apply(width, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t worker) {
            for (NSUInteger index = worker; index < files.count && !failed; index += width) {
                @autoreleasepool {
                    NSError *fileError = nil;
                    NSDictionary *row = [self encryptFile:files[index] source:source data:data contentKey:contentKey
                                                 progress:serialProgress stats:stats error:&fileError];
                    @synchronized (rows) {
                        if (row) {
                            rows[files[index].row] = row;
                        } else if (!failed) {
                            failed = YES;
                            firstError = fileError;
                        }
                    }
                }
            }
        });
    }
    stats.encryptWallSeconds = WQMSeconds(encryptStart);
    if (failed && ok) {
        ok = NO;
        if (error) *error = firstError ?: WQMEBError(WQMEncryptedBackupErrorIO, nil, nil);
    }

    uint64_t metadataStart = mach_absolute_time();
    NSData *index = ok ? WQMSealMetadata(@{@"Version": @1, @"Entries": rows}, @"index:", contentKey, error) : nil;
    NSData *sealedSummary = index ? WQMSealMetadata(summary, @"summary:", contentKey, error) : nil;
    NSDictionary *wrap = sealedSummary ? [self wrapContentKey:contentKey backupID:backupID kind:wrapKind wrappingKey:wrappingKey
        fields:wrapFields error:error] : nil;
    NSDictionary *header = @{@"Container": @1, @"BackupID": backupID, @"Cipher": kWQMCipher, @"KeyWraps": wrap ? @[wrap] : @[]};
    ok = wrap &&
        WQMReplaceFile([container stringByAppendingPathComponent:kWQMIndexFile], index, error) &&
        WQMReplaceFile([container stringByAppendingPathComponent:kWQMSummaryFile], sealedSummary, error) &&
        WQMReplaceFile([container stringByAppendingPathComponent:kWQMHeaderFile], WQMPlist(header), error);
    stats.metadataSeconds = WQMSeconds(metadataStart);
    // Read back before publishing: only a container that decrypts and matches its file
    // table ever reaches the library, and only then is the plaintext copy removed (§12.5).
    if (ok && gWQMBeforeVerifyHook) gWQMBeforeVerifyHook(container);
    if (ok) {
        uint64_t verifyStart = mach_absolute_time();
        WQMEncryptedBackup *written = [self openAtPath:container contentKey:contentKey error:error];
        ok = written && [written verifyWithProgress:progress error:error];
        stats.verifySeconds = WQMSeconds(verifyStart);
    }
    if (contentKey) [contentKey resetBytesInRange:NSMakeRange(0, contentKey.length)];
    NSString *final = destination(backupID);
    NSString *folder = final.stringByDeletingLastPathComponent;
    if (ok && ![manager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) ok = NO;
    if (ok && rename(container.fileSystemRepresentation, final.fileSystemRepresentation) != 0) {
        if (error) *error = WQMEBPosix(final);
        ok = NO;
    }
    stats.wallSeconds = WQMSeconds(wallStart);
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
    NSDictionary *index = WQMOpenMetadata([self.path stringByAppendingPathComponent:kWQMIndexFile], @"index:", _contentKey, error);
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
    NSNumber *length = [WQMCrypto decryptStreamFrom:input to:output key:WQMDerive(_contentKey, @"file:", WQMUTF8(entry.blockID))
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
    int output = open(WQMExactPath(destination), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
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
    if (!ok) unlink(WQMExactPath(destination));
    return ok;
}

- (BOOL)restoreToDirectory:(NSString *)destination progress:(BOOL (^)(int64_t))progress error:(NSError **)error
{
    return [self restoreToDirectory:destination progress:progress attributeFailures:NULL error:error];
}

- (BOOL)restoreToDirectory:(NSString *)destination progress:(BOOL (^)(int64_t))progress
         attributeFailures:(NSArray<NSString *> **)attributeFailures error:(NSError **)error
{
    NSMutableArray<NSString *> *failed = [NSMutableArray new];
    if (attributeFailures) *attributeFailures = failed;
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
    // Every entry is made under exactly the name the file table holds (WQMExactPath): the
    // content signature the restore is held to covers names, byte for byte.
    NSMutableSet<NSString *> *made = [NSMutableSet new];
    // Folders first, then files, links last: nothing is written through a link.
    for (WQMEncryptedEntry *entry in sorted) {
        if (entry.type != WQMEncryptedEntryTypeDirectory) continue;
        if (!WQMMakeDirectories(destination, entry.path, made)) {
            if (error) *error = WQMEBPosix(entry.path);
            return NO;
        }
    }
    for (WQMEncryptedEntry *entry in sorted) {
        if (entry.type != WQMEncryptedEntryTypeFile) continue;
        NSString *target = [destination stringByAppendingPathComponent:entry.path];
        (void)WQMMakeDirectories(destination, entry.path.stringByDeletingLastPathComponent, made);
        int output = open(WQMExactPath(target), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (output < 0) {
            if (error) *error = WQMEBPosix(entry.path);
            return NO;
        }
        BOOL ok = [self decryptEntry:entry to:output progress:progress error:error];
        if (ok && !WQMApplyAttributes(output, entry)) [failed addObject:entry.path];
        if (close(output) != 0) ok = NO;
        if (!ok) return NO;
    }
    for (WQMEncryptedEntry *entry in sorted) {
        if (entry.type != WQMEncryptedEntryTypeLink) continue;
        NSString *target = [destination stringByAppendingPathComponent:entry.path];
        (void)WQMMakeDirectories(destination, entry.path.stringByDeletingLastPathComponent, made);
        // Where the link points is kept byte for byte too: the signature covers it.
        if (symlink(WQMExactPath(entry.linkTarget), WQMExactPath(target)) != 0) {
            if (error) *error = WQMEBPosix(entry.path);
            return NO;
        }
        struct timespec times[2] = {{0, UTIME_OMIT}, {(time_t)entry.modifiedSeconds, entry.modifiedNanoseconds}};
        if (utimensat(AT_FDCWD, WQMExactPath(target), times, AT_SYMLINK_NOFOLLOW) != 0) [failed addObject:entry.path];
    }
    // Folder attributes last, deepest first: writing inside changes a folder's time.
    for (WQMEncryptedEntry *entry in sorted.reverseObjectEnumerator) {
        if (entry.type != WQMEncryptedEntryTypeDirectory) continue;
        int fd = open(WQMExactPath([destination stringByAppendingPathComponent:entry.path]),
                      O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) {
            [failed addObject:entry.path];
            continue;
        }
        if (!WQMApplyAttributes(fd, entry)) [failed addObject:entry.path];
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

/// `path` itself (a link is not followed) is a plain file, or a plain folder.
static BOOL WQMIsPlain(NSString *path, BOOL folder)
{
    struct stat status;
    return lstat(path.fileSystemRepresentation, &status) == 0 && (folder ? S_ISDIR(status.st_mode) : S_ISREG(status.st_mode));
}

- (BOOL)holdsOnlyItsOwnFilesWithError:(NSError **)error
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *foreign = nil;
    NSArray<NSString *> *top = [manager contentsOfDirectoryAtPath:self.path error:NULL];
    if (!top || !WQMIsPlain(self.path, YES)) foreign = @"";
    for (NSString *name in top) {
        NSString *path = [self.path stringByAppendingPathComponent:name];
        BOOL own = [name isEqualToString:kWQMDataFolder] ? WQMIsPlain(path, YES)
            : [@[kWQMHeaderFile, kWQMSummaryFile, kWQMIndexFile] containsObject:name] && WQMIsPlain(path, NO);
        if (!own) { foreign = name; break; }
    }
    // Under data: folders of blocks, and nothing else. (Which blocks belong is -verifyWithProgress:'s.)
    NSString *data = [self.path stringByAppendingPathComponent:kWQMDataFolder];
    for (NSString *folder in foreign ? @[] : [manager contentsOfDirectoryAtPath:data error:NULL] ?: @[]) {
        NSString *folderPath = [data stringByAppendingPathComponent:folder];
        if (!WQMIsPlain(folderPath, YES)) { foreign = [kWQMDataFolder stringByAppendingPathComponent:folder]; break; }
        for (NSString *name in [manager contentsOfDirectoryAtPath:folderPath error:NULL] ?: @[]) {
            if (!WQMIsPlain([folderPath stringByAppendingPathComponent:name], NO)) {
                foreign = [[kWQMDataFolder stringByAppendingPathComponent:folder] stringByAppendingPathComponent:name];
                break;
            }
        }
        if (foreign) break;
    }
    if (foreign && error) *error = WQMEBError(WQMEncryptedBackupErrorDamaged, foreign, nil);
    return foreign == nil;
}

#pragma mark Changing

- (BOOL)replaceSummary:(NSDictionary *)summary error:(NSError **)error
{
    NSData *sealed = WQMSealMetadata(summary, @"summary:", _contentKey, error);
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

- (NSArray<NSDictionary *> *)keyWraps
{
    NSArray *wraps = self.header[@"KeyWraps"];
    return [wraps isKindOfClass:NSArray.class] ? wraps : @[];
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
