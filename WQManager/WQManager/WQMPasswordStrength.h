#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// How long a password would hold against someone guessing offline, shown while a recovery or
/// export password is typed (docs/BACKUP_ENCRYPTION_PLAN.md §8.4, decision 26).
///
/// A rough estimate on purpose: guesses = (kinds of characters used) ^ length, where digits
/// count 10, lowercase letters 26, uppercase letters 26 and anything else 33. Patterns
/// (names, dates, phone numbers, common words) are not recognised, so a patterned password
/// is estimated too long; the screen says so in a fixed sentence.
typedef NS_ENUM(NSInteger, WQMPasswordCrackTier) {
    WQMPasswordCrackTierInstant = 0,  // under a minute
    WQMPasswordCrackTierMinutes,
    WQMPasswordCrackTierHours,
    WQMPasswordCrackTierDays,
    WQMPasswordCrackTierMonths,
    WQMPasswordCrackTierYears,
    WQMPasswordCrackTierCenturies,
    WQMPasswordCrackTierMillennia,    // ten thousand years or more
};

@interface WQMPasswordStrength : NSObject

/// The only rule: at least this many characters (decision 26).
@property (class, nonatomic, readonly) NSUInteger minimumLength;
/// Guesses per second of the assumed attacker at one PBKDF2 iteration (10 high-end graphics
/// cards at about 10^10 iterations a second each): an order of magnitude from public
/// benchmarks, not measured. Kept here, in one place, to follow hardware.
@property (class, nonatomic, readonly) double attackerIterationsPerSecond;

/// Characters as a person counts them (a composed character is one).
+ (NSUInteger)lengthOfPassword:(NSString *)password;
+ (BOOL)isAcceptable:(NSString *)password;
/// log10 of the number of guesses to try every password of this kind and length.
+ (double)log10GuessesForPassword:(NSString *)password;
/// Expected seconds (half the guesses) at `iterations` PBKDF2 iterations per guess.
+ (double)log10SecondsToCrackPassword:(NSString *)password iterations:(uint32_t)iterations;
+ (WQMPasswordCrackTier)tierForPassword:(NSString *)password iterations:(uint32_t)iterations;
/// 瞬间, 几分钟, … 上万年以上.
+ (NSString *)nameForTier:(WQMPasswordCrackTier)tier;

@end

NS_ASSUME_NONNULL_END
