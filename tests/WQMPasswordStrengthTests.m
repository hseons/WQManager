#import <Foundation/Foundation.h>
#import "WQMPasswordStrength.h"

static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }

int main(void) { @autoreleasepool {
    // Only the length is a rule; a composed character is one character.
    Check(![WQMPasswordStrength isAcceptable:@"1234567"] && [WQMPasswordStrength isAcceptable:@"12345678"], @"at least 8 characters");
    Check([WQMPasswordStrength isAcceptable:@"密码密码密码密码"], @"any characters count");
    Check([WQMPasswordStrength lengthOfPassword:@"éééé"] == 4, @"a letter with a combining accent is one character");
    Check([WQMPasswordStrength lengthOfPassword:@"👨‍👩‍👧‍👦abc"] == 4, @"an emoji family is one character");
    Check(![WQMPasswordStrength isAcceptable:@""], @"an empty password is not accepted");

    if (failures) { fprintf(stderr, "WQMPasswordStrengthTests: %lu failure(s)\n", (unsigned long)failures); return 1; }
    printf("WQMPasswordStrengthTests passed\n");
    return 0;
} }
