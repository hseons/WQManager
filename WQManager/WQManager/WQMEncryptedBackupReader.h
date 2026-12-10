#import <Foundation/Foundation.h>
#import "WQMEncryptedBackup.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// Reading an encrypted backup of the library when it is needed (docs/BACKUP_ENCRYPTION_PLAN.md
/// §9.2): what files it holds, one file decrypted for a preview or to take back, the
/// plaintext hashes for comparing, a new note or protected flag. Nothing is decrypted
/// that was not asked for, and what is decrypted lives in a private temporary folder
/// that goes when the reader does (launch housekeeping catches what a crash leaves).
@interface WQMEncryptedBackupReader : NSObject

/// Opens `backup` with this device's key after checking it is an encrypted backup in the
/// library that has not changed since it was listed. The error's description is a plain
/// sentence (+messageForError:).
+ (nullable instancetype)readerForBackup:(WQMBackupRecord *)backup error:(NSError *_Nullable *_Nullable)error;

/// One sentence for a failure to open or read an encrypted backup: the phone is locked,
/// the key is gone, another key made it, it is damaged.
+ (NSString *)messageForError:(nullable NSError *)error;

@property (nonatomic, readonly) WQMEncryptedBackup *container;
/// What the unencrypted backup keeps in manifest.plist.
@property (nonatomic, readonly) NSDictionary *summary;

- (nullable NSArray<WQMEncryptedEntry *> *)entriesWithError:(NSError *_Nullable *_Nullable)error;
/// The entry at a path relative to the backup ("Documents/notes.txt").
- (nullable WQMEncryptedEntry *)entryAtPath:(NSString *)relativePath error:(NSError *_Nullable *_Nullable)error;

/// One file decrypted (and checked) into this reader's temporary folder, readable only
/// while the phone is unlocked, under its own name. Gone with -discardTemporaryCopies or
/// the reader.
- (nullable NSURL *)temporaryCopyOfEntry:(WQMEncryptedEntry *)entry error:(NSError *_Nullable *_Nullable)error;
- (void)discardTemporaryCopies;

/// Path → SHA-256 of the plaintext for every file, from the file table (no block is read).
- (nullable NSDictionary<NSString *, NSData *> *)fileHashesWithError:(NSError *_Nullable *_Nullable)error;

/// Checks every block (verifyWithProgress) and records the result like a plaintext check.
- (BOOL)verifyWithProgress:(nullable BOOL (^)(int64_t bytes))progress error:(NSError *_Nullable *_Nullable)error;

/// A new note and protected flag: the encrypted summary is rewritten (§6.3) and the
/// registry follows the new fingerprint, so the backup stays registered as it was.
+ (BOOL)updateBackup:(WQMBackupRecord *)backup note:(NSString *)note protected:(BOOL)protectedBackup
               error:(NSError *_Nullable *_Nullable)error;

/// Encrypted backups in the library that the registry does not know (or that changed since it
/// recorded them) but this device's key opens: their summary is read and they are registered
/// as imported, so they are listed with their app and work like any other; never as a safety
/// backup. `deviceKey` nil: the key is taken only when it opens without asking (no
/// verification), otherwise nothing happens. Returns how many were registered.
+ (NSUInteger)adoptUnregisteredBackupsWithDeviceKey:(nullable NSData *)deviceKey;

/// Tests: where temporary copies go (default NSTemporaryDirectory()).
+ (void)setTemporaryRootForTesting:(nullable NSString *)root;

@end

NS_ASSUME_NONNULL_END
