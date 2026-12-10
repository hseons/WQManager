#import <Foundation/Foundation.h>
#import "WQMAppModel.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

int main(void)
{
    @autoreleasepool {
        WQMAssert([[WQMAppModel searchInitialsForName:@"社交"] isEqualToString:@"sj"],
                  @"社交 should search as sj");
        WQMAssert([[WQMAppModel searchInitialsForName:@"照片"] isEqualToString:@"zp"],
                  @"照片 should search as zp");
        WQMAssert([[WQMAppModel searchInitialsForName:@"剪辑"] isEqualToString:@"jj"],
                  @"剪辑 should search as jj");
        WQMAssert([[WQMAppModel searchInitialsForName:@"文件"] isEqualToString:@"wj"],
                  @"文件 should search as wj");
        WQMAssert([[WQMAppModel searchInitialsForName:@"Social"] isEqualToString:@"s"],
                  @"latin names keep their first letter");
        WQMAssert([[WQMAppModel searchInitialsForName:@"短视频极速版"] isEqualToString:@"dspjsb"],
                  @"every word should contribute an initial");
        WQMAssert([[WQMAppModel searchInitialsForName:@""] isEqualToString:@""],
                  @"empty names have no initials");
        WQMAssert([[WQMAppModel searchInitialsForName:@"  "] isEqualToString:@""],
                  @"whitespace-only names have no initials");

        WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:@"com.example.social"
                                                             displayName:@"社交"
                                                           containerPath:@"/tmp/xin"
                                                                dataSize:1024];
        WQMAssert([app.searchInitials isEqualToString:@"sj"], @"model exposes cached initials");
        WQMAssert(app.searchInitials == app.searchInitials, @"initials are computed once per model");
    }

    if (gFailures) {
        fprintf(stderr, "%lu search test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM search tests passed\n");
    return 0;
}
