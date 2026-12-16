#import "WQMSandboxTokenStore.h"
#import "Hotd0gShim.h"
#import "WQAccess.h"

NSNotificationName const WQMSandboxTokensDidChangeNotification = @"WQMSandboxTokensDidChangeNotification";
static NSString *const WQMSandboxTokensDefaultsKey = @"WQMSandboxTokens.v1";

static NSString *WQMNormalizedTokenPath(NSString *path)
{
    if (![path isKindOfClass:NSString.class]) return @"";
    NSString *p = [path stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![p hasPrefix:@"/"]) return @"";
    p = p.stringByStandardizingPath;
    if ([p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    while (p.length > 1 && [p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
    return p;
}

static NSString *WQMPathFromToken(NSString *token)
{
    NSArray<NSString *> *parts = [token componentsSeparatedByString:@";"];
    return WQMNormalizedTokenPath(parts.lastObject ?: @"");
}

@interface WQMSandboxTokenStore ()
@property (nonatomic, strong) NSMutableArray<NSString *> *mutableTokens;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *mutableActivePaths;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *activeHandles;
@property (nonatomic, strong) NSLock *lock;
@end

@implementation WQMSandboxTokenStore

+ (WQMSandboxTokenStore *)sharedStore
{
    static WQMSandboxTokenStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [WQMSandboxTokenStore new]; });
    return store;
}

+ (NSArray<NSString *> *)activationRoots
{
    return @[
        @"/private/var/mobile/Containers/Data/Application",
        @"/private/var/mobile/Media",
        @"/private/var/mobile/Library",
    ];
}

- (instancetype)init
{
    if ((self = [super init])) {
        _lock = [NSLock new];
        NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:WQMSandboxTokensDefaultsKey] ?: @[];
        _mutableTokens = [saved mutableCopy];
        _mutableActivePaths = [NSMutableOrderedSet orderedSet];
        _activeHandles = [NSMutableArray array];
    }
    return self;
}

- (NSArray<NSString *> *)tokens
{
    [self.lock lock];
    NSArray *copy = self.mutableTokens.copy;
    [self.lock unlock];
    return copy ?: @[];
}

- (NSArray<NSString *> *)activePaths
{
    [self.lock lock];
    NSArray *copy = self.mutableActivePaths.array;
    [self.lock unlock];
    return copy ?: @[];
}

- (void)releaseActiveHandles
{
    for (NSNumber *handle in self.activeHandles) hd_release_token(handle.longLongValue);
    [self.activeHandles removeAllObjects];
    [self.mutableActivePaths removeAllObjects];
}

- (void)persistTokens
{
    NSArray *copy = self.mutableTokens.copy;
    [NSUserDefaults.standardUserDefaults setObject:copy forKey:WQMSandboxTokensDefaultsKey];
}

- (void)notifyChange
{
    [NSNotificationCenter.defaultCenter postNotificationName:WQMSandboxTokensDidChangeNotification
                                                    object:self];
}

- (NSArray<NSString *> *)consumeSavedTokens
{
    NSArray<NSString *> *saved = self.tokens;
    [self.lock lock];
    [self releaseActiveHandles];
    [self.lock unlock];

    NSMutableArray<NSString *> *validTokens = [NSMutableArray array];
    for (NSString *raw in saved) {
        NSString *token = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!token.length) continue;
        int64_t handle = hd_consume_token(token);
        NSString *path = WQMPathFromToken(token);
        if (handle >= 0 && path.length) {
            [validTokens addObject:token];
            [self.lock lock];
            [self.activeHandles addObject:@(handle)];
            [self.mutableActivePaths addObject:path];
            [self.lock unlock];
        }
    }

    [self.lock lock];
    self.mutableTokens = [validTokens mutableCopy];
    [self persistTokens];
    NSArray *paths = self.mutableActivePaths.array;
    [self.lock unlock];
    [self notifyChange];
    return paths;
}

- (NSDictionary<NSString *, id> *)importTokens:(NSString *)rawText
{
    NSArray<NSString *> *lines = [rawText componentsSeparatedByCharactersInSet:
                                  NSCharacterSet.newlineCharacterSet];
    NSUInteger consumed = 0;
    NSUInteger rejected = 0;
    NSMutableArray<NSString *> *addedPaths = [NSMutableArray array];

    [self.lock lock];
    NSMutableSet *knownTokens = [NSMutableSet setWithArray:self.mutableTokens];
    [self.lock unlock];

    for (NSString *line in lines) {
        NSString *token = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!token.length) continue;
        int64_t handle = hd_consume_token(token);
        NSString *path = WQMPathFromToken(token);
        if (handle < 0 || !path.length) {
            rejected++;
            continue;
        }
        consumed++;
        [addedPaths addObject:path];
        [self.lock lock];
        [self.activeHandles addObject:@(handle)];
        [self.mutableActivePaths addObject:path];
        if (![knownTokens containsObject:token]) {
            [self.mutableTokens addObject:token];
            [knownTokens addObject:token];
        }
        [self persistTokens];
        [self.lock unlock];
    }

    if (consumed) [self notifyChange];
    return @{
        @"consumed": @(consumed),
        @"rejected": @(rejected),
        @"paths": addedPaths,
        @"activePaths": self.activePaths,
    };
}

- (NSDictionary<NSString *, id> *)issueActivationTokens
{
    NSMutableArray<NSString *> *issued = [NSMutableArray array];
    NSMutableArray<NSString *> *failed = [NSMutableArray array];

    for (NSString *root in WQMSandboxTokenStore.activationRoots) {
        if (!wq_grant(root)) {
            [failed addObject:[NSString stringWithFormat:@"%@: grant failed", root]];
            continue;
        }
        NSString *token = hd_issue_token(root, @"com.apple.app-sandbox.read-write");
        if (token.length) {
            [issued addObject:token];
        } else {
            [failed addObject:[NSString stringWithFormat:@"%@: issue failed", root]];
        }
    }

    return @{
        @"tokens": issued.copy,
        @"text": [issued componentsJoinedByString:@"\n"],
        @"failed": failed.copy,
    };
}

- (void)clear
{
    [self.lock lock];
    [self releaseActiveHandles];
    [self.mutableTokens removeAllObjects];
    [self persistTokens];
    [self.lock unlock];
    [self notifyChange];
}

- (BOOL)hasCoverageForPath:(NSString *)path
{
    NSString *target = WQMNormalizedTokenPath(path);
    if (!target.length) return NO;
    [self.lock lock];
    NSArray<NSString *> *roots = self.mutableActivePaths.array;
    [self.lock unlock];
    for (NSString *root in roots) {
        if ([target isEqualToString:root] || [target hasPrefix:[root stringByAppendingString:@"/"]]) return YES;
    }
    return NO;
}

@end
