#import <Foundation/Foundation.h>
#import "WQMScanDiagnosticsReport.h"
#import "WQMProjectLinks.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static void WQMAssertContains(NSString *text, NSString *part)
{
    WQMAssert([text containsString:part], [NSString stringWithFormat:@"expected \"%@\" in:\n%@", part, text]);
}

static NSDate *WQMDate(NSString *iso)
{
    return [[NSISO8601DateFormatter new] dateFromString:iso];
}

int main(void)
{
    @autoreleasepool {
        NSTimeZone *shanghai = [NSTimeZone timeZoneWithName:@"Asia/Shanghai"];
        NSDictionary *environment = @{
            @"OSVersion": @"27.0.1", @"OSBuild": @"24A350", @"Hardware": @"iPhone16,1",
            @"AppVersion": @"0.7.2", @"AppBuild": @"11", @"Configuration": @"Release",
            @"InstallLocation": @"inside-another-app", @"AppGroupEntitlementCount": @1, @"UsableAppGroup": @YES,
            // Never printed: not on the allow list.
            @"AppGroupIdentifiers": @[@"group.com.example.secret"], @"DeviceName": @"JoiHouse's iPhone",
        };

        // iOS 27: the database search ran out of time; the full scan isn't offered.
        NSDictionary *timedOut = @{
            @"at": WQMDate(@"2026-12-15T01:40:00Z"), @"systemAreas": @YES,
            @"containerManager": @"queried", @"containerManagerApps": @1,
            @"launchServicesAPI": @"queried", @"launchServicesAPIApps": @0,
            @"storeRemembered": @"none", @"storeSearch": @"time-limit", @"storeSearchSeconds": @20.04,
            @"storeSearchLimit": @20, @"storeSearchChecked": @2457600, @"storeSearchTotal": @31872512,
            @"idScanCache": @"none", @"otherFilesById": @"visible", @"fullScan": @"not-offered", @"result": @"failed",
        };
        NSDictionary *rememberedRead = @{@"source": @"remembered", @"outcome": @"no-location", @"containers": @0};
        NSString *text = [WQMScanDiagnosticsReport textWithEnumeration:timedOut launchServices:rememberedRead
                                                          environment:environment
                                                                  now:WQMDate(@"2026-12-15T01:41:30Z") timeZone:shanghai];
        WQMAssertContains(text, WQM_APP_NAME @" scan diagnostics\n");
        WQMAssertContains(text, @"Time: 2026-12-15 09:41 (UTC+8)");
        WQMAssertContains(text, @"App: 0.7.2 (11) Release");
        WQMAssertContains(text, @"iOS: 27.0.1 (24A350)   Device: iPhone16,1");
        WQMAssertContains(text, @"Install location: inside another app");
        WQMAssertContains(text, @"App Group: entitled 1, usable yes");
        WQMAssert(![text containsString:@"worse_query:"], @"no worse_query line when the caller did not say");
        WQMAssertContains(text, @"Finding apps (last attempt 09:40)");
        WQMAssertContains(text, @"1 Container list: own container only (1)");
        WQMAssertContains(text, @"2 LaunchServices API: 0 apps (not used on this iOS)");
        WQMAssertContains(text, @"3 Remembered database: none");
        WQMAssertContains(text, @"4 Database search: not found, time limit, 20.0 s (limit 20 s),\n  checked 2,457,600 of 31,872,512 ids");
        WQMAssertContains(text, @"5 Database read: no location (remembered database)");
        WQMAssertContains(text, @"6 Other apps' files by id: visible");
        WQMAssertContains(text, @"7 Full scan: not offered in this version");
        WQMAssertContains(text, @"Result: failed");
        WQMAssert(![text containsString:@"secret"] && ![text containsString:@"JoiHouse"],
                  @"keys off the allow list must not be printed");

        // Found but unreadable in any known layout.
        NSDictionary *unparsed = @{
            @"at": WQMDate(@"2026-12-15T01:40:00Z"), @"systemAreas": @YES,
            @"containerManager": @"unavailable", @"launchServicesAPI": @"unavailable",
            @"storeRemembered": @"none", @"storeSearch": @"found", @"storeSearchSeconds": @3.2,
            @"storeSearchLimit": @20, @"storeSearchChecked": @65536, @"storeSearchTotal": @31872512,
            @"result": @"failed",
        };
        text = [WQMScanDiagnosticsReport textWithEnumeration:unparsed
                                              launchServices:@{@"source": @"found", @"outcome": @"no-bundle-records", @"containers": @0}
                                                 environment:environment now:NSDate.date timeZone:shanghai];
        WQMAssertContains(text, @"1 Container list: unavailable");
        WQMAssertContains(text, @"4 Database search: found, 3.2 s");
        WQMAssertContains(text, @"5 Database read: no app records in a known layout (found database)");
        WQMAssertContains(text, @"6 Other apps' files by id: not reached");

        // Listed from the database.
        NSDictionary *listed = @{
            @"at": NSDate.date, @"systemAreas": @YES, @"containerManager": @"queried", @"containerManagerApps": @1,
            @"launchServicesAPI": @"queried", @"launchServicesAPIApps": @0, @"storeRemembered": @"listed",
            @"storeSearch": @"not-needed", @"storeApps": @292, @"storeExtensions": @140, @"storeStale": @3,
            @"source": @"database", @"result": @"listed",
        };
        text = [WQMScanDiagnosticsReport textWithEnumeration:listed
                                              launchServices:@{@"source": @"remembered", @"outcome": @"listed",
                                                               @"layout": @"layout 27.0", @"containers": @435}
                                                 environment:environment now:NSDate.date timeZone:shanghai];
        WQMAssertContains(text, @"5 Database read: listed (remembered database), layout 27.0, 435 containers,\n  292 apps, 140 extensions, 3 removed apps skipped");
        WQMAssertContains(text, @"Result: listed via database");

        // The app data folder itself was missing: step 0, nothing after it reached.
        text = [WQMScanDiagnosticsReport textWithEnumeration:@{@"at": NSDate.date, @"systemAreas": @YES,
                                                                @"appFolder": @"missing", @"result": @"failed"}
                                              launchServices:@{} environment:environment now:NSDate.date timeZone:shanghai];
        WQMAssertContains(text, @"0 App data folder: missing\n1 Container list: not reached");
        WQMAssertContains(text, @"7 Full scan: not reached\nResult: failed");

        // A build where worse_query is patched away says so (A1), and one where it isn't, too.
        NSMutableDictionary *patchedEnv = [environment mutableCopy];
        patchedEnv[@"AccessPatched"] = @YES;
        text = [WQMScanDiagnosticsReport textWithEnumeration:@{} launchServices:@{} environment:patchedEnv
                                                         now:NSDate.date timeZone:shanghai];
#ifdef HD_MANAGER
        WQMAssert(![text containsString:@"worse_query:"], @"HD must ignore WQ-only metadata");
#else
        WQMAssertContains(text, @"worse_query: patched in this iOS build\n");
#endif
        patchedEnv[@"AccessPatched"] = @NO;
        text = [WQMScanDiagnosticsReport textWithEnumeration:@{} launchServices:@{} environment:patchedEnv
                                                         now:NSDate.date timeZone:shanghai];
#ifdef HD_MANAGER
        WQMAssert(![text containsString:@"worse_query:"], @"HD must ignore WQ-only metadata");
#else
        WQMAssertContains(text, @"worse_query: not patched\n");
#endif

        // No attempt yet.
        text = [WQMScanDiagnosticsReport textWithEnumeration:@{} launchServices:@{} environment:environment
                                                         now:NSDate.date timeZone:shanghai];
        WQMAssertContains(text, @"Finding apps: no attempt in this session");

        // Redaction: whatever a caller passes in, no path, container id, bundle
        // id, group, team or device name reaches the text.
        NSString *uuid = @"0F5C3D1E-8A2B-4C6D-9E7F-1A2B3C4D5E6F";
        NSString *path = [@"/private/var/mobile/Containers/Data/Application/" stringByAppendingString:uuid];
        NSDictionary *poisonEnv = @{
            @"OSVersion": path, @"OSBuild": uuid, @"Hardware": @"某人的 iPhone", @"AppVersion": @"com.ten*.xin",  // 某社交软件的包名（已打码）
            @"AppBuild": @"group.0123456789abcdef.1", @"Configuration": @"ABCDE12345.*",
            @"InstallLocation": path, @"AppGroupEntitlementCount": @"group.com.example", @"UsableAppGroup": path,
            @"AccessPatched": path,
        };
        NSMutableDictionary *poison = [NSMutableDictionary new];
        for (NSString *key in @[@"appFolder", @"containerManager", @"launchServicesAPI", @"storeRemembered", @"storeSearch",
                                @"idScan", @"otherFilesById", @"idScanCache", @"fullScan", @"result", @"source"])
            poison[key] = path;
        for (NSString *key in @[@"containerManagerApps", @"launchServicesAPIApps", @"storeSearchSeconds", @"storeSearchChecked",
                                @"storeSearchTotal", @"storeApps", @"storeExtensions", @"storeStale", @"systemAreas", @"at"])
            poison[key] = @"com.example.app";
        NSDictionary *poisonLS = @{@"source": path, @"outcome": uuid, @"layout": [@"layout " stringByAppendingString:path],
                                   @"containers": @"group.com.example"};
        text = [WQMScanDiagnosticsReport textWithEnumeration:poison launchServices:poisonLS environment:poisonEnv
                                                         now:NSDate.date timeZone:shanghai];
        for (NSString *leak in @[@"/", uuid, @"0F5C3D1E", @"某人", @"com.", @"group", @"ten*", @"ABCDE12345", @"Containers"])
            WQMAssert(![text containsString:leak], [NSString stringWithFormat:@"\"%@\" leaked into:\n%@", leak, text]);
        WQMAssertContains(text, @"iOS: ? (?)   Device: ?");

        // Where the build runs from.
        WQMAssert([[WQMScanDiagnosticsReport installLocationForBundlePath:
                    @"/private/var/containers/Bundle/Application/0F5C3D1E-8A2B-4C6D-9E7F-1A2B3C4D5E6F/WQManager.app" simulator:NO]
                   isEqualToString:@"standard"], @"an installed app is standard");
        WQMAssert([[WQMScanDiagnosticsReport installLocationForBundlePath:
                    @"/private/var/mobile/Containers/Data/Application/0F5C3D1E-8A2B-4C6D-9E7F-1A2B3C4D5E6F/Documents/Applications/WQManager.app" simulator:NO]
                   isEqualToString:@"inside-another-app"], @"a LiveContainer guest is inside another app");
        WQMAssert([[WQMScanDiagnosticsReport installLocationForBundlePath:@"/anything" simulator:YES]
                   isEqualToString:@"simulator"], @"the simulator says so");
    }
    if (gFailures) {
        fprintf(stderr, "%lu scan diagnostics test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQMScanDiagnosticsReport tests passed\n");
    return 0;
}
