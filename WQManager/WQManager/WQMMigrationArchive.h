#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMMigrationArchive : NSObject

// Synchronous streaming operations for a worker queue. Destination paths must be owned by the caller.
+ (nullable NSString *)packDirectory:(NSURL *)package toFile:(NSURL *)file cancellation:(NSProgress *)cancellation
                              error:(NSError **)error;
+ (BOOL)unpackFile:(NSURL *)file expectedDigest:(NSString *)digest toNewDirectory:(NSURL *)package
      cancellation:(NSProgress *)cancellation error:(NSError **)error;

// Single-file backup export. The archive carries a small root marker recording whether the
// contained backup is a sealed container, so import can choose the password flow before unpacking.
+ (nullable NSString *)packBackupDirectory:(NSURL *)package sealed:(BOOL)sealed toFile:(NSURL *)file
                              cancellation:(NSProgress *)cancellation error:(NSError **)error;
+ (BOOL)unpackBackupFile:(NSURL *)file toNewDirectory:(NSURL *)package cancellation:(NSProgress *)cancellation
                   error:(NSError **)error;
// YES sealed, NO plain, nil when file is not a backup export archive.
+ (nullable NSNumber *)backupExportSealedAtFile:(NSURL *)file;

@end

NS_ASSUME_NONNULL_END
