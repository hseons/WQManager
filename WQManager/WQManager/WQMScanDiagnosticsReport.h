#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The text a user copies when no app is found, to paste into an issue.
///
/// Only what's on an allow list gets in: each step's outcome token is turned
/// into a fixed phrase, counts and durations must be numbers, and each version,
/// build or model string must have its field's exact shape (27.0.1, 24A350,
/// iPhone16,1). Anything else prints as "?", so a path, a container id, a
/// bundle id, an App Group or team
/// identifier, or a device name can't reach the text even if a caller passes
/// one in. Field names are English on purpose: the reader is the developer.
@interface WQMScanDiagnosticsReport : NSObject

/// enumeration: wq_enumeration_report(); launchServices: its "databaseRead" (the same listing);
/// environment: OSVersion, OSBuild, Hardware, AppVersion, AppBuild, Configuration,
/// InstallLocation, AppGroupEntitlementCount, UsableAppGroup, AccessPatched
/// (wq_worse_query_patched) (other keys are ignored).
+ (NSString *)textWithEnumeration:(NSDictionary<NSString *, id> *)enumeration
                   launchServices:(NSDictionary<NSString *, id> *)launchServices
                      environment:(NSDictionary<NSString *, id> *)environment
                              now:(NSDate *)now
                         timeZone:(NSTimeZone *)timeZone;

/// Where this build runs from, without the path: "standard" (installed as an
/// app), "inside-another-app" (loaded by a host such as LiveContainer) or
/// "simulator".
+ (NSString *)installLocationForBundlePath:(NSString *)bundlePath simulator:(BOOL)simulator;

@end

NS_ASSUME_NONNULL_END
