#import <Foundation/Foundation.h>
#import "WQMWiFiShareSession.h"

static NSUInteger failures;

static void Check(BOOL passed, NSString *message)
{
    if (passed) return;
    failures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static BOOL Wait(BOOL (^condition)(void))
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    while (!condition() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return condition();
}

static NSData *Request(NSURL *url, NSString *method, NSInteger *status, NSDictionary **headers)
{
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 4;
    NSURLSession *client = [NSURLSession sessionWithConfiguration:config];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = method;
    __block NSData *payload = nil;
    __block NSHTTPURLResponse *response = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[client dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *reply, NSError *error) {
        if (!error && [reply isKindOfClass:NSHTTPURLResponse.class]) {
            response = (NSHTTPURLResponse *)reply;
            payload = data;
        }
        dispatch_semaphore_signal(done);
    }] resume];
    BOOL completed = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0;
    [client invalidateAndCancel];
    if (!completed) return nil;
    *status = response.statusCode;
    if (headers) *headers = response.allHeaderFields;
    return payload;
}

int main(void)
{
    @autoreleasepool {
        setenv("WQM_UI_WIFI_LOOPBACK", "1", 1);
        NSURL *directory = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *file = [directory URLByAppendingPathComponent:@"备份文件.txt"];
        NSMutableData *fixture = [NSMutableData dataWithLength:2 * 1024 * 1024 + 17];
        arc4random_buf(fixture.mutableBytes, fixture.length);
        Check([fixture writeToURL:file atomically:YES], @"create download fixture");
        [@"private" writeToURL:[directory URLByAppendingPathComponent:@"other.txt"] atomically:YES
                     encoding:NSUTF8StringEncoding error:nil];

        WQMWiFiShareSession *server = [[WQMWiFiShareSession alloc] initWithFile:file];
        __block NSURL *link = nil;
        __block NSString *message = nil;
        [server startWithUpdate:^(NSURL *url, NSString *error) { link = url; message = error; }];
        Check(Wait(^BOOL{ return link || message; }) && link != nil && [link.host isEqual:@"127.0.0.1"],
              message ?: @"session starts on the requested interface");
        if (link) {
            NSInteger status = 0;
            NSDictionary *headers = nil;
            NSData *download = Request(link, @"GET", &status, &headers);
            Check(status == 200 && [download isEqualToData:fixture], @"download streams the exact selected bytes");
            NSString *disposition = nil;
            for (NSString *name in headers) {
                if ([name caseInsensitiveCompare:@"Content-Disposition"] == NSOrderedSame) disposition = headers[name];
            }
            Check([disposition containsString:@"filename*=UTF-8''%E5%A4%87"], @"download retains a Unicode filename");
            NSData *head = Request(link, @"HEAD", &status, NULL);
            Check(status == 200 && head && !head.length, @"HEAD returns download metadata without file bytes");
            NSURL *wrong = [[link URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"other.txt"];
            NSData *rejected = Request(wrong, @"GET", &status, NULL);
            Check(status == 404 && !rejected.length, @"an unrelated filename has no download route");
            rejected = Request(link, @"POST", &status, NULL);
            Check(status == 404 && !rejected.length, @"the selected route accepts read-only HTTP methods");
            [server stop];
            status = 0;
            Check(Request(link, @"GET", &status, NULL) == nil && status == 0, @"stopped links are no longer reachable");
        }
        [server stop];
        [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
    }
    printf("WQM Wi-Fi sharing tests: %s\n", failures ? "FAILED" : "passed");
    return failures ? 1 : 0;
}
