#import <Foundation/Foundation.h>

@class WQMBackupRecord;
NS_ASSUME_NONNULL_BEGIN

/// wqmanager://receive?url=<http://private-address:port/uuid>&sha256=<64 hex>&key=<43 base64url>
/// (docs/BACKUP_ENCRYPTION_PLAN.md §8.3): where to download, the digest of the file, and the
/// one-time 256-bit transfer key that opens it. Exactly these three; the key is checked for
/// length and characters. Shown as a QR code face to face, so the key never crosses the network.
@interface WQMMigrationCode : NSObject
@property (nonatomic, readonly) NSURL *URL;
@property (nonatomic, readonly) NSString *digest;
@property (nonatomic, readonly) NSData *transferKey;
+ (nullable NSString *)codeWithDownloadURL:(NSURL *)url digest:(NSString *)digest transferKey:(NSData *)transferKey;
+ (nullable instancetype)parse:(NSString *)code;
/// A code from WQManager 0.7.0 (no transfer key): not accepted, but recognised, so the person
/// is told to update the sending phone rather than that the code is invalid.
+ (BOOL)isLegacyCode:(NSString *)code;
/// Whether the text starts like a transfer code this app reads (scheme://receive?),
/// so a camera or photo can skip unrelated QR codes before parsing.
+ (BOOL)hasReceivePrefix:(NSString *)text;
@end

@interface WQMMigrationTransfer : NSObject
/// Call on the main thread. Reports bytes, then verification, then publication. A received
/// encrypted backup stays encrypted with this device's key: `deviceKey` is asked for then (on
/// the main thread; it may make the first key), and not at all for a plain one.
- (void)receiveCode:(WQMMigrationCode *)code
           progress:(void (^)(int64_t received, int64_t total))progress
          verifying:(void (^)(void))verifying
          importing:(void (^)(void))importing
          deviceKey:(nullable void (^)(void (^reply)(NSData *_Nullable deviceKey, NSUInteger keyVersion, NSError *_Nullable error)))deviceKey
         completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
