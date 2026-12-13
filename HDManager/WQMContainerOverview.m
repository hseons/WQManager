//
//  WQMContainerOverview.m
//  WQManager
//

#import "WQMContainerOverview.h"
#import "WQAccessSafety.h"

#pragma mark - Path identity

/// Only Apple's documented /var alias is rewritten, matching WQAccess, so a path
/// seen through LaunchServices and through the container query compares equal.
/// ".." is rejected rather than resolved: resolving it would let two different
/// containers claim the same identity.
static NSString *_Nullable WQMContainerCanonicalPath(NSString *path)
{
    if (![path isKindOfClass:NSString.class] || path.length == 0) return nil;
    if (![path hasPrefix:@"/"]) return nil;
    if ([path rangeOfString:@"\0"].location != NSNotFound) return nil;
    NSString *trimmed = path;
    while (trimmed.length > 1 && [trimmed hasSuffix:@"/"]) {
        trimmed = [trimmed substringToIndex:trimmed.length - 1];
    }
    NSUInteger components = 0;
    for (NSString *part in [trimmed componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@"."] || [part isEqualToString:@".."]) return nil;
        if (part.length) components++;
    }
    // A container always lives below the filesystem root; "/" cannot be one.
    if (components < 2) return nil;
    return WQCanonicalVarPath(trimmed);
}

static BOOL WQMBundleIDLooksValid(NSString *bundleID)
{
    if (![bundleID isKindOfClass:NSString.class] || bundleID.length == 0) return NO;
    if ([bundleID rangeOfCharacterFromSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) return NO;
    return [bundleID rangeOfString:@"."].location != NSNotFound;
}

/// Bundle ids are hierarchical: an extension id starts with its host id plus a
/// dot. The separator matters - "com.a.bc" is not nested in "com.a.b".
static BOOL WQMBundleIDIsNestedIn(NSString *candidate, NSString *parent)
{
    if (candidate.length <= parent.length + 1) return NO;
    if (![candidate hasPrefix:parent]) return NO;
    return [candidate characterAtIndex:parent.length] == '.';
}

#pragma mark - Observation

@implementation WQMContainerObservation

+ (instancetype)observationWithPath:(NSString *)path
                         identifier:(NSString *)identifier
                          sizeBytes:(unsigned long long)sizeBytes
                          sizeKnown:(BOOL)sizeKnown
                           readable:(BOOL)readable
                             device:(unsigned long long)device
                              inode:(unsigned long long)inode
{
    WQMContainerObservation *observation = [self new];
    observation->_path = [path copy];
    observation->_identifier = [identifier copy];
    observation->_sizeBytes = sizeBytes;
    observation->_sizeKnown = sizeKnown;
    observation->_readable = readable;
    observation->_device = device;
    observation->_inode = inode;
    return observation;
}

@end

#pragma mark - Entry

@interface WQMContainerEntry ()
@property (nonatomic) WQMContainerKind kind;
@property (nonatomic, copy, nullable) NSString *identifier;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *canonicalPath;
@property (nonatomic) unsigned long long sizeBytes;
@property (nonatomic) BOOL sizeKnown;
@property (nonatomic) BOOL readable;
@property (nonatomic) BOOL probed;
@property (nonatomic) WQMContainerOwnership ownership;
@property (nonatomic) WQMContainerEvidence evidence;
@property (nonatomic, copy) NSArray<NSString *> *owners;
@property (nonatomic) WQMContainerUnknownReason unknownReason;
@property (nonatomic) BOOL identityConflict;
@property (nonatomic) BOOL duplicateIdentifier;
@property (nonatomic) NSUInteger duplicateContainerCount;
@property (nonatomic) NSUInteger pathCount;
@property (nonatomic) BOOL ownBuild;
@property (nonatomic) NSUInteger observationCount;
@end

@implementation WQMContainerEntry

- (instancetype)init
{
    if ((self = [super init])) {
        _owners = @[];
        _pathCount = 1;
        _duplicateContainerCount = 1;
    }
    return self;
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@ %@ %@ %llu%s>",
            NSStringFromClass(self.class), self.identifier ?: @"(nil)", self.path,
            self.sizeBytes, self.sizeKnown ? "" : "?"];
}

@end

#pragma mark - Overview

@interface WQMContainerOverview ()
@property (nonatomic, copy) NSArray<WQMContainerEntry *> *entries;
@property (nonatomic) NSUInteger invalidObservationCount;
@property (nonatomic) NSUInteger unreadableCount;
@property (nonatomic) NSUInteger unknownSizeCount;
@end

@implementation WQMContainerOverview

- (instancetype)init
{
    if ((self = [super init])) {
        _entries = @[];
    }
    return self;
}

- (NSArray<WQMContainerEntry *> *)entriesOfKind:(WQMContainerKind)kind
{
    return [self.entries filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMContainerEntry *entry, NSDictionary *bindings) {
            return entry.kind == kind;
        }]];
}

- (NSArray<WQMContainerEntry *> *)entriesOfKind:(WQMContainerKind)kind
                                      ownership:(WQMContainerOwnership)ownership
{
    return [self.entries filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMContainerEntry *entry, NSDictionary *bindings) {
            return entry.kind == kind && entry.ownership == ownership;
        }]];
}

- (NSArray<WQMContainerEntry *> *)entriesWithIdentityConflict
{
    return [self.entries filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMContainerEntry *entry, NSDictionary *bindings) {
            return entry.identityConflict;
        }]];
}

- (NSArray<WQMContainerEntry *> *)entriesWithDuplicateIdentifier
{
    return [self.entries filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(WQMContainerEntry *entry, NSDictionary *bindings) {
            return entry.duplicateIdentifier;
        }]];
}

- (unsigned long long)knownBytesOfKind:(WQMContainerKind)kind
{
    unsigned long long total = 0;
    for (WQMContainerEntry *entry in self.entries) {
        if (entry.kind != kind || !entry.sizeKnown) continue;
        total += entry.sizeBytes;
    }
    return total;
}

- (NSUInteger)countOfKind:(WQMContainerKind)kind ownership:(WQMContainerOwnership)ownership
{
    return [self entriesOfKind:kind ownership:ownership].count;
}

- (WQMContainerEntry *)entryForPath:(NSString *)path
{
    NSString *canonical = WQMContainerCanonicalPath(path);
    if (!canonical) return nil;
    for (WQMContainerEntry *entry in self.entries) {
        if ([entry.canonicalPath isEqualToString:canonical]) return entry;
    }
    return nil;
}

@end

#pragma mark - Accumulator

/// One physical container while the builder is still merging observations.
@interface WQMContainerAccumulator : NSObject
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *paths;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *identifiers;
@property (nonatomic) unsigned long long sizeBytes;
@property (nonatomic) BOOL sizeKnown;
@property (nonatomic) BOOL readable;
@property (nonatomic) unsigned long long device;
@property (nonatomic) unsigned long long inode;
@property (nonatomic) NSUInteger observationCount;
/// YES once at least one observation was actually opened (size or listing).
@property (nonatomic) BOOL probed;
@end

@implementation WQMContainerAccumulator
- (instancetype)init
{
    if ((self = [super init])) {
        _paths = [NSMutableOrderedSet orderedSet];
        _identifiers = [NSMutableOrderedSet orderedSet];
    }
    return self;
}
@end

#pragma mark - Builder

@implementation WQMContainerOverviewBuilder

- (instancetype)init
{
    if ((self = [super init])) {
        _applicationContainers = @{};
        _extensionContainers = @{};
        _sharedGroupContainers = @[];
        _extensionObservations = @[];
        _ownGroupIdentifiers = @[];
        _membershipRecords = @{};
    }
    return self;
}

- (WQMContainerOverview *)build
{
    WQMContainerOverview *overview = [WQMContainerOverview new];
    NSMutableArray<WQMContainerEntry *> *entries = [NSMutableArray array];
    __block NSUInteger invalid = 0;

    NSMutableDictionary<NSString *, NSString *> *appsByCanonicalPath = [NSMutableDictionary dictionary];
    [self.applicationContainers enumerateKeysAndObjectsUsingBlock:
        ^(NSString *bundleID, NSString *path, BOOL *stop) {
            if (!WQMBundleIDLooksValid(bundleID)) { invalid++; return; }
            NSString *canonical = WQMContainerCanonicalPath(path);
            if (!canonical) { invalid++; return; }
            appsByCanonicalPath[canonical] = bundleID;
        }];

    NSMutableDictionary<NSString *, NSMutableArray<WQMContainerObservation *> *> *byPath =
        [NSMutableDictionary dictionary];
    for (WQMContainerObservation *observation in self.sharedGroupContainers) {
        NSString *canonical = WQMContainerCanonicalPath(observation.path);
        if (!canonical) { invalid++; continue; }
        NSMutableArray *list = byPath[canonical];
        if (!list) { list = [NSMutableArray array]; byPath[canonical] = list; }
        [list addObject:observation];
    }

    // 1. Collapse repeated observations of the same path, then merge paths that
    //    resolve to the same container identity (firmlinks, /var aliases).
    NSMutableArray<WQMContainerAccumulator *> *accumulators = [NSMutableArray array];
    NSMutableDictionary<NSString *, WQMContainerAccumulator *> *byIdentity = [NSMutableDictionary dictionary];
    for (NSString *canonical in [byPath.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        WQMContainerAccumulator *accumulator = [WQMContainerAccumulator new];
        for (WQMContainerObservation *observation in byPath[canonical]) {
            [accumulator.paths addObject:canonical];
            if (observation.identifier.length) [accumulator.identifiers addObject:observation.identifier];
            accumulator.observationCount += 1;
            if (observation.sizeKnown && (!accumulator.sizeKnown || observation.sizeBytes > accumulator.sizeBytes)) {
                accumulator.sizeBytes = observation.sizeBytes;
            }
            accumulator.sizeKnown = accumulator.sizeKnown || observation.sizeKnown;
            accumulator.readable = accumulator.readable || observation.readable;
            accumulator.probed = accumulator.probed || observation.sizeKnown || observation.readable;
            if (!accumulator.device && observation.device) accumulator.device = observation.device;
            if (!accumulator.inode && observation.inode) accumulator.inode = observation.inode;
        }
        NSString *identity = (accumulator.device && accumulator.inode)
            ? [NSString stringWithFormat:@"%llu:%llu", accumulator.device, accumulator.inode] : nil;
        WQMContainerAccumulator *existing = identity ? byIdentity[identity] : nil;
        if (!existing) {
            [accumulators addObject:accumulator];
            if (identity) byIdentity[identity] = accumulator;
            continue;
        }
        for (NSString *path in accumulator.paths) [existing.paths addObject:path];
        for (NSString *identifier in accumulator.identifiers) [existing.identifiers addObject:identifier];
        existing.observationCount += accumulator.observationCount;
        if (accumulator.sizeKnown && (!existing.sizeKnown || accumulator.sizeBytes > existing.sizeBytes)) {
            existing.sizeBytes = accumulator.sizeBytes;
        }
        existing.sizeKnown = existing.sizeKnown || accumulator.sizeKnown;
        existing.readable = existing.readable || accumulator.readable;
        existing.probed = existing.probed || accumulator.probed;
    }

    // Identifiers seen at more than one physical container. One id, two
    // containers is a real inconsistency and must not be summed as one.
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *pathsByIdentifier =
        [NSMutableDictionary dictionary];
    for (WQMContainerAccumulator *accumulator in accumulators) {
        NSString *identityKey = accumulator.paths.firstObject;
        for (NSString *identifier in accumulator.identifiers) {
            NSMutableSet *paths = pathsByIdentifier[identifier];
            if (!paths) { paths = [NSMutableSet set]; pathsByIdentifier[identifier] = paths; }
            [paths addObject:identityKey];
        }
    }

    // 2. Turn accumulators into entries with an ownership verdict.
    for (WQMContainerAccumulator *accumulator in accumulators) {
        WQMContainerEntry *entry = [WQMContainerEntry new];
        entry.kind = WQMContainerKindSharedGroup;
        entry.canonicalPath = accumulator.paths.firstObject ?: @"";
        entry.path = accumulator.paths.firstObject ?: @"";
        entry.pathCount = accumulator.paths.count;
        entry.observationCount = accumulator.observationCount;
        entry.sizeBytes = accumulator.sizeBytes;
        entry.sizeKnown = accumulator.sizeKnown;
        entry.readable = accumulator.readable;
        // A container nobody measured is "not measured", not "unreadable": the
        // two read very differently when a device has hundreds of groups.
        entry.probed = accumulator.probed;
        entry.identityConflict = accumulator.identifiers.count > 1;
        entry.identifier = accumulator.identifiers.firstObject;

        if (entry.identityConflict) {
            entry.ownership = WQMContainerOwnershipUnknown;
            entry.unknownReason = WQMContainerUnknownReasonIdentityConflict;
            entry.evidence = WQMContainerEvidenceNone;
        } else if (entry.identifier.length) {
            NSString *identifier = entry.identifier;
            NSUInteger containers = [pathsByIdentifier[identifier] count];
            entry.duplicateContainerCount = MAX(containers, (NSUInteger)1);
            entry.duplicateIdentifier = containers > 1;
            NSArray<NSString *> *members = self.membershipRecords[identifier];
            members = [members filteredArrayUsingPredicate:
                [NSPredicate predicateWithBlock:^BOOL(NSString *member, NSDictionary *bindings) {
                    return WQMBundleIDLooksValid(member);
                }]];
            if (members.count) {
                entry.owners = members;
                entry.evidence = WQMContainerEvidenceMembershipRecord;
                entry.ownership = members.count == 1 ? WQMContainerOwnershipVerified
                                                     : WQMContainerOwnershipShared;
            } else if ([self.ownGroupIdentifiers containsObject:identifier] &&
                       WQMBundleIDLooksValid(self.ownBundleIdentifier)) {
                entry.owners = @[self.ownBundleIdentifier];
                entry.evidence = WQMContainerEvidenceOwnEntitlement;
                entry.ownership = WQMContainerOwnershipVerified;
                entry.ownBuild = YES;
            } else {
                NSString *remainder = [identifier hasPrefix:@"group."]
                    ? [identifier substringFromIndex:@"group.".length] : nil;
                if (remainder.length && self.applicationContainers[remainder]) {
                    // The name agrees, but a name is not the system's statement
                    // of membership. Record the hint, attribute nothing.
                    entry.owners = @[remainder];
                    entry.evidence = WQMContainerEvidenceNameConvention;
                    entry.ownership = WQMContainerOwnershipSuspected;
                    entry.unknownReason = WQMContainerUnknownReasonNoMembershipSource;
                } else {
                    entry.evidence = WQMContainerEvidenceNone;
                    entry.ownership = WQMContainerOwnershipUnknown;
                    entry.unknownReason = WQMContainerUnknownReasonNoMembershipSource;
                }
            }
        } else {
            entry.evidence = WQMContainerEvidenceNone;
            entry.ownership = WQMContainerOwnershipUnknown;
            entry.unknownReason = WQMContainerUnknownReasonIdentifierUnavailable;
        }
        [entries addObject:entry];
    }

    // 3. Extensions. Host resolution uses the longest installed host id so a
    //    nested app id cannot be mistaken for its parent.
    NSArray<NSString *> *appIDs = [self.applicationContainers.allKeys
        sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            if (a.length != b.length) return a.length > b.length ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b];
        }];
    for (NSString *extensionID in [self.extensionContainers.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *path = self.extensionContainers[extensionID];
        NSString *canonical = WQMContainerCanonicalPath(path);
        if (!WQMBundleIDLooksValid(extensionID) || !canonical) { invalid++; continue; }
        WQMContainerEntry *entry = [WQMContainerEntry new];
        entry.kind = WQMContainerKindExtension;
        entry.identifier = extensionID;
        entry.path = canonical;
        entry.canonicalPath = canonical;
        entry.observationCount = 1;
        for (WQMContainerObservation *observation in self.extensionObservations) {
            if (![WQMContainerCanonicalPath(observation.path) isEqualToString:canonical]) continue;
            entry.probed = YES;
            entry.readable = observation.readable;
            entry.sizeBytes = observation.sizeBytes;
            entry.sizeKnown = observation.sizeKnown;
            break;
        }
        NSString *host = nil;
        for (NSString *appID in appIDs) {
            if (WQMBundleIDIsNestedIn(extensionID, appID)) { host = appID; break; }
        }
        if (host) {
            entry.owners = @[host];
            entry.evidence = WQMContainerEvidenceBundleHierarchy;
            entry.ownership = WQMContainerOwnershipVerified;
        } else {
            entry.evidence = WQMContainerEvidenceNone;
            entry.ownership = WQMContainerOwnershipUnknown;
            entry.unknownReason = WQMContainerUnknownReasonHostAppMissing;
        }
        if (WQMBundleIDLooksValid(self.ownBundleIdentifier) &&
            ([extensionID isEqualToString:self.ownBundleIdentifier] ||
             WQMBundleIDIsNestedIn(extensionID, self.ownBundleIdentifier))) {
            entry.ownBuild = YES;
        }
        [entries addObject:entry];
    }

    [entries sortUsingComparator:^NSComparisonResult(WQMContainerEntry *a, WQMContainerEntry *b) {
        if (a.kind != b.kind) return a.kind < b.kind ? NSOrderedAscending : NSOrderedDescending;
        if (a.sizeKnown != b.sizeKnown) return a.sizeKnown ? NSOrderedAscending : NSOrderedDescending;
        if (a.sizeKnown && a.sizeBytes != b.sizeBytes) {
            return a.sizeBytes > b.sizeBytes ? NSOrderedAscending : NSOrderedDescending;
        }
        NSComparisonResult byIdentifier = [a.identifier ?: @"" compare:b.identifier ?: @""];
        if (byIdentifier != NSOrderedSame) return byIdentifier;
        return [a.canonicalPath compare:b.canonicalPath];
    }];

    overview.entries = entries;
    overview.invalidObservationCount = invalid;
    NSUInteger unreadable = 0, unknownSize = 0;
    for (WQMContainerEntry *entry in entries) {
        if (!entry.probed) continue;
        if (!entry.readable) unreadable++;
        if (!entry.sizeKnown) unknownSize++;
    }
    overview.unreadableCount = unreadable;
    overview.unknownSizeCount = unknownSize;
    return overview;
}

@end
