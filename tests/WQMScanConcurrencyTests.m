#import <Foundation/Foundation.h>
#import "WQMScanConcurrency.h"

static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }

int main(void) { @autoreleasepool {
    // Every index runs once, never more than `width` at a time.
    for (NSNumber *widthNumber in @[@1, @2, @4]) {
        NSUInteger width = widthNumber.unsignedIntegerValue;
        NSMutableIndexSet *seen = [NSMutableIndexSet new];
        __block NSInteger running = 0, peak = 0;
        NSObject *lock = [NSObject new];
        WQMRunConcurrently(200, width, QOS_CLASS_UTILITY, nil, ^(NSUInteger index) {
            @synchronized (lock) { running++; peak = MAX(peak, running); [seen addIndex:index]; }
            usleep(200);
            @synchronized (lock) { running--; }
        });
        Check(seen.count == 200, [NSString stringWithFormat:@"width %lu runs every index once", (unsigned long)width]);
        Check(peak <= (NSInteger)width, [NSString stringWithFormat:@"width %lu never runs more at a time (peak %ld)", (unsigned long)width, (long)peak]);
        if (width > 1) Check(peak > 1, [NSString stringWithFormat:@"width %lu actually overlaps work", (unsigned long)width]);
    }
    // Width 1 is an ordinary loop: in order, on the calling thread.
    NSMutableArray<NSNumber *> *order = [NSMutableArray new];
    NSThread *caller = NSThread.currentThread;
    __block BOOL sameThread = YES;
    WQMRunConcurrently(10, 1, QOS_CLASS_UTILITY, nil, ^(NSUInteger index) {
        [order addObject:@(index)];
        if (NSThread.currentThread != caller) sameThread = NO;
    });
    Check([order isEqual:(@[@0, @1, @2, @3, @4, @5, @6, @7, @8, @9])] && sameThread, @"width 1 runs in order on the calling thread");
    // A stop request ends the run: nothing new starts once it says YES.
    __block NSUInteger started = 0;
    NSObject *lock = [NSObject new];
    WQMRunConcurrently(1000, 4, QOS_CLASS_UTILITY, ^BOOL { @synchronized (lock) { return started >= 20; } }, ^(__unused NSUInteger index) {
        @synchronized (lock) { started++; }
        usleep(100);
    });
    Check(started >= 20 && started < 30, [NSString stringWithFormat:@"a stop request stops new work (%lu started)", (unsigned long)started]);
    Check(WQMScanWidth() >= 1 && WQMScanWidth() <= 4, @"the width is between 1 and 4");
} printf("WQM scan concurrency tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
