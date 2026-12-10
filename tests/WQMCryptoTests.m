#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import "WQManager-Swift.h"
#include <fcntl.h>
#include <unistd.h>

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static NSData *WQMHex(NSString *hex)
{
    NSMutableData *data = [NSMutableData new];
    for (NSUInteger index = 0; index + 1 < hex.length; index += 2) {
        unsigned value = 0;
        [[NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(index, 2)]] scanHexInt:&value];
        uint8_t byte = (uint8_t)value;
        [data appendBytes:&byte length:1];
    }
    return data;
}

static NSData *WQMSHA256(NSData *data)
{
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

static NSString *gScratch;

static NSString *WQMWriteTemp(NSData *data)
{
    NSString *path = [gScratch stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [data writeToFile:path atomically:NO];
    return path;
}

/// Encrypts `plaintext` through files, as the backup code will.
static NSData *WQMEncrypt(NSData *plaintext, NSData *key)
{
    NSString *in = WQMWriteTemp(plaintext);
    NSString *out = [gScratch stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    int input = open(in.fileSystemRepresentation, O_RDONLY);
    int output = open(out.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    NSError *error = nil;
    NSData *digest = nil;
    NSNumber *length = [WQMCrypto encryptStreamFrom:input to:output key:key digest:&digest progress:nil error:&error];
    close(input); close(output);
    WQMAssert(length.unsignedLongLongValue == plaintext.length, @"encryptStream reports the plaintext length");
    WQMAssert([digest isEqualToData:WQMSHA256(plaintext)], @"encryptStream reports the plaintext SHA-256");
    return [NSData dataWithContentsOfFile:out];
}

/// Opens a stream; nil when it does not authenticate. `check`: only verify.
static NSData *WQMDecrypt(NSData *sealed, NSData *key, NSData **digest, BOOL check)
{
    NSString *in = WQMWriteTemp(sealed);
    NSString *out = [gScratch stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    int input = open(in.fileSystemRepresentation, O_RDONLY);
    int output = check ? -1 : open(out.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    NSError *error = nil;
    NSData *hash = nil;
    NSNumber *length = [WQMCrypto decryptStreamFrom:input to:output key:key digest:&hash progress:nil error:&error];
    close(input);
    if (output >= 0) close(output);
    if (!length) return nil;
    if (digest) *digest = hash;
    return check ? [NSData data] : [NSData dataWithContentsOfFile:out];
}

static NSData *WQMPattern(NSUInteger length)
{
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger index = 0; index < length; index++) bytes[index] = (uint8_t)(index * 31 + 7);
    return data;
}

int main(void)
{
    @autoreleasepool {
        gScratch = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [NSFileManager.defaultManager createDirectoryAtPath:gScratch withIntermediateDirectories:YES attributes:nil error:NULL];

        // HKDF-SHA256, RFC 5869 test case 1.
        NSData *okm = [WQMCrypto hkdfWithKey:WQMHex(@"0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b")
                                        salt:WQMHex(@"000102030405060708090a0b0c")
                                        info:WQMHex(@"f0f1f2f3f4f5f6f7f8f9") length:42];
        WQMAssert([okm isEqualToData:WQMHex(@"3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")],
                  @"HKDF matches RFC 5869 test case 1");

        // AES-256-GCM, test case 16 of the GCM specification (McGrew and Viega).
        NSData *gcmKey = WQMHex(@"feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308");
        NSMutableData *combined = [WQMHex(@"cafebabefacedbaddecaf888") mutableCopy];
        [combined appendData:WQMHex(@"522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662")];
        [combined appendData:WQMHex(@"76fc6ece0f4e1768cddf8853bb2d551b")];
        NSData *aad = WQMHex(@"feedfacedeadbeeffeedfacedeadbeefabaddad2");
        NSData *opened = [WQMCrypto open:combined key:gcmKey authenticating:aad error:NULL];
        WQMAssert([opened isEqualToData:WQMHex(@"d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")],
                  @"AES-GCM opens test case 16");
        NSMutableData *forged = [combined mutableCopy];
        ((uint8_t *)forged.mutableBytes)[20] ^= 1;
        WQMAssert(![WQMCrypto open:forged key:gcmKey authenticating:aad error:NULL], @"AES-GCM rejects a changed byte");
        WQMAssert(![WQMCrypto open:combined key:gcmKey authenticating:[@"other" dataUsingEncoding:NSUTF8StringEncoding] error:NULL],
                  @"AES-GCM rejects other associated data");

        NSData *key = [WQMCrypto randomBytes:32 error:NULL];
        WQMAssert(key.length == 32 && ![key isEqualToData:[WQMCrypto randomBytes:32 error:NULL]], @"random keys differ");
        NSData *aadWrap = [@"WQManager backup key c1|ID|device" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *sealed = [WQMCrypto seal:key key:gcmKey authenticating:aadWrap error:NULL];
        WQMAssert(sealed.length == 12 + 32 + 16 && [[WQMCrypto open:sealed key:gcmKey authenticating:aadWrap error:NULL] isEqualToData:key],
                  @"seal and open round trip");
        WQMAssert(![[WQMCrypto seal:key key:gcmKey authenticating:aadWrap error:NULL] isEqualToData:sealed],
                  @"every seal uses a new nonce");
        NSError *badKey = nil;
        WQMAssert(![WQMCrypto seal:key key:WQMHex(@"00") authenticating:aadWrap error:&badKey] && badKey,
                  @"a key that is not 256 bits is refused");

        // PBKDF2-HMAC-SHA256, checked against Python's hashlib.
        NSData *salt = [@"0123456789abcdef" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *derived = [WQMCrypto pbkdf2WithPassword:[@"correct horse battery" dataUsingEncoding:NSUTF8StringEncoding]
                                                   salt:salt iterations:600000 length:32 error:NULL];
        WQMAssert([derived isEqualToData:WQMHex(@"16cb1405f207ab5113b3afbeb6cad2d02ca8caf6d13a76f52fd93e6b43bec1e1")],
                  @"PBKDF2 matches an independent implementation");
        WQMAssert(![WQMCrypto pbkdf2WithPassword:NSData.data salt:salt iterations:599999 length:32 error:NULL] &&
                  ![WQMCrypto pbkdf2WithPassword:NSData.data salt:salt iterations:20000001 length:32 error:NULL] &&
                  ![WQMCrypto pbkdf2WithPassword:NSData.data salt:[salt subdataWithRange:NSMakeRange(0, 8)] iterations:600000 length:32 error:NULL],
                  @"PBKDF2 refuses iterations outside 600,000–20,000,000 and salts that are not 16 bytes");
        uint32_t calibrated = [WQMCrypto calibratedIterationsWithMilliseconds:50];
        WQMAssert(calibrated >= 600000 && calibrated <= 20000000, @"calibrated iterations stay within bounds");

        // STREAM: sizes around the 1 MiB segment.
        NSUInteger segment = (NSUInteger)WQMCrypto.segmentSize;
        for (NSNumber *size in @[@0, @1, @(segment - 1), @(segment), @(segment + 1), @(2 * segment + 5)]) {
            NSData *plain = WQMPattern(size.unsignedIntegerValue);
            NSData *stream = WQMEncrypt(plain, key);
            NSUInteger segments = MAX((NSUInteger)1, (plain.length + segment - 1) / segment);
            WQMAssert(stream.length == 16 + plain.length + 16 * segments,
                      [NSString stringWithFormat:@"%@ bytes: header, data and one tag per segment", size]);
            NSData *digest = nil;
            NSData *back = WQMDecrypt(stream, key, &digest, NO);
            WQMAssert([back isEqualToData:plain], [NSString stringWithFormat:@"%@ bytes round trip", size]);
            WQMAssert([digest isEqualToData:WQMSHA256(plain)], [NSString stringWithFormat:@"%@ bytes: plaintext SHA-256", size]);
            WQMAssert(WQMDecrypt(stream, key, NULL, YES) != nil, [NSString stringWithFormat:@"%@ bytes verify without writing", size]);
        }

        // Tampering, cutting, reordering and swapping are all refused.
        NSData *plain = WQMPattern(2 * segment + 5);
        NSData *stream = WQMEncrypt(plain, key);
        NSUInteger sealedSegment = segment + 16;
        NSRange first = NSMakeRange(16, sealedSegment), second = NSMakeRange(16 + sealedSegment, sealedSegment);
        NSRange last = NSMakeRange(16 + 2 * sealedSegment, stream.length - 16 - 2 * sealedSegment);
        NSData *(^flip)(NSUInteger) = ^NSData *(NSUInteger offset) {
            NSMutableData *copy = [stream mutableCopy];
            ((uint8_t *)copy.mutableBytes)[offset] ^= 0x40;
            return copy;
        };
        WQMAssert(!WQMDecrypt(flip(5), key, NULL, YES), @"a changed header is refused");
        WQMAssert(!WQMDecrypt(flip(16 + 100), key, NULL, YES), @"a changed byte in the first segment is refused");
        WQMAssert(!WQMDecrypt(flip(stream.length - 1), key, NULL, YES), @"a changed tag is refused");
        WQMAssert(!WQMDecrypt([stream subdataWithRange:NSMakeRange(0, stream.length - 1)], key, NULL, YES), @"a cut last byte is refused");
        WQMAssert(!WQMDecrypt([stream subdataWithRange:NSMakeRange(0, last.location)], key, NULL, YES), @"a dropped last segment is refused");
        NSMutableData *swapped = [[stream subdataWithRange:NSMakeRange(0, 16)] mutableCopy];
        [swapped appendData:[stream subdataWithRange:second]];
        [swapped appendData:[stream subdataWithRange:first]];
        [swapped appendData:[stream subdataWithRange:last]];
        WQMAssert(!WQMDecrypt(swapped, key, NULL, YES), @"reordered segments are refused");
        NSMutableData *extended = [stream mutableCopy];
        [extended appendData:[stream subdataWithRange:last]];
        WQMAssert(!WQMDecrypt(extended, key, NULL, YES), @"an extra segment is refused");
        WQMAssert(!WQMDecrypt(stream, [WQMCrypto randomBytes:32 error:NULL], NULL, YES), @"another key is refused");
        WQMAssert(!WQMDecrypt([stream subdataWithRange:NSMakeRange(0, 16)], key, NULL, YES), @"a header without segments is refused");
        WQMAssert(!WQMDecrypt(NSData.data, key, NULL, YES), @"an empty file is refused");
        NSData *otherFile = WQMEncrypt(WQMPattern(2 * segment + 5), [WQMCrypto randomBytes:32 error:NULL]);
        NSMutableData *spliced = [[stream subdataWithRange:NSMakeRange(0, second.location)] mutableCopy];
        [spliced appendData:[otherFile subdataWithRange:second]];
        [spliced appendData:[stream subdataWithRange:last]];
        WQMAssert(!WQMDecrypt(spliced, key, NULL, YES), @"a segment from another file's stream is refused");

        [NSFileManager.defaultManager removeItemAtPath:gScratch error:NULL];
        if (gFailures == 0) fprintf(stdout, "WQMCryptoTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
