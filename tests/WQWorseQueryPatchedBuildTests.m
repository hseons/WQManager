#import <Foundation/Foundation.h>
#import "WQAccessSafety.h"

int main(void)
{
    @autoreleasepool {
        NSUInteger failures = 0;
        // Build → patched? iOS 26 is 23x; 27.0 24A, 27.1/27.2 24B; 27.3 betas run on 24C5xxx.
        NSDictionary<NSString *, NSNumber *> *cases = @{
            @"23A341": @NO,        // iOS 26.0
            @"23F77": @NO,         // iOS 26.5
            @"24A350": @NO,        // iOS 27.0
            @"24A5279h": @NO,      // an iOS 27.0 beta
            @"24B91016s": @NO,     // 27.1 / 27.2 train
            @"24C5000a": @NO,      // 27.3 beta 1, first
            @"24C5037i": @NO,      // 27.3 beta 1, confirmed on a device by WQFiles
            @"24C5048z": @NO,      // 27.3 beta 1, last
            @"24C5049d": @YES,     // 27.3 beta 2: patched
            @"24C5060a": @YES,
            @"24C101": @YES,       // a 27.3 release build (assumed to keep the fix)
            @"24D5": @YES,         // a later train
            @"25A100": @YES,       // a later major
            @"": @NO, @"abc": @NO, @"24": @NO, @"24C": @NO, @"24c5049d": @NO,
        };
        for (NSString *build in cases) {
            BOOL patched = WQWorseQueryPatchedBuild(build);
            if (patched != cases[build].boolValue) {
                fprintf(stderr, "FAIL: %s should %sbe patched\n", build.UTF8String, cases[build].boolValue ? "" : "not ");
                failures++;
            }
        }
        if (WQWorseQueryPatchedBuild((NSString *)nil)) { fprintf(stderr, "FAIL: nil is not patched\n"); failures++; }
        if (failures) {
            fprintf(stderr, "%lu patched-build test(s) failed\n", (unsigned long)failures);
            return 1;
        }
        printf("WQ worse_query patched-build tests passed\n");
    }
    return 0;
}
