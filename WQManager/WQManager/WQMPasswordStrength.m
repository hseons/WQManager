#import "WQMPasswordStrength.h"

@implementation WQMPasswordStrength

+ (NSUInteger)minimumLength { return 8; }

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

@end
