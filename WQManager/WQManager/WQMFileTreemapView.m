#import "WQMFileTreemapView.h"
#import "WQMTheme.h"

@implementation WQMTreemapItem
@end

/// The gap between blocks, and their corner radius.
static const CGFloat WQMTreemapGap = 3;
static const CGFloat WQMTreemapRadius = 6;

/// One tappable block with its name and size in the lower leading corner.
@interface WQMTreemapBlock : UIControl
@property (nonatomic) NSUInteger index;
@property (nonatomic, strong, readonly) UILabel *titleLabel;
@property (nonatomic, strong, readonly) UILabel *detailLabel;
@end

@implementation WQMTreemapBlock

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = WQMTreemapRadius;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        _titleLabel = [UILabel new];
        _titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
        _titleLabel.textColor = UIColor.whiteColor;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _detailLabel = [UILabel new];
        _detailLabel.font = WQMMotionTabularFont([UIFont systemFontOfSize:10 weight:UIFontWeightMedium]);
        _detailLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
        [self addSubview:_titleLabel];
        [self addSubview:_detailLabel];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    // Words only where they fit; a sliver of a block stays a plain colour.
    BOOL fits = bounds.size.width > 60 && bounds.size.height > 34;
    self.titleLabel.hidden = !fits;
    self.detailLabel.hidden = !fits;
    if (!fits) return;
    CGFloat inset = 7, width = bounds.size.width - inset * 2;
    self.detailLabel.frame = CGRectMake(inset, bounds.size.height - 6 - 13, width, 13);
    self.titleLabel.frame = CGRectMake(inset, CGRectGetMinY(self.detailLabel.frame) - 14, width, 14);
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.alpha = highlighted ? 0.78 : 1;
    } completion:nil];
}

@end

@implementation WQMFileTreemapView {
    NSArray<WQMTreemapItem *> *_items;
    NSMutableArray<WQMTreemapBlock *> *_blocks;
    NSMutableArray<UIView *> *_skeleton;
    CAGradientLayer *_shimmer;
    BOOL _entrancePending;
    NSUInteger _highlighted;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _blocks = [NSMutableArray new];
        _skeleton = [NSMutableArray new];
        _highlighted = NSNotFound;
        self.layer.cornerRadius = 14;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        if (@available(iOS 17.0, *)) {
            [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                                      withHandler:^(WQMFileTreemapView *view, __unused UITraitCollection *previous) { [view updateHighlightColors]; }];
        }
    }
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 156);
}

#pragma mark Items

- (void)setItems:(NSArray<WQMTreemapItem *> *)items animated:(BOOL)animated
{
    _items = [items copy];
    _highlighted = NSNotFound;
    for (UIView *block in _blocks) [block removeFromSuperview];
    [_blocks removeAllObjects];
    for (NSUInteger index = 0; index < _items.count; index++) {
        WQMTreemapItem *item = _items[index];
        WQMTreemapBlock *block = [WQMTreemapBlock new];
        block.index = index;
        block.backgroundColor = item.color;
        block.titleLabel.text = item.title;
        block.detailLabel.text = item.detail;
        block.accessibilityLabel = item.title;
        block.accessibilityValue = item.detail;
        [block addTarget:self action:@selector(blockTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:block];
        [_blocks addObject:block];
    }
    _entrancePending = animated && _items.count && !WQMTheme.shouldReduceMotion;
    if (_entrancePending) {
        // Hidden until the first layout gives them frames to pop from.
        for (UIView *block in _blocks) block.alpha = 0;
    }
    [self setNeedsLayout];
}

- (void)blockTapped:(WQMTreemapBlock *)block
{
    [self highlightItemAtIndex:block.index];
    if (self.selectionHandler) self.selectionHandler(block.index);
}

- (void)highlightItemAtIndex:(NSUInteger)index
{
    _highlighted = index;
    [self updateHighlightColors];
    if (index >= _blocks.count) return;
    WQMTreemapBlock *block = _blocks[index];
    [self bringSubviewToFront:block];
    if (WQMTheme.shouldReduceMotion) return;
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        block.transform = CGAffineTransformMakeScale(1.04, 1.04);
    } completion:^(__unused BOOL finished) {
        [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0 options:0 animations:^{
            block.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
}

- (void)updateHighlightColors
{
    UIColor *outline = [UIColor.labelColor resolvedColorWithTraitCollection:self.traitCollection];
    for (WQMTreemapBlock *block in _blocks) {
        BOOL on = block.index == _highlighted;
        block.layer.borderWidth = on ? 3 : 0;
        block.layer.borderColor = outline.CGColor;
        block.accessibilityTraits = on ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
    }
}

#pragma mark Layout

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    _shimmer.frame = bounds;
    [self layoutSkeleton];
    if (!_blocks.count || bounds.size.width <= 0 || bounds.size.height <= 0) return;
    NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:_items.count];
    for (WQMTreemapItem *item in _items) [values addObject:@(MAX(item.value, 1))];
    NSArray<NSValue *> *rects = [self.class squarify:values inRect:bounds];
    for (NSUInteger index = 0; index < _blocks.count && index < rects.count; index++) {
        CGRect rect = CGRectInset(rects[index].CGRectValue, WQMTreemapGap / 2, WQMTreemapGap / 2);
        WQMTreemapBlock *block = _blocks[index];
        // Frames are set under an identity transform, so a pop in progress does not skew them.
        CGAffineTransform transform = block.transform;
        block.transform = CGAffineTransformIdentity;
        block.frame = rect;
        block.transform = transform;
    }
    if (_entrancePending && self.window) {
        _entrancePending = NO;
        [self playEntrance];
    }
}

- (void)didMoveToWindow
{
    [super didMoveToWindow];
    if (self.window && _entrancePending) [self setNeedsLayout];
    if (self.window && _loading) [self startShimmer];
}

/// Largest first, each block from 60% with a spring, 0.07 s apart.
- (void)playEntrance
{
    [_blocks enumerateObjectsUsingBlock:^(WQMTreemapBlock *block, NSUInteger index, __unused BOOL *stop) {
        block.alpha = 0;
        block.transform = CGAffineTransformMakeScale(0.6, 0.6);
        [UIView animateWithDuration:0.55 delay:0.15 + index * 0.07 usingSpringWithDamping:0.62 initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction animations:^{
            block.alpha = 1;
            block.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
}

/// Squarified treemap (Bruls, Huizing, van Wijk): rows of blocks laid along
/// the shorter side, a new row started when adding would worsen the aspect.
+ (NSArray<NSValue *> *)squarify:(NSArray<NSNumber *> *)values inRect:(CGRect)rect
{
    double total = 0;
    for (NSNumber *value in values) total += value.doubleValue;
    NSMutableArray<NSValue *> *out = [NSMutableArray arrayWithCapacity:values.count];
    if (total <= 0) return out;
    double scale = rect.size.width * rect.size.height / total;
    NSMutableArray<NSNumber *> *areas = [NSMutableArray arrayWithCapacity:values.count];
    for (NSNumber *value in values) [areas addObject:@(value.doubleValue * scale)];

    double x = rect.origin.x, y = rect.origin.y, w = rect.size.width, h = rect.size.height;
    NSUInteger start = 0;
    while (start < areas.count) {
        double side = MIN(w, h);
        NSUInteger end = start + 1;
        double worst = [self worstOf:areas from:start to:end side:side];
        while (end < areas.count) {
            double next = [self worstOf:areas from:start to:end + 1 side:side];
            if (next > worst) break;
            worst = next;
            end++;
        }
        double sum = 0;
        for (NSUInteger i = start; i < end; i++) sum += areas[i].doubleValue;
        BOOL last = end >= areas.count;
        if (w >= h) {
            double column = last ? w : sum / h;
            double cy = y;
            for (NSUInteger i = start; i < end; i++) {
                double height = sum > 0 ? areas[i].doubleValue / sum * h : 0;
                [out addObject:[NSValue valueWithCGRect:CGRectMake(x, cy, column, height)]];
                cy += height;
            }
            x += column;
            w -= column;
        } else {
            double row = last ? h : sum / w;
            double cx = x;
            for (NSUInteger i = start; i < end; i++) {
                double width = sum > 0 ? areas[i].doubleValue / sum * w : 0;
                [out addObject:[NSValue valueWithCGRect:CGRectMake(cx, y, width, row)]];
                cx += width;
            }
            y += row;
            h -= row;
        }
        start = end;
    }
    return out;
}

+ (double)worstOf:(NSArray<NSNumber *> *)areas from:(NSUInteger)start to:(NSUInteger)end side:(double)side
{
    double sum = 0, largest = 0, smallest = DBL_MAX;
    for (NSUInteger i = start; i < end; i++) {
        double area = areas[i].doubleValue;
        sum += area;
        largest = MAX(largest, area);
        smallest = MIN(smallest, area);
    }
    if (sum <= 0 || smallest <= 0 || side <= 0) return DBL_MAX;
    return MAX(side * side * largest / (sum * sum), sum * sum / (side * side * smallest));
}

#pragma mark Skeleton

- (void)setLoading:(BOOL)loading
{
    if (_loading == loading) return;
    _loading = loading;
    if (loading) {
        for (UIView *block in _blocks) block.hidden = YES;
        // A fixed pattern of grey blocks: one large, two medium, three small.
        if (!_skeleton.count) {
            for (NSUInteger index = 0; index < 6; index++) {
                UIView *block = [UIView new];
                block.backgroundColor = [UIColor.secondarySystemFillColor colorWithAlphaComponent:1];
                block.layer.cornerRadius = WQMTreemapRadius;
                block.layer.cornerCurve = kCACornerCurveContinuous;
                block.userInteractionEnabled = NO;
                [self insertSubview:block atIndex:0];
                [_skeleton addObject:block];
            }
        }
        for (UIView *block in _skeleton) block.hidden = NO;
        [self startShimmer];
    } else {
        for (UIView *block in _blocks) block.hidden = NO;
        for (UIView *block in _skeleton) block.hidden = YES;
        [_shimmer removeAllAnimations];
        [_shimmer removeFromSuperlayer];
    }
    [self setNeedsLayout];
}

- (void)layoutSkeleton
{
    if (!_skeleton.count) return;
    NSArray<NSValue *> *rects = [self.class squarify:@[@40, @22, @16, @10, @7, @5] inRect:self.bounds];
    for (NSUInteger index = 0; index < _skeleton.count && index < rects.count; index++) {
        _skeleton[index].frame = CGRectInset(rects[index].CGRectValue, WQMTreemapGap / 2, WQMTreemapGap / 2);
    }
}

- (void)startShimmer
{
    if (!self.window || WQMTheme.shouldReduceMotion) return;
    if (!_shimmer) {
        _shimmer = [CAGradientLayer layer];
        _shimmer.startPoint = CGPointMake(0, 0.5);
        _shimmer.endPoint = CGPointMake(1, 0.5);
        _shimmer.locations = @[@0.35, @0.5, @0.65];
    }
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *light = [UIColor colorWithWhite:1 alpha:dark ? 0.12 : 0.55];
    _shimmer.colors = @[(id)[light colorWithAlphaComponent:0].CGColor, (id)light.CGColor,
                        (id)[light colorWithAlphaComponent:0].CGColor];
    _shimmer.frame = self.bounds;
    if (!_shimmer.superlayer) [self.layer addSublayer:_shimmer];
    if ([_shimmer animationForKey:@"sweep"]) return;
    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"locations"];
    sweep.fromValue = @[@(-0.3), @(-0.15), @0];
    sweep.toValue = @[@1, @1.15, @1.3];
    sweep.duration = 1.2;
    sweep.repeatCount = HUGE_VALF;
    [_shimmer addAnimation:sweep forKey:@"sweep"];
}

@end
