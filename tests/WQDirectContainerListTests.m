#import <Foundation/Foundation.h>
#import "WQDirectContainerList.h"
#import <errno.h>

static void Check(BOOL condition, NSString *message)
{
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *first = [root stringByAppendingPathComponent:@"00000000-0000-4000-8000-000000000001"];
        NSString *second = [root stringByAppendingPathComponent:@"00000000-0000-4000-8000-000000000002"];
        [fm createDirectoryAtPath:first withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:second withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"not-a-container"]
 withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"00000000-0000-4000-8000-000000000003"]
                  withDestinationPath:first error:nil];
        [@"file" writeToFile:[root stringByAppendingPathComponent:@"00000000-0000-4000-8000-000000000004"]
                  atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSArray *listed = WQDirectContainerList(root, nil);
        Check([listed isEqualToArray:@[first, second]], @"only direct UUID directories are returned in order");
        Check(WQDirectContainerList(root, ^BOOL { return YES; }) == nil, @"cancelled listing is incomplete");
        Check(WQDirectContainerList([root stringByAppendingPathComponent:@"missing"], nil) == nil,
              @"missing parent is an error, not an empty list");
        [fm removeItemAtPath:root error:nil];
    }
    puts("WQ direct container list tests: passed");
    return 0;
}
