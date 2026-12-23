#import <Foundation/Foundation.h>
#import "WQAccess.h"

// Link the production name loader, without a device database or any container I/O.
static NSUInteger searches, failures;
static BOOL complete;
static NSString *candidate;
NSString *wq_locate_ls_store(BOOL *completed)
{
    searches++;
    *completed = complete;
    return candidate;
}
void wq_log(NSString *format, ...) {}
BOOL wq_stat(NSString *path, struct stat *info) { return NO; }
NSData *wq_read(NSString *path, NSUInteger max, NSString **reason) { return nil; }
NSArray *wq_list(NSString *path, NSString **reason) { return nil; }
static void Check(BOOL ok, const char *message)
{
    if (!ok) { fprintf(stderr, "FAIL: %s\n", message); failures++; }
}
int main(void)
{
    @autoreleasepool {
        // Only this standalone test executable's defaults domain is used.
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        [defaults removeObjectForKey:@"WQLaunchServicesStore"];
        wq_display_names_reset_miss();
        wq_load_display_names();
        Check(![wq_display_names_diagnostics()[@"NamesMissMarker"] boolValue], "timeout is not a completed miss");
        wq_load_display_names();
        Check(searches == 1, "retry is throttled");
        complete = YES;
        candidate = @"unreadable";
        wq_display_names_reset_miss();
        wq_load_display_names();
        Check(![wq_display_names_diagnostics()[@"NamesMissMarker"] boolValue], "unreadable candidate is not absent");
        candidate = nil;
        wq_display_names_reset_miss();
        wq_load_display_names();
        Check([wq_display_names_diagnostics()[@"NamesMissMarker"] boolValue], "completed miss sets the daily marker");
        wq_load_display_names();
        Check(searches == 3, "cached miss does not scan again");
        wq_display_names_reset_miss();
        Check(![wq_display_names_diagnostics()[@"NamesMissMarker"] boolValue], "manual refresh invalidates the marker");
        wq_load_display_names();
        Check(searches == 4, "manual refresh allows a retry");
        wq_display_names_reset_miss();
        printf("WQLS name cache tests: %s\n", failures ? "FAILED" : "passed");
        return failures ? 1 : 0;
    }
}
