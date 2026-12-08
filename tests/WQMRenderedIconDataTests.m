#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "WQMRenderedIconData.h"

static NSUInteger gFailures = 0;

static void WQMCheck(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

/// Header + pixels (+ trailing bytes standing in for the BOMStore).
static NSData *WQMIconData(uint32_t version, float width, float height,
                           NSData *pixels, NSUInteger trailing)
{
    NSMutableData *data = [NSMutableData dataWithLength:48];
    uint8_t *bytes = data.mutableBytes;
    uint32_t pixelBytes = (uint32_t)pixels.length, bom = (uint32_t)trailing, flags = 1;
    memcpy(bytes, &version, 4);
    memcpy(bytes + 4, &pixelBytes, 4);
    memcpy(bytes + 8, &bom, 4);
    memcpy(bytes + 12, &flags, 4);
    memcpy(bytes + 16, &width, 4);
    memcpy(bytes + 20, &height, 4);
    [data appendData:pixels];
    [data increaseLengthBy:trailing];
    return data;
}

/// The decoded image drawn into 8-bit RGBA; returns the first pixel.
static void WQMFirstPixel(CGImageRef image, uint8_t rgba[4])
{
    memset(rgba, 0, 4);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(rgba, 1, 1, 8, 4, space,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextDrawImage(context, CGRectMake(0, 0, 1, 1), image);
    CGContextRelease(context);
}

int main(void)
{
    @autoreleasepool {
        // Half-float RGBA, as Apple's own (Liquid Glass) icons come: opaque red.
        uint16_t red16[4] = {0x3c00, 0x0000, 0x0000, 0x3c00};
        NSMutableData *wide = [NSMutableData data];
        for (int i = 0; i < 4; i++) [wide appendBytes:red16 length:sizeof red16];
        CGImageRef image = WQMCreateRenderedIconImage(WQMIconData(9, 2, 2, wide, 64));
        WQMCheck(image != NULL, @"half-float RGBA should decode");
        if (image) {
            WQMCheck(CGImageGetWidth(image) == 2 && CGImageGetHeight(image) == 2, @"half-float size");
            uint8_t rgba[4];
            WQMFirstPixel(image, rgba);
            WQMCheck(rgba[0] > 240 && rgba[1] < 16 && rgba[2] < 16 && rgba[3] > 240, @"half-float pixel is red");
            CGImageRelease(image);
        }

        // 8-bit BGRA: opaque red is B=0 G=0 R=255 A=255.
        uint8_t red8[4] = {0x00, 0x00, 0xff, 0xff};
        NSMutableData *narrow = [NSMutableData data];
        for (int i = 0; i < 4; i++) [narrow appendBytes:red8 length:sizeof red8];
        image = WQMCreateRenderedIconImage(WQMIconData(9, 2, 2, narrow, 0));
        WQMCheck(image != NULL, @"8-bit BGRA should decode");
        if (image) {
            uint8_t rgba[4];
            WQMFirstPixel(image, rgba);
            WQMCheck(rgba[0] > 240 && rgba[1] < 16 && rgba[2] < 16 && rgba[3] > 240, @"8-bit pixel is red");
            CGImageRelease(image);
        }

        // Refused: another version, truncated pixels, odd pixel size, bad sizes, short data.
        WQMCheck(WQMCreateRenderedIconImage(WQMIconData(8, 2, 2, wide, 0)) == NULL, @"version 8 refused");
        NSData *cut = WQMIconData(9, 2, 2, wide, 0);
        WQMCheck(WQMCreateRenderedIconImage([cut subdataWithRange:NSMakeRange(0, cut.length - 1)]) == NULL,
                 @"truncated pixels refused");
        WQMCheck(WQMCreateRenderedIconImage(WQMIconData(9, 2, 2, [NSMutableData dataWithLength:12], 0)) == NULL,
                 @"3 bytes per pixel refused");
        WQMCheck(WQMCreateRenderedIconImage(WQMIconData(9, 0, 2, wide, 0)) == NULL, @"zero width refused");
        WQMCheck(WQMCreateRenderedIconImage(WQMIconData(9, NAN, 2, wide, 0)) == NULL, @"NaN width refused");
        WQMCheck(WQMCreateRenderedIconImage(WQMIconData(9, 2.5f, 2, wide, 0)) == NULL, @"fractional width refused");
        WQMCheck(WQMCreateRenderedIconImage(WQMIconData(9, 8192, 8192, wide, 0)) == NULL, @"oversized refused");
        WQMCheck(WQMCreateRenderedIconImage([NSData dataWithBytes:"short" length:5]) == NULL, @"short data refused");
    }
    if (gFailures) {
        fprintf(stderr, "WQM rendered icon data tests: %lu failure(s)\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM rendered icon data tests passed\n");
    return 0;
}
