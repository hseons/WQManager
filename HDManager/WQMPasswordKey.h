#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A 256-bit key from a password a person typed, for the recovery password and the export
/// password (docs/BACKUP_ENCRYPTION_PLAN.md §5.7, §8.1): PBKDF2-HMAC-SHA256 over the password
/// in Unicode NFC (the same password typed with another keyboard or on another device can be
/// other bytes), a 16-byte random salt, iterations calibrated on this device to about half a
/// second and never fewer than 600,000. The parameters travel in the clear next to what the key
/// seals; those read back are checked before any work, so a crafted file cannot stall the app.
@interface WQMPasswordKey : NSObject

/// The words written next to a sealed value: KDF, Normalization, Salt, Iterations.
@property (class, nonatomic, readonly) NSString *kdfName;          // "PBKDF2-SHA256"
@property (class, nonatomic, readonly) NSString *normalizationName; // "NFC"

/// The password as the key is made from it: NFC, UTF-8.
+ (NSData *)bytesOfPassword:(NSString *)password;

/// Fresh parameters for a new password: KDF, Normalization, Salt (16 random bytes) and
/// Iterations (calibrated). Nil only when random bytes cannot be had.
+ (nullable NSDictionary<NSString *, id> *)newParametersWithError:(NSError *_Nullable *_Nullable)error;

/// Whether parameters read from a file are ones this app would make: the names above, a
/// 16-byte salt, 600,000 to 20,000,000 iterations.
+ (BOOL)acceptsParameters:(NSDictionary *)parameters;

/// The key, or nil when the parameters are not accepted. The caller wipes it after use.
+ (nullable NSMutableData *)keyFromPassword:(NSString *)password parameters:(NSDictionary *)parameters
                                      error:(NSError *_Nullable *_Nullable)error;

/// Tests: a fixed iteration count instead of calibrating (still at least 600,000).
+ (void)setIterationsForTesting:(uint32_t)iterations;

@end

NS_ASSUME_NONNULL_END
