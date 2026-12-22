#import "WQMScanDiagnosticsReport.h"
#import "WQMProjectLinks.h"

// The only values that reach the text: fixed phrases per token, numbers, and
// short version-like strings.
static NSString *WQMDiagToken(id value, NSDictionary<NSString *, NSString *> *phrases)
{
    if (![value isKindOfClass:NSString.class]) return nil;
    return phrases[value] ?: @"?";
}

static NSNumber *WQMDiagNumber(id value)
{
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

// A string passes only in the exact shape its field has, so an identifier
// can't ride along in it: a bundle id or a UUID uses the same characters as a
// version number, but not the same shape.
static NSString *WQMDiagShaped(id value, NSString *pattern)
{
    if (![value isKindOfClass:NSString.class] || [value length] > 24) return @"?";
    NSPredicate *shape = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", pattern];
    return [shape evaluateWithObject:value] ? value : @"?";
}

static NSString *const kWQMDiagVersion = @"[0-9]{1,4}(\\.[0-9]{1,4}){0,3}";       // 27.0.1, 0.7.2, 11
static NSString *const kWQMDiagOSBuild = @"[0-9]{2}[A-Z][0-9]{1,6}[a-z]?";           // 24A350, 24B91016s
static NSString *const kWQMDiagHardware = @"[A-Za-z]{2,16}[0-9]{1,3},[0-9]{1,3}";     // iPhone16,1
static NSString *const kWQMDiagLayout = @"[0-9]{2}(\\.[0-9])?[a-z]?";               // 26, 27.0, 27.2d

static NSString *WQMDiagCount(NSNumber *number)
{
    static NSNumberFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSNumberFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.numberStyle = NSNumberFormatterDecimalStyle;
        formatter.usesGroupingSeparator = YES;
        formatter.groupingSeparator = @",";
        formatter.maximumFractionDigits = 0;
    });
    return number ? [formatter stringFromNumber:number] ?: @"?" : @"?";
}

static NSString *WQMDiagYesNo(id value)
{
    NSNumber *number = WQMDiagNumber(value);
    return number ? (number.boolValue ? @"yes" : @"no") : @"?";
}

static NSString *WQMDiagPlural(NSNumber *number, NSString *one, NSString *many)
{
    return [NSString stringWithFormat:@"%@ %@", WQMDiagCount(number), number.longLongValue == 1 ? one : many];
}

@implementation WQMScanDiagnosticsReport

+ (NSString *)installLocationForBundlePath:(NSString *)bundlePath simulator:(BOOL)simulator
{
    if (simulator) return @"simulator";
    // An installed app's bundle sits in /var/containers/Bundle/Application/<id>/;
    // a host that loads apps keeps them in its own data folder.
    NSString *lower = bundlePath.lowercaseString;
    return [lower containsString:@"/containers/bundle/application/"] ? @"standard" : @"inside-another-app";
}

+ (NSString *)textWithEnumeration:(NSDictionary<NSString *, id> *)e
                   launchServices:(NSDictionary<NSString *, id> *)ls
                      environment:(NSDictionary<NSString *, id> *)env
                              now:(NSDate *)now
                         timeZone:(NSTimeZone *)timeZone
{
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = timeZone;
    formatter.dateFormat = @"yyyy-MM-dd HH:mm";
    NSInteger offset = [timeZone secondsFromGMTForDate:now];
    NSString *zone = offset % 3600
        ? [NSString stringWithFormat:@"UTC%+ld:%02ld", (long)(offset / 3600), (long)labs(offset % 3600 / 60)]
        : [NSString stringWithFormat:@"UTC%+ld", (long)(offset / 3600)];

    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    [lines addObject:WQM_APP_NAME @" scan diagnostics"];
    [lines addObject:[NSString stringWithFormat:@"Time: %@ (%@)", [formatter stringFromDate:now], zone]];
    [lines addObject:[NSString stringWithFormat:@"App: %@ (%@) %@", WQMDiagShaped(env[@"AppVersion"], kWQMDiagVersion),
                      WQMDiagShaped(env[@"AppBuild"], kWQMDiagVersion),
                      WQMDiagToken(env[@"Configuration"], @{@"Debug": @"Debug", @"Release": @"Release"}) ?: @"?"]];
    [lines addObject:[NSString stringWithFormat:@"iOS: %@ (%@)   Device: %@", WQMDiagShaped(env[@"OSVersion"], kWQMDiagVersion),
                      WQMDiagShaped(env[@"OSBuild"], kWQMDiagOSBuild), WQMDiagShaped(env[@"Hardware"], kWQMDiagHardware)]];
#ifndef HD_MANAGER
    if (WQMDiagNumber(env[@"AccessPatched"])) {
        [lines addObject:[NSString stringWithFormat:@"worse_query: %@",
                          [env[@"AccessPatched"] boolValue] ? @"patched in this iOS build" : @"not patched"]];
    }
#endif
    [lines addObject:[NSString stringWithFormat:@"Install location: %@", WQMDiagToken(env[@"InstallLocation"], @{
        @"standard": @"standard", @"inside-another-app": @"inside another app", @"simulator": @"simulator"}) ?: @"?"]];
    NSNumber *groups = WQMDiagNumber(env[@"AppGroupEntitlementCount"]);
    [lines addObject:[NSString stringWithFormat:@"App Group: entitled %@, usable %@",
                      WQMDiagCount(groups), WQMDiagYesNo(env[@"UsableAppGroup"])]];
#ifdef HD_MANAGER
    if (env[@"NamesOutcome"]) {
        [lines addObject:[NSString stringWithFormat:@"App names: %@, loaded %@, display %@, bundle %@",
                          WQMDiagShaped(env[@"NamesOutcome"], @"[a-z-]{1,24}") ?: @"?",
                          WQMDiagYesNo(env[@"NamesLoaded"]),
                          WQMDiagCount(WQMDiagNumber(env[@"NamesDisplayCount"])),
                          WQMDiagCount(WQMDiagNumber(env[@"NamesBundleCount"]))]];
        [lines addObject:[NSString stringWithFormat:@"Name store: source %@, locate %@, cached %@, miss %@",
                          WQMDiagShaped(env[@"NamesStoreSource"], @"[a-z-]{1,24}") ?: @"?",
                          WQMDiagShaped(env[@"NamesLocate"], @"[a-zA-Z0-9._-]{1,80}") ?: @"?",
                          WQMDiagYesNo(env[@"NamesCachedPath"]),
                          WQMDiagYesNo(env[@"NamesMissMarker"])]];
    }
#endif

    if (!e.count) {
        [lines addObject:@""];
        [lines addObject:@"Finding apps: no attempt in this session"];
        return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    }

    [lines addObject:[NSString stringWithFormat:@"System areas reachable: %@", WQMDiagYesNo(e[@"systemAreas"])]];
    [lines addObject:@""];
    NSDate *at = [e[@"at"] isKindOfClass:NSDate.class] ? e[@"at"] : nil;
    NSDateFormatter *clock = [formatter copy];
    clock.dateFormat = @"HH:mm";
    [lines addObject:at ? [NSString stringWithFormat:@"Finding apps (last attempt %@)", [clock stringFromDate:at]]
                        : @"Finding apps"];
    NSString *notReached = @"not reached";
    NSString *folder = WQMDiagToken(e[@"appFolder"], @{@"missing": @"missing", @"not-a-folder": @"not a folder",
                                                      @"volume-unreadable": @"volume unreadable"});
    if (folder) [lines addObject:[@"0 App data folder: " stringByAppendingString:folder]];

    // 1. Container manager.
    NSString *mcm = WQMDiagToken(e[@"containerManager"], @{@"queried": @"queried", @"unavailable": @"unavailable"});
    NSNumber *mcmApps = WQMDiagNumber(e[@"containerManagerApps"]);
    NSString *step1 = !mcm ? notReached
        : ![mcm isEqualToString:@"queried"] ? mcm
        : mcmApps.longLongValue > 1 ? [WQMDiagPlural(mcmApps, @"app container", @"app containers") stringByAppendingString:@", used"]
        : mcmApps.longLongValue == 1 ? @"own container only (1)"
        : @"no app containers";
    NSString *mcmProblem = WQMDiagToken(e[@"containerManagerProblem"], @{
        @"permission-denied": @"permission denied", @"grant-failed": @"access not granted",
        @"missing": @"folder missing", @"cancelled": @"cancelled", @"other": @"could not be read"});
    NSNumber *mcmError = WQMDiagNumber(e[@"containerManagerError"]);
    if (mcmProblem && mcmApps.longLongValue == 0) {
        step1 = [step1 stringByAppendingFormat:@" (%@%@)", mcmProblem,
                 mcmError && mcmError.intValue != 0 ? [NSString stringWithFormat:@", errno %@", WQMDiagCount(mcmError)] : @""];
    }
    [lines addObject:[@"1 Container list: " stringByAppendingString:step1]];

    // 2. LaunchServices API (iOS 27 refuses it; it's only used before 27).
    NSString *api = WQMDiagToken(e[@"launchServicesAPI"], @{@"queried": @"queried", @"unavailable": @"unavailable"});
    NSNumber *apiApps = WQMDiagNumber(e[@"launchServicesAPIApps"]);
    NSString *step2 = !api ? notReached
        : ![api isEqualToString:@"queried"] ? api
        : WQMDiagPlural(apiApps, @"app", @"apps");
    if (api && [WQMDiagNumber(e[@"systemAreas"]) boolValue]) step2 = [step2 stringByAppendingString:@" (not used on this iOS)"];
    [lines addObject:[@"2 LaunchServices API: " stringByAppendingString:step2]];

    // 3. The database location remembered from an earlier run.
    NSString *remembered = WQMDiagToken(e[@"storeRemembered"], @{@"listed": @"listed apps", @"none": @"none"});
    if (!remembered && [e[@"storeSearch"] isEqual:@"unavailable"]) remembered = @"unavailable";
    [lines addObject:[@"3 Remembered database: " stringByAppendingString:remembered ?: notReached]];

    // 4. The search for the database among the newest file ids.
    NSString *search = WQMDiagToken(e[@"storeSearch"], @{
        @"not-needed": @"not needed", @"found": @"found", @"not-found": @"not found",
        @"time-limit": @"not found, time limit", @"no-id-bound": @"no file id bound", @"unavailable": @"unavailable"});
    NSMutableString *step4 = [(search ?: notReached) mutableCopy];
    NSNumber *seconds = WQMDiagNumber(e[@"storeSearchSeconds"]), *limit = WQMDiagNumber(e[@"storeSearchLimit"]);
    if (seconds) {
        [step4 appendFormat:@", %.1f s", seconds.doubleValue];
        if (limit) [step4 appendFormat:@" (limit %.0f s)", limit.doubleValue];
        [step4 appendFormat:@",\n  checked %@ of %@ ids", WQMDiagCount(WQMDiagNumber(e[@"storeSearchChecked"])),
                            WQMDiagCount(WQMDiagNumber(e[@"storeSearchTotal"]))];
    }
    [lines addObject:[@"4 Database search: " stringByAppendingString:step4]];

    // 5. Reading the database that steps 3-4 pointed at.
    NSString *step5 = notReached;
    if (remembered && ls.count) {
        NSString *outcome = WQMDiagToken(ls[@"outcome"], @{
            @"listed": @"listed", @"few-containers": @"lists fewer than 2 containers",
            @"no-location": @"no location", @"unreadable": @"unreadable", @"too-large": @"too large",
            @"not-a-store": @"not a LaunchServices database", @"parser-allocation": @"out of memory",
            @"record-limit": @"too many records", @"string-limit": @"too many strings",
            @"no-bundle-records": @"no app records in a known layout", @"unparsed": @"could not be parsed"}) ?: @"?";
        NSString *source = WQMDiagToken(ls[@"source"], @{@"found": @"found", @"remembered": @"remembered"}) ?: @"?";
        NSMutableString *read = [NSMutableString stringWithFormat:@"%@ (%@ database)", outcome, source];
        NSString *layout = [ls[@"layout"] isKindOfClass:NSString.class] && [ls[@"layout"] hasPrefix:@"layout "]
            ? WQMDiagShaped([ls[@"layout"] substringFromIndex:7], kWQMDiagLayout) : nil;
        if (layout) [read appendFormat:@", layout %@", layout];
        NSNumber *containers = WQMDiagNumber(ls[@"containers"]);
        if (containers.longLongValue) [read appendFormat:@", %@", WQMDiagPlural(containers, @"container", @"containers")];
        NSNumber *apps = WQMDiagNumber(e[@"storeApps"]);
        if (apps) {
            [read appendFormat:@",\n  %@, %@", WQMDiagPlural(apps, @"app", @"apps"),
                               WQMDiagPlural(WQMDiagNumber(e[@"storeExtensions"]), @"extension", @"extensions")];
            NSNumber *stale = WQMDiagNumber(e[@"storeStale"]);
            if (stale.longLongValue) [read appendFormat:@", %@ skipped", WQMDiagPlural(stale, @"removed app", @"removed apps")];
        }
        step5 = read;
    }
    [lines addObject:[@"5 Database read: " stringByAppendingString:step5]];

    // 6-7. The id scan: whether other apps' files resolve, and the full scan.
    NSString *idScan = WQMDiagToken(e[@"idScan"], @{@"no-id-bound": @"no file id bound",
                                                    @"id-bound-too-large": @"file id bound too large"});
    NSString *others = WQMDiagToken(e[@"otherFilesById"], @{@"visible": @"visible", @"own-only": @"own files only"});
    if (!others && [e[@"idScanCache"] isEqual:@"saved"]) others = @"not checked (saved scan)";
    [lines addObject:[@"6 Other apps' files by id: " stringByAppendingString:idScan ?: others ?: notReached]];
    NSString *full = WQMDiagToken(e[@"fullScan"], @{@"not-offered": @"not offered in this version", @"started": @"started"});
    if (!full && [e[@"idScanCache"] isEqual:@"saved"]) full = @"continued from saved scan";
    [lines addObject:[@"7 Full scan: " stringByAppendingString:full ?: notReached]];

    NSString *result = WQMDiagToken(e[@"result"], @{@"listed": @"listed", @"failed": @"failed"});
    NSString *via = WQMDiagToken(e[@"source"], @{@"container-manager": @"container list", @"launchservices-api": @"LaunchServices API",
                                                 @"database": @"database", @"id-scan": @"id scan"});
    [lines addObject:[NSString stringWithFormat:@"Result: %@", !result ? @"unfinished"
                      : via && [result isEqualToString:@"listed"] ? [NSString stringWithFormat:@"listed via %@", via] : result]];
    return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

@end
