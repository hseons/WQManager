#import <Foundation/Foundation.h>
#import "WQMPasswordStrength.h"
#include <math.h>

static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }

int main(void) { @autoreleasepool {
    const uint32_t iterations = 600000;
    // The reference table of §8.4, at 600,000 iterations.
    NSDictionary<NSString *, NSNumber *> *table = @{
        @"123456": @(WQMPasswordCrackTierInstant),
        @"12345678": @(WQMPasswordCrackTierMinutes),
        @"12345678901": @(WQMPasswordCrackTierDays),
        @"k3n8x0q2": @(WQMPasswordCrackTierMonths),
        @"1234567890123456": @(WQMPasswordCrackTierCenturies),
        @"k3n8x0q2m7z4": @(WQMPasswordCrackTierMillennia),
    };
    [table enumerateKeysAndObjectsUsingBlock:^(NSString *password, NSNumber *tier, BOOL *stop) {
        WQMPasswordCrackTier got = [WQMPasswordStrength tierForPassword:password iterations:iterations];
        Check(got == tier.integerValue, [NSString stringWithFormat:@"%@ is %@, not %@", password,
                                         [WQMPasswordStrength nameForTier:got], [WQMPasswordStrength nameForTier:tier.integerValue]]);
    }];

    // Guesses: the kinds used, to the power of the length.
    Check(fabs([WQMPasswordStrength log10GuessesForPassword:@"12345678"] - 8) < 1e-9, @"8 digits are 10^8 guesses");
    Check(fabs([WQMPasswordStrength log10GuessesForPassword:@"abcd1234"] - 8 * log10(36)) < 1e-9, @"lowercase and digits are 36 kinds");
    Check(fabs([WQMPasswordStrength log10GuessesForPassword:@"aB1!aB1!"] - 8 * log10(95)) < 1e-9, @"all four kinds are 95");
    Check(fabs([WQMPasswordStrength log10GuessesForPassword:@"密码密码密码密码"] - 8 * log10(33)) < 1e-9,
          @"other characters count as the symbol kind");

    // Twice the iterations, twice the time.
    double once = [WQMPasswordStrength log10SecondsToCrackPassword:@"abcd1234" iterations:600000];
    double twice = [WQMPasswordStrength log10SecondsToCrackPassword:@"abcd1234" iterations:1200000];
    Check(fabs(twice - once - log10(2)) < 1e-9, @"doubling the iterations doubles the time");

    // Only the length is a rule; a composed character is one character.
    Check(![WQMPasswordStrength isAcceptable:@"1234567"] && [WQMPasswordStrength isAcceptable:@"12345678"], @"at least 8 characters");
    Check([WQMPasswordStrength lengthOfPassword:@"éééé"] == 4, @"a letter with a combining accent is one character");
    Check([WQMPasswordStrength lengthOfPassword:@"👨‍👩‍👧‍👦abc"] == 4, @"an emoji family is one character");
    Check([WQMPasswordStrength tierForPassword:@"" iterations:iterations] == WQMPasswordCrackTierInstant, @"an empty password is instant");

    if (failures) { fprintf(stderr, "WQMPasswordStrengthTests: %lu failure(s)\n", (unsigned long)failures); return 1; }
    printf("WQMPasswordStrengthTests passed\n");
    return 0;
} }
