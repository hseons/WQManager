#import <Foundation/Foundation.h>

@class LAContext;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const WQMKeyStoreErrorDomain;
/// The key was made, replaced or switched, or verification turned on or off (posted on the main
/// queue, after the change).
FOUNDATION_EXPORT NSNotificationName const WQMKeyStoreDidChangeNotification;

typedef NS_ENUM(NSInteger, WQMKeyStoreError) {
    /// One half is gone (keychain cleared, file deleted, another signature).
    /// Never replaced silently: old encrypted backups would be lost for good (§5.6).
    WQMKeyStoreErrorLost = 1,
    WQMKeyStoreErrorNotCreated,
    WQMKeyStoreErrorStoreFailed,
    WQMKeyStoreErrorReadBackFailed,
    WQMKeyStoreErrorEnclaveFailed,
    /// The halves are there but cannot be read now: the phone is locked (both are
    /// readable only while it is unlocked). Not a lost key; try again once unlocked.
    WQMKeyStoreErrorUnavailable,
};

typedef NS_ENUM(NSInteger, WQMKeyStoreState) {
    /// No device key yet: made on the first encrypted backup.
    WQMKeyStoreStateNone = 0,
    WQMKeyStoreStateReady,
    WQMKeyStoreStateLost,
    /// Cannot tell right now: the phone is locked.
    WQMKeyStoreStateUnavailable,
};

/// Where the keychain half and the Secure Enclave key live. The real one uses the
/// keychain; tests substitute one in memory.
@protocol WQMKeyStoreBackend <NSObject>
/// Stored keychain half of `version`; nil and no error when there is none.
- (nullable NSData *)keychainHalfForVersion:(NSUInteger)version context:(nullable LAContext *)context
                                      error:(NSError *_Nullable *_Nullable)error;
/// Stores the half of `version`, in place of one that is there. On failure the one that was
/// there must still be there: it may be the only copy of a key in use.
- (BOOL)storeKeychainHalf:(NSData *)blob version:(NSUInteger)version error:(NSError *_Nullable *_Nullable)error;
- (void)deleteKeychainHalfForVersion:(NSUInteger)version;
/// Versions that have a keychain half, whether or not the file half is still there;
/// nil when the keychain cannot be read now (locked), which is not "none".
- (nullable NSArray<NSNumber *> *)keychainHalfVersions;

@property (nonatomic, readonly) BOOL enclaveAvailable;
- (nullable id)enclaveKeyForVersion:(NSUInteger)version context:(nullable LAContext *)context;
- (nullable id)createEnclaveKeyForVersion:(NSUInteger)version userPresence:(BOOL)userPresence
                                    error:(NSError *_Nullable *_Nullable)error;
- (void)deleteEnclaveKeyForVersion:(NSUInteger)version;
- (nullable NSData *)enclaveEncrypt:(NSData *)plaintext key:(id)key error:(NSError *_Nullable *_Nullable)error;
- (nullable NSData *)enclaveDecrypt:(NSData *)sealed key:(id)key error:(NSError *_Nullable *_Nullable)error;
@optional
/// Which install the keychain halves and enclave keys are named for; nil for the names used
/// before installs were told apart. Apps signed with the same shared certificate have one
/// App ID and see each other's keychain items by name (docs/BACKUP_ENCRYPTION_PLAN.md §12.3):
/// under one name, a second WQManager took the first one's key for its own leftovers and
/// removed it. The key store sets this before every use.
@property (nonatomic, copy, nullable) NSString *scope;
/// As -enclaveKeyForVersion:context:, telling "there is none" (nil, no error) from "it could
/// not be looked up now" (nil with an error: a locked phone, a keychain that does not
/// answer). Without this method every nil means there is none.
- (nullable id)enclaveKeyForVersion:(NSUInteger)version context:(nullable LAContext *)context
                              error:(NSError *_Nullable *_Nullable)error;
@end

/// The keychain and Secure Enclave as the app uses them.
@interface WQMKeychainKeyStoreBackend : NSObject <WQMKeyStoreBackend>
/// nil: the app's default keychain access group.
@property (nonatomic, copy, nullable) NSString *accessGroup;
@property (nonatomic, copy, nullable) NSString *scope;
@end

/// The device key M (docs/BACKUP_ENCRYPTION_PLAN.md §5.1–§5.3):
/// M = HKDF(Sk ‖ Sf). Sk is in the keychain, this device only, sealed to a Secure
/// Enclave key where there is one; Sf is a file in the app's sandbox. A copy of the
/// sandbox without the keychain, or the keychain without the sandbox, opens nothing.
/// M is never stored; it is put together when needed and should be wiped after use.
@interface WQMKeyStore : NSObject

+ (WQMKeyStoreState)state;
+ (NSUInteger)keyVersion;
/// Whether the keychain half is sealed by the Secure Enclave.
+ (BOOL)enclaveProtected;

/// M, created first when there is none and `create` is YES. Each new half is read
/// back before it is used. When the key was lost it is made again only if the library
/// holds no encrypted backup (none would be lost with it): the leftovers go first, as
/// after deleting and reinstalling the app, or creation stopped halfway (§5.6).
/// Otherwise it fails with WQMKeyStoreErrorLost and creates nothing. While the phone
/// is locked it fails with WQMKeyStoreErrorUnavailable.
/// `context`: an LAContext the user already passed (§5.4). The caller wipes the
/// returned bytes (resetBytesInRange) when done.
+ (nullable NSMutableData *)deviceKeyCreatingIfNeeded:(BOOL)create context:(nullable LAContext *)context
                                                error:(NSError *_Nullable *_Nullable)error;

/// 16 bytes derived from M: tells "made with another device key" from "damaged"
/// without revealing M (§5.7).
+ (NSData *)keyIDForDeviceKey:(NSData *)deviceKey;
/// 16 bytes naming the current key without opening it: derived from the file half, which is
/// read without verification. Tells whether something kept for "the key" (a recovery
/// password) belongs to this one; reveals nothing of M or of the file half. Nil when there
/// is no key or the phone is locked.
+ (nullable NSData *)currentKeyMarker;

#pragma mark Verification (docs/BACKUP_ENCRYPTION_PLAN.md §5.4)

/// Whether opening the key needs Face ID, Touch ID or the passcode (the enclave key carries
/// user presence).
@property (class, nonatomic, readonly) BOOL verificationEnabled;
/// Turns verification on or off: Sk is opened with `context` (already evaluated when
/// verification is on), sealed to a new enclave key with or without user presence, read
/// back, and only then the old enclave key goes. M does not change.
+ (BOOL)setVerificationEnabled:(BOOL)enabled context:(nullable LAContext *)context
                         error:(NSError *_Nullable *_Nullable)error;
/// The context one operation was verified with (a backup, a restore, a browse): every key
/// read during it uses this instead of asking again. Nil ends it.
+ (void)setOperationContext:(nullable LAContext *)context;

/// The first device key, with or without verification (the first-time question, §5.4).
+ (nullable NSMutableData *)createDeviceKeyWithVerification:(BOOL)verification context:(nullable LAContext *)context
                                                     error:(NSError *_Nullable *_Nullable)error;
/// The key was lost: what is left goes and a new key is made, whatever encrypted backups
/// remain (the person was told they will not open again, §5.6).
+ (nullable NSMutableData *)replaceLostDeviceKeyWithVerification:(BOOL)verification context:(nullable LAContext *)context
                                                          error:(NSError *_Nullable *_Nullable)error;

#pragma mark Changing the key (§5.6)

/// A new key is being switched to: made, not yet in use (WQMKeyChange finishes it).
@property (class, nonatomic, readonly) BOOL hasPendingKeyChange;
/// The key being switched to: made now (with the current verification setting) or, after an
/// interruption, read back. The current key stays in use until -commitKeyChange.
+ (nullable NSMutableData *)nextDeviceKeyWithContext:(nullable LAContext *)context error:(NSError *_Nullable *_Nullable)error;
/// The new key becomes the key; the old halves and enclave key go.
+ (BOOL)commitKeyChangeWithError:(NSError *_Nullable *_Nullable)error;
/// The version of the key being switched to; 0 when none is.
@property (class, nonatomic, readonly) NSUInteger pendingKeyVersion;

+ (void)setBackendForTesting:(nullable id<WQMKeyStoreBackend>)backend;

@end

NS_ASSUME_NONNULL_END
