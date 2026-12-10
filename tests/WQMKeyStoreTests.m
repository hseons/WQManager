#import <Foundation/Foundation.h>
#import "WQMKeyStore.h"
#import "WQMBackupStorage.h"
#include <sys/stat.h>

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

/// Keychain and Secure Enclave in memory. "Sealing" XORs with the key's own pad,
/// so only the matching key opens it.
@interface WQMMemoryBackend : NSObject <WQMKeyStoreBackend>
@property (nonatomic) BOOL enclaveAvailable;
@property (nonatomic) BOOL failStore;
@property (nonatomic) BOOL corruptReads;
/// The next store fails and takes the stored half with it, as deleting first and adding
/// after does when the add fails.
@property (nonatomic) BOOL failNextStoreLosingIt;
/// The enclave key cannot be looked up now (a locked phone), which is not "there is none".
@property (nonatomic) BOOL enclaveLookupFails;
/// The phone is locked: the keychain answers errSecInteractionNotAllowed.
@property (nonatomic) BOOL locked;
/// The next listing of versions fails (a keychain that does not answer just then).
@property (nonatomic) BOOL failNextListing;
/// Which install the key store names its items for (nil: the names from before installs were
/// told apart). Everything below is what is stored under that name: one keychain, as apps
/// signed with the same shared certificate have.
@property (nonatomic, copy) NSString *scope;
@property (nonatomic, readonly) NSMutableDictionary<NSNumber *, NSData *> *halves;
@property (nonatomic, readonly) NSMutableDictionary<NSNumber *, NSData *> *enclaveKeys;
/// Which enclave keys were made needing user presence.
@property (nonatomic, readonly) NSMutableSet<NSNumber *> *presence;
/// Every name's items: [halves, enclave keys, presence] by scope ("" for the old names).
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray *> *stores;
@end

@implementation WQMMemoryBackend

- (instancetype)init
{
    self = [super init];
    _stores = [NSMutableDictionary new];
    _enclaveAvailable = YES;
    return self;
}

- (NSArray *)store
{
    NSString *name = self.scope ?: @"";
    if (!self.stores[name]) self.stores[name] = @[[NSMutableDictionary new], [NSMutableDictionary new], [NSMutableSet new]];
    return self.stores[name];
}
- (NSMutableDictionary<NSNumber *, NSData *> *)halves { return self.store[0]; }
- (NSMutableDictionary<NSNumber *, NSData *> *)enclaveKeys { return self.store[1]; }
- (NSMutableSet<NSNumber *> *)presence { return self.store[2]; }

- (NSData *)keychainHalfForVersion:(NSUInteger)version context:(id)context error:(NSError **)error
{
    if (self.locked) {
        if (error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:-25308 userInfo:nil];
        return nil;
    }
    NSData *half = self.halves[@(version)];
    if (half && self.corruptReads) {
        NSMutableData *changed = [half mutableCopy];
        ((uint8_t *)changed.mutableBytes)[changed.length - 1] ^= 1;
        return changed;
    }
    return half;
}

- (BOOL)storeKeychainHalf:(NSData *)blob version:(NSUInteger)version error:(NSError **)error
{
    if (self.failNextStoreLosingIt) {
        self.failNextStoreLosingIt = NO;
        [self.halves removeObjectForKey:@(version)];
        if (error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:-34018 userInfo:nil];
        return NO;
    }
    if (self.failStore) {
        if (error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:-34018 userInfo:nil];
        return NO;
    }
    self.halves[@(version)] = blob;
    return YES;
}

- (void)deleteKeychainHalfForVersion:(NSUInteger)version { [self.halves removeObjectForKey:@(version)]; }
- (NSArray<NSNumber *> *)keychainHalfVersions
{
    if (self.failNextListing) { self.failNextListing = NO; return nil; }
    return self.locked ? nil : self.halves.allKeys;
}
- (id)enclaveKeyForVersion:(NSUInteger)version context:(id)context { return self.enclaveKeys[@(version)]; }
- (id)enclaveKeyForVersion:(NSUInteger)version context:(id)context error:(NSError **)error
{
    if (self.enclaveLookupFails) {
        if (error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:-25308 userInfo:nil];
        return nil;
    }
    return self.enclaveKeys[@(version)];
}

- (id)createEnclaveKeyForVersion:(NSUInteger)version userPresence:(BOOL)userPresence error:(NSError **)error
{
    uint8_t pad[64];
    arc4random_buf(pad, sizeof(pad));
    self.enclaveKeys[@(version)] = [NSData dataWithBytes:pad length:sizeof(pad)];
    if (userPresence) [self.presence addObject:@(version)]; else [self.presence removeObject:@(version)];
    return self.enclaveKeys[@(version)];
}

- (void)deleteEnclaveKeyForVersion:(NSUInteger)version { [self.enclaveKeys removeObjectForKey:@(version)]; }

- (NSData *)xor:(NSData *)data with:(NSData *)pad
{
    NSMutableData *out = [data mutableCopy];
    for (NSUInteger index = 0; index < out.length; index++) {
        ((uint8_t *)out.mutableBytes)[index] ^= ((const uint8_t *)pad.bytes)[index % pad.length];
    }
    return out;
}

- (NSData *)enclaveEncrypt:(NSData *)plaintext key:(id)key error:(NSError **)error
{
    NSMutableData *sealed = [[key subdataWithRange:NSMakeRange(0, 4)] mutableCopy];
    [sealed appendData:[self xor:plaintext with:key]];
    return sealed;
}

- (NSData *)enclaveDecrypt:(NSData *)sealed key:(id)key error:(NSError **)error
{
    if (sealed.length < 4 || ![[sealed subdataWithRange:NSMakeRange(0, 4)] isEqualToData:[key subdataWithRange:NSMakeRange(0, 4)]]) {
        if (error) *error = [NSError errorWithDomain:@"memory" code:1 userInfo:nil];
        return nil;
    }
    return [self xor:[sealed subdataWithRange:NSMakeRange(4, sealed.length - 4)] with:key];
}

@end

static NSString *WQMKeyFile(void)
{
    return [WQMBackupStorage.keysPath stringByAppendingPathComponent:@"device.key"];
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [WQMBackupStorage setHomeForTesting:home];
        WQMMemoryBackend *backend = [WQMMemoryBackend new];
        [WQMKeyStore setBackendForTesting:backend];

        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateNone, @"no device key before the first encrypted backup");
        NSError *error = nil;
        WQMAssert(![WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&error] &&
                  error.code == WQMKeyStoreErrorNotCreated, @"asking without creating makes nothing");
        WQMAssert(!backend.halves.count && ![fm fileExistsAtPath:WQMKeyFile()], @"nothing was stored");

        NSMutableData *first = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error];
        WQMAssert(first.length == 32, @"the device key is 256 bits");
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady && WQMKeyStore.keyVersion == 1, @"key version 1 is ready");
        WQMAssert(WQMKeyStore.enclaveProtected, @"the keychain half is sealed by the enclave when there is one");
        NSMutableData *again = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL];
        WQMAssert([again isEqualToData:first], @"the same halves give the same key");
        NSData *keyID = [WQMKeyStore keyIDForDeviceKey:first];
        WQMAssert(keyID.length == 16 && [keyID isEqualToData:[WQMKeyStore keyIDForDeviceKey:again]] &&
                  ![keyID isEqualToData:[first subdataWithRange:NSMakeRange(0, 16)]], @"the key ID is derived, stable and not part of the key");

        // The file half: owner only, out of system backups.
        struct stat info;
        WQMAssert(stat(WQMKeyFile().fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0600,
                  @"the file half is readable by the owner only");
        NSNumber *excluded = nil;
        [[NSURL fileURLWithPath:WQMKeyFile()] getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:NULL];
        WQMAssert(excluded.boolValue, @"the file half is left out of system backups");

        // The keychain half alone is not the key, nor is the file half.
        NSDictionary *blob = [NSPropertyListSerialization propertyListWithData:backend.halves[@1] options:0 format:NULL error:NULL];
        NSDictionary *file = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:WQMKeyFile()]
                                                                       options:0 format:NULL error:NULL];
        WQMAssert(![blob[@"Half"] isEqualToData:first] && ![file[@"Half"] isEqualToData:first] &&
                  [blob[@"Wrapped"] boolValue], @"neither stored half is the key; the keychain one is sealed");

        // Locked: nothing can be read, and that is not a lost key.
        NSData *savedFile = [NSData dataWithContentsOfFile:WQMKeyFile()];
        backend.locked = YES;
        error = nil;
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateUnavailable, @"a locked keychain is unavailable, not lost");
        WQMAssert(![WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error] &&
                  error.code == WQMKeyStoreErrorUnavailable, @"while locked the key is not handed out");
        WQMAssert(backend.halves.count == 1 && [fm fileExistsAtPath:WQMKeyFile()], @"and nothing is replaced while locked");
        backend.locked = NO;
        chmod(WQMKeyFile().fileSystemRepresentation, 0000);
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateUnavailable, @"a file half that cannot be read now is unavailable");
        chmod(WQMKeyFile().fileSystemRepresentation, 0600);
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady, @"readable again: ready");

        // Lost halves are reported, never silently replaced while an encrypted backup needs them.
        NSString *container = [WQMBackupStorage.libraryPath stringByAppendingPathComponent:@"_encrypted/0B5E7C2A-0000-4000-8000-000000000001"];
        [fm createDirectoryAtPath:container withIntermediateDirectories:YES attributes:nil error:NULL];
        [fm removeItemAtPath:WQMKeyFile() error:NULL];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateLost, @"a missing file half is a lost key");
        error = nil;
        WQMAssert(![WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error] && error.code == WQMKeyStoreErrorLost,
                  @"a lost key is not recreated while an encrypted backup is in the library");
        WQMAssert(backend.halves.count == 1 && backend.halves[@1], @"the keychain half survives a lost file half");
        [savedFile writeToFile:WQMKeyFile() atomically:YES];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:first],
                  @"with the file half back, the same key opens again");
        [fm removeItemAtPath:container error:NULL];

        NSData *savedHalf = backend.halves[@1];
        [backend.halves removeAllObjects];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateLost, @"a missing keychain half is a lost key");
        backend.halves[@1] = savedHalf;
        NSData *savedEnclave = backend.enclaveKeys[@1];
        [backend.enclaveKeys removeAllObjects];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateLost, @"a sealed half without its enclave key is a lost key");
        backend.enclaveKeys[@1] = savedEnclave;
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady, @"everything back: ready");

        [@"garbage" writeToFile:WQMKeyFile() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateLost, @"an unreadable file half is a lost key");
        [savedFile writeToFile:WQMKeyFile() atomically:YES];

        // Deleted and reinstalled: the keychain half stayed, the sandbox (file half and
        // library) went. With no encrypted backup to lose, a new key is made (§5.6).
        [fm removeItemAtPath:WQMKeyFile() error:NULL];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateLost, @"after a reinstall the leftover keychain half reads as lost");
        error = nil;
        WQMAssert(![WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:&error] && error.code == WQMKeyStoreErrorLost,
                  @"only a request to create makes a new key");
        NSMutableData *fresh = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error];
        WQMAssert(fresh.length == 32 && ![fresh isEqualToData:first] && WQMKeyStore.state == WQMKeyStoreStateReady &&
                  WQMKeyStore.keyVersion == 1 && backend.halves.count == 1 && backend.enclaveKeys.count == 1,
                  @"with nothing to lose, the leftovers go and a new key is made");
        // Creation that stopped after the keychain half (and enclave key) were written.
        [fm removeItemAtPath:WQMKeyFile() error:NULL];
        WQMAssert([WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL].length == 32 &&
                  WQMKeyStore.state == WQMKeyStoreStateReady && backend.enclaveKeys.count == 1,
                  @"a creation that stopped halfway is made again in one try");
        [savedFile writeToFile:WQMKeyFile() atomically:YES];
        backend.halves[@1] = savedHalf;
        backend.enclaveKeys[@1] = savedEnclave;
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady, @"the original key restored for what follows");

        // Verification (§5.4): on and off without changing the key; the enclave key is replaced.
        NSMutableData *before = [WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL];
        WQMAssert(!WQMKeyStore.verificationEnabled, @"verification is off unless asked for");
        WQMAssert([WQMKeyStore setVerificationEnabled:YES context:nil error:&error], [NSString stringWithFormat:@"verification turns on (%@)", error]);
        WQMAssert(WQMKeyStore.verificationEnabled && backend.enclaveKeys.count == 1 && [backend.presence containsObject:@10001] &&
                  !backend.enclaveKeys[@1], @"a new enclave key needing presence replaces the old one");
        WQMAssert([[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:before], @"the key itself does not change");
        WQMAssert([WQMKeyStore setVerificationEnabled:NO context:nil error:NULL] && !WQMKeyStore.verificationEnabled &&
                  backend.enclaveKeys.count == 1 && backend.enclaveKeys[@20001] && ![backend.presence containsObject:@20001],
                  @"and off again, with yet another enclave key");
        WQMAssert([[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:before], @"still the same key");
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady, @"ready after switching");

        // A switch whose store fails must not cost the half in use, even when the keychain
        // lost it while failing: the old half is written back, whatever went wrong.
        backend.failNextStoreLosingIt = YES;
        error = nil;
        WQMAssert(![WQMKeyStore setVerificationEnabled:YES context:nil error:&error] && error, @"a switch whose store fails is reported");
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady && !WQMKeyStore.verificationEnabled &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:before],
                  @"and the key in use is still there, as it was");
        WQMAssert(backend.enclaveKeys.count == 1 && backend.enclaveKeys[@20001], @"with its enclave key, and no other left behind");

        // A keychain half that is there but is not a half: no key can be put together from it.
        NSNumber *inUse = @(WQMKeyStore.keyVersion);
        NSData *savedBlob = backend.halves[inUse];
        backend.halves[inUse] = [@"not a half" dataUsingEncoding:NSUTF8StringEncoding];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateLost, @"a keychain half that cannot be read as one is a lost key, not a ready one");
        backend.halves[inUse] = savedBlob;

        // The enclave key cannot be looked up right now: that is not a lost key, and nothing
        // is made or replaced.
        backend.enclaveLookupFails = YES;
        error = nil;
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateUnavailable, @"an enclave key that cannot be looked up is not a lost key");
        WQMAssert(![WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error] && error.code == WQMKeyStoreErrorUnavailable,
                  @"the key is unavailable for now");
        WQMAssert([backend.halves[inUse] isEqualToData:savedBlob] && backend.enclaveKeys.count == 1 && backend.enclaveKeys[@20001],
                  @"and nothing was replaced");
        backend.enclaveLookupFails = NO;
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:before], @"once it can be, the same key again");

        // Changing the key (§5.6): the next key is made beside the current one, which stays
        // in use until the change is committed; an interruption reads the same next key back.
        NSMutableData *next = [WQMKeyStore nextDeviceKeyWithContext:nil error:&error];
        WQMAssert(next.length == 32 && ![next isEqualToData:before] && WQMKeyStore.hasPendingKeyChange &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:before],
                  @"the next key exists while the current one is still the key");
        // A next key that cannot be read just now (a locked phone, an enclave key that cannot be
        // looked up) is kept: backups may already be sealed with it. Only one that is gone is made again.
        NSUInteger nextVersion = WQMKeyStore.pendingKeyVersion;
        NSData *nextBlob = backend.halves[@(nextVersion)];
        backend.enclaveLookupFails = YES;
        error = nil;
        WQMAssert(![WQMKeyStore nextDeviceKeyWithContext:nil error:&error] && error.code == WQMKeyStoreErrorUnavailable &&
                  WQMKeyStore.pendingKeyVersion == nextVersion && [backend.halves[@(nextVersion)] isEqualToData:nextBlob],
                  @"a next key that cannot be read right now is reported and kept");
        backend.enclaveLookupFails = NO;
        WQMAssert([[WQMKeyStore nextDeviceKeyWithContext:nil error:NULL] isEqualToData:next], @"once it can be read it is the same next key");
        [backend.halves removeObjectForKey:@(nextVersion)];
        NSMutableData *remade = [WQMKeyStore nextDeviceKeyWithContext:nil error:NULL];
        WQMAssert(remade.length == 32 && ![remade isEqualToData:next] && WQMKeyStore.hasPendingKeyChange,
                  @"a next key whose keychain half is gone is made again");
        next = remade;
        WQMAssert([[WQMKeyStore nextDeviceKeyWithContext:nil error:NULL] isEqualToData:next], @"after an interruption the same next key comes back");
        WQMAssert([WQMKeyStore commitKeyChangeWithError:&error] && !WQMKeyStore.hasPendingKeyChange &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:next] &&
                  backend.halves.count == 1 && backend.enclaveKeys.count == 1, @"committed: the next key is the key, the old one is gone");

        // Lost with encrypted backups left: a new key only when asked to replace it.
        NSString *kept = [WQMBackupStorage.libraryPath stringByAppendingPathComponent:@"_encrypted/0B5E7C2A-0000-4000-8000-000000000002"];
        [fm createDirectoryAtPath:kept withIntermediateDirectories:YES attributes:nil error:NULL];
        [fm removeItemAtPath:WQMKeyFile() error:NULL];
        WQMAssert(![WQMKeyStore createDeviceKeyWithVerification:NO context:nil error:NULL], @"the first-key call does not replace a lost key with backups left");
        NSMutableData *replaced = [WQMKeyStore replaceLostDeviceKeyWithVerification:YES context:nil error:&error];
        WQMAssert(replaced.length == 32 && WQMKeyStore.state == WQMKeyStoreStateReady && WQMKeyStore.verificationEnabled,
                  @"replacing a lost key makes a new one, with verification as chosen");
        [fm removeItemAtPath:kept error:NULL];
        [fm removeItemAtPath:WQMBackupStorage.keysPath error:NULL];
        [backend.halves removeAllObjects];
        [backend.enclaveKeys removeAllObjects];
        WQMAssert([WQMKeyStore createDeviceKeyWithVerification:YES context:nil error:NULL].length == 32 && WQMKeyStore.verificationEnabled,
                  @"the first key can be made with verification");
        [fm removeItemAtPath:WQMBackupStorage.keysPath error:NULL];
        [backend.halves removeAllObjects];
        [backend.enclaveKeys removeAllObjects];

        // A half that does not read back as written: nothing is kept.
        [fm removeItemAtPath:WQMBackupStorage.keysPath error:NULL];
        [backend.halves removeAllObjects];
        [backend.enclaveKeys removeAllObjects];
        backend.corruptReads = YES;
        error = nil;
        WQMAssert(![WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error] &&
                  error.code == WQMKeyStoreErrorReadBackFailed, @"a half that reads back differently is refused");
        WQMAssert(!backend.halves.count && !backend.enclaveKeys.count && ![fm fileExistsAtPath:WQMKeyFile()],
                  @"a failed creation leaves nothing behind");
        backend.corruptReads = NO;

        backend.failStore = YES;
        error = nil;
        WQMAssert(![WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:&error] &&
                  error.code == WQMKeyStoreErrorStoreFailed, @"a keychain that refuses the half fails creation");
        WQMAssert(!backend.halves.count && !backend.enclaveKeys.count && ![fm fileExistsAtPath:WQMKeyFile()] &&
                  WQMKeyStore.state == WQMKeyStoreStateNone, @"and leaves nothing behind");
        backend.failStore = NO;

        // Without a Secure Enclave the keychain half is stored as it is.
        backend.enclaveAvailable = NO;
        NSMutableData *plainKey = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL];
        WQMAssert(plainKey.length == 32 && !WQMKeyStore.enclaveProtected && !backend.enclaveKeys.count,
                  @"without an enclave the key still works, unsealed");
        WQMAssert(![plainKey isEqualToData:first], @"a new key is a different key");

        // A keychain that does not answer once while the next key of a reset is being made: the
        // key in use is not touched (taken for "no versions", the next key would be version 1
        // again, and making it removes that enclave key and replaces that half in place).
        [fm removeItemAtPath:home error:NULL];
        WQMMemoryBackend *flaky = [WQMMemoryBackend new];
        [WQMKeyStore setBackendForTesting:flaky];
        NSMutableData *inUseKey = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL];
        NSUInteger inUseVersion = WQMKeyStore.keyVersion;
        flaky.failNextListing = YES;
        error = nil;
        WQMAssert(inUseKey && ![WQMKeyStore nextDeviceKeyWithContext:nil error:&error] && error.code == WQMKeyStoreErrorUnavailable &&
                  !WQMKeyStore.hasPendingKeyChange, @"with the versions unlistable no next key is made");
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady && WQMKeyStore.keyVersion == inUseVersion &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:inUseKey],
                  @"and the key in use is still the key");
        NSMutableData *afterwards = [WQMKeyStore nextDeviceKeyWithContext:nil error:NULL];
        WQMAssert(afterwards && WQMKeyStore.pendingKeyVersion == inUseVersion + 1 &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:inUseKey],
                  @"once it answers, the next key gets the next version, beside the key in use");
        [fm removeItemAtPath:home error:NULL];

        // Two WQManagers signed with the same shared certificate see one keychain (§12.3): each
        // names its items for itself, so the second neither takes the first one's half for its
        // own lost key nor removes it, whatever it does with its own.
        WQMMemoryBackend *shared = [WQMMemoryBackend new];
        [WQMKeyStore setBackendForTesting:shared];
        NSString *firstHome = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *secondHome = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [WQMBackupStorage setHomeForTesting:firstHome];
        NSMutableData *firstKey = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL];
        WQMAssert(firstKey.length == 32 && WQMKeyStore.state == WQMKeyStoreStateReady, @"the first install has its key");
        [WQMBackupStorage setHomeForTesting:secondHome];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateNone, @"a second install sees no key of its own, not a lost one");
        NSMutableData *secondKey = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL];
        WQMAssert(secondKey.length == 32 && ![secondKey isEqualToData:firstKey] && WQMKeyStore.state == WQMKeyStoreStateReady,
                  @"and makes its own");
        // It loses its file half and replaces the key, then resets it: all within its own name.
        [fm removeItemAtPath:WQMKeyFile() error:NULL];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateLost, @"its own lost key is still told as lost");
        WQMAssert([WQMKeyStore replaceLostDeviceKeyWithVerification:NO context:nil error:NULL] != nil, @"and replaced");
        WQMAssert([WQMKeyStore nextDeviceKeyWithContext:nil error:NULL] != nil && [WQMKeyStore commitKeyChangeWithError:NULL],
                  @"and reset");
        [WQMBackupStorage setHomeForTesting:firstHome];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:firstKey],
                  @"the first install's key is untouched by all of it");

        // An install whose key was made before installs were told apart keeps the old names: its
        // key still opens, and a new install beside it leaves it alone.
        NSString *oldHome = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        WQMMemoryBackend *oldAndNew = [WQMMemoryBackend new];
        [WQMKeyStore setBackendForTesting:oldAndNew];
        [WQMBackupStorage setHomeForTesting:oldHome];
        NSMutableData *oldKey = [WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL];
        NSString *madeUnder = oldAndNew.stores.allKeys.firstObject;
        WQMAssert(oldKey && oldAndNew.stores.count == 1 && madeUnder.length == 32, @"a new key is stored under the install's own name");
        // As an earlier build left it: no name of its own, the items under the old shared name.
        oldAndNew.stores[@""] = oldAndNew.stores[madeUnder];
        [oldAndNew.stores removeObjectForKey:madeUnder];
        [fm removeItemAtPath:[WQMBackupStorage.keysPath stringByAppendingPathComponent:@"install"] error:NULL];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:oldKey],
                  @"a key under the old names is still found and opens");
        NSString *newHome = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [WQMBackupStorage setHomeForTesting:newHome];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateNone, @"a new install beside it does not take the old-named half for its own lost key");
        WQMAssert([WQMKeyStore deviceKeyCreatingIfNeeded:YES context:nil error:NULL] != nil, @"and makes a key of its own");
        [WQMBackupStorage setHomeForTesting:oldHome];
        WQMAssert(WQMKeyStore.state == WQMKeyStoreStateReady &&
                  [[WQMKeyStore deviceKeyCreatingIfNeeded:NO context:nil error:NULL] isEqualToData:oldKey],
                  @"which leaves the old-named key as it was");
        for (NSString *path in @[firstHome, secondHome, oldHome, newHome]) [fm removeItemAtPath:path error:NULL];
        [WQMBackupStorage setHomeForTesting:home];

        [fm removeItemAtPath:home error:NULL];
        if (gFailures == 0) fprintf(stdout, "WQMKeyStoreTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
