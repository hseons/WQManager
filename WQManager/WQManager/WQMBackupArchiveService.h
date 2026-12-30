#import <Foundation/Foundation.h>

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupArchiveService : NSObject

+ (NSString *)backupContentTypeIdentifier;

- (void)prepareExportForBackup:(WQMBackupRecord *)backup
                    completion:(void (^)(NSURL *_Nullable exportURL, NSError *_Nullable error))completion;

- (void)importBackupAtURL:(NSURL *)sourceURL
               completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

/// Consumes the extracted directory under an app-owned migration staging folder.
- (void)importStagedMigrationAtURL:(NSURL *)url
    completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

#pragma mark Sealed (docs/BACKUP_ENCRYPTION_PLAN.md §8)

/// An export sealed with a password (§8.1): an encrypted backup leaves with only its header
/// changed (K wrapped for the password alone), a plain one is encrypted on the way out. An
/// encrypted backup needs `deviceKey`, taken by the caller (verified). Progress 0–1 on any queue.
- (void)prepareSealedExportForBackup:(WQMBackupRecord *)backup
                            password:(NSString *)password
                           deviceKey:(nullable NSData *)deviceKey
                            progress:(nullable void (^)(double fraction))progress
                          completion:(void (^)(NSURL *_Nullable exportURL, NSError *_Nullable error))completion;

/// A file to import that is sealed with a password (asks for it), rather than a plain backup.
+ (BOOL)isSealedPackageAtURL:(NSURL *)url;

/// A chosen backup may be a legacy backup directory or a single-file .wqbackup archive.
/// A single-file archive is unpacked once into a temporary directory; the caller owns that
/// directory and must delete it. A directory is returned as is (temporary NO).
+ (void)prepareImportSourceAtURL:(NSURL *)url
                      completion:(void (^)(NSURL *_Nullable source, BOOL temporary, NSError *_Nullable error))completion;

/// Whether `password` opens the package (about half a second; off the main thread): nil when it
/// does, else a WQMSealedPackage error (WrongPassword, Invalid). Nothing is copied or kept.
+ (nullable NSError *)checkSealedPassword:(NSString *)password forURL:(NSURL *)url;

/// Imports a password package (§8.2): its parameters are checked before any key is derived; a
/// wrong password imports nothing (WQMSealedPackageErrorWrongPassword); every block is checked;
/// it becomes an encrypted backup of this device (K wrapped with `deviceKey`), registered as
/// imported. Errors carry WQMSealedPackage's domain; +[WQMSealedPackage messageForError:].
- (void)importSealedBackupAtURL:(NSURL *)url
                       password:(NSString *)password
                      deviceKey:(NSData *)deviceKey
                     keyVersion:(NSUInteger)keyVersion
                       progress:(nullable void (^)(double fraction))progress
                     completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

/// A Wi‑Fi migration sealed with a fresh 256-bit transfer key (§8.3), which goes into the code
/// only: the network carries ciphertext. An encrypted backup needs `deviceKey`; a plain one is
/// encrypted for the trip and arrives plain.
- (NSProgress *)prepareSealedMigrationForBackup:(WQMBackupRecord *)backup
                                      deviceKey:(nullable NSData *)deviceKey
    completion:(void (^)(NSURL *_Nullable file, NSString *_Nullable digest, NSData *_Nullable transferKey,
                         NSError *_Nullable error))completion;

/// Whether a received package (unpacked under the migration staging folder) will be kept
/// encrypted, so this device's key is needed. Read from the clear header; the sealed summary
/// decides what is actually done.
+ (BOOL)stagedMigrationNeedsDeviceKey:(NSURL *)url;

/// Takes in a received package opened with `transferKey`: a sealed plain backup is decrypted
/// and imported plain (its content hashes checked); an encrypted one is checked block by block
/// and kept encrypted with `deviceKey`. Registered as imported either way.
- (void)importStagedSealedMigrationAtURL:(NSURL *)url
                             transferKey:(NSData *)transferKey
                               deviceKey:(nullable NSData *)deviceKey
                              keyVersion:(NSUInteger)keyVersion
    completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

- (void)deleteBackup:(WQMBackupRecord *)backup
           completion:(void (^)(BOOL success, NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

