#import "WQMSecurityProbe.h"
#import "WQMPerf.h"

#if !(WQM_PERF_ENABLED && WQM_S0)

void WQMSecurityProbeRunIfBuilt(void) {}

#else

#import <LocalAuthentication/LocalAuthentication.h>
#import <Security/Security.h>
#import <fcntl.h>
#import <sys/xattr.h>
#import <unistd.h>
#import <objc/message.h>
#import "WQAccess.h"
#import "WQBulkListing.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMContainerAccess.h"
#import "WQMKeyStore.h"
#import "WQMEncryptedBackup.h"
#import "WQMBackupStore.h"
#include <mach/mach_time.h>
#import "WQManager-Swift.h"
#import "WQMBackupStorage.h"

static NSString *const kS0Service = @"mumu.wqm.s0";
static NSString *const kS0Account = @"probe";
static NSString *const kS0KeyTag = @"mumu.wqm.s0.se";

#pragma mark - Log

static NSFileHandle *gS0Log;
static NSUInteger gS0Launch;

/// One line appended to Documents/s0-results.log, which every launch adds to.
static void S0(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void S0(NSString *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSString *stamped = [NSString stringWithFormat:@"%@ #%lu %@\n",
                         [NSISO8601DateFormatter stringFromDate:NSDate.date timeZone:NSTimeZone.localTimeZone
                                                  formatOptions:NSISO8601DateFormatWithInternetDateTime],
                         (unsigned long)gS0Launch, line];
    [gS0Log writeData:[stamped dataUsingEncoding:NSUTF8StringEncoding] error:nil];
    wq_log(@"s0 %@", line);
}

static NSString *S0Status(OSStatus status)
{
    if (status == errSecSuccess) return @"ok";
    NSString *message = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
    return [NSString stringWithFormat:@"%d (%@)", (int)status, message ?: @"?"];
}

static NSString *S0Short(NSData *data)
{
    const uint8_t *bytes = data.bytes;
    NSMutableString *hex = [NSMutableString new];
    for (NSUInteger index = 0; index < MIN((NSUInteger)4, data.length); index++) [hex appendFormat:@"%02x", bytes[index]];
    return hex;
}

#pragma mark - A. Signing

/// What the install method put into the app: from embedded.mobileprovision.
static void S0Signing(void)
{
    S0(@"A bundle %@, version %@ (%@)", NSBundle.mainBundle.bundleIdentifier,
       [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
       [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"]);
    NSString *path = [NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSData *raw = path ? [NSData dataWithContentsOfFile:path] : nil;
    if (!raw) { S0(@"A no embedded.mobileprovision (signed without a profile)"); return; }
    NSRange start = [raw rangeOfData:[@"<?xml" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, raw.length)];
    NSRange end = [raw rangeOfData:[@"</plist>" dataUsingEncoding:NSUTF8StringEncoding] options:NSDataSearchBackwards range:NSMakeRange(0, raw.length)];
    if (start.location == NSNotFound || end.location == NSNotFound) { S0(@"A profile unreadable"); return; }
    NSData *plistData = [raw subdataWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)];
    NSDictionary *profile = [NSPropertyListSerialization propertyListWithData:plistData options:0 format:NULL error:nil];
    NSDictionary *entitlements = profile[@"Entitlements"];
    NSArray *devices = profile[@"ProvisionedDevices"];
    S0(@"A profile: expires %@, %@, get-task-allow %@",
       profile[@"ExpirationDate"],
       [profile[@"ProvisionsAllDevices"] boolValue] ? @"all devices (enterprise)" :
           [NSString stringWithFormat:@"%lu provisioned devices", (unsigned long)devices.count],
       entitlements[@"get-task-allow"]);
    S0(@"A application-identifier %@", entitlements[@"application-identifier"]);
    S0(@"A keychain-access-groups %@", [entitlements[@"keychain-access-groups"] componentsJoinedByString:@", "]);
    S0(@"A application-groups %@", [entitlements[@"com.apple.security.application-groups"] componentsJoinedByString:@", "]);
}

#pragma mark - B. Keychain

/// A this-device-only item: written on the first launch of an install, then
/// found again (or not) on later launches and reinstalls.
static void S0Keychain(void)
{
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                            (__bridge id)kSecAttrService: kS0Service,
                            (__bridge id)kSecAttrAccount: kS0Account,
                            (__bridge id)kSecReturnData: @YES,
                            (__bridge id)kSecReturnAttributes: @YES};
    CFTypeRef found = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
    if (status == errSecSuccess) {
        NSDictionary *item = CFBridgingRelease(found);
        S0(@"B keychain item FOUND from earlier: group %@, created %@, value %@",
           item[(__bridge id)kSecAttrAccessGroup], item[(__bridge id)kSecAttrCreationDate],
           S0Short(item[(__bridge id)kSecValueData]));
        return;
    }
    S0(@"B keychain item not found: %@", S0Status(status));
    uint8_t secret[32];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(secret), secret) != errSecSuccess) { S0(@"B random failed"); return; }
    NSData *value = [NSData dataWithBytes:secret length:sizeof(secret)];
    NSDictionary *add = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                          (__bridge id)kSecAttrService: kS0Service,
                          (__bridge id)kSecAttrAccount: kS0Account,
                          (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                          (__bridge id)kSecAttrSynchronizable: @NO,
                          (__bridge id)kSecValueData: value,
                          (__bridge id)kSecReturnAttributes: @YES};
    CFTypeRef added = NULL;
    status = SecItemAdd((__bridge CFDictionaryRef)add, &added);
    NSDictionary *attributes = added ? CFBridgingRelease(added) : nil;
    S0(@"B keychain add: %@, group %@, value %@", S0Status(status),
       attributes[(__bridge id)kSecAttrAccessGroup], S0Short(value));
    if (status != errSecSuccess) return;
    CFTypeRef again = NULL;
    status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &again);
    NSDictionary *read = again ? CFBridgingRelease(again) : nil;
    S0(@"B keychain read back: %@, same value %@", S0Status(status),
       [read[(__bridge id)kSecValueData] isEqual:value] ? @"yes" : @"NO");
}

#pragma mark - C. Secure Enclave

static NSString *S0RoundTrip(SecKeyRef privateKey)
{
    SecKeyRef publicKey = SecKeyCopyPublicKey(privateKey);
    if (!publicKey) return @"no public key";
    SecKeyAlgorithm algorithm = kSecKeyAlgorithmECIESEncryptionCofactorVariableIVX963SHA256AESGCM;
    if (!SecKeyIsAlgorithmSupported(publicKey, kSecKeyOperationTypeEncrypt, algorithm)) { CFRelease(publicKey); return @"ECIES not supported"; }
    uint8_t bytes[32];
    (void)SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes);
    NSData *plain = [NSData dataWithBytes:bytes length:sizeof(bytes)];
    CFErrorRef error = NULL;
    NSData *sealed = CFBridgingRelease(SecKeyCreateEncryptedData(publicKey, algorithm, (__bridge CFDataRef)plain, &error));
    CFRelease(publicKey);
    if (!sealed) return [NSString stringWithFormat:@"encrypt failed: %@", CFBridgingRelease(error)];
    NSData *opened = CFBridgingRelease(SecKeyCreateDecryptedData(privateKey, algorithm, (__bridge CFDataRef)sealed, &error));
    if (!opened) return [NSString stringWithFormat:@"decrypt failed: %@", CFBridgingRelease(error)];
    return [opened isEqual:plain] ? [NSString stringWithFormat:@"encrypt/decrypt ok (%lu bytes sealed)", (unsigned long)sealed.length]
                                  : @"decrypt MISMATCH";
}

static void S0SecureEnclave(void)
{
    NSData *tag = [kS0KeyTag dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassKey,
                            (__bridge id)kSecAttrApplicationTag: tag,
                            (__bridge id)kSecAttrTokenID: (__bridge id)kSecAttrTokenIDSecureEnclave,
                            (__bridge id)kSecReturnRef: @YES};
    CFTypeRef found = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
    if (status == errSecSuccess) {
        SecKeyRef key = (SecKeyRef)found;
        S0(@"C enclave key FOUND from earlier: %@", S0RoundTrip(key));
        CFRelease(key);
    } else {
        S0(@"C enclave key not found: %@", S0Status(status));
        CFErrorRef error = NULL;
        SecAccessControlRef access = SecAccessControlCreateWithFlags(kCFAllocatorDefault,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAccessControlPrivateKeyUsage, &error);
        if (!access) { S0(@"C access control failed: %@", CFBridgingRelease(error)); return; }
        NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
                                     (__bridge id)kSecAttrKeySizeInBits: @256,
                                     (__bridge id)kSecAttrTokenID: (__bridge id)kSecAttrTokenIDSecureEnclave,
                                     (__bridge id)kSecPrivateKeyAttrs: @{(__bridge id)kSecAttrIsPermanent: @YES,
                                                                        (__bridge id)kSecAttrApplicationTag: tag,
                                                                        (__bridge id)kSecAttrAccessControl: (__bridge id)access}};
        SecKeyRef key = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attributes, &error);
        CFRelease(access);
        if (!key) { S0(@"C enclave key create FAILED: %@", CFBridgingRelease(error)); return; }
        S0(@"C enclave key created: %@", S0RoundTrip(key));
        CFRelease(key);
    }
    // A key that needs the owner present is only created here, never used, so
    // nothing asks for Face ID during the check.
    CFErrorRef error = NULL;
    SecAccessControlRef presence = SecAccessControlCreateWithFlags(kCFAllocatorDefault,
        kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAccessControlPrivateKeyUsage | kSecAccessControlUserPresence, &error);
    if (!presence) { S0(@"C user-presence access control failed: %@", CFBridgingRelease(error)); return; }
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
                                 (__bridge id)kSecAttrKeySizeInBits: @256,
                                 (__bridge id)kSecAttrTokenID: (__bridge id)kSecAttrTokenIDSecureEnclave,
                                 (__bridge id)kSecPrivateKeyAttrs: @{(__bridge id)kSecAttrIsPermanent: @NO,
                                                                    (__bridge id)kSecAttrAccessControl: (__bridge id)presence}};
    SecKeyRef presenceKey = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attributes, &error);
    CFRelease(presence);
    S0(@"C user-presence enclave key create: %@", presenceKey ? @"ok" : [NSString stringWithFormat:@"FAILED %@", CFBridgingRelease(error)]);
    if (presenceKey) CFRelease(presenceKey);
}

#pragma mark - D. Passcode and biometry

static void S0Authentication(void)
{
    LAContext *context = [LAContext new];
    NSError *error = nil;
    BOOL owner = [context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error];
    S0(@"D passcode set: %@%@", owner ? @"yes" : @"NO",
       owner ? @"" : [NSString stringWithFormat:@" (LAError %ld)", (long)error.code]);
    NSError *biometryError = nil;
    BOOL biometry = [context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&biometryError];
    NSString *type = context.biometryType == LABiometryTypeFaceID ? @"Face ID"
        : context.biometryType == LABiometryTypeTouchID ? @"Touch ID"
        : context.biometryType == LABiometryTypeOpticID ? @"Optic ID" : @"none";
    S0(@"D biometry: %@, usable %@%@", type, biometry ? @"yes" : @"no",
       biometry ? @"" : [NSString stringWithFormat:@" (LAError %ld)", (long)biometryError.code]);
    S0(@"D NSFaceIDUsageDescription present: %@",
       [NSBundle.mainBundle objectForInfoDictionaryKey:@"NSFaceIDUsageDescription"] ? @"yes" : @"no (needed before Face ID is used)");
}

#pragma mark - E. Other apps' files (read only)

static NSString *S0ClassName(int value)
{
    switch (value) {
        case 1: return @"A Complete";
        case 2: return @"B CompleteUnlessOpen";
        case 3: return @"C UntilFirstAuth";
        case 4: return @"D None";
        case 7: return @"F";
        default: return [NSString stringWithFormat:@"%d", value];
    }
}

static NSArray<NSString *> *S0XattrNames(int fd)
{
    char names[4096];
    ssize_t length = flistxattr(fd, names, sizeof(names), XATTR_SHOWCOMPRESSION);
    if (length <= 0) return @[];
    NSMutableArray *result = [NSMutableArray new];
    for (char *name = names; name < names + length; name += strlen(name) + 1) [result addObject:@(name)];
    return result;
}

/// Protection classes and extended attribute names of up to 200 files of the
/// largest app, and whether the backup copy (NSFileManager, as wq_copy_entry)
/// keeps them. Nothing is written into the app's container.
static void S0OtherAppFiles(void)
{
    WQMAppModel *target = nil;
    for (WQMAppModel *app in [WQMAppCache load].apps) {
        if (!app.accessAvailable || !app.identityKnown || !app.bundleIdentifier.length) continue;
        if (!target || app.dataSize > target.dataSize) target = app;
    }
    if (!target) { S0(@"E no app to inspect (run a scan first)"); return; }
    int root = WQMBorrowAppContainer(target);
    if (root < 0) { S0(@"E cannot open the largest app's container"); return; }
    NSCountedSet *classes = [NSCountedSet new], *xattrs = [NSCountedSet new];
    NSMutableArray<NSString *> *samples = [NSMutableArray new];   // relative paths with something to keep
    __block NSUInteger files = 0, unreadable = 0;
    __block void (^walk)(int, NSString *, NSUInteger);
    __block __weak void (^weakWalk)(int, NSString *, NSUInteger);
    weakWalk = walk = ^(int fd, NSString *relative, NSUInteger depth) {
        if (files >= 200 || depth > 12) return;
        NSMutableArray<NSString *> *children = [NSMutableArray new];
        WQBulkList(fd, ^BOOL(const WQBulkEntry *entry) {
            if (files >= 200) return NO;
            NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->name length:entry->nameLength];
            if (!name || entry->error) return YES;
            NSString *path = relative.length ? [relative stringByAppendingPathComponent:name] : name;
            if (entry->type == WQBulkTypeDirectory) { [children addObject:name]; return YES; }
            if (entry->type != WQBulkTypeRegular) return YES;
            files++;
            int file = openat(fd, name.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
            if (file < 0) { unreadable++; [classes addObject:[NSString stringWithFormat:@"open failed: %s", strerror(errno)]]; return YES; }
            int value = fcntl(file, F_GETPROTECTIONCLASS);
            [classes addObject:value < 0 ? [NSString stringWithFormat:@"unknown (%s)", strerror(errno)] : S0ClassName(value)];
            NSArray *names = S0XattrNames(file);
            for (NSString *xattr in names) [xattrs addObject:xattr];
            if ((names.count || (value > 0 && value != 3)) && samples.count < 6) [samples addObject:path];
            close(file);
            return YES;
        });
        for (NSString *child in children) {
            int sub = openat(fd, child.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (sub < 0) continue;
            weakWalk(sub, relative.length ? [relative stringByAppendingPathComponent:child] : child, depth + 1);
            close(sub);
        }
    };
    walk(root, @"", 0);
    close(root);
    S0(@"E largest app: %lu files inspected, %lu could not be opened", (unsigned long)files, (unsigned long)unreadable);
    for (NSString *name in classes) S0(@"E   protection %@: %lu", name, (unsigned long)[classes countForObject:name]);
    for (NSString *name in xattrs) S0(@"E   xattr %@: %lu", name, (unsigned long)[xattrs countForObject:name]);
    if (!xattrs.count) S0(@"E   no extended attributes on these files");

    // Copy samples the way a backup does, and compare what survived.
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:@"s0-copy"];
    [NSFileManager.defaultManager removeItemAtPath:staging error:nil];
    [NSFileManager.defaultManager createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:nil];
    NSUInteger index = 0;
    for (NSString *relative in samples) {
        NSString *source = [target.containerPath stringByAppendingPathComponent:relative];
        NSString *copy = [staging stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu", (unsigned long)index++]];
        NSError *error = nil;
        BOOL copied = [NSFileManager.defaultManager copyItemAtPath:source toPath:copy error:&error];
        int sourceFD = open(source.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        int copyFD = copied ? open(copy.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) : -1;
        NSString *before = sourceFD >= 0 ? S0ClassName(fcntl(sourceFD, F_GETPROTECTIONCLASS)) : @"?";
        NSString *after = copyFD >= 0 ? S0ClassName(fcntl(copyFD, F_GETPROTECTIONCLASS)) : @"?";
        NSArray *xBefore = sourceFD >= 0 ? S0XattrNames(sourceFD) : @[];
        NSArray *xAfter = copyFD >= 0 ? S0XattrNames(copyFD) : @[];
        if (sourceFD >= 0) close(sourceFD);
        if (copyFD >= 0) close(copyFD);
        S0(@"E copy sample %lu: %@; protection %@ → %@; xattrs %lu → %lu%@", (unsigned long)index,
           copied ? @"copied" : [NSString stringWithFormat:@"FAILED %@", error.localizedDescription],
           before, after, (unsigned long)xBefore.count, (unsigned long)xAfter.count,
           [[NSSet setWithArray:xBefore] isEqualToSet:[NSSet setWithArray:xAfter]] ? @" (same names)" : @" (names DIFFER)");
    }
    if (!samples.count) S0(@"E no sample with a non-default protection class or extended attributes in the first 200 files");
    [NSFileManager.defaultManager removeItemAtPath:staging error:nil];
    wq_grant_release(target.containerPath);
}

#pragma mark - F. Our own files

static void S0OwnFiles(void)
{
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"s0-own.bin"];
    [[NSData dataWithBytes:"s0" length:2] writeToFile:path atomically:NO];
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CLOEXEC);
    if (fd < 0) { S0(@"F cannot open own file"); return; }
    NSMutableArray *results = [NSMutableArray new];
    for (NSNumber *wanted in @[@1, @2, @3]) {
        int rc = fcntl(fd, F_SETPROTECTIONCLASS, wanted.intValue);
        int now = fcntl(fd, F_GETPROTECTIONCLASS);
        [results addObject:[NSString stringWithFormat:@"set %@ → %@%@", S0ClassName(wanted.intValue), S0ClassName(now),
                            rc == 0 ? @"" : [NSString stringWithFormat:@" (%s)", strerror(errno)]]];
    }
    S0(@"F own file protection: %@", [results componentsJoinedByString:@"; "]);
    const char *name = "com.apple.metadata:com_apple_backup_excludeItem";
    int rc = fsetxattr(fd, name, "com.apple.backupd", 17, 0, 0);
    char value[64] = {0};
    ssize_t length = fgetxattr(fd, name, value, sizeof(value) - 1, 0, 0);
    S0(@"F own file xattr set: %@, read back: %@", rc == 0 ? @"ok" : @(strerror(errno)),
       length > 0 ? @(value) : @"none");
    close(fd);
    NSURL *url = [NSURL fileURLWithPath:path];
    NSError *error = nil;
    BOOL excluded = [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:&error];
    S0(@"F exclude from backup: %@", excluded ? @"ok" : error.localizedDescription);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

#pragma mark - G. Device key (S2)

static NSString *S0Hex(NSData *data)
{
    NSMutableString *hex = [NSMutableString new];
    for (NSUInteger index = 0; index < data.length; index++) [hex appendFormat:@"%02x", ((const uint8_t *)data.bytes)[index]];
    return hex;
}

/// WQMKeyStore on this signature: made once, then the same key on every launch.
/// Only the key ID is logged, never the key.
static void S0DeviceKey(void)
{
    WQMKeyStoreState before = WQMKeyStore.state;
    NSError *error = nil;
    NSMutableData *key = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error];
    if (!key) {
        S0(@"G device key FAILED (state before %ld): %@", (long)before, error);
        return;
    }
    NSString *keyID = S0Hex([WQMKeyStore keyIDForDeviceKey:key]);
    [key resetBytesInRange:NSMakeRange(0, key.length)];
    NSString *previous = [NSUserDefaults.standardUserDefaults stringForKey:@"WQMS2KeyID"];
    // State before: 0 none, 1 ready, 2 lost (after a reinstall: the keychain half outlived the
    // app and was replaced, as there was no encrypted backup), 3 unavailable (locked).
    S0(@"G device key %@ (state before %ld): version %lu, enclave %@, key ID %@%@",
       before == WQMKeyStoreStateNone ? @"CREATED" : before == WQMKeyStoreStateLost ? @"RECREATED after lost" : @"read",
       (long)before, (unsigned long)WQMKeyStore.keyVersion,
       WQMKeyStore.enclaveProtected ? @"yes" : @"NO", [keyID substringToIndex:16],
       previous ? ([previous isEqualToString:keyID] ? @" (same as last launch)" : @" (DIFFERENT from last launch)") : @"");
    [NSUserDefaults.standardUserDefaults setObject:keyID forKey:@"WQMS2KeyID"];
}

#pragma mark - H. Keychain isolation test items (S2)

/// Two items for the same-certificate reader app: one in the default group, one
/// in this app's own group (its application identifier).
static void S0IsolationItems(void)
{
    NSString *path = [NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSData *raw = path ? [NSData dataWithContentsOfFile:path] : nil;
    NSRange start = raw ? [raw rangeOfData:[@"<?xml" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, raw.length)] : NSMakeRange(NSNotFound, 0);
    NSRange end = raw ? [raw rangeOfData:[@"</plist>" dataUsingEncoding:NSUTF8StringEncoding] options:NSDataSearchBackwards range:NSMakeRange(0, raw.length)] : NSMakeRange(NSNotFound, 0);
    NSString *appID = nil;
    if (start.location != NSNotFound && end.location != NSNotFound) {
        NSDictionary *profile = [NSPropertyListSerialization propertyListWithData:
            [raw subdataWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)] options:0 format:NULL error:NULL];
        appID = profile[@"Entitlements"][@"application-identifier"];
    }
    for (NSString *account in @[@"default-group", @"own-group"]) {
        BOOL own = [account isEqualToString:@"own-group"];
        if (own && !appID.length) { S0(@"H no application identifier: own-group item skipped"); continue; }
        NSMutableDictionary *item = [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                                       (__bridge id)kSecAttrService: @"mumu.wqm.s2.isolation",
                                       (__bridge id)kSecAttrAccount: account} mutableCopy];
        if (own) item[(__bridge id)kSecAttrAccessGroup] = appID;
        SecItemDelete((__bridge CFDictionaryRef)item);
        item[(__bridge id)kSecValueData] = [account dataUsingEncoding:NSUTF8StringEncoding];
        item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
        item[(__bridge id)kSecReturnAttributes] = @YES;
        CFTypeRef added = NULL;
        OSStatus status = SecItemAdd((__bridge CFDictionaryRef)item, &added);
        NSDictionary *attributes = added ? CFBridgingRelease(added) : nil;
        S0(@"H isolation item %@: %@, group %@", account, S0Status(status), attributes[(__bridge id)kSecAttrAccessGroup]);
    }
}

#pragma mark - I. Another WQManager's file half (S2)

/// Whether an app that reads other apps' containers, as WQManager does, can read
/// the file half of another WQManager install. Reads its size only; logs no bytes.
static void S0OtherFileHalf(void)
{
    WQMAppModel *target = nil;
    for (WQMAppModel *app in [WQMAppCache load].apps) {
        if ([app.bundleIdentifier.lowercaseString hasSuffix:@".wqmanager"] &&
            ![app.bundleIdentifier isEqualToString:NSBundle.mainBundle.bundleIdentifier]) target = app;
    }
    if (!target) { S0(@"I no other WQManager in the app list (run a scan first)"); return; }
    int root = WQMBorrowAppContainer(target);
    if (root < 0) { S0(@"I %@: container could not be opened (%s)", target.bundleIdentifier, strerror(errno)); return; }
    NSString *base = @"Library/Application Support/WQManager";
    for (NSString *relative in @[base, [base stringByAppendingPathComponent:@"Keys"]]) {
        int fd = openat(root, relative.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (fd < 0) { S0(@"I %@: open failed: %s", relative, strerror(errno)); continue; }
        NSMutableArray *names = [NSMutableArray new];
        WQBulkList(fd, ^BOOL(const WQBulkEntry *entry) {
            NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->name length:entry->nameLength];
            if (name) [names addObject:name];
            return YES;
        });
        close(fd);
        S0(@"I %@ lists: %@", relative, [[names sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]);
    }
    NSString *file = [base stringByAppendingPathComponent:@"Keys/device.key"];
    int fd = openat(root, file.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        S0(@"I %@: open failed: %s", file, strerror(errno));
    } else {
        uint8_t buffer[512];
        ssize_t got = read(fd, buffer, sizeof(buffer));
        S0(@"I %@: READ %zd bytes%@", file, got, got < 0 ? [NSString stringWithFormat:@" (%s)", strerror(errno)] : @"");
        memset(buffer, 0, sizeof(buffer));
        close(fd);
    }
    close(root);
    wq_grant_release(target.containerPath);
}

#pragma mark - J. Encryption throughput (S4)

static double S0Elapsed(uint64_t start)
{
    static mach_timebase_info_data_t timebase;
    if (!timebase.denom) mach_timebase_info(&timebase);
    return (double)(mach_absolute_time() - start) * timebase.numer / timebase.denom / 1e9;
}

/// Where encrypted backups lose their time on this device: CPU alone, plain writes,
/// plain copies and encrypt+write, into a default folder and into Staging (protected
/// CompleteUnlessOpen). 64 MB each, once per install of the test build.
static void S0Throughput(void)
{
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"WQMS4Throughput"]) return;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WQMS4Throughput"];
    const NSUInteger size = 64 << 20;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"s4-bench"];
    NSString *staging = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:@"s4-bench"];
    for (NSString *folder in @[tmp, staging]) {
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    NSMutableData *chunk = [NSMutableData dataWithLength:1 << 20];
    arc4random_buf(chunk.mutableBytes, chunk.length);
    NSString *source = [tmp stringByAppendingPathComponent:@"source.bin"];
    int fd = open(source.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    for (NSUInteger index = 0; index < size / chunk.length; index++) write(fd, chunk.bytes, chunk.length);
    fsync(fd); close(fd);
    NSData *key = [WQMCrypto randomBytes:32 error:NULL];
    double mb = size / 1048576.0;

    // CPU only.
    NSMutableData *memory = [NSMutableData dataWithLength:size];
    arc4random_buf(memory.mutableBytes, memory.length);
    uint64_t start = mach_absolute_time();
    NSData *sealed = [WQMCrypto sealStream:memory key:key error:NULL];
    S0(@"J encrypt in memory: %.0f MB/s (%lu bytes)", mb / S0Elapsed(start), (unsigned long)sealed.length);
    sealed = nil; memory = nil;

    for (NSString *folder in @[tmp, staging]) {
        NSString *where = folder == tmp ? @"tmp" : @"Staging";
        // Plain writes of the same 1 MiB + 16 segments.
        NSString *plain = [folder stringByAppendingPathComponent:@"plain.bin"];
        NSMutableData *segment = [chunk mutableCopy];
        [segment appendData:[NSMutableData dataWithLength:16]];
        start = mach_absolute_time();
        fd = open(plain.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        for (NSUInteger index = 0; index < size / chunk.length; index++) write(fd, segment.bytes, segment.length);
        close(fd);
        S0(@"J write %@: %.0f MB/s", where, mb / S0Elapsed(start));
        // Plain read + write copy.
        NSString *copy = [folder stringByAppendingPathComponent:@"copy.bin"];
        start = mach_absolute_time();
        int in = open(source.fileSystemRepresentation, O_RDONLY);
        int out = open(copy.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        NSMutableData *buffer = [NSMutableData dataWithLength:1 << 20];
        ssize_t got;
        while ((got = read(in, buffer.mutableBytes, buffer.length)) > 0) write(out, buffer.bytes, (size_t)got);
        close(in); close(out);
        S0(@"J read+write copy %@: %.0f MB/s", where, mb / S0Elapsed(start));
        // Encrypt+write as backups do.
        NSString *encrypted = [folder stringByAppendingPathComponent:@"encrypted.bin"];
        start = mach_absolute_time();
        in = open(source.fileSystemRepresentation, O_RDONLY);
        out = open(encrypted.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        NSData *digest = nil;
        (void)[WQMCrypto encryptStreamFrom:in to:out key:key digest:&digest progress:nil error:NULL];
        close(in); close(out);
        S0(@"J encryptStream %@: %.0f MB/s", where, mb / S0Elapsed(start));
        // Reading the encrypted file back without writing.
        start = mach_absolute_time();
        in = open(encrypted.fileSystemRepresentation, O_RDONLY);
        (void)[WQMCrypto decryptStreamFrom:in to:-1 key:key digest:&digest progress:nil error:NULL];
        close(in);
        S0(@"J decrypt (verify) %@: %.0f MB/s", where, mb / S0Elapsed(start));
        int check = open(encrypted.fileSystemRepresentation, O_RDONLY);
        S0(@"J protection class of a new file in %@: %d", where, check >= 0 ? fcntl(check, F_GETPROTECTIONCLASS) : -1);
        if (check >= 0) close(check);
    }
    for (NSString *folder in @[tmp, staging]) [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
}

#pragma mark - K. Real backup data (S4)

/// The newest plaintext backup in the library as the source: reading its files alone,
/// then encrypting it as a backup does (removed afterwards). Tells whether real, cloned
/// app files read slowly. Once per install of the test build.
static void S0RealData(void)
{
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"WQMS4RealDataClassC"]) return;
    WQMBackupRecord *source = nil;
    for (WQMBackupRecord *record in [WQMBackupStore allBackups]) {
        if (!record.encrypted && (!source || record.totalBytes > source.totalBytes)) source = record;
    }
    if (!source) { S0(@"K no plaintext backup to read"); return; }
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WQMS4RealDataClassC"];
    S0(@"K source: %@ backup, %llu bytes, parts %@", source.scopeCode, source.totalBytes, [source.parts componentsJoinedByString:@","]);

    // Read every regular file once, 1 MiB at a time.
    __block unsigned long long bytes = 0, files = 0, compressed = 0;
    __block double slowest = 0;
    __block NSString *slowestName = @"";
    NSMutableData *buffer = [NSMutableData dataWithLength:1 << 20];
    uint64_t start = mach_absolute_time();
    for (NSString *part in source.parts) {
        NSString *root = [source.path stringByAppendingPathComponent:part];
        NSDirectoryEnumerator *walk = [NSFileManager.defaultManager enumeratorAtPath:root];
        for (NSString *relative in walk) {
            if (![walk.fileAttributes.fileType isEqual:NSFileTypeRegular]) continue;
            NSString *path = [root stringByAppendingPathComponent:relative];
            struct stat info;
            if (lstat(path.fileSystemRepresentation, &info) == 0 && (info.st_flags & UF_COMPRESSED)) compressed++;
            uint64_t one = mach_absolute_time();
            int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
            if (fd < 0) continue;
            ssize_t got;
            while ((got = read(fd, buffer.mutableBytes, buffer.length)) > 0) bytes += (unsigned long long)got;
            close(fd);
            files++;
            double took = S0Elapsed(one);
            if (took > slowest) { slowest = took; slowestName = relative; }
        }
    }
    double readSeconds = S0Elapsed(start);
    S0(@"K read only: %llu files (%llu compressed), %llu bytes in %.1fs = %.0f MB/s; slowest file %.2fs (%@)",
       files, compressed, bytes, readSeconds, bytes / 1048576.0 / MAX(readSeconds, 0.001), slowest, slowestName.lastPathComponent);

    // Encrypt it the way a backup does, into a scratch library, then remove it.
    NSData *key = [WQMCrypto randomBytes:32 error:NULL];
    NSString *library = [WQMBackupStorage.stagingPath stringByAppendingPathComponent:@"s4-real-library"];
    WQMEncryptedBackupStats *stats = [WQMEncryptedBackupStats new];
    NSError *error = nil;
    NSString *written = [WQMEncryptedBackup writeFromDirectory:source.path parts:source.parts summary:@{@"Probe": @YES}
                                                     deviceKey:key keyVersion:1 library:library
                                                       staging:WQMBackupStorage.stagingPath stats:stats progress:nil error:&error];
    S0(@"K encrypt: %@; %lu files, %llu bytes, width %lu; wall %.1fs (walk %.1f, files %.1f, metadata %.1f); summed open %.1f, create %.1f, encrypt+write %.1f = %.0f MB/s",
       written ? @"ok" : error, (unsigned long)stats.files, stats.bytes, (unsigned long)stats.width, stats.wallSeconds,
       stats.walkSeconds, stats.encryptWallSeconds, stats.metadataSeconds, stats.openSeconds, stats.createSeconds,
       stats.encryptSeconds, stats.bytes / 1048576.0 / MAX(stats.encryptWallSeconds, 0.001));
    [NSFileManager.defaultManager removeItemAtPath:library error:NULL];
}

#pragma mark - L. Creating many small files per protection class (S4)

/// 1,000 files of 16 KB each: in tmp (default class), in Staging (inherits
/// CompleteUnlessOpen), and in Staging created as class C with open_dprotected_np.
/// Tells whether creating class B files is what makes encrypted backups slow.
static void S0SmallFiles(void)
{
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"WQMS4SmallFiles"]) return;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WQMS4SmallFiles"];
    NSMutableData *data = [NSMutableData dataWithLength:16 << 10];
    arc4random_buf(data.mutableBytes, data.length);
    NSArray *cases = @[@[@"tmp, default", NSTemporaryDirectory(), @0],
                       @[@"Staging, inherited", WQMBackupStorage.stagingPath, @0],
                       @[@"Staging, created as class C", WQMBackupStorage.stagingPath, @3]];
    for (NSArray *one in cases) {
        NSString *folder = [one[1] stringByAppendingPathComponent:[NSString stringWithFormat:@"s4-small-%@", NSUUID.UUID.UUIDString]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        int wanted = [one[2] intValue];
        int classSeen = -1;
        uint64_t start = mach_absolute_time();
        for (int index = 0; index < 1000; index++) {
            NSString *path = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%d", index]];
            int fd = wanted ? open_dprotected_np(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, wanted, 0, 0600)
                            : open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
            if (fd < 0) continue;
            (void)write(fd, data.bytes, data.length);
            if (index == 0) classSeen = fcntl(fd, F_GETPROTECTIONCLASS);
            close(fd);
        }
        double seconds = S0Elapsed(start);
        S0(@"L 1000 x 16 KB, %@ (class %d): %.2fs = %.1f ms per file", one[0], classSeen, seconds, seconds);
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    }
}

#pragma mark - M. Opening another app (restore result, 2026-12-09)

/// Whether LaunchServices opens another app for us: tried once per install (it leaves
/// WQManager), with Settings as the app.
static void S0OpenOtherApp(void)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:@"WQMS0OpenAppTried"]) {
        S0(@"M open app: tried on an earlier launch");
        return;
    }
    [defaults setBool:YES forKey:@"WQMS0OpenAppTried"];
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    id (*send)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id workspace = [workspaceClass respondsToSelector:defaultSel] ? send(workspaceClass, defaultSel) : nil;
    BOOL responds = [workspace respondsToSelector:openSel];
    if (!responds) {
        S0(@"M open app: workspace %@, openApplicationWithBundleID: NOT available", workspace ? @"yes" : @"NO");
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL opened = ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, openSel, @"com.apple.Preferences");
        S0(@"M open app: openApplicationWithBundleID:(Settings) returned %@", opened ? @"YES" : @"NO");
    });
}

#pragma mark - Run

void WQMSecurityProbeRunIfBuilt(void)
{
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *logPath = [documents stringByAppendingPathComponent:@"s0-results.log"];
    if (![NSFileManager.defaultManager fileExistsAtPath:logPath])
        [NSFileManager.defaultManager createFileAtPath:logPath contents:nil attributes:nil];
    gS0Log = [NSFileHandle fileHandleForWritingAtPath:logPath];
    [gS0Log seekToEndOfFile];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    gS0Launch = (NSUInteger)[defaults integerForKey:@"WQMS0Launches"] + 1;
    [defaults setInteger:(NSInteger)gS0Launch forKey:@"WQMS0Launches"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        S0(@"---- S0 start (launch %lu of this install's data)", (unsigned long)gS0Launch);
        S0Signing();
        S0Keychain();
        S0SecureEnclave();
        S0Authentication();
        S0OtherAppFiles();
        S0OwnFiles();
        S0DeviceKey();
        S0OpenOtherApp();
        S0IsolationItems();
        S0OtherFileHalf();
        S0SmallFiles();
        S0Throughput();
        S0RealData();
        S0(@"---- S0 done");
        [gS0Log synchronizeFile];
    });
}

#endif
