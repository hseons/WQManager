#import <Foundation/Foundation.h>
#import "WQMBackupQueue.h"
#import "WQMAppModel.h"
static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }
static BOOL Wait(BOOL (^condition)(void)) { NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5]; while (!condition() && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; return condition(); }
int main(void) { @autoreleasepool {
    NSMutableArray *apps = [NSMutableArray new];
    for (NSString *name in @[@"one", @"two", @"three"]) {
        WQMAppModel *app = [[WQMAppModel alloc] initWithBundleIdentifier:[@"com.test." stringByAppendingString:name] displayName:name containerPath:@"/fixture" dataSize:1];
        app.accessAvailable = app.identityKnown = YES; [apps addObject:app];
    }
    __block NSUInteger calls = 0;
    __block void (^complete)(BOOL, NSString *, unsigned long long, NSUInteger);
    WQMBackupQueue *queue = [[WQMBackupQueue alloc] initWithExecutor:^(WQMAppModel *app, NSInteger scope, void (^progress)(NSString *), void (^completion)(BOOL, NSString *, unsigned long long, NSUInteger)) { calls++; complete = completion; }];
    Check([queue startApps:apps scope:WQMBackupScopeQuick], @"queue starts");
    Check(calls == 1 && queue.jobs[0].status == WQMBackupJobRunning && queue.jobs[1].status == WQMBackupJobPending, @"only one task starts at a time");
    Check(![queue startApps:apps scope:0], @"overlapping start is rejected");
    complete(NO, @"fixture failure", 0, 2);
    Check(Wait(^BOOL{ return calls == 2; }), @"a failure does not stall following tasks");
    Check(queue.jobs[0].changedDuringBackupCount == 0, @"failed job records zero changed files");
    [queue stopRemaining];
    Check(queue.jobs[1].status == WQMBackupJobRunning && queue.jobs[2].status == WQMBackupJobCancelled, @"stop preserves active backup and cancels pending tasks");
    complete(YES, @"done", 4096, 3);
    Check(Wait(^BOOL{ return !queue.running; }), @"queue finishes after the active task");
    Check(queue.jobs[1].changedDuringBackupCount == 3, @"succeeded job keeps changed-file count");
    Check(calls == 2, @"stopped task never executes");
    Check([queue retryFailures] && calls == 3, @"only failed job retries");
    complete(YES, @"retried", 4096, 0);
    Check(Wait(^BOOL{ return !queue.running; }), @"retry finishes");
    Check(queue.jobs[0].status == WQMBackupJobSucceeded && queue.jobs[0].changedDuringBackupCount == 0 && queue.jobs[2].status == WQMBackupJobCancelled, @"retry leaves cancelled job untouched");
    // Retrying only some failures: the others stay failed.
    Check([queue startApps:@[apps[0], apps[1]] scope:0], @"a batch of two");
    complete(NO, @"first fails", 0, 0);
    Wait(^BOOL{ return calls >= 5; });
    complete(NO, @"second fails", 0, 0);
    Check(Wait(^BOOL{ return !queue.running; }) && queue.jobs[0].status == WQMBackupJobFailed && queue.jobs[1].status == WQMBackupJobFailed, @"both failed");
    Check([queue retryFailuresOf:[NSSet setWithObject:((WQMAppModel *)apps[1]).bundleIdentifier]] &&
          queue.jobs[0].status == WQMBackupJobFailed && queue.jobs[1].status == WQMBackupJobRunning, @"only the chosen failure runs again");
    complete(YES, @"retried", 4096, 5);
    Check(Wait(^BOOL{ return !queue.running; }) && queue.jobs[1].bytes == 4096 && queue.jobs[1].changedDuringBackupCount == 5 && queue.jobs[0].status == WQMBackupJobFailed,
          @"the chosen one finished with its size and changed count, the other is still failed");
    Check([queue startApps:@[apps[0], apps[0]] scope:0] && queue.jobs.count == 1, @"duplicate bundle IDs are queued once");
    complete(YES, @"done", 4096, 0); Wait(^BOOL{ return !queue.running; }); complete = nil;
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *path = [root stringByAppendingPathComponent:@"queue.plist"];
    WQMBackupQueueExecutor executor = ^(WQMAppModel *app, NSInteger scope, void (^progress)(NSString *), void (^completion)(BOOL, NSString *, unsigned long long, NSUInteger)) { calls++; complete = completion; };
    WQMBackupQueue *persistent = [[WQMBackupQueue alloc] initWithExecutor:executor storagePath:path];
    [persistent resolveApps:apps];
    Check([persistent startApps:apps scope:WQMBackupScopeFull encrypt:YES] && persistent.encrypt, @"persistent batch starts, encrypted");
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfFile:path];
    Check(stored[@"Jobs"][0][@"Container"] == nil && stored[@"Jobs"][0][@"Status"] != nil, @"persisted intent does not contain a container path");
    persistent.suspended = YES;
    NSUInteger beforeCalls = calls; complete(YES, @"done", 4096, 4);
    Check(Wait(^BOOL{ return persistent.jobs[0].status == WQMBackupJobSucceeded; }) && calls == beforeCalls, @"background completion starts no subsequent job");
    WQMBackupQueue *restored = [[WQMBackupQueue alloc] initWithExecutor:executor storagePath:path];
    [restored resolveApps:apps];
    Check(restored.jobs[0].status == WQMBackupJobSucceeded && restored.jobs[1].status == WQMBackupJobPending, @"relaunch preserves completed and pending tasks");
    Check(restored.encrypt, @"relaunch keeps the batch's choice to encrypt");
    Check(restored.jobs[0].bytes == 4096 && restored.jobs[0].seconds >= 0 && restored.jobs[0].changedDuringBackupCount == 4, @"relaunch keeps a finished backup's size, time and changed count");
    [persistent stopRemaining]; complete = nil;
    Check([restored resumeRemaining], @"remaining tasks resume explicitly");
    stored = [NSDictionary dictionaryWithContentsOfFile:path];
    WQMBackupQueue *interrupted = [[WQMBackupQueue alloc] initWithExecutor:executor storagePath:path];
    Check(interrupted.jobs[1].status == WQMBackupJobInterrupted, @"crashed active task becomes interrupted");
    [interrupted resolveApps:@[]];
    Check([interrupted resumeRemaining], @"missing-app queue can be reconciled");
    Check(Wait(^BOOL{ return !interrupted.running; }) && interrupted.jobs[1].status == WQMBackupJobFailed, @"unresolved apps fail without executing stale paths");
    complete(YES, @"done", 4096, 0);
    Check(Wait(^BOOL{ return restored.jobs[2].status == WQMBackupJobRunning; }), @"resume skips already-completed tasks");
    complete(YES, @"done", 4096, 0); Wait(^BOOL{ return !restored.running; }); complete = nil;
    // Older persisted queues without ChangedDuringBackup default to 0.
    NSString *legacyPath = [root stringByAppendingPathComponent:@"legacy-queue.plist"];
    NSDictionary *legacy = @{@"Format": @1, @"Scope": @(WQMBackupScopeQuick), @"Encrypt": @NO,
                             @"Jobs": @[@{@"BundleID": @"com.test.one", @"Name": @"one", @"Status": @(WQMBackupJobSucceeded),
                                          @"Message": @"done", @"Bytes": @1024, @"Seconds": @2.0}]};
    [legacy writeToFile:legacyPath atomically:YES];
    WQMBackupQueue *legacyQueue = [[WQMBackupQueue alloc] initWithExecutor:executor storagePath:legacyPath];
    Check(legacyQueue.jobs.count == 1 && legacyQueue.jobs[0].changedDuringBackupCount == 0, @"older queue without ChangedDuringBackup defaults to zero");
    WQMBackupQueue *bad = [[WQMBackupQueue alloc] initWithExecutor:executor storagePath:[path stringByAppendingPathComponent:@"bad"]];
    Check(![bad startApps:apps scope:0] && bad.persistenceError.length > 0, @"failed persistence prevents execution");
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];

} printf("WQM backup queue tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
