#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const WQMRecoveryPasswordErrorDomain;

typedef NS_ENUM(NSInteger, WQMRecoveryPasswordError) {
    /// No recovery file opens with this password. Nothing was changed.
    WQMRecoveryPasswordErrorWrongPassword = 1,
    /// The library holds no recovery file.
    WQMRecoveryPasswordErrorNone,
    /// Shorter than WQMPasswordStrength.minimumLength.
    WQMRecoveryPasswordErrorTooShort,
    /// The file could not be written (or removed).
    WQMRecoveryPasswordErrorWriteFailed,
};

/// What a recovery did.
@interface WQMRecoveryResult : NSObject
/// Backups that now open with this device's current key.
@property (nonatomic) NSUInteger recovered;
/// Already did before (nothing to do).
@property (nonatomic) NSUInteger alreadyThere;
/// Sealed with a key no recovery file opened with this password, or damaged: left as they are.
@property (nonatomic) NSUInteger otherKey;
/// Opened, but the new key could not be written into them (a full disk): left as they were,
/// still openable with the recovery password; trying again later carries on.
@property (nonatomic) NSUInteger failed;
/// The password typed is now the recovery password of the current key: written for it, or it
/// already was. NO when that key has one of its own, set since (left as the person set it), or
/// when it could not be written.
@property (nonatomic) BOOL passwordKept;
@end

/// The recovery password (docs/BACKUP_ENCRYPTION_PLAN.md §5.7): the device key M sealed with a
/// key from a password, kept in the backup library as `_keys/<KeyID>.plist`, so it goes where
/// the library goes (the Files switch, a device backup restored to a new phone). When M cannot
/// be had any more (another signature, a cleared keychain, a new phone), the password opens the
/// old M once and every encrypted backup it sealed gets a wrap for this device's current key.
/// M is never written anywhere else, and the old M is not kept.
@interface WQMRecoveryPassword : NSObject

/// <library>/_keys
@property (class, nonatomic, readonly) NSString *folderPath;
/// A recovery password is set for the current key (its file names this key's marker).
@property (class, nonatomic, readonly) BOOL isSet;
/// When it was set; nil when it is not.
@property (class, nonatomic, readonly, nullable) NSDate *setDate;
/// The library holds at least one recovery file (for any key): offered when the key is lost.
@property (class, nonatomic, readonly) BOOL hasAnyFile;
/// The library holds the recovery file of a key other than the current one that some encrypted
/// backup still needs (the key was replaced, or a recovery left backups behind): recovering is
/// still offered beside the current key's own recovery password. Reads the header of every
/// encrypted backup.
@property (class, nonatomic, readonly) BOOL hasFileForOtherKey;

/// Sets, or replaces, the recovery password of the current key. `deviceKey` is M, taken by the
/// caller after the person verified (§5.7: no old password needed while the key is here).
/// Recovery files of other keys go once no backup needs them (+removeUnneededFilesExceptKeyID:).
+ (BOOL)setPassword:(NSString *)password deviceKey:(NSData *)deviceKey keyVersion:(NSUInteger)keyVersion
              error:(NSError *_Nullable *_Nullable)error;
/// Removes the recovery password of the current key. That of another key stays while a backup
/// still needs it.
+ (BOOL)removeWithError:(NSError *_Nullable *_Nullable)error;
/// Recovery files that open a key no backup needs any more go: those of keys other than `keyID`
/// (the current key) that seal no encrypted backup in the library the current key cannot open.
/// After a key reset that is the replaced key's (§5.6); the file of a key lost earlier stays
/// until its backups are recovered, being the only way left into them. Nothing goes when the
/// library cannot be listed.
+ (void)removeUnneededFilesExceptKeyID:(NSData *)keyID;

/// Whether the password opens a recovery file (about half a second per file; off the main thread).
/// Asked before a lost key is replaced, so a wrong password changes nothing at all.
+ (BOOL)passwordOpensAnyFile:(NSString *)password;

/// The password opens recovery files; every encrypted backup sealed with one of the keys they
/// hold gets a wrap for `deviceKey` (this device's current M, version `keyVersion`), the old
/// wraps go, the registry follows, unregistered ones this opens are listed as imported, and the
/// recovery password is kept, now for the current key (unless that key has one of its own
/// already: -passwordKept). The old keys' recovery files go once no backup needs them. Under the
/// backup store lock; long-running: call it off the main thread. A wrong password changes
/// nothing (WrongPassword).
+ (nullable WQMRecoveryResult *)recoverWithPassword:(NSString *)password deviceKey:(NSData *)deviceKey
                                          keyVersion:(NSUInteger)keyVersion
                                            progress:(nullable void (^)(NSUInteger done, NSUInteger total))progress
                                               error:(NSError *_Nullable *_Nullable)error;

@end

NS_ASSUME_NONNULL_END
