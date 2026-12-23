#import "WQMLanguageManager.h"
#import "WQMProjectLinks.h"

NSNotificationName const WQMLanguageDidChangeNotification = @"WQMLanguageDidChangeNotification";
static NSString *const kWQMLanguagePreference = @"WQManagerLanguage";

@interface WQMLanguageManager () {
    NSBundle *_localizationBundle;
    // Whole numbers and two decimals, for the language in use. Built once per
    // language and only read afterwards.
    NSArray<NSNumberFormatter *> *_byteFormatters;
    // Date formatters by style or format, for the language in use.
    NSMutableDictionary<NSString *, NSDateFormatter *> *_dateFormatters;
}
@end

@implementation WQMLanguageManager

+ (instancetype)sharedManager
{
    static WQMLanguageManager *manager;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ manager = [self new]; });
    return manager;
}

+ (NSString *)simplifiedChinese { return @"zh-Hans"; }
+ (NSString *)english { return @"en"; }

- (instancetype)init
{
    self = [super init];
    if (self) {
        NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:kWQMLanguagePreference];
        _languageCode = [saved isEqualToString:self.class.english]
            ? self.class.english : self.class.simplifiedChinese;
        _locale = [NSLocale localeWithLocaleIdentifier:_languageCode];
        NSString *path = [NSBundle.mainBundle pathForResource:_languageCode ofType:@"lproj"];
        _localizationBundle = path ? [NSBundle bundleWithPath:path] : nil;
    }
    return self;
}

- (void)setLanguageCode:(NSString *)languageCode
{
    NSString *normalized = [languageCode isEqualToString:self.class.english]
        ? self.class.english : self.class.simplifiedChinese;
    if ([_languageCode isEqualToString:normalized]) return;
    _languageCode = [normalized copy];
    _locale = [NSLocale localeWithLocaleIdentifier:_languageCode];
    NSString *path = [NSBundle.mainBundle pathForResource:_languageCode ofType:@"lproj"];
    _localizationBundle = path ? [NSBundle bundleWithPath:path] : nil;
    @synchronized (self) { _byteFormatters = nil; _dateFormatters = nil; }
    [NSUserDefaults.standardUserDefaults setObject:_languageCode forKey:kWQMLanguagePreference];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:WQMLanguageDidChangeNotification object:nil];
    });
}

/// Text that names the app says {APP}; WQManager and HD Manager share the strings.
static NSString *WQMWithAppName(NSString *text)
{
    if ([text rangeOfString:@"{APP}"].location == NSNotFound) return text;
    return [text stringByReplacingOccurrencesOfString:@"{APP}" withString:WQM_APP_NAME];
}

- (NSString *)localizedStringForKey:(NSString *)key fallback:(NSString *)fallback
{
    if (!_localizationBundle) return WQMWithAppName(fallback);
    NSString *value = [_localizationBundle localizedStringForKey:key value:fallback table:nil];
    return WQMWithAppName(value.length ? value : fallback);
}

/// A size is formatted for every row and on every frame of a counting figure:
/// the formatter is kept, not built each time.
- (NSNumberFormatter *)byteFormatterWithDecimals:(BOOL)decimals
{
    @synchronized (self) {
        if (!_byteFormatters) {
            NSMutableArray<NSNumberFormatter *> *formatters = [NSMutableArray new];
            for (NSUInteger digits = 0; digits <= 2; digits += 2) {
                NSNumberFormatter *formatter = [NSNumberFormatter new];
                formatter.locale = _locale;
                formatter.numberStyle = NSNumberFormatterDecimalStyle;
                formatter.minimumFractionDigits = digits;
                formatter.maximumFractionDigits = digits;
                [formatters addObject:formatter];
            }
            _byteFormatters = [formatters copy];
        }
        return _byteFormatters[decimals ? 1 : 0];
    }
}

/// Builds the formatter for `key` once per language; formatters are only read afterwards.
- (NSString *)formattedDate:(NSDate *)date key:(NSString *)key setup:(void (^)(NSDateFormatter *formatter))setup
{
    NSDateFormatter *formatter;
    @synchronized (self) {
        if (!_dateFormatters) _dateFormatters = [NSMutableDictionary new];
        formatter = _dateFormatters[key];
        if (!formatter) {
            formatter = [NSDateFormatter new];
            formatter.locale = _locale;
            setup(formatter);
            _dateFormatters[key] = formatter;
        }
    }
    return [formatter stringFromDate:date] ?: @"";
}

- (NSString *)formattedDate:(NSDate *)date dateStyle:(NSDateFormatterStyle)dateStyle timeStyle:(NSDateFormatterStyle)timeStyle
{
    NSString *key = [NSString stringWithFormat:@"style:%ld:%ld", (long)dateStyle, (long)timeStyle];
    return [self formattedDate:date key:key setup:^(NSDateFormatter *formatter) {
        formatter.dateStyle = dateStyle;
        formatter.timeStyle = timeStyle;
    }];
}

- (NSString *)formattedDate:(NSDate *)date template:(NSString *)dateTemplate format:(NSString *)dateFormat
{
    NSString *key = dateTemplate.length ? [@"template:" stringByAppendingString:dateTemplate]
                                         : [@"format:" stringByAppendingString:dateFormat ?: @""];
    return [self formattedDate:date key:key setup:^(NSDateFormatter *formatter) {
        if (dateTemplate.length) [formatter setLocalizedDateFormatFromTemplate:dateTemplate];
        else formatter.dateFormat = dateFormat;
    }];
}

- (NSString *)formattedByteCount:(unsigned long long)byteCount
{
    if (byteCount == 0) return @"0 KB";
    NSArray<NSString *> *units = @[@"B", @"KB", @"MB", @"GB", @"TB", @"PB"];
    double value = (double)byteCount;
    NSUInteger unitIndex = 0;
    while (value >= 1000.0 && unitIndex + 1 < units.count) {
        value /= 1000.0;
        unitIndex++;
    }
    NSNumberFormatter *formatter = [self byteFormatterWithDecimals:unitIndex != 0];
    return [NSString stringWithFormat:@"%@ %@",
            [formatter stringFromNumber:@(value)], units[unitIndex]];
}

@end

