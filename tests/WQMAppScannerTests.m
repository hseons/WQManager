#import <Foundation/Foundation.h>
#import "WQMAppScanner.h"
#import "WQMAppModel.h"
#import "WQAccess.h"
#import "WQMAccessPresentation.h"
#import "WQMLanguageManager.h"
#import <stdatomic.h>
#import <sys/stat.h>
static NSArray<NSString *> *paths;
static dispatch_semaphore_t deferredGate;
static NSUInteger failures;
static _Atomic NSUInteger quickMeasured, drops, measured, borrows;
static BOOL labelsValid = YES;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }
static BOOL Wait(BOOL (^condition)(void)) { NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5]; while (!condition() && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; return condition(); }
@implementation WQScanCancellation { BOOL _cancelled; }
- (BOOL)isCancelled { @synchronized(self) { return _cancelled; } }
- (void)cancel { @synchronized(self) { _cancelled = YES; } }
@end
BOOL wq_grant(NSString *path) { return YES; }
void wq_drop_grant(NSString *path) { drops++; }
static BOOL grantsRefused;
BOOL wq_grant_acquire(NSString *path) { borrows++; return !grantsRefused; }
void wq_grant_release(NSString *path) { drops++; }
BOOL wq_stat(NSString *path, struct stat *st) { return lstat(path.fileSystemRepresentation, st) == 0; }
NSString *wq_container_label(NSString *path) { return labelsValid ? [@"com.fixture." stringByAppendingString:path.lastPathComponent] : @"com.fixture.changed"; }
BOOL wq_display_names_loaded(void) { return NO; }
void wq_load_display_names(void) { }
void wq_display_names_reset_miss(void) { Check(NO, @"ordinary scans must not clear the daily miss cache"); }
NSString *wq_display_name(NSString *bundle) { return bundle; }
BOOL wq_full_scan_was_declined(void) { return NO; }
static BOOL systemPatched;
BOOL wq_worse_query_patched(void) { return systemPatched; }
NSArray<NSString *> *wq_enumerate(NSString *dir, int64_t max, WQScanCancellation *cancel, void (^progress)(int64_t, int64_t, NSUInteger)) { return paths; }
WQMeasureResult wq_measure_tree_budgeted(NSString *dir, WQScanCancellation *cancel, unsigned long long *bytes, WQMeasureBudget budget) { quickMeasured++; *bytes = 10; return WQMeasureResultBudgetExceeded; }
WQMeasureResult wq_measure_tree(NSString *dir, WQScanCancellation *cancel, unsigned long long *bytes) {
    measured++;
    if (deferredGate) dispatch_semaphore_wait(deferredGate, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    if (cancel.cancelled) return WQMeasureResultCancelled;
    *bytes = 100; return WQMeasureResultKnown;
}
int main(void) { @autoreleasepool {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *one = [root stringByAppendingPathComponent:@"one"], *two = [root stringByAppendingPathComponent:@"two"];
    for (NSString *path in @[one, two]) [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    paths = @[one, two]; deferredGate = dispatch_semaphore_create(0);
    __block BOOL finished = NO;
    __block NSArray *initial;
    // Read when the first list arrives: the worker is still parked in that delivery,
    // so a later read would race the measuring that starts once it returns.
    __block NSUInteger measuredBeforeInitial = NSUIntegerMax;
    __block WQMAppScanResult *result;
    WQMAppScanner *scanner = [WQMAppScanner new]; WQScanCancellation *cancel = [WQScanCancellation new];
    [scanner scanWithCancellation:cancel progress:nil partial:^(NSArray *apps) {
        Check(NSThread.isMainThread, @"partial snapshots arrive on main thread");
        if (!initial) { initial = apps; measuredBeforeInitial = quickMeasured; }
    } completion:^(WQMAppScanResult *value) { result = value; finished = YES; }];
#ifdef HD_MANAGER
    // HD Manager identifies every container before it measures any of them.
    Check(Wait(^BOOL{ return initial != nil; }) && !finished && measuredBeforeInitial == 0,
          @"app list is published before any tree measurement starts");
#else
    Check(Wait(^BOOL{ return initial != nil; }) && !finished, @"app list is published before slow measurement completes");
#endif
    dispatch_semaphore_signal(deferredGate); dispatch_semaphore_signal(deferredGate);
    Check(Wait(^BOOL{ return finished; }) && result.apps.count == 2, @"final scan completes");
#ifdef HD_MANAGER
    Check(![initial[0] sizeKnown] && [initial[0] dataSize] == 0 && result.apps[0].sizeKnown,
          @"partial models stay detached when worker measurements change");
    Check(drops == 6 && borrows == 6, @"every identify, quick and deferred grant borrowed is given back");
#else
    Check(![initial[0] sizeKnown] && [initial[0] dataSize] == 10 && result.apps[0].sizeKnown, @"partial models stay detached when worker measurements change");
    Check(drops == 4 && borrows == 4, @"every quick and deferred grant borrowed is given back");
#endif
    deferredGate = nil; finished = NO;
    WQMAppModel *app = result.apps[0];
    [scanner refreshApp:app cancellation:[WQScanCancellation new] completion:^(WQMAppModel *value) { Check(value.sizeKnown && value.dataSize == 100, @"single-app refresh returns a known measurement"); finished = YES; }];
    Check(Wait(^BOOL{ return finished; }), @"single-app refresh completes");
    labelsValid = NO; measured = 0; finished = NO;
    [scanner refreshApp:app cancellation:[WQScanCancellation new] completion:^(WQMAppModel *value) { Check(!value.identityKnown && !value.accessAvailable, @"changed identity is reported without reading children"); finished = YES; }];
    Check(Wait(^BOOL{ return finished; }) && measured == 0, @"identity mismatch never starts measurement");
    labelsValid = YES; finished = NO; initial = nil;
    cancel = [WQScanCancellation new];
    [scanner scanWithCancellation:cancel progress:nil partial:^(NSArray *apps) { [cancel cancel]; } completion:^(WQMAppScanResult *value) { result = value; finished = YES; }];
    // Cancellation remains deterministic even if the tiny synthetic scan already finished.
    [cancel cancel];
    Check(Wait(^BOOL{ return finished; }) && result.cancelled && result.apps.count == 0, @"cancelled scan does not publish a persistable final index");
    // On a build with worse_query patched away, an empty or restricted listing says why.
    __block WQMAppScanResult *patchedResult = nil;
    void (^scan)(void) = ^{
        patchedResult = nil;
        [scanner scanWithCancellation:[WQScanCancellation new] progress:nil partial:nil
                           completion:^(WQMAppScanResult *value) { patchedResult = value; }];
        Wait(^BOOL{ return patchedResult != nil; });
    };
    paths = nil; systemPatched = NO; scan();
    Check(patchedResult.enumerationFailed &&
          [patchedResult.status isEqualToString:WQML(@"SCAN_ENUMERATION_FAILED", @"无法枚举 App 容器，请查看日志或稍后重试。")],
          @"an unpatched system keeps the old message when nothing is listed");
    systemPatched = YES; scan();
#ifdef HD_MANAGER
    Check(patchedResult.enumerationFailed &&
          [patchedResult.status isEqualToString:WQML(@"SCAN_ENUMERATION_FAILED", @"无法枚举 App 容器，请查看日志或稍后重试。")],
          @"HD reports the failed enumeration without a WQ-specific explanation");
    paths = @[one, two]; grantsRefused = YES; scan();
    Check(patchedResult.limitedCount == 2 && [patchedResult.status isEqualToString:
          [NSString stringWithFormat:WQML(@"SCAN_LIMITED_STATUS", @"%lu 个 App · %lu 个项目的访问、身份或大小受限"), 2UL, 2UL]],
          @"HD reports observed restrictions, not the WQ system status");
#else
    Check(patchedResult.enumerationFailed &&
          [patchedResult.status isEqualToString:WQML(@"SCAN_SYSTEM_PATCHED", @"这个 iOS 版本已不允许 {APP} 读取其他 App 的数据，所以找不到 App。")],
          @"a patched system says why nothing is listed");
    paths = @[one, two]; grantsRefused = YES; scan();
    Check(patchedResult.limitedCount == 2 && [patchedResult.status isEqualToString:
          [NSString stringWithFormat:WQML(@"SCAN_LIMITED_PATCHED_STATUS", @"%lu 个 App · 这个 iOS 版本已不允许读取它们的数据"), 2UL]],
          [NSString stringWithFormat:@"a patched system says why apps are restricted (%@)", patchedResult.status]);
#endif
    BOOL stale = NO;
    NSString *status = WQMCachedIndexStatus(NO, YES, &stale);
#ifdef HD_MANAGER
    NSString *prefix = @"HDManager-access-";
    Check(stale && [status isEqual:WQML(@"APP_INDEX_REFRESH_FAILED", @"刷新失败，继续显示上次索引")], @"HD retains stale index");
#else
    NSString *prefix = @"WQManager-access-";
    Check(!stale && [status isEqual:WQML(@"APP_INDEX_SYSTEM_PATCHED", @"这个 iOS 版本已不允许读取其他 App 的数据，显示的是上次的索引")], @"WQ explains old index");
#endif
    Check([WQMCachedIndexStatus(YES, YES, &stale) isEqual:WQML(@"APP_INDEX_UPDATE_CANCELLED", @"更新已取消，继续显示缓存索引")] && stale,
          @"cancellation takes priority over build and enumeration");
    NSUUID *uuid = NSUUID.UUID;
    Check([WQMAccessReportName(uuid) isEqual:[NSString stringWithFormat:@"%@%@.json", prefix, uuid.UUIDString]], @"access report identity");
    systemPatched = NO; grantsRefused = NO;
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
} printf("WQM app scanner tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
