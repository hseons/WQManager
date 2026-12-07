#import "WQMSegmentBarView.h"
#import "WQMTheme.h"

@implementation WQMSegmentBarView {
    NSArray<NSNumber *> *_fractions;
    NSMutableArray<UIView *> *_segments;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.tertiarySystemFillColor;
        self.layer.cornerRadius = 3;
        self.clipsToBounds = YES;
        self.isAccessibilityElement = NO;
        _segments = [NSMutableArray new];
    }
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 6);
}

- (void)setFractions:(NSArray<NSNumber *> *)fractions colors:(NSArray<UIColor *> *)colors
{
    while (_segments.count < fractions.count) {
        UIView *segment = [UIView new];
        [self addSubview:segment];
        [_segments addObject:segment];
    }
    for (NSUInteger index = 0; index < _segments.count; index++) {
        _segments[index].hidden = index >= fractions.count;
        if (index < colors.count) _segments[index].backgroundColor = colors[index];
    }
    _fractions = fractions;
    if (WQMTheme.shouldReduceMotion || !self.window) {
        [self setNeedsLayout];
        return;
    }
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:1 initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ [self layoutSegments]; } completion:nil];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    [self layoutSegments];
}

- (void)layoutSegments
{
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height, x = 0;
    for (NSUInteger index = 0; index < _fractions.count && index < _segments.count; index++) {
        CGFloat w = round(width * MAX(0, MIN(1, _fractions[index].doubleValue)));
        // A 2 pt gap between segments, as long as the segment is wide enough to keep one.
        _segments[index].frame = CGRectMake(x, 0, MAX(0, w - (w > 4 ? 2 : 0)), height);
        x += w;
    }
}

@end
