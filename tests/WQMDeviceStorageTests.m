#import <Foundation/Foundation.h>
#import "WQMDeviceStorage.h"

static int failures = 0;

static void Expect(BOOL condition, NSString *message)
{
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    }
}

int main(void)
{
    @autoreleasepool {
        const unsigned long long GB = 1000ULL * 1000 * 1000;

        WQMStorageSplit split = WQMStorageSplitMake(128 * GB, 26 * GB, 40 * GB);
        Expect(split.valid, @"a real volume is valid");
        Expect(split.used == 102 * GB, @"used is total minus available");
        Expect(split.apps == 40 * GB, @"app data is kept as measured");
        Expect(split.other == 62 * GB, @"other is used minus app data");
        Expect(split.percentUsed == 80, @"102 of 128 rounds to 80%");

        split = WQMStorageSplitMake(100 * GB, 10 * GB, 120 * GB);
        Expect(split.apps == 90 * GB, @"app data never exceeds what is used");
        Expect(split.other == 0, @"nothing is left for other when apps fill the used space");

        split = WQMStorageSplitMake(100 * GB, 150 * GB, 5 * GB);
        Expect(split.used == 0 && split.apps == 0 && split.percentUsed == 0,
               @"available above total reads as an empty disk");

        split = WQMStorageSplitMake(0, 0, 5 * GB);
        Expect(!split.valid, @"no capacity means no split");

        unsigned long long total = 0, available = 0;
        Expect(WQMDeviceStorageRead(NSTemporaryDirectory(), &total, &available),
               @"the temporary directory's volume can be read");
        Expect(total > 0 && available <= total, @"available never exceeds total");
        Expect(!WQMDeviceStorageRead(@"", &total, &available), @"an empty path is refused");
    }
    if (failures) return 1;
    printf("WQMDeviceStorageTests passed\n");
    return 0;
}
