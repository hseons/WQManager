#import "WQMKeyStore.h"
#import "WQMBackupStorage.h"
#import "WQManager-Swift.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import <Security/Security.h>
#include <TargetConditionals.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

NSErrorDomain const WQMKeyStoreErrorDomain = @"WQMKeyStore";
NSNotificationName const WQMKeyStoreDidChangeNotification = @"WQMKeyStoreDidChangeNotification";

/// Posted later on the main queue: never from inside the key store's lock, and never making
/// the thread that changed the key wait for observers on the main thread (which may be
/// waiting for that lock).
static void WQMKeyStorePostChange(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:WQMKeyStoreDidChangeNotification object:nil];
    });
}

static NSString *const kWQMKeyService = @"mumu.wqmanager.device-key";
static NSString *const kWQMKeyFile = @"device.key";
static NSString *const kWQMBlobVersion = @"Version";
static NSString *const kWQMBlobKeyVersion = @"KeyVersion";
static NSString *const kWQMBlobWrapped = @"Wrapped";
static NSString *const kWQMBlobHalf = @"Half";
/// The keychain half's enclave key carries user presence (verification on).
static NSString *const kWQMBlobPresence = @"Presence";
/// Which enclave key seals it: turning verification on or off makes a new one (§5.4).
static NSString *const kWQMBlobGeneration = @"Gen";
static NSString *const kWQMNextKeyFile = @"device.next.key";
static NSString *const kWQMScopeFile = @"install";
static LAContext *gWQMOperationContext;

/// The backend names enclave keys by a number: the key version for the first one (as
/// before), version + 10000 × generation after verification was switched.
static NSUInteger WQMEnclaveSlot(NSUInteger version, NSDictionary *blob)
{
    return version + 10000 * [blob[kWQMBlobGeneration] unsignedIntegerValue];
}
static const NSUInteger kWQMHalfLength = 32;

/// A new file for the file half, in protection class A (NSFileProtectionComplete) from its
/// first byte where classes exist: on a device. Elsewhere (simulator, macOS tests) a plain file.
static int WQMCreateKeyFile(NSString *path)
{
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
    const int classA = 1;
    int fd = open_dprotected_np(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, classA, 0, 0600);
    if (fd >= 0 || errno == EEXIST) return fd;
#endif
    return open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
}

/// Whether the file half is in class A, setting it when it was not made so. On a device a
/// half that is not is not kept: it would be readable while the phone is locked (§5.2).
static BOOL WQMKeyFileProtected(int fd)
{
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
    const int classA = 1;
    if (fcntl(fd, F_GETPROTECTIONCLASS) == classA) return YES;
    return fcntl(fd, F_SETPROTECTIONCLASS, classA) == 0 && fcntl(fd, F_GETPROTECTIONCLASS) == classA;
#else
    return YES;
#endif
}

static id<WQMKeyStoreBackend> gWQMKeyStoreBackend;

static NSError *WQMKeyError(WQMKeyStoreError code, NSError *underlying)
{
    return [NSError errorWithDomain:WQMKeyStoreErrorDomain code:code
                           userInfo:underlying ? @{NSUnderlyingErrorKey: underlying} : nil];
}

/// With no scope these are the names used before installs were told apart, to the byte: keys
/// made then are still found.
static NSString *WQMScopedService(NSString *scope)
{
    return scope.length ? [NSString stringWithFormat:@"%@.%@", kWQMKeyService, scope] : kWQMKeyService;
}

static NSData *WQMEnclaveTag(NSString *scope, NSUInteger version)
{
    return [[NSString stringWithFormat:@"%@.se.v%lu", WQMScopedService(scope), (unsigned long)version]
            dataUsingEncoding:NSUTF8StringEncoding];
}

static NSString *WQMKeychainAccount(NSUInteger version)
{
    return [NSString stringWithFormat:@"sk.v%lu", (unsigned long)version];
}

#pragma mark - Keychain backend

@implementation WQMKeychainKeyStoreBackend

- (NSMutableDictionary *)queryForVersion:(NSUInteger)version
{
    NSMutableDictionary *query = [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                                    (__bridge id)kSecAttrService: WQMScopedService(self.scope),
                                    (__bridge id)kSecAttrAccount: WQMKeychainAccount(version)} mutableCopy];
    if (self.accessGroup.length) query[(__bridge id)kSecAttrAccessGroup] = self.accessGroup;
    return query;
}

- (NSData *)keychainHalfForVersion:(NSUInteger)version context:(LAContext *)context error:(NSError **)error
{
    NSMutableDictionary *query = [self queryForVersion:version];
    query[(__bridge id)kSecReturnData] = @YES;
    if (context) query[(__bridge id)kSecUseAuthenticationContext] = context;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) return nil;
    if (status != errSecSuccess) {
        if (error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil];
        return nil;
    }
    return CFBridgingRelease(result);
}

- (BOOL)storeKeychainHalf:(NSData *)blob version:(NSUInteger)version error:(NSError **)error
{
    // One that is there is replaced in place: turning verification on or off rewrites the
    // half of the key in use, and an update either happens or leaves the old value. Deleting
    // first and adding after could fail, or be stopped, in between, and leave no half at
    // all: every encrypted backup would be lost with it (§5.6).
    NSDictionary *query = [self queryForVersion:version];
    NSDictionary *value = @{(__bridge id)kSecValueData: blob};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)value);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        item[(__bridge id)kSecValueData] = blob;
        item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
        item[(__bridge id)kSecAttrSynchronizable] = @NO;
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
        // Made in the meantime: replace that one, as above.
        if (status == errSecDuplicateItem) status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)value);
    }
    if (status != errSecSuccess && error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil];
    return status == errSecSuccess;
}

- (void)deleteKeychainHalfForVersion:(NSUInteger)version
{
    SecItemDelete((__bridge CFDictionaryRef)[self queryForVersion:version]);
}

- (NSArray<NSNumber *> *)keychainHalfVersions
{
    NSMutableDictionary *query = [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                                    (__bridge id)kSecAttrService: WQMScopedService(self.scope),
                                    (__bridge id)kSecReturnAttributes: @YES,
                                    (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll} mutableCopy];
    if (self.accessGroup.length) query[(__bridge id)kSecAttrAccessGroup] = self.accessGroup;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) return @[];
    if (status != errSecSuccess) return nil;   // locked, or otherwise unreadable: not "none"
    NSMutableArray<NSNumber *> *versions = [NSMutableArray new];
    for (NSDictionary *item in (NSArray *)CFBridgingRelease(result)) {
        NSString *account = item[(__bridge id)kSecAttrAccount];
        if ([account hasPrefix:@"sk.v"]) {
            NSInteger version = [account substringFromIndex:4].integerValue;
            if (version > 0) [versions addObject:@(version)];
        }
    }
    return versions;
}

- (BOOL)enclaveAvailable
{
    return WQMCrypto.secureEnclaveAvailable;
}

- (id)enclaveKeyForVersion:(NSUInteger)version context:(LAContext *)context
{
    return (__bridge id)[WQMCrypto enclaveKeyWithTag:WQMEnclaveTag(self.scope, version) context:context];
}

- (id)enclaveKeyForVersion:(NSUInteger)version context:(LAContext *)context error:(NSError **)error
{
    OSStatus status = errSecSuccess;
    id key = (__bridge id)[WQMCrypto enclaveKeyWithTag:WQMEnclaveTag(self.scope, version) context:context status:&status];
    // Not found is "there is none"; anything else is "could not ask".
    if (!key && status != errSecItemNotFound && status != errSecSuccess && error) {
        *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil];
    }
    return key;
}

- (id)createEnclaveKeyForVersion:(NSUInteger)version userPresence:(BOOL)userPresence error:(NSError **)error
{
    SecKeyRef key = [WQMCrypto createEnclaveKeyWithTag:WQMEnclaveTag(self.scope, version) userPresence:userPresence
                                           accessGroup:self.accessGroup error:error];
    return (__bridge id)key;
}

- (void)deleteEnclaveKeyForVersion:(NSUInteger)version
{
    [WQMCrypto deleteEnclaveKeyWithTag:WQMEnclaveTag(self.scope, version)];
}

- (NSData *)enclaveEncrypt:(NSData *)plaintext key:(id)key error:(NSError **)error
{
    return [WQMCrypto enclaveEncrypt:plaintext key:(__bridge SecKeyRef)key error:error];
}

- (NSData *)enclaveDecrypt:(NSData *)sealed key:(id)key error:(NSError **)error
{
    return [WQMCrypto enclaveDecrypt:sealed key:(__bridge SecKeyRef)key error:error];
}

@end

#pragma mark - Key store

@implementation WQMKeyStore

+ (void)setBackendForTesting:(id<WQMKeyStoreBackend>)backend
{
    gWQMKeyStoreBackend = backend;
}

+ (id<WQMKeyStoreBackend>)backend
{
    @synchronized (self) {
        if (!gWQMKeyStoreBackend) gWQMKeyStoreBackend = [WQMKeychainKeyStoreBackend new];
        // Named for this install at every use: the file that says which one is read each time
        // (it is tiny), so nothing is ever looked up or removed under another install's name.
        if ([gWQMKeyStoreBackend respondsToSelector:@selector(setScope:)]) gWQMKeyStoreBackend.scope = [self scopeUnreadable:NULL];
        return gWQMKeyStoreBackend;
    }
}

#pragma mark This install (§12.3)

+ (NSString *)scopePath
{
    return [WQMBackupStorage.keysPath stringByAppendingPathComponent:kWQMScopeFile];
}

/// The install's own name for its keychain items: 32 hex characters in Keys/install, made
/// with the first key. nil when there is none. `unreadable`: the file is there but did not
/// read as one, which is not "none" (a second name would orphan the key under the first).
+ (NSString *)scopeUnreadable:(BOOL *)unreadable
{
    if (unreadable) *unreadable = NO;
    NSString *path = self.scopePath;
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *scope = data ? [[NSString alloc] initWithData:data encoding:NSASCIIStringEncoding] : nil;
    NSCharacterSet *notHex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet;
    if (scope.length == 32 && [scope rangeOfCharacterFromSet:notHex].location == NSNotFound) return scope;
    if (unreadable && [NSFileManager.defaultManager fileExistsAtPath:path]) *unreadable = YES;
    return nil;
}

/// A key file is there. With no name of its own beside it, it is from before installs were
/// told apart, and its halves keep the old names.
+ (BOOL)hasKeyFiles
{
    NSFileManager *manager = NSFileManager.defaultManager;
    return [manager fileExistsAtPath:self.filePath] || [manager fileExistsAtPath:self.nextFilePath];
}

/// Before a key is made: this install has a name of its own, unless a key from before is in
/// use (the next key of a reset then keeps its names). Written and read back before anything
/// goes into the keychain under it.
+ (BOOL)ensureScopeWithError:(NSError **)error
{
    BOOL unreadable = NO;
    if ([self scopeUnreadable:&unreadable]) return YES;
    if (unreadable) {
        if (error) *error = WQMKeyError(WQMKeyStoreErrorUnavailable, nil);
        return NO;
    }
    if (self.hasKeyFiles) return YES;
    NSString *directory = WQMBackupStorage.keysPath;
    NSError *failure = nil;
    NSData *random = [WQMCrypto randomBytes:16 error:&failure];
    BOOL made = random && [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES
                                                                    attributes:@{NSFilePosixPermissions: @0700} error:&failure];
    if (made) {
        [[NSURL fileURLWithPath:directory isDirectory:YES] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
        NSMutableString *scope = [NSMutableString stringWithCapacity:32];
        const uint8_t *bytes = random.bytes;
        for (NSUInteger index = 0; index < random.length; index++) [scope appendFormat:@"%02x", bytes[index]];
        // Not a secret (it only names items), and read to tell the key's state while the
        // phone is locked too: readable after the first unlock.
        made = [[scope dataUsingEncoding:NSASCIIStringEncoding] writeToFile:self.scopePath
            options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:&failure] &&
            [[self scopeUnreadable:NULL] isEqualToString:scope];
        int folder = open(directory.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (folder >= 0) { (void)fsync(folder); close(folder); }
    }
    if (!made && error) *error = WQMKeyError(WQMKeyStoreErrorStoreFailed, failure);
    return made;
}

+ (NSString *)filePath
{
    return [WQMBackupStorage.keysPath stringByAppendingPathComponent:kWQMKeyFile];
}

/// The file half and its key version, or nil when the file is missing or unreadable.
+ (NSData *)currentKeyMarker
{
    NSData *half = self.fileHalf[kWQMBlobHalf];
    if (!half) return nil;
    return [WQMCrypto hkdfWithKey:half salt:[NSData data]
                             info:[@"WQManager key marker" dataUsingEncoding:NSUTF8StringEncoding] length:16];
}

+ (NSDictionary *)fileHalf
{
    return [self fileHalfLocked:NULL];
}

/// As -fileHalf; `locked` says the file is there but cannot be read now (it is
/// NSFileProtectionComplete: unreadable while the phone is locked).
+ (NSDictionary *)fileHalfLocked:(BOOL *)locked
{
    if (locked) *locked = NO;
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:self.filePath options:0 error:&readError];
    if (!data) {
        NSError *posix = readError.userInfo[NSUnderlyingErrorKey];
        BOOL denied = readError.code == NSFileReadNoPermissionError ||
            ([posix.domain isEqualToString:NSPOSIXErrorDomain] && (posix.code == EPERM || posix.code == EACCES));
        if (locked && denied && [NSFileManager.defaultManager fileExistsAtPath:self.filePath]) *locked = YES;
        return nil;
    }
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if (![plist isKindOfClass:NSDictionary.class]) return nil;
    NSData *half = plist[kWQMBlobHalf];
    NSNumber *version = plist[kWQMBlobKeyVersion];
    if (![half isKindOfClass:NSData.class] || half.length != kWQMHalfLength ||
        ![version isKindOfClass:NSNumber.class] || version.integerValue <= 0) return nil;
    return plist;
}

/// The keychain half as stored: {Version, Wrapped, Half}.
+ (NSDictionary *)keychainBlobForVersion:(NSUInteger)version context:(LAContext *)context error:(NSError **)error
{
    NSData *data = [self.backend keychainHalfForVersion:version context:context error:error];
    if (!data) return nil;
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if (![plist isKindOfClass:NSDictionary.class] || ![plist[kWQMBlobHalf] isKindOfClass:NSData.class]) return nil;
    return plist;
}

/// The enclave key in `slot`; nil with `error` set when it could not be looked up now,
/// nil without when there is none.
+ (id)enclaveKeyInSlot:(NSUInteger)slot context:(LAContext *)context error:(NSError **)error
{
    id<WQMKeyStoreBackend> backend = self.backend;
    if ([backend respondsToSelector:@selector(enclaveKeyForVersion:context:error:)]) {
        return [backend enclaveKeyForVersion:slot context:context error:error];
    }
    return [backend enclaveKeyForVersion:slot context:context];
}

+ (WQMKeyStoreState)state
{
    @synchronized (self) {
        // No name of its own and no key file: this install never made a key. Halves under the
        // old shared name, if any, are another install's (or of one deleted before); they are
        // not looked at, so never taken for a lost key's leftovers and removed (§12.3).
        BOOL scopeUnreadable = NO;
        NSString *scope = [self scopeUnreadable:&scopeUnreadable];
        if (scopeUnreadable) return WQMKeyStoreStateUnavailable;
        if (!scope && !self.hasKeyFiles) return WQMKeyStoreStateNone;
        // Locked: neither half can be read, which says nothing about whether they exist.
        BOOL locked = NO;
        NSDictionary *file = [self fileHalfLocked:&locked];
        NSArray<NSNumber *> *versions = self.backend.keychainHalfVersions;
        if (locked || !versions) return WQMKeyStoreStateUnavailable;
        if (!file) {
            BOOL fileThere = [NSFileManager.defaultManager fileExistsAtPath:self.filePath];
            return (fileThere || versions.count) ? WQMKeyStoreStateLost : WQMKeyStoreStateNone;
        }
        NSUInteger version = [file[kWQMBlobKeyVersion] unsignedIntegerValue];
        if (![versions containsObject:@(version)]) return WQMKeyStoreStateLost;
        // A sealed half whose enclave key is gone can never be opened again.
        NSError *blobError = nil;
        NSDictionary *blob = [self keychainBlobForVersion:version context:nil error:&blobError];
        // Unreadable now is not lost; there but not a half (or gone since it was listed) is:
        // no key can be put together from it.
        if (!blob) return blobError ? WQMKeyStoreStateUnavailable : WQMKeyStoreStateLost;
        if ([blob[kWQMBlobWrapped] boolValue]) {
            NSError *lookupError = nil;
            if (![self enclaveKeyInSlot:WQMEnclaveSlot(version, blob) context:nil error:&lookupError]) {
                return lookupError ? WQMKeyStoreStateUnavailable : WQMKeyStoreStateLost;
            }
        }
        return WQMKeyStoreStateReady;
    }
}

+ (NSUInteger)keyVersion
{
    return [self.fileHalf[kWQMBlobKeyVersion] unsignedIntegerValue];
}

+ (BOOL)enclaveProtected
{
    NSUInteger version = self.keyVersion;
    if (!version) return NO;
    // The keychain item itself asks for nothing (the enclave key does): no Face ID here.
    NSDictionary *blob = [self keychainBlobForVersion:version context:nil error:NULL];
    return [blob[kWQMBlobWrapped] boolValue];
}

+ (NSMutableData *)combineKeychainHalf:(NSData *)keychainHalf fileHalf:(NSData *)fileHalf
{
    NSMutableData *material = [NSMutableData dataWithData:keychainHalf];
    [material appendData:fileHalf];
    NSData *derived = [WQMCrypto hkdfWithKey:material salt:[@"WQManager device key" dataUsingEncoding:NSUTF8StringEncoding]
                                        info:[@"M v1" dataUsingEncoding:NSUTF8StringEncoding] length:32];
    [material resetBytesInRange:NSMakeRange(0, material.length)];
    return [derived mutableCopy];
}

+ (NSData *)keyIDForDeviceKey:(NSData *)deviceKey
{
    return [WQMCrypto hkdfWithKey:deviceKey salt:NSData.data
                             info:[@"key id" dataUsingEncoding:NSUTF8StringEncoding] length:16];
}

/// Sk out of its keychain blob, through the Secure Enclave when sealed.
+ (NSData *)keychainHalfFromBlob:(NSDictionary *)blob version:(NSUInteger)version
                         context:(LAContext *)context error:(NSError **)error
{
    NSData *stored = blob[kWQMBlobHalf];
    if (![blob[kWQMBlobWrapped] boolValue]) return stored.length == kWQMHalfLength ? stored : nil;
    NSError *lookupError = nil;
    id key = [self enclaveKeyInSlot:WQMEnclaveSlot(version, blob) context:context error:&lookupError];
    if (!key) {
        // Could not be asked for now (locked) is not gone.
        if (error) *error = lookupError ? WQMKeyError(WQMKeyStoreErrorUnavailable, lookupError)
                                        : WQMKeyError(WQMKeyStoreErrorLost, nil);
        return nil;
    }
    NSError *enclaveError = nil;
    NSData *half = [self.backend enclaveDecrypt:stored key:key error:&enclaveError];
    if (half.length != kWQMHalfLength) {
        if (error) *error = WQMKeyError(WQMKeyStoreErrorEnclaveFailed, enclaveError);
        return nil;
    }
    return half;
}

+ (NSMutableData *)readDeviceKeyWithContext:(LAContext *)context error:(NSError **)error
{
    return [self readDeviceKeyFromFile:self.filePath context:context error:error];
}

+ (NSDictionary *)fileHalfAtPath:(NSString *)path
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *plist = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    if (![plist isKindOfClass:NSDictionary.class] || ![plist[kWQMBlobHalf] isKindOfClass:NSData.class] ||
        [plist[kWQMBlobHalf] length] != kWQMHalfLength || [plist[kWQMBlobKeyVersion] integerValue] <= 0) return nil;
    return plist;
}

+ (NSMutableData *)readDeviceKeyFromFile:(NSString *)path context:(LAContext *)context error:(NSError **)error
{
    context = context ?: gWQMOperationContext;
    NSDictionary *file = [path isEqualToString:self.filePath] ? self.fileHalf : [self fileHalfAtPath:path];
    NSUInteger version = [file[kWQMBlobKeyVersion] unsignedIntegerValue];
    NSError *readError = nil;
    NSDictionary *blob = version ? [self keychainBlobForVersion:version context:context error:&readError] : nil;
    if (!blob) {
        BOOL locked = [readError.domain isEqualToString:NSOSStatusErrorDomain] && readError.code == errSecInteractionNotAllowed;
        if (error) *error = locked ? WQMKeyError(WQMKeyStoreErrorUnavailable, readError)
                          : readError ? WQMKeyError(WQMKeyStoreErrorReadBackFailed, readError)
                                      : WQMKeyError(WQMKeyStoreErrorLost, nil);
        return nil;
    }
    NSData *keychainHalf = [self keychainHalfFromBlob:blob version:version context:context error:error];
    if (!keychainHalf) return nil;
    return [self combineKeychainHalf:keychainHalf fileHalf:file[kWQMBlobHalf]];
}

+ (BOOL)writeFileHalf:(NSData *)half version:(NSUInteger)version error:(NSError **)error
{
    return [self writeFileHalf:half version:version toPath:self.filePath error:error];
}

+ (BOOL)writeFileHalf:(NSData *)half version:(NSUInteger)version toPath:(NSString *)destination error:(NSError **)error
{
    NSString *directory = WQMBackupStorage.keysPath;
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtPath:directory withIntermediateDirectories:YES
                             attributes:@{NSFilePosixPermissions: @0700} error:error]) return NO;
    [[NSURL fileURLWithPath:directory isDirectory:YES] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{kWQMBlobVersion: @1,
                                                                       kWQMBlobKeyVersion: @(version),
                                                                       kWQMBlobHalf: half}
                                                              format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data) return NO;
    // Unreadable while the phone is locked, owner only, never in system backups.
    NSString *temporary = [directory stringByAppendingPathComponent:
                           [NSString stringWithFormat:@".%@.tmp", NSUUID.UUID.UUIDString]];
    int fd = WQMCreateKeyFile(temporary);
    BOOL written = fd >= 0 && WQMKeyFileProtected(fd) && write(fd, data.bytes, data.length) == (ssize_t)data.length &&
        (fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0);   // past the drive's cache too
    int failure = errno;
    if (fd >= 0) close(fd);
    if (written) {
        written = rename(temporary.fileSystemRepresentation, destination.fileSystemRepresentation) == 0;
        failure = errno;
    }
    if (!written) {
        unlink(temporary.fileSystemRepresentation);
        if (error) *error = WQMKeyError(WQMKeyStoreErrorStoreFailed,
                                        [NSError errorWithDomain:NSPOSIXErrorDomain code:failure userInfo:nil]);
        return NO;
    }
    [[NSURL fileURLWithPath:destination] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    // Its name on the storage too: a backup may be encrypted with this key right away.
    int folder = open(directory.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (folder >= 0) { (void)fsync(folder); close(folder); }
    return YES;
}

/// Makes Sk, Sf and (where possible) the enclave key, stores them, reads both back,
/// and only then hands out M. On any failure everything made here is removed.
+ (NSMutableData *)createDeviceKeyWithContext:(LAContext *)context error:(NSError **)error
{
    return [self createDeviceKeyWithPresence:NO filePath:self.filePath context:context error:error];
}

+ (NSMutableData *)createDeviceKeyWithPresence:(BOOL)presence filePath:(NSString *)filePath
                                       context:(LAContext *)context error:(NSError **)error
{
    if (![self ensureScopeWithError:error]) return nil;
    id<WQMKeyStoreBackend> backend = self.backend;
    // The versions there are, or nothing is made: taken for none, a listing that failed would
    // give this key version 1 again, and the steps below (the enclave key of that number
    // removed, its keychain half replaced in place) would then destroy the key in use.
    NSArray<NSNumber *> *existingVersions = backend.keychainHalfVersions;
    if (!existingVersions) {
        if (error) *error = WQMKeyError(WQMKeyStoreErrorUnavailable, nil);
        return nil;
    }
    NSUInteger version = 1;
    for (NSNumber *existing in existingVersions) version = MAX(version, existing.unsignedIntegerValue + 1);
    NSError *failure = nil;
    NSData *keychainHalf = [WQMCrypto randomBytes:kWQMHalfLength error:&failure];
    NSData *fileHalf = keychainHalf ? [WQMCrypto randomBytes:kWQMHalfLength error:&failure] : nil;
    if (!fileHalf) {
        if (error) *error = WQMKeyError(WQMKeyStoreErrorStoreFailed, failure);
        return nil;
    }
    void (^undo)(void) = ^{
        [backend deleteKeychainHalfForVersion:version];
        [backend deleteEnclaveKeyForVersion:version];
        [NSFileManager.defaultManager removeItemAtPath:filePath error:NULL];
    };
    NSData *stored = keychainHalf;
    BOOL wrapped = NO;
    if (backend.enclaveAvailable) {
        // One left by a creation that stopped halfway would make this one fail.
        [backend deleteEnclaveKeyForVersion:version];
        id key = [backend createEnclaveKeyForVersion:version userPresence:presence error:&failure];
        stored = key ? [backend enclaveEncrypt:keychainHalf key:key error:&failure] : nil;
        if (!stored) {
            undo();
            if (error) *error = WQMKeyError(WQMKeyStoreErrorEnclaveFailed, failure);
            return nil;
        }
        wrapped = YES;
    }
    NSData *blob = [NSPropertyListSerialization dataWithPropertyList:@{kWQMBlobVersion: @1, kWQMBlobWrapped: @(wrapped),
                                                                       kWQMBlobHalf: stored, kWQMBlobPresence: @(presence && wrapped),
                                                                       kWQMBlobGeneration: @0}
                                                              format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (![backend storeKeychainHalf:blob version:version error:&failure] ||
        ![self writeFileHalf:fileHalf version:version toPath:filePath error:&failure]) {
        undo();
        if (error) *error = WQMKeyError(WQMKeyStoreErrorStoreFailed, failure);
        return nil;
    }
    NSMutableData *expected = [self combineKeychainHalf:keychainHalf fileHalf:fileHalf];
    NSMutableData *readBack = [self readDeviceKeyFromFile:filePath context:context error:&failure];
    if (!readBack || ![readBack isEqualToData:expected]) {
        undo();
        [expected resetBytesInRange:NSMakeRange(0, expected.length)];
        if (error) *error = WQMKeyError(WQMKeyStoreErrorReadBackFailed, failure);
        return nil;
    }
    [expected resetBytesInRange:NSMakeRange(0, expected.length)];
    if ([filePath isEqualToString:self.filePath]) {
        WQMKeyStorePostChange();
    }
    return readBack;
}

/// Whether either library location holds anything under _encrypted (decided without
/// any key: whatever is there might need the old one).
+ (BOOL)libraryHasEncryptedBackups
{
    NSFileManager *manager = NSFileManager.defaultManager;
    NSMutableSet<NSString *> *libraries = [NSMutableSet setWithObject:WQMBackupStorage.libraryPath];
    [libraries addObject:WQMBackupStorage.hiddenLibraryPath];
    [libraries addObject:WQMBackupStorage.visibleLibraryPath];
    for (NSString *library in libraries) {
        NSString *folder = [library stringByAppendingPathComponent:@"_encrypted"];
        for (NSString *name in [manager contentsOfDirectoryAtPath:folder error:NULL] ?: @[]) {
            if (![name hasPrefix:@"."]) return YES;
        }
    }
    return NO;
}

/// What a lost key left: keychain halves of every version with their enclave keys,
/// and the file half.
+ (void)removeLeftovers
{
    id<WQMKeyStoreBackend> backend = self.backend;
    for (NSNumber *version in backend.keychainHalfVersions ?: @[]) {
        NSDictionary *blob = [self keychainBlobForVersion:version.unsignedIntegerValue context:nil error:NULL];
        [backend deleteEnclaveKeyForVersion:WQMEnclaveSlot(version.unsignedIntegerValue, blob)];
        [backend deleteEnclaveKeyForVersion:version.unsignedIntegerValue];
        [backend deleteKeychainHalfForVersion:version.unsignedIntegerValue];
    }
    [NSFileManager.defaultManager removeItemAtPath:self.filePath error:NULL];
}

#pragma mark Verification

+ (void)setOperationContext:(LAContext *)context
{
    @synchronized (self) { gWQMOperationContext = context; }
}

+ (BOOL)verificationEnabled
{
    NSUInteger version = self.keyVersion;
    if (!version) return NO;
    NSDictionary *blob = [self keychainBlobForVersion:version context:nil error:NULL];
    return [blob[kWQMBlobWrapped] boolValue] && [blob[kWQMBlobPresence] boolValue];
}

+ (BOOL)setVerificationEnabled:(BOOL)enabled context:(LAContext *)context error:(NSError **)error
{
    @synchronized (self) {
        id<WQMKeyStoreBackend> backend = self.backend;
        NSUInteger version = self.keyVersion;
        NSData *raw = version ? [backend keychainHalfForVersion:version context:nil error:NULL] : nil;
        NSDictionary *blob = version ? [self keychainBlobForVersion:version context:nil error:NULL] : nil;
        if (!blob || !raw) {
            if (error) *error = WQMKeyError(WQMKeyStoreErrorLost, nil);
            return NO;
        }
        if (![blob[kWQMBlobWrapped] boolValue]) {
            // Without a Secure Enclave there is nothing to carry user presence.
            if (error) *error = WQMKeyError(WQMKeyStoreErrorEnclaveFailed, nil);
            return NO;
        }
        if ([blob[kWQMBlobPresence] boolValue] == enabled) return YES;
        NSError *failure = nil;
        NSMutableData *keychainHalf = [[self keychainHalfFromBlob:blob version:version context:context ?: gWQMOperationContext
                                                            error:&failure] mutableCopy];
        if (!keychainHalf) {
            if (error) *error = failure;
            return NO;
        }
        NSUInteger generation = [blob[kWQMBlobGeneration] unsignedIntegerValue] + 1;
        NSUInteger oldSlot = WQMEnclaveSlot(version, blob), newSlot = version + 10000 * generation;
        [backend deleteEnclaveKeyForVersion:newSlot];
        id key = [backend createEnclaveKeyForVersion:newSlot userPresence:enabled error:&failure];
        NSData *sealed = key ? [backend enclaveEncrypt:keychainHalf key:key error:&failure] : nil;
        NSData *newBlob = sealed ? [NSPropertyListSerialization dataWithPropertyList:@{kWQMBlobVersion: @1, kWQMBlobWrapped: @YES,
            kWQMBlobHalf: sealed, kWQMBlobPresence: @(enabled), kWQMBlobGeneration: @(generation)}
                                                                             format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL] : nil;
        BOOL stored = newBlob && [backend storeKeychainHalf:newBlob version:version error:&failure];
        // Read back through the new enclave key before the old one goes.
        NSDictionary *file = self.fileHalf;
        NSMutableData *expected = [self combineKeychainHalf:keychainHalf fileHalf:file[kWQMBlobHalf]];
        NSMutableData *readBack = stored ? [self readDeviceKeyWithContext:context error:&failure] : nil;
        BOOL same = readBack && [readBack isEqualToData:expected];
        [keychainHalf resetBytesInRange:NSMakeRange(0, keychainHalf.length)];
        [expected resetBytesInRange:NSMakeRange(0, expected.length)];
        [readBack resetBytesInRange:NSMakeRange(0, readBack.length)];
        if (!same) {
            // The old half back, whether or not the new one was stored: a store that failed
            // must not have cost the old one, and one that worked must not stay.
            [backend storeKeychainHalf:raw version:version error:NULL];
            [backend deleteEnclaveKeyForVersion:newSlot];
            if (error) *error = WQMKeyError(WQMKeyStoreErrorReadBackFailed, failure);
            return NO;
        }
        [backend deleteEnclaveKeyForVersion:oldSlot];
        WQMKeyStorePostChange();
        return YES;
    }
}

+ (NSMutableData *)createDeviceKeyWithVerification:(BOOL)verification context:(LAContext *)context error:(NSError **)error
{
    @synchronized (self) {
        WQMKeyStoreState state = self.state;
        if (state == WQMKeyStoreStateReady) return [self readDeviceKeyWithContext:context error:error];
        if (state == WQMKeyStoreStateUnavailable) {
            if (error) *error = WQMKeyError(WQMKeyStoreErrorUnavailable, nil);
            return nil;
        }
        if (state == WQMKeyStoreStateLost) {
            if (self.libraryHasEncryptedBackups) {
                if (error) *error = WQMKeyError(WQMKeyStoreErrorLost, nil);
                return nil;
            }
            [self removeLeftovers];
        }
        return [self createDeviceKeyWithPresence:verification && self.backend.enclaveAvailable filePath:self.filePath
                                         context:context error:error];
    }
}

+ (NSMutableData *)replaceLostDeviceKeyWithVerification:(BOOL)verification context:(LAContext *)context error:(NSError **)error
{
    @synchronized (self) {
        if (self.state == WQMKeyStoreStateUnavailable) {
            if (error) *error = WQMKeyError(WQMKeyStoreErrorUnavailable, nil);
            return nil;
        }
        [self removeLeftovers];
        [NSFileManager.defaultManager removeItemAtPath:self.nextFilePath error:NULL];
        return [self createDeviceKeyWithPresence:verification && self.backend.enclaveAvailable filePath:self.filePath
                                         context:context error:error];
    }
}

#pragma mark Changing the key

+ (NSString *)nextFilePath
{
    return [WQMBackupStorage.keysPath stringByAppendingPathComponent:kWQMNextKeyFile];
}

+ (NSUInteger)pendingKeyVersion
{
    return [[self fileHalfAtPath:self.nextFilePath][kWQMBlobKeyVersion] unsignedIntegerValue];
}

+ (BOOL)hasPendingKeyChange
{
    return [NSFileManager.defaultManager fileExistsAtPath:self.nextFilePath];
}

+ (NSMutableData *)nextDeviceKeyWithContext:(LAContext *)context error:(NSError **)error
{
    @synchronized (self) {
        if (self.hasPendingKeyChange) {
            NSError *readError = nil;
            NSMutableData *pending = [self readDeviceKeyFromFile:self.nextFilePath context:context error:&readError];
            if (pending) return pending;
            // Only a next key that is really gone (no half of it left) is made again. One that
            // cannot be read right now (a locked phone, a verification not given, a keychain
            // that does not answer) may already seal backups: it stays, and so does everything
            // else, until it can be read.
            BOOL gone = [readError.domain isEqualToString:WQMKeyStoreErrorDomain] && readError.code == WQMKeyStoreErrorLost;
            if (!gone) {
                if (error) *error = readError ?: WQMKeyError(WQMKeyStoreErrorUnavailable, nil);
                return nil;
            }
            NSUInteger version = [[self fileHalfAtPath:self.nextFilePath][kWQMBlobKeyVersion] unsignedIntegerValue];
            if (version && version != self.keyVersion) {
                [self.backend deleteKeychainHalfForVersion:version];
                [self.backend deleteEnclaveKeyForVersion:version];
            }
            [NSFileManager.defaultManager removeItemAtPath:self.nextFilePath error:NULL];
        }
        return [self createDeviceKeyWithPresence:self.verificationEnabled filePath:self.nextFilePath context:context error:error];
    }
}

+ (BOOL)commitKeyChangeWithError:(NSError **)error
{
    @synchronized (self) {
        NSDictionary *next = [self fileHalfAtPath:self.nextFilePath];
        NSUInteger version = [next[kWQMBlobKeyVersion] unsignedIntegerValue];
        if (!version) {
            if (error) *error = WQMKeyError(WQMKeyStoreErrorNotCreated, nil);
            return NO;
        }
        if (rename(self.nextFilePath.fileSystemRepresentation, self.filePath.fileSystemRepresentation) != 0) {
            if (error) *error = WQMKeyError(WQMKeyStoreErrorStoreFailed, [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]);
            return NO;
        }
        int directory = open(WQMBackupStorage.keysPath.fileSystemRepresentation, O_RDONLY);
        if (directory >= 0) { fsync(directory); close(directory); }
        // Every other version goes, with its enclave key.
        for (NSNumber *old in self.backend.keychainHalfVersions ?: @[]) {
            if (old.unsignedIntegerValue == version) continue;
            NSDictionary *blob = [self keychainBlobForVersion:old.unsignedIntegerValue context:nil error:NULL];
            [self.backend deleteEnclaveKeyForVersion:WQMEnclaveSlot(old.unsignedIntegerValue, blob)];
            [self.backend deleteKeychainHalfForVersion:old.unsignedIntegerValue];
        }
        WQMKeyStorePostChange();
        return YES;
    }
}

+ (NSMutableData *)deviceKeyCreatingIfNeeded:(BOOL)create context:(LAContext *)context error:(NSError **)error
{
    @synchronized (self) {
        switch (self.state) {
            case WQMKeyStoreStateReady:
                return [self readDeviceKeyWithContext:context error:error];
            case WQMKeyStoreStateUnavailable:
                if (error) *error = WQMKeyError(WQMKeyStoreErrorUnavailable, nil);
                return nil;
            case WQMKeyStoreStateLost:
                // Nothing to lose (§5.6): no encrypted backup is left that the old key opens.
                if (create && !self.libraryHasEncryptedBackups) {
                    [self removeLeftovers];
                    return [self createDeviceKeyWithContext:context error:error];
                }
                if (error) *error = WQMKeyError(WQMKeyStoreErrorLost, nil);
                return nil;
            case WQMKeyStoreStateNone:
                if (!create) {
                    if (error) *error = WQMKeyError(WQMKeyStoreErrorNotCreated, nil);
                    return nil;
                }
                return [self createDeviceKeyWithContext:context error:error];
        }
    }
}

@end
