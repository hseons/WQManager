#import "WQMPasswordStrength.h"
#import "WQMLanguageManager.h"
#include <math.h>

@implementation WQMPasswordStrength

+ (NSUInteger)minimumLength { return 8; }

+ (double)attackerIterationsPerSecond { return 10 * 1e10; }

+ (NSUInteger)lengthOfPassword:(NSString *)password
{
    __block NSUInteger count = 0;
    [password enumerateSubstringsInRange:NSMakeRange(0, password.length)
                                 options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired
                              usingBlock:^(__unused NSString *s, __unused NSRange r, __unused NSRange e, __unused BOOL *stop) {
        count++;
    }];
    return count;
}

+ (BOOL)isAcceptable:(NSString *)password
{
    return [self lengthOfPassword:password] >= self.minimumLength;
}

+ (double)log10GuessesForPassword:(NSString *)password
{
    BOOL digit = NO, lower = NO, upper = NO, other = NO;
    for (NSUInteger i = 0; i < password.length; i++) {
        unichar c = [password characterAtIndex:i];
        if (c >= '0' && c <= '9') digit = YES;
        else if (c >= 'a' && c <= 'z') lower = YES;
        else if (c >= 'A' && c <= 'Z') upper = YES;
        else other = YES;
    }
    double kinds = (digit ? 10 : 0) + (lower ? 26 : 0) + (upper ? 26 : 0) + (other ? 33 : 0);
    NSUInteger length = [self lengthOfPassword:password];
    if (kinds <= 0 || length == 0) return 0;
    return (double)length * log10(kinds);
}

+ (double)log10SecondsToCrackPassword:(NSString *)password iterations:(uint32_t)iterations
{
    double perSecond = self.attackerIterationsPerSecond / (double)MAX(iterations, 1u);
    return [self log10GuessesForPassword:password] - log10(2.0) - log10(perSecond);
}

+ (WQMPasswordCrackTier)tierForPassword:(NSString *)password iterations:(uint32_t)iterations
{
    if (!password.length) return WQMPasswordCrackTierInstant;
    double seconds = [self log10SecondsToCrackPassword:password iterations:iterations];
    const double minute = 60, hour = 3600, day = 86400, year = 365 * 86400.0;
    const double limits[] = {minute, hour, day, 30 * day, year, 100 * year, 10000 * year};
    for (NSInteger tier = 0; tier < 7; tier++) {
        if (seconds < log10(limits[tier])) return (WQMPasswordCrackTier)tier;
    }
    return WQMPasswordCrackTierMillennia;
}

+ (NSString *)nameForTier:(WQMPasswordCrackTier)tier
{
    switch (tier) {
        case WQMPasswordCrackTierInstant: return WQML(@"PASSWORD_TIER_INSTANT", @"瞬间");
        case WQMPasswordCrackTierMinutes: return WQML(@"PASSWORD_TIER_MINUTES", @"几分钟");
        case WQMPasswordCrackTierHours: return WQML(@"PASSWORD_TIER_HOURS", @"几小时");
        case WQMPasswordCrackTierDays: return WQML(@"PASSWORD_TIER_DAYS", @"几天");
        case WQMPasswordCrackTierMonths: return WQML(@"PASSWORD_TIER_MONTHS", @"几个月");
        case WQMPasswordCrackTierYears: return WQML(@"PASSWORD_TIER_YEARS", @"几年");
        case WQMPasswordCrackTierCenturies: return WQML(@"PASSWORD_TIER_CENTURIES", @"几百年");
        case WQMPasswordCrackTierMillennia: return WQML(@"PASSWORD_TIER_MILLENNIA", @"上万年以上");
    }
    return @"";
}

@end
