#import <Foundation/Foundation.h>
#import "WQLSInlineString.h"

static NSUInteger gFailures = 0;

static void WQLSAssertName(uint32_t value, NSString *_Nullable expected)
{
    NSString *decoded = WQLSInlineString(value);
    if ((decoded == nil && expected == nil) || [decoded isEqualToString:expected]) return;
    gFailures++;
    fprintf(stderr, "FAIL: 0x%08x decoded as %s, expected %s\n", value,
            decoded.UTF8String ?: "(nil)", expected.UTF8String ?: "(nil)");
}

int main(void)
{
    @autoreleasepool {
        // The rule was worked out from seven system app records of an iOS 26.5.2
        // store, and checked against all seven. Neutral words encoded by the same
        // rule, from one to five letters, both cases:
        WQLSAssertName(0x70310519, @"Abcde");
        WQLSAssertName(0xd5a6585d, @"Zyxwv");
        WQLSAssertName(0x02718f51, @"Lens");
        WQLSAssertName(0x00075065, @"Box");
        WQLSAssertName(0x00001bd5, @"zZ");
        WQLSAssertName(0x00003249, @"Wq");
        WQLSAssertName(0x00000071, @"A");

        // The same value worked out step by step: W = 28 + 22 = 50, q = 2 + 16 = 18,
        // (50·64 + 18) << 2 | 1.
        WQLSAssertName(((50u * 64 + 18) << 2) | 1, @"Wq");

        // Not inline: ordinary string references (low bits 00) and other tags.
        WQLSAssertName(0x00041010, nil);
        WQLSAssertName(0x0000324a, nil);
        WQLSAssertName(0x0000324b, nil);
        if (WQLSIsInlineString(0x00041010)) { gFailures++; fprintf(stderr, "FAIL: 0x00041010 is a reference\n"); }
        if (!WQLSIsInlineString(0x02718f51)) { gFailures++; fprintf(stderr, "FAIL: 0x02718f51 is inline\n"); }

        // Codes that have not been confirmed are refused rather than guessed.
        WQLSAssertName(0x00000001, nil);                                  // nothing in it
        WQLSAssertName((((2u * 64 + 1) << 2) | 1), nil);                  // code 1
        WQLSAssertName((((2u * 64 + 54) << 2) | 1), nil);                 // code 54
        WQLSAssertName((((2u * 64 * 64 + 0 * 64 + 2) << 2) | 1), nil);    // a zero after a character
    }
    if (gFailures) {
        fprintf(stderr, "WQLS inline string tests: %lu failure(s)\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQLS inline string tests passed\n");
    return 0;
}
