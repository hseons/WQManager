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
#import "WQAccess.h"
#import "WQBulkListing.h"
#import "WQMAppCache.h"
#import "WQMAppModel.h"
#import "WQMContainerAccess.h"
#import "WQMKeyStore.h"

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
    S0(@"G device key %@: version %lu, enclave %@, key ID %@%@",
       before == WQMKeyStoreStateNone ? @"CREATED" : @"read", (unsigned long)WQMKeyStore.keyVersion,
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
        S0IsolationItems();
        S0OtherFileHalf();
        S0(@"---- S0 done");
        [gS0Log synchronizeFile];
    });
}

#endif
