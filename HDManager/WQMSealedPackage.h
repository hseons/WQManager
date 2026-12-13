#import <Foundation/Foundation.h>

@class WQMBackupRecord;
@class WQMEncryptedBackup;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const WQMSealedPackageErrorDomain;

typedef NS_ENUM(NSInteger, WQMSealedPackageError) {
    /// The password (or transfer key) does not open it. Nothing was imported.
    WQMSealedPackageErrorWrongPassword = 1,
    /// Not a package this app makes: no wrap of the kind, parameters out of range, damaged.
    WQMSealedPackageErrorInvalid,
    /// The library already holds this very backup.
    WQMSealedPackageErrorAlreadyThere,
    /// The backup changed since it was listed, or its content does not match what it records.
    WQMSealedPackageErrorChanged,
    /// Not enough free space.
    WQMSealedPackageErrorSpace,
    /// Writing or moving failed.
    WQMSealedPackageErrorIO,
};

/// A backup leaving this device sealed (docs/BACKUP_ENCRYPTION_PLAN.md §8): an encrypted
/// container whose content key K is wrapped once, by a key from a password (an export,
/// Kind "password") or by a one-time transfer key (a Wi‑Fi migration, Kind "transfer"), never
/// by this device's key. An encrypted backup leaves as it is, only its header changes; a plain
/// one is encrypted on the way out. Taking one in checks every block before it is kept.
@interface WQMSealedPackage : NSObject

/// A summary key marking a package made from a plain backup: a Wi‑Fi migration of a plain
/// backup arrives plain again.
@property (class, nonatomic, readonly) NSString *plainMark;

/// An encrypted container (header.plist) rather than a plain backup folder.
+ (BOOL)isSealedPackageAtPath:(NSString *)path;

/// Writes `backup` (in the library, unchanged since it was listed) as a container at
/// `destination` (which must not exist), K wrapped once by `wrappingKey` as `kind` with
/// `fields` in the clear. An encrypted backup needs `deviceKey`. `markPlain` marks a plain
/// backup's package with +plainMark. Progress is a fraction; returning NO cancels.
+ (BOOL)sealBackup:(WQMBackupRecord *)backup
                to:(NSString *)destination
              kind:(NSString *)kind
       wrappingKey:(NSData *)wrappingKey
            fields:(NSDictionary *)fields
         deviceKey:(nullable NSData *)deviceKey
         markPlain:(BOOL)markPlain
          progress:(nullable BOOL (^)(double fraction))progress
             error:(NSError *_Nullable *_Nullable)error;

/// The parameters of a password package's wrap, if they are ones this app makes; nil otherwise
/// (checked before any key is derived, so a crafted file cannot stall the app).
+ (nullable NSDictionary *)passwordParametersAtPath:(NSString *)path;

/// Opens a package with its one wrap of `kind`. WrongPassword when `key` does not open it.
+ (nullable WQMEncryptedBackup *)openPackageAtPath:(NSString *)path kind:(NSString *)kind wrappingKey:(NSData *)key
                                             error:(NSError *_Nullable *_Nullable)error;

/// Checks every block of an opened package, then makes it an encrypted backup of this device:
/// K wrapped with `deviceKey` only, moved into the library, registered as imported (never a
/// safety backup). The package folder is moved, not copied.
+ (nullable WQMBackupRecord *)adoptPackage:(WQMEncryptedBackup *)package
                                 deviceKey:(NSData *)deviceKey
                                keyVersion:(NSUInteger)keyVersion
                                  progress:(nullable BOOL (^)(double fraction))progress
                                     error:(NSError *_Nullable *_Nullable)error;

/// Decrypts an opened package into `destination` (which must not exist) as a plain backup
/// folder: the files and a manifest.plist without +plainMark. The caller imports it as a
/// plain backup, which checks its content hashes.
+ (BOOL)unsealPackage:(WQMEncryptedBackup *)package
                   to:(NSString *)destination
             progress:(nullable BOOL (^)(double fraction))progress
                error:(NSError *_Nullable *_Nullable)error;

/// One sentence for a failure of the methods above.
+ (NSString *)messageForError:(nullable NSError *)error;

@end

NS_ASSUME_NONNULL_END
