#import <Foundation/Foundation.h>
#import "WQMFileCatalog.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// An encrypted backup seen as a file catalog (docs/BACKUP_ENCRYPTION_PLAN.md §6, S4b-3): its file
/// table becomes the catalog the file pages use, each entry carrying the plaintext's SHA-256 so
/// comparing needs no decryption; one file is decrypted only when it is opened or taken out.
/// With verification on, the caller has the owner verified first (WQMKeyAuthenticator).
@interface WQMEncryptedCatalog : NSObject

/// The regular files of `backup`, largest first; nil (and a sentence) when it cannot be opened.
+ (nullable WQMFileCatalog *)catalogForBackup:(WQMBackupRecord *)backup error:(NSString *_Nullable *_Nullable)error;
/// One file decrypted to `destination` (a new file); NO when it could not be.
+ (BOOL)copyFile:(NSString *)relativePath ofBackup:(WQMBackupRecord *)backup toURL:(NSURL *)destination
           error:(NSString *_Nullable *_Nullable)error;

@end

NS_ASSUME_NONNULL_END
