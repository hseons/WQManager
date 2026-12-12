#import "WQMKeyProtectionArtView.h"
#import "WQMTheme.h"

static const CFTimeInterval kWQMArtLoop = 6;
static const CGFloat kWQMArtSize = 100;

static CAKeyframeAnimation *WQMArtLoop(NSString *keyPath, NSArray<NSNumber *> *times, NSArray *values)
{
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:keyPath];
    animation.keyTimes = times;
    animation.values = values;
    NSMutableArray *timing = [NSMutableArray new];
    for (NSUInteger index = 1; index < times.count; index++) {
        [timing addObject:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    }
    animation.timingFunctions = timing;
    animation.duration = kWQMArtLoop;
    animation.repeatCount = HUGE_VALF;
    animation.removedOnCompletion = NO;
    animation.fillMode = kCAFillModeBoth;
    return animation;
}

static CAShapeLayer *WQMArtStroke(UIBezierPath *path, CGFloat width)
{
    CAShapeLayer *layer = [CAShapeLayer layer];
    layer.frame = CGRectMake(0, 0, kWQMArtSize, kWQMArtSize);
    layer.path = path.CGPath;
    layer.fillColor = UIColor.clearColor.CGColor;
    layer.lineWidth = width;
    layer.lineCap = kCALineCapRound;
    layer.lineJoin = kCALineJoinRound;
    return layer;
}

static CALayer *WQMArtGroup(void)
{
    CALayer *group = [CALayer layer];
    group.frame = CGRectMake(0, 0, kWQMArtSize, kWQMArtSize);
    return group;
}

/// The ridges of the fingerprint, inner first (the demo's paths, in a 100-point square).
static NSArray<UIBezierPath *> *WQMFingerprintRidges(void)
{
    NSMutableArray<UIBezierPath *> *ridges = [NSMutableArray new];
    UIBezierPath *path;
    path = [UIBezierPath bezierPath]; [path moveToPoint:CGPointMake(50, 47)]; [path addLineToPoint:CGPointMake(50, 57)];
    [path addCurveToPoint:CGPointMake(55, 72) controlPoint1:CGPointMake(50, 63) controlPoint2:CGPointMake(52, 68)]; [ridges addObject:path];
    path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(50, 50) radius:6 startAngle:M_PI endAngle:2 * M_PI clockwise:YES];
    [path addLineToPoint:CGPointMake(56, 56)]; [ridges addObject:path];
    path = [UIBezierPath bezierPath]; [path moveToPoint:CGPointMake(44, 56)];
    [path addCurveToPoint:CGPointMake(49, 74) controlPoint1:CGPointMake(44, 64) controlPoint2:CGPointMake(46, 70)]; [ridges addObject:path];
    path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(50, 51) radius:12 startAngle:M_PI endAngle:2 * M_PI clockwise:YES];
    [path addLineToPoint:CGPointMake(62, 59)];
    [path addCurveToPoint:CGPointMake(60.5, 69) controlPoint1:CGPointMake(62, 63) controlPoint2:CGPointMake(61.5, 66)]; [ridges addObject:path];
    path = [UIBezierPath bezierPath]; [path moveToPoint:CGPointMake(38, 58)];
    [path addCurveToPoint:CGPointMake(44, 76) controlPoint1:CGPointMake(38, 65) controlPoint2:CGPointMake(40, 71)]; [ridges addObject:path];
    path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(50, 52) radius:18 startAngle:M_PI endAngle:2 * M_PI clockwise:YES];
    [path addLineToPoint:CGPointMake(68, 58)]; [ridges addObject:path];
    path = [UIBezierPath bezierPath]; [path moveToPoint:CGPointMake(33, 64)];
    [path addCurveToPoint:CGPointMake(32, 54) controlPoint1:CGPointMake(32, 61) controlPoint2:CGPointMake(32, 57)]; [ridges addObject:path];
    path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(50, 50) radius:24 startAngle:M_PI endAngle:2 * M_PI clockwise:YES];
    [path addCurveToPoint:CGPointMake(72, 65) controlPoint1:CGPointMake(74, 56) controlPoint2:CGPointMake(73, 61)]; [ridges addObject:path];
    CGFloat rise = sqrt(28.0 * 28.0 - 20.0 * 20.0);
    path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(50, 30 + rise) radius:28
                                      startAngle:atan2(-rise, -20) endAngle:atan2(-rise, 20) clockwise:YES]; [ridges addObject:path];
    // The demo draws them in an 18…82 square: scale that up to the whole picture.
    CGAffineTransform fit = CGAffineTransformConcat(CGAffineTransformMakeTranslation(-18, -18), CGAffineTransformMakeScale(100.0 / 64.0, 100.0 / 64.0));
    for (UIBezierPath *ridge in ridges) [ridge applyTransform:fit];
    return ridges;
}

@implementation WQMKeyProtectionArtView {
    WQMDeviceProof _proof;
    CAGradientLayer *_background, *_tint;
    CALayer *_stage, *_first, *_look, *_lock;
    CAReplicatorLayer *_ring;
    CALayer *_ringDot;
    CAShapeLayer *_brackets, *_features, *_ridgesBase, *_checkCircle, *_checkMark, *_shackle, *_body, *_keyhole;
    NSArray<CAShapeLayer *> *_ridgesLit;
    NSArray<CAShapeLayer *> *_dots, *_dotFills;
    BOOL _animating;
}

- (instancetype)initWithProof:(WQMDeviceProof)proof
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _proof = proof;
    self.layer.cornerRadius = 22;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.clipsToBounds = YES;
    self.isAccessibilityElement = NO;
    _background = [CAGradientLayer layer];
    _background.startPoint = CGPointMake(0.2, 0);
    _background.endPoint = CGPointMake(0.8, 1);
    _tint = [CAGradientLayer layer];
    _tint.startPoint = _background.startPoint;
    _tint.endPoint = _background.endPoint;
    _tint.opacity = 0;
    [self.layer addSublayer:_background];
    [self.layer addSublayer:_tint];
    _stage = WQMArtGroup();
    [self.layer addSublayer:_stage];

    // What recognises the owner.
    _first = WQMArtGroup();
    [_stage addSublayer:_first];
    if (proof == WQMDeviceProofFaceID || proof == WQMDeviceProofOpticID) {
        UIBezierPath *corners = [UIBezierPath bezierPath];
        CGFloat r = 8;
        [corners moveToPoint:CGPointMake(14, 32)]; [corners addLineToPoint:CGPointMake(14, 22)];
        [corners addArcWithCenter:CGPointMake(22, 22) radius:r startAngle:M_PI endAngle:1.5 * M_PI clockwise:YES]; [corners addLineToPoint:CGPointMake(32, 14)];
        [corners moveToPoint:CGPointMake(68, 14)]; [corners addLineToPoint:CGPointMake(78, 14)];
        [corners addArcWithCenter:CGPointMake(78, 22) radius:r startAngle:1.5 * M_PI endAngle:2 * M_PI clockwise:YES]; [corners addLineToPoint:CGPointMake(86, 32)];
        [corners moveToPoint:CGPointMake(86, 68)]; [corners addLineToPoint:CGPointMake(86, 78)];
        [corners addArcWithCenter:CGPointMake(78, 78) radius:r startAngle:0 endAngle:0.5 * M_PI clockwise:YES]; [corners addLineToPoint:CGPointMake(68, 86)];
        [corners moveToPoint:CGPointMake(32, 86)]; [corners addLineToPoint:CGPointMake(22, 86)];
        [corners addArcWithCenter:CGPointMake(22, 78) radius:r startAngle:0.5 * M_PI endAngle:M_PI clockwise:YES]; [corners addLineToPoint:CGPointMake(14, 68)];
        _brackets = WQMArtStroke(corners, 5);
        UIBezierPath *face = [UIBezierPath bezierPath];
        [face moveToPoint:CGPointMake(37, 37)]; [face addLineToPoint:CGPointMake(37, 43)];
        [face moveToPoint:CGPointMake(63, 37)]; [face addLineToPoint:CGPointMake(63, 43)];
        [face moveToPoint:CGPointMake(50, 37)]; [face addLineToPoint:CGPointMake(50, 52)]; [face addLineToPoint:CGPointMake(46, 52)];
        [face moveToPoint:CGPointMake(39, 63)]; [face addCurveToPoint:CGPointMake(61, 63) controlPoint1:CGPointMake(45, 68) controlPoint2:CGPointMake(55, 68)];
        _features = WQMArtStroke(face, 5);
        _look = WQMArtGroup();
        [_look addSublayer:_features];
        [_first addSublayer:_brackets];
        [_first addSublayer:_look];
        // While it scans: a ring of dots that turns.
        _ring = [CAReplicatorLayer layer];
        _ring.frame = CGRectMake(0, 0, kWQMArtSize, kWQMArtSize);
        _ring.instanceCount = 24;
        _ring.instanceTransform = CATransform3DMakeRotation(2 * M_PI / 24, 0, 0, 1);
        _ring.instanceDelay = kWQMArtLoop / 24 / 20;
        _ring.opacity = 0;
        _ringDot = [CALayer layer];
        _ringDot.frame = CGRectMake(50 - 2.6, 10 - 2.6, 5.2, 5.2);
        _ringDot.cornerRadius = 2.6;
        [_ring addSublayer:_ringDot];
        [_stage addSublayer:_ring];
    } else if (proof == WQMDeviceProofTouchID) {
        NSArray<UIBezierPath *> *ridges = WQMFingerprintRidges();
        UIBezierPath *all = [UIBezierPath bezierPath];
        for (UIBezierPath *ridge in ridges) [all appendPath:ridge];
        _ridgesBase = WQMArtStroke(all, 5.6);
        [_first addSublayer:_ridgesBase];
        NSMutableArray *lit = [NSMutableArray new];
        for (UIBezierPath *ridge in ridges) {
            CAShapeLayer *layer = WQMArtStroke(ridge, 5.6);
            layer.opacity = 0;
            [_first addSublayer:layer];
            [lit addObject:layer];
        }
        _ridgesLit = lit;
    } else {
        NSMutableArray *dots = [NSMutableArray new], *fills = [NSMutableArray new];
        for (NSInteger index = 0; index < 6; index++) {
            CGPoint centre = CGPointMake(12 + index * 15.2, 50);
            CAShapeLayer *ring = WQMArtStroke([UIBezierPath bezierPathWithArcCenter:centre radius:5.5 startAngle:0 endAngle:2 * M_PI clockwise:YES], 2.2);
            CAShapeLayer *fill = [CAShapeLayer layer];
            fill.frame = ring.frame;
            fill.path = ring.path;
            fill.opacity = 0;
            [_first addSublayer:ring];
            [_first addSublayer:fill];
            [dots addObject:ring];
            [fills addObject:fill];
        }
        _dots = dots;
        _dotFills = fills;
    }

    // Recognised: a check.
    _checkCircle = WQMArtStroke([UIBezierPath bezierPathWithArcCenter:CGPointMake(50, 50) radius:40 startAngle:-0.5 * M_PI endAngle:1.5 * M_PI clockwise:YES], 4);
    UIBezierPath *tick = [UIBezierPath bezierPath];
    [tick moveToPoint:CGPointMake(34, 51)]; [tick addLineToPoint:CGPointMake(45, 62)]; [tick addLineToPoint:CGPointMake(66, 39)];
    _checkMark = WQMArtStroke(tick, 6);
    for (CAShapeLayer *layer in @[_checkCircle, _checkMark]) { layer.strokeEnd = 0; layer.opacity = 0; [_stage addSublayer:layer]; }

    // And then a lock.
    _lock = WQMArtGroup();
    _lock.anchorPoint = CGPointMake(0.5, 0.6);
    _lock.frame = CGRectMake(0, 0, kWQMArtSize, kWQMArtSize);
    _lock.opacity = 0;
    UIBezierPath *shackle = [UIBezierPath bezierPath];
    [shackle moveToPoint:CGPointMake(35, 46)]; [shackle addLineToPoint:CGPointMake(35, 36)];
    [shackle addArcWithCenter:CGPointMake(50, 36) radius:15 startAngle:M_PI endAngle:2 * M_PI clockwise:YES]; [shackle addLineToPoint:CGPointMake(65, 46)];
    _shackle = WQMArtStroke(shackle, 5.5);
    _body = WQMArtStroke([UIBezierPath bezierPathWithRoundedRect:CGRectMake(25, 45, 50, 36) cornerRadius:9], 5.5);
    UIBezierPath *hole = [UIBezierPath bezierPath];
    [hole moveToPoint:CGPointMake(50, 58)]; [hole addLineToPoint:CGPointMake(50, 67)];
    _keyhole = WQMArtStroke(hole, 5.5);
    for (CALayer *layer in @[_shackle, _body, _keyhole]) [_lock addSublayer:layer];
    [_stage addSublayer:_lock];

    if (@available(iOS 17.0, *)) {
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(applyColors)];
    }
    [self applyColors];
    return self;
}

- (CGSize)intrinsicContentSize
{
    return CGSizeMake(UIViewNoIntrinsicMetric, 150);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _background.frame = self.bounds;
    _tint.frame = self.bounds;
    _stage.position = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    [CATransaction commit];
}

/// Layer colours do not follow light and dark by themselves.
- (void)applyColors
{
    UITraitCollection *traits = self.traitCollection;
    CGColorRef (^resolve)(UIColor *) = ^CGColorRef(UIColor *color) { return [color resolvedColorWithTraitCollection:traits].CGColor; };
    UIColor *surface = UIColor.systemBackgroundColor;
    UIColor *indigo = UIColor.systemIndigoColor, *green = UIColor.systemGreenColor;
    UIColor *(^mix)(UIColor *, CGFloat) = ^UIColor *(UIColor *color, CGFloat share) {
        CGFloat r1, g1, b1, a1, r2, g2, b2, a2;
        [[color resolvedColorWithTraitCollection:traits] getRed:&r1 green:&g1 blue:&b1 alpha:&a1];
        [[surface resolvedColorWithTraitCollection:traits] getRed:&r2 green:&g2 blue:&b2 alpha:&a2];
        return [UIColor colorWithRed:r1 * share + r2 * (1 - share) green:g1 * share + g2 * (1 - share) blue:b1 * share + b2 * (1 - share) alpha:1];
    };
    _background.colors = @[(id)mix(indigo, 0.18).CGColor, (id)mix(green, 0.12).CGColor];
    _tint.colors = @[(id)mix(green, 0.22).CGColor, (id)mix(green, 0.10).CGColor];
    _brackets.strokeColor = resolve(indigo);
    _features.strokeColor = resolve(indigo);
    _ringDot.backgroundColor = resolve(indigo);
    _ridgesBase.strokeColor = resolve(UIColor.tertiaryLabelColor);
    for (CAShapeLayer *layer in _ridgesLit) layer.strokeColor = [UIColor colorWithRed:1 green:0.216 blue:0.373 alpha:1].CGColor;
    for (CAShapeLayer *layer in _dots) layer.strokeColor = resolve(UIColor.secondaryLabelColor);
    for (CAShapeLayer *layer in _dotFills) layer.fillColor = resolve(UIColor.labelColor);
    _checkCircle.strokeColor = resolve(green);
    _checkMark.strokeColor = resolve(green);
    for (CAShapeLayer *layer in @[_shackle, _body, _keyhole]) layer.strokeColor = resolve(green);
    _body.fillColor = [[green resolvedColorWithTraitCollection:traits] colorWithAlphaComponent:0.14].CGColor;
}

- (void)didMoveToWindow
{
    [super didMoveToWindow];
    if (self.window && _animating) [self startAnimating];   // animations go when the view leaves a window
}

- (void)stopAnimating
{
    for (CALayer *layer in @[_stage, _first, _look ?: _stage, _ring ?: _stage, _ringDot ?: _stage, _checkCircle, _checkMark, _lock, _shackle, _tint]) {
        [layer removeAllAnimations];
    }
    for (CALayer *layer in _ridgesLit) [layer removeAllAnimations];
    for (CALayer *layer in _dotFills) [layer removeAllAnimations];
}

- (void)startAnimating
{
    [self stopAnimating];
    _animating = YES;
    if (WQMTheme.shouldReduceMotion) {
        // One still picture: the lock.
        _first.opacity = 0;
        _lock.opacity = 1;
        _tint.opacity = 1;
        return;
    }
    BOOL face = _ring != nil;
    // The first picture lasts while it recognises; Face ID hands over to its ring early.
    NSArray *firstTimes = face ? @[@0, @0.18, @0.26, @0.96, @1] : @[@0, @0.36, @0.42, @0.96, @1];
    [_first addAnimation:WQMArtLoop(@"opacity", firstTimes, @[@1, @1, @0, @0, @1]) forKey:@"art"];
    [_first addAnimation:WQMArtLoop(@"transform.scale", firstTimes, @[@1, @1, @0.85, @1, @1]) forKey:@"artScale"];
    if (face) {
        [_look addAnimation:WQMArtLoop(@"transform.translation.x", @[@0, @0.03, @0.07, @0.12, @0.16, @1], @[@0, @0, @(-3), @3, @0, @0]) forKey:@"art"];
        [_ring addAnimation:WQMArtLoop(@"opacity", @[@0, @0.20, @0.26, @0.40, @0.44, @1], @[@0, @0, @1, @1, @0, @0]) forKey:@"art"];
        CAKeyframeAnimation *turn = WQMArtLoop(@"transform.rotation.z", @[@0, @0.20, @0.44, @1], @[@0, @0, @(2 * M_PI * 1.05), @(2 * M_PI * 1.05)]);
        turn.timingFunctions = nil;
        [_ring addAnimation:turn forKey:@"turn"];
        // Each dot brightens in turn as the ring goes round.
        CAKeyframeAnimation *glow = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        glow.values = @[@0.3, @1, @0.3];
        glow.keyTimes = @[@0, @0.5, @1];
        glow.duration = 0.6;
        glow.repeatCount = HUGE_VALF;
        [_ringDot addAnimation:glow forKey:@"art"];
        _ring.instanceDelay = 0.6 / 24;
    }
    [_ridgesLit enumerateObjectsUsingBlock:^(CAShapeLayer *layer, NSUInteger index, BOOL *stop) {
        double at = 0.06 + index * 0.03;
        [layer addAnimation:WQMArtLoop(@"opacity", @[@0, @(at), @(at + 0.025), @0.36, @0.42, @1], @[@0, @0, @1, @1, @0, @0]) forKey:@"art"];
    }];
    [_dotFills enumerateObjectsUsingBlock:^(CAShapeLayer *layer, NSUInteger index, BOOL *stop) {
        double at = 0.06 + index * 0.044;
        [layer addAnimation:WQMArtLoop(@"opacity", @[@0, @(at), @(at + 0.002), @0.36, @0.42, @1], @[@0, @0, @1, @1, @0, @0]) forKey:@"art"];
    }];
    for (CAShapeLayer *layer in @[_checkCircle, _checkMark]) {
        [layer addAnimation:WQMArtLoop(@"opacity", @[@0, @0.40, @0.43, @0.50, @0.56, @1], @[@0, @0, @1, @1, @0, @0]) forKey:@"art"];
    }
    [_checkCircle addAnimation:WQMArtLoop(@"strokeEnd", @[@0, @0.40, @0.45, @1], @[@0, @0, @1, @1]) forKey:@"draw"];
    [_checkMark addAnimation:WQMArtLoop(@"strokeEnd", @[@0, @0.43, @0.49, @1], @[@0, @0, @1, @1]) forKey:@"draw"];
    NSArray *lockTimes = @[@0, @0.52, @0.60, @0.64, @0.90, @0.97, @1];
    [_lock addAnimation:WQMArtLoop(@"opacity", lockTimes, @[@0, @0, @1, @1, @1, @0, @0]) forKey:@"art"];
    [_lock addAnimation:WQMArtLoop(@"transform.scale", lockTimes, @[@0.6, @0.6, @1.06, @1, @1, @0.85, @0.85]) forKey:@"artScale"];
    [_shackle addAnimation:WQMArtLoop(@"transform.translation.y", @[@0, @0.62, @0.68, @1], @[@(-8), @(-8), @0, @0]) forKey:@"art"];
    [_tint addAnimation:WQMArtLoop(@"opacity", @[@0, @0.50, @0.60, @0.90, @1], @[@0, @0, @1, @1, @0]) forKey:@"art"];
}

@end
