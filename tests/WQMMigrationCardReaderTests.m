#import <Foundation/Foundation.h>
#import <sys/stat.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import "WQMMigrationCardReader.h"
#import "WQMMigrationTransfer.h"
#import "WQMProjectLinks.h"
#import "WQAccess.h"

// The card reader is the only place a still image becomes a transfer code, so these
// checks pin the three things that decide whether a photo import works at all:
// a real code is found, noise and foreign codes are not, and a small crop still reads.
static NSUInteger failures;
static void Check(BOOL ok, NSString *message)
{
    if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); }
}

// The privileged access bridge is not exercised here; the linked services only need
// these to resolve at link time.
BOOL wq_grant(NSString *path) { return YES; }
BOOL wq_grant_acquire(NSString *path) { return YES; }
void wq_grant_release(NSString *path) { }
BOOL wq_stat(NSString *path, struct stat *st) { return lstat(path.fileSystemRepresentation, st) == 0; }
NSString *wq_container_label(NSString *path) { return @"com.fixture.card"; }
int wq_process_id_for_bundle(NSString *bundleID) { return 0; }
WQAppRunState wq_app_run_state(NSString *bundleID) { return WQAppRunStateNotRunning; }
void wq_log(NSString *format, ...) { }
BOOL wq_copy_contents_paced(NSString *source, NSString *destination, void (^consume)(void), NSString **reason) { return NO; }
BOOL wq_copy_contents_paced_excluding(NSString *source, NSString *destination, NSSet<NSString *> *excluded, void (^consume)(void), NSString **reason) { return NO; }
BOOL wq_copy_contents_cancellable_excluding(NSString *source, NSString *destination, NSSet<NSString *> *excluded, void (^consume)(void), BOOL (^isCancelled)(void), NSString **reason) { return NO; }
BOOL wq_copy_entry(NSString *source, NSString *destination, NSString **reason) { return NO; }
BOOL wq_purge_contents(NSString *dir, unsigned long long *freed) { return NO; }

static NSString *const kDigest = @"a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4";

static NSURL *LocalLink(void)
{
    return [NSURL URLWithString:@"http://192.168.1.5:54321/bd09820c-cf18-4996-91c1-b464ccb7ac3a"];
}

static CGImageRef QRImageForText(NSString *text, CGFloat scale);
static NSData *PNGForImage(CGImageRef bitmap, CGImagePropertyOrientation orientation);

static NSData *PNGForText(NSString *text, CGFloat scale)
{
    NSData *data = PNGForImage(QRImageForText(text, scale), kCGImagePropertyOrientationUp);
    return data;
}

static CGImageRef QRImageForText(NSString *text, CGFloat scale)
{
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *image = filter.outputImage;
    if (!image) return NULL;
    image = [image imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
    return [[CIContext context] createCGImage:image fromRect:image.extent];
}

/// Writes a frame with an explicit EXIF orientation, the way a phone photo arrives.
static NSData *PNGForImage(CGImageRef bitmap, CGImagePropertyOrientation orientation)
{
    if (!bitmap) return nil;
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)data, (__bridge CFStringRef)@"public.png", 1, NULL);
    if (!destination) { CGImageRelease(bitmap); return nil; }
    NSDictionary *options = @{(NSString *)kCGImagePropertyOrientation: @(orientation)};
    CGImageDestinationAddImage(destination, bitmap, (__bridge CFDictionaryRef)options);
    BOOL written = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    CGImageRelease(bitmap);
    return written ? data : nil;
}

/// An animated GIF whose frames carry the code only at `codeFrame`.
static NSData *GIFWithCode(NSString *code, NSUInteger frames, NSUInteger codeFrame)
{
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)data, (__bridge CFStringRef)@"com.compuserve.gif", frames, NULL);
    if (!destination) return nil;
    CGImageRef codeImage = QRImageForText(code, 8);
    CGImageRef blankImage = QRImageForText(@"", 8);
    NSDictionary *frameOptions = @{(NSString *)kCGImagePropertyGIFDictionary:
        @{(NSString *)kCGImagePropertyGIFDelayTime: @0.05}};
    for (NSUInteger index = 0; index < frames; index++) {
        CGImageRef frame = index == codeFrame ? codeImage : blankImage;
        if (frame) CGImageDestinationAddImage(destination, frame, (__bridge CFDictionaryRef)frameOptions);
    }
    BOOL written = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    if (codeImage) CGImageRelease(codeImage);
    if (blankImage) CGImageRelease(blankImage);
    return written && data.length ? data : nil;
}

int main(void) { @autoreleasepool {
    NSMutableData *transferKey = [NSMutableData dataWithLength:32];
    for (NSUInteger i = 0; i < 32; i++) ((uint8_t *)transferKey.mutableBytes)[i] = (uint8_t)(i * 37 + 11);
    NSString *code = [WQMMigrationCode codeWithDownloadURL:LocalLink() digest:kDigest transferKey:transferKey];
    Check(code.length > 0, @"the fixture link makes a transfer code");
    if (!code.length) { fprintf(stderr, "cannot continue without a code\n"); return 1; }

    // Each app makes codes with its own scheme. HD Manager also reads codes made by WQManager;
    // WQManager reads only its own. Run once without and once with HD_MANAGER defined.
    Check([code hasPrefix:WQM_URL_SCHEME @"://receive?"] && [WQMMigrationCode hasReceivePrefix:code],
          @"a code carries this app's own scheme");
    NSString *fromWQ = [code stringByReplacingOccurrencesOfString:WQM_URL_SCHEME @"://" withString:@"wqmanager://"];
    NSString *fromHD = [code stringByReplacingOccurrencesOfString:WQM_URL_SCHEME @"://" withString:@"hdmanager://"];
#ifdef HD_MANAGER
    Check([WQMMigrationCode parse:fromWQ] != nil && [WQMMigrationCode hasReceivePrefix:fromWQ] &&
          [[WQMMigrationCardReader codeInImageData:PNGForText(fromWQ, 10)] isEqual:fromWQ],
          @"HD Manager imports a code made by WQManager");
#else
    Check([WQMMigrationCode parse:fromHD] == nil && ![WQMMigrationCode hasReceivePrefix:fromHD] &&
          [WQMMigrationCardReader codeInImageData:PNGForText(fromHD, 10)] == nil,
          @"WQManager does not take a code made by HD Manager");
#endif
    (void)fromWQ; (void)fromHD;

    // A 0.7.0 code (no transfer key) is still found in a photo, so the receive screen can say
    // the sending phone needs an update instead of finding nothing.
    NSURLComponents *legacy = [NSURLComponents new];
    legacy.scheme = @"wqmanager";
    legacy.host = @"receive";
    legacy.queryItems = @[[NSURLQueryItem queryItemWithName:@"url" value:LocalLink().absoluteString],
                          [NSURLQueryItem queryItemWithName:@"sha256" value:kDigest]];
    Check([[WQMMigrationCardReader codeInImageData:PNGForText(legacy.string, 10)] isEqual:legacy.string] &&
          [WQMMigrationCode isLegacyCode:legacy.string], @"a 0.7.0 code in a photo is read back, recognised as old");

    // A full-size screenshot of the sender screen.
    NSData *screenshot = PNGForText(code, 10);
    Check(screenshot.length > 0, @"a QR image encodes to PNG");
    Check([[WQMMigrationCardReader codeInImageData:screenshot] isEqual:code],
          @"a screenshot of the sender code reads back byte for byte");

    // A crop small enough that Vision needs the upscale pass.
    Check([[WQMMigrationCardReader codeInImageData:PNGForText(code, 1.5)] isEqual:code],
          @"a small cropped code is still read");

    // Codes that must never be accepted, even though they are valid QR payloads.
    Check([WQMMigrationCardReader codeInImageData:PNGForText(@"https://example.com/not-a-transfer", 10)] == nil,
          @"an unrelated QR code yields no transfer code");
    NSString *offNetwork = [NSString stringWithFormat:
        @"wqmanager://receive?url=http://203.0.113.10:8080/bd09820c-cf18-4996-91c1-b464ccb7ac3a&sha256=%@", kDigest];
    Check([WQMMigrationCardReader codeInImageData:PNGForText(offNetwork, 10)] == nil,
          @"a code pointing off the local network is rejected");
    NSString *badDigest = [NSString stringWithFormat:
        @"wqmanager://receive?url=http://192.168.1.5:54321/bd09820c-cf18-4996-91c1-b464ccb7ac3a&sha256=%@",
        [kDigest substringToIndex:63]];
    Check([WQMMigrationCardReader codeInImageData:PNGForText(badDigest, 10)] == nil,
          @"a code with a truncated digest is rejected");

    // Inputs that arrive from the picker in bad states.
    Check([WQMMigrationCardReader codeInImageData:[NSData data]] == nil, @"empty data yields no code");
    Check([WQMMigrationCardReader codeInImageData:[@"not an image" dataUsingEncoding:NSUTF8StringEncoding]] == nil,
          @"non-image data yields no code");
    Check([WQMMigrationCardReader codeInImageData:PNGForText(@"", 10)] == nil, @"a blank image yields no code");

    // A phone photo stores the sensor frame plus an EXIF rotation. Rotating the pixels and
    // declaring orientation 6 is how a portrait shot of the sender screen really arrives.
    CGImageRef upright = QRImageForText(code, 10);
    CIImage *rotated = [[CIImage imageWithCGImage:upright] imageByApplyingTransform:
        CGAffineTransformMakeRotation((CGFloat)M_PI_2)];
    CGImageRef sideways = [[CIContext context] createCGImage:rotated fromRect:rotated.extent];
    NSData *portrait = PNGForImage(CGImageRetain(sideways), kCGImagePropertyOrientationRight);
    Check([[WQMMigrationCardReader codeInImageData:portrait] isEqual:code],
          @"a code stored sideways with an EXIF rotation is read");
    if (sideways) CGImageRelease(sideways);
    if (upright) CGImageRelease(upright);

    // An animated GIF is decoded frame by frame, but only the first few frames are tried.
    Check([[WQMMigrationCardReader codeInImageData:GIFWithCode(code, 8, 5)] isEqual:code],
          @"a code in an early frame of an animation is read");
    Check([WQMMigrationCardReader codeInImageData:GIFWithCode(code, 30, 20)] == nil,
          @"frames past the limit are not decoded");

    if (failures) { fprintf(stderr, "%lu card reader checks failed\n", (unsigned long)failures); return 1; }
    printf("WQM migration card reader tests: passed\n");
    return 0;
} }
