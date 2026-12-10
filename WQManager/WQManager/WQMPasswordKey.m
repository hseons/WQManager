#import "WQMPasswordKey.h"
#import "WQManager-Swift.h"

static uint32_t gWQMPasswordIterationsForTesting;

@implementation WQMPasswordKey

+ (NSString *)kdfName { return @"PBKDF2-SHA256"; }
+ (NSString *)normalizationName { return @"NFC"; }

+ (NSData *)bytesOfPassword:(NSString *)password
{
    return [password.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
}

+ (void)setIterationsForTesting:(uint32_t)iterations
{
    gWQMPasswordIterationsForTesting = iterations;
}

+ (NSDictionary<NSString *, id> *)newParametersWithError:(NSError **)error
{
    NSData *salt = [WQMCrypto randomBytes:16 error:error];
    if (!salt) return nil;
    uint32_t iterations = gWQMPasswordIterationsForTesting
        ? MAX(gWQMPasswordIterationsForTesting, WQMCrypto.minimumIterations)
        : [WQMCrypto calibratedIterationsWithMilliseconds:500];
    return @{@"KDF": self.kdfName, @"Normalization": self.normalizationName, @"Salt": salt, @"Iterations": @(iterations)};
}

+ (BOOL)acceptsParameters:(NSDictionary *)parameters
{
    if (![parameters isKindOfClass:NSDictionary.class]) return NO;
    NSData *salt = parameters[@"Salt"];
    NSNumber *iterations = parameters[@"Iterations"];
    if (![parameters[@"KDF"] isEqual:self.kdfName] || ![parameters[@"Normalization"] isEqual:self.normalizationName]) return NO;
    if (![salt isKindOfClass:NSData.class] || salt.length != 16) return NO;
    if (![iterations isKindOfClass:NSNumber.class]) return NO;
    long long count = iterations.longLongValue;
    return count >= WQMCrypto.minimumIterations && count <= WQMCrypto.maximumIterations;
}

+ (NSMutableData *)keyFromPassword:(NSString *)password parameters:(NSDictionary *)parameters error:(NSError **)error
{
    if (![self acceptsParameters:parameters]) {
        if (error) *error = [NSError errorWithDomain:@"WQMPasswordKey" code:1 userInfo:nil];
        return nil;
    }
    NSData *key = [WQMCrypto pbkdf2WithPassword:[self bytesOfPassword:password] salt:parameters[@"Salt"]
                                     iterations:(uint32_t)[parameters[@"Iterations"] unsignedIntValue] length:32 error:error];
    return [key mutableCopy];
}

@end
