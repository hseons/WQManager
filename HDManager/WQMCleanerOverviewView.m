#import "WQMCleanerOverviewView.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

#pragma mark - Overview card

@implementation WQMCleanerOverviewView {
    WQMCleanRingView *_ring;
    UILabel *_captionLabel;
    UILabel *_totalLabel;
    UILabel *_countLabel;
    UIStackView *_legend;
    UIView *_legendRule;
    UILabel *_noteLabel;
    UILabel *_selectionLabel;
    UIStackView *_tokens;
    UIStackView *_listHeader;
    WQMMotionCounter *_pickedCounter;
    WQMMotionCounter *_totalCounter;
    double _pickedShown;
    double _pickedTarget;
    double _totalShown;
    double _totalTarget;
    NSString *_centerCaption;
    BOOL _cleaning;
    /// Which apps each segment of the ring stands for, and the bytes of the whole ring.
    NSArray<NSArray<WQMCleanItem *> *> *_segmentItems;
    unsigned long long _ringTotal;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        BOOL large = WQMCleanLargeText(self.traitCollection);
        _card = [WQMHeroCardView new];
        _card.layer.cornerRadius = 28;

        _ring = [[WQMCleanRingView alloc] initWithDiameter:116 lineWidth:14 showsCenter:YES];
        _ring.isAccessibilityElement = YES;
        _ring.accessibilityIdentifier = @"cleaner.ring";
        _captionLabel = [self labelWithFont:WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
        _totalLabel = [self labelWithFont:WQMMotionTabularFont(WQMScaledFont(26, UIFontWeightBold, UIFontTextStyleTitle1, 44)) color:UIColor.labelColor];
        _pickedCounter = [WQMMotionCounter new];
        _totalCounter = [WQMMotionCounter new];
        _pickedTarget = -1;
        _totalTarget = -1;
        _centerCaption = WQML(@"CLEAN_PICKED", @"已选");
        _countLabel = [self labelWithFont:WQMScaledFont(13.5, UIFontWeightSemibold, UIFontTextStyleSubheadline, 26) color:UIColor.labelColor];
        UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _totalLabel, _countLabel]];
        summary.axis = UILayoutConstraintAxisVertical;
        summary.spacing = 3;
        [summary setCustomSpacing:6 afterView:_totalLabel];
        UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_ring, summary]];
        top.spacing = 18;
        top.alignment = UIStackViewAlignmentCenter;
        if (large) {
            top.axis = UILayoutConstraintAxisVertical;
            top.alignment = UIStackViewAlignmentLeading;
        }

        _legendRule = [UIView new];
        _legendRule.backgroundColor = WQMHairlineColor();
        [_legendRule.heightAnchor constraintEqualToConstant:1].active = YES;
        _legend = [UIStackView new];
        _legend.axis = UILayoutConstraintAxisVertical;
        _legend.spacing = 8;
        _noteLabel = [self labelWithFont:WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];

        UIStackView *cardStack = [[UIStackView alloc] initWithArrangedSubviews:@[top, _legendRule, _legend, _noteLabel]];
        cardStack.axis = UILayoutConstraintAxisVertical;
        cardStack.spacing = 12;
        [cardStack setCustomSpacing:16 afterView:top];
        [cardStack setCustomSpacing:14 afterView:_legend];
        cardStack.translatesAutoresizingMaskIntoConstraints = NO;
        [_card addSubview:cardStack];

        UILabel *listTitle = [self labelWithFont:WQMScaledFont(19, UIFontWeightSemibold, UIFontTextStyleTitle3, 32) color:UIColor.labelColor];
        listTitle.text = WQML(@"APP_CACHES", @"App 缓存");
        listTitle.accessibilityTraits = UIAccessibilityTraitHeader;
        _selectionLabel = [self labelWithFont:WQMScaledFont(13, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
        _selectionLabel.textAlignment = NSTextAlignmentRight;
        _selectionLabel.accessibilityIdentifier = @"cleaner.selection";
        [_selectionLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *listHeader = [[UIStackView alloc] initWithArrangedSubviews:@[listTitle, _selectionLabel]];
        listHeader.spacing = 8;
        listHeader.alignment = UIStackViewAlignmentFirstBaseline;
        _listHeader = listHeader;
        if (large) {
            listHeader.axis = UILayoutConstraintAxisVertical;
            listHeader.alignment = UIStackViewAlignmentLeading;
            _selectionLabel.textAlignment = NSTextAlignmentLeft;
        }

        _allButton = [self tokenWithTitle:WQML(@"SELECT_ALL", @"全选") identifier:@"cleaner.select.all" checked:YES];
        _largeButton = [self tokenWithTitle:WQML(@"CLEAN_SELECT_LARGE", @"50 MB 以上") identifier:@"cleaner.select.large" checked:NO];
        _tokens = [[UIStackView alloc] initWithArrangedSubviews:@[_allButton, _largeButton]];
        _tokens.spacing = 8;
        if (large) {
            _tokens.axis = UILayoutConstraintAxisVertical;
            _tokens.alignment = UIStackViewAlignmentLeading;
        } else {
            [_tokens addArrangedSubview:[UIView new]];
        }

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_card, listHeader, _tokens]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 12;
        [stack setCustomSpacing:24 afterView:_card];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];
        NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-32];
        fill.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [cardStack.topAnchor constraintEqualToAnchor:_card.topAnchor constant:18],
            [cardStack.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:18],
            [cardStack.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-18],
            [cardStack.bottomAnchor constraintEqualToAnchor:_card.bottomAnchor constant:-16],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:6],
            [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [stack.widthAnchor constraintLessThanOrEqualToConstant:760],
            fill,
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
        ]];
    }
    return self;
}

- (UILabel *)labelWithFont:(UIFont *)font color:(UIColor *)color
{
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    return label;
}

/// A quick pick. `checked` ones carry a check mark while on: they are switches,
/// a second tap undoes them.
- (UIButton *)tokenWithTitle:(NSString *)title identifier:(NSString *)identifier checked:(BOOL)checked
{
    UIButtonConfiguration *token = [UIButtonConfiguration plainButtonConfiguration];
    token.title = title;
    token.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    token.contentInsets = NSDirectionalEdgeInsetsMake(7, 13, 7, 13);
    token.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *incoming) {
        NSMutableDictionary *attributes = [incoming mutableCopy];
        attributes[NSFontAttributeName] = WQMScaledFont(13, UIFontWeightSemibold, UIFontTextStyleFootnote, 26);
        return attributes;
    };
    UIButton *button = [UIButton buttonWithConfiguration:token primaryAction:nil];
    button.accessibilityIdentifier = identifier;
    button.configurationUpdateHandler = ^(UIButton *sender) {
        UIButtonConfiguration *configuration = sender.configuration;
        BOOL on = sender.isSelected;
        configuration.baseForegroundColor = on ? WQMCleanAccentColor()
            : sender.isEnabled ? UIColor.labelColor : UIColor.tertiaryLabelColor;
        configuration.background.backgroundColor = on
            ? [WQMCleanAccentColor() colorWithAlphaComponent:0.14] : WQMSoftFillColor();
        if (checked) {
            configuration.image = on ? [UIImage systemImageNamed:@"checkmark"] : nil;
            configuration.imagePadding = 4;
            configuration.preferredSymbolConfigurationForImage =
                [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
        }
        sender.configuration = configuration;
    };
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

- (UIView *)legendItemWithName:(NSString *)name size:(NSString *)size color:(UIColor *)color picked:(BOOL)picked
{
    UIView *dot = [UIView new];
    dot.backgroundColor = color;
    dot.layer.cornerRadius = 4;
    [dot.widthAnchor constraintEqualToConstant:8].active = YES;
    [dot.heightAnchor constraintEqualToConstant:8].active = YES;
    UILabel *nameLabel = [self labelWithFont:WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24) color:UIColor.secondaryLabelColor];
    nameLabel.text = name;
    nameLabel.numberOfLines = 1;
    [nameLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *sizeLabel = [self labelWithFont:WQMScaledFont(12.5, UIFontWeightSemibold, UIFontTextStyleFootnote, 24) color:UIColor.labelColor];
    sizeLabel.numberOfLines = 1;
    // A part left out of the clean is struck through.
    sizeLabel.attributedText = [[NSAttributedString alloc] initWithString:size attributes:picked ? @{} : @{
        NSStrikethroughStyleAttributeName: @(NSUnderlineStyleSingle),
        NSStrikethroughColorAttributeName: UIColor.secondaryLabelColor}];
    [sizeLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [sizeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[dot, nameLabel, [UIView new], sizeLabel]];
    row.spacing = 7;
    row.alignment = UIStackViewAlignmentCenter;
    row.alpha = picked ? 1 : 0.45;
    row.isAccessibilityElement = YES;
    row.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@", name, size,
                              picked ? WQML(@"SELECTED", @"已选择") : WQML(@"NOT_SELECTED", @"未选择")];
    return row;
}

- (void)updateWithItems:(NSArray<WQMCleanItem *> *)items scanning:(BOOL)scanning status:(NSString *)status interactive:(BOOL)interactive
{
    if (_cleaning) return;   // The card is showing a clean in progress.
    NSArray<WQMCleanItem *> *eligible = [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"eligible == YES"]];
    unsigned long long total = 0, picked = 0;
    NSUInteger pickedCount = 0;
    for (WQMCleanItem *item in eligible) {
        total += item.bytes;
        if (item.selected) {
            picked += item.selectedBytes;
            pickedCount++;
        }
    }
    NSString *pickedText = WQMFormatBytes(picked);
    _captionLabel.text = WQML(@"RECLAIMABLE", @"可清理空间");
    if (!eligible.count) {
        // Nothing to count: the figures are words or zero, set at once.
        [_pickedCounter stop];
        [_totalCounter stop];
        _pickedShown = _totalShown = 0;
        _pickedTarget = _totalTarget = -1;
    }
    if (scanning && !eligible.count) {
        _totalLabel.text = WQML(@"CLEAN_SCANNING_SHORT", @"正在扫描…");
        _countLabel.text = status;
        [_ring setCenterText:@"—" caption:nil];
    } else if (!eligible.count) {
        _totalLabel.text = WQMFormatBytes(0);
        _countLabel.text = status.length ? status : WQML(@"CLEAN_NO_ELIGIBLE_CACHES", @"没有可清理的 App 缓存");
        [_ring setCenterText:WQMFormatBytes(0) caption:WQML(@"CLEAN_PICKED", @"已选")];
    } else {
        BOOL animated = self.animatesChanges && self.window && !WQMTheme.shouldReduceMotion;
        _countLabel.text = [NSString stringWithFormat:WQML(@"CLEAN_PICKED_APPS", @"已选 %lu 个 App · 共 %lu 个"),
                            (unsigned long)pickedCount, (unsigned long)eligible.count];
        [self countPickedTo:(double)picked duration:0.52 animated:animated];
        [self countTotalTo:(double)total duration:0.52 animated:animated];
    }

    // The ring and legend: the three apps with the most to clean, then the rest.
    NSArray<WQMCleanItem *> *bySize = [eligible sortedArrayUsingComparator:^NSComparisonResult(WQMCleanItem *a, WQMCleanItem *b) {
        if (a.bytes == b.bytes) return NSOrderedSame;
        return a.bytes > b.bytes ? NSOrderedAscending : NSOrderedDescending;
    }];
    NSArray<UIColor *> *palette = WQMCleanSegmentColors();
    NSMutableArray<NSNumber *> *fractions = [NSMutableArray new];
    NSMutableArray<UIColor *> *colors = [NSMutableArray new];
    NSMutableArray<NSNumber *> *pickedFlags = [NSMutableArray new];
    NSMutableArray<UIView *> *legendItems = [NSMutableArray new];
    NSMutableArray<NSArray<WQMCleanItem *> *> *segmentItems = [NSMutableArray new];
    NSMutableArray<WQMCleanItem *> *rest = [NSMutableArray new];
    unsigned long long shown = 0;
    BOOL restPicked = NO;
    for (NSUInteger index = 0; index < bySize.count; index++) {
        WQMCleanItem *item = bySize[index];
        if (index < 3 && item.bytes > 0) [segmentItems addObject:@[item]];
        else [rest addObject:item];
        if (index < 3 && item.bytes > 0) {
            shown += item.bytes;
            [fractions addObject:@(total ? (double)item.bytes / total : 0)];
            [colors addObject:palette[index]];
            [pickedFlags addObject:@(item.selected)];
            [legendItems addObject:[self legendItemWithName:item.name ?: item.bundleIdentifier size:WQMFormatBytes(item.bytes)
                                                      color:palette[index] picked:item.selected]];
        } else if (item.selected) {
            restPicked = YES;
        }
    }
    if (total > shown) {
        [fractions addObject:@((double)(total - shown) / total)];
        [colors addObject:palette.lastObject];
        [pickedFlags addObject:@(restPicked)];
        [legendItems addObject:[self legendItemWithName:WQML(@"BACKUPS_OTHER_APPS", @"其他") size:WQMFormatBytes(total - shown)
                                                  color:palette.lastObject picked:restPicked]];
    }
    if (total > shown) [segmentItems addObject:rest];
    _segmentItems = segmentItems;
    _ringTotal = total;
    [_ring setFractions:fractions colors:colors picked:pickedFlags];
    _ring.accessibilityLabel = eligible.count
        ? [NSString stringWithFormat:WQML(@"CLEAN_RING_A11Y", @"已选 %@，可清理 %@"), pickedText, WQMFormatBytes(total)]
        : _totalLabel.text;

    for (UIView *view in _legend.arrangedSubviews) [view removeFromSuperview];
    BOOL large = WQMCleanLargeText(self.traitCollection);
    // Two columns; one at accessibility sizes.
    for (NSUInteger index = 0; index < legendItems.count; index += large ? 1 : 2) {
        if (large) {
            [_legend addArrangedSubview:legendItems[index]];
            continue;
        }
        UIView *second = index + 1 < legendItems.count ? legendItems[index + 1] : [UIView new];
        UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[legendItems[index], second]];
        line.spacing = 16;
        line.distribution = UIStackViewDistributionFillEqually;
        [_legend addArrangedSubview:line];
    }
    _legend.hidden = legendItems.count == 0;
    _legendRule.hidden = _legend.hidden;

    // A fresh font: once attributed text is set, the label's font is its first run's.
    UIFont *noteFont = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
    NSMutableAttributedString *note = [[NSMutableAttributedString alloc] initWithString:@"● " attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:noteFont.pointSize * 0.8],
        NSForegroundColorAttributeName: UIColor.systemOrangeColor}];
    [note appendAttributedString:[[NSAttributedString alloc] initWithString:WQML(@"CLEAN_NOTE_NO_BACKUP", @"缓存不会备份，部分内容 App 会重新下载")
        attributes:@{NSFontAttributeName: noteFont, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    _noteLabel.attributedText = note;
    _noteLabel.hidden = !eligible.count;

    _selectionLabel.text = eligible.count
        ? [NSString stringWithFormat:WQML(@"CLEAN_PICKED_SUMMARY", @"已选 %lu 个 · %@"), (unsigned long)pickedCount, pickedText]
        : nil;

    // Which quick pick matches the current selection.
    BOOL all = eligible.count > 0, largeOnly = eligible.count > 0, anyLarge = NO;
    for (WQMCleanItem *item in eligible) {
        WQMCleanCheckState state = WQMCleanItemCheckState(item);
        BOOL isLarge = item.bytes >= kWQMCleanLargeBytes;
        anyLarge = anyLarge || isLarge;
        if (state != WQMCleanCheckOn) all = NO;
        if (isLarge ? state != WQMCleanCheckOn : state != WQMCleanCheckOff) largeOnly = NO;
    }
    _allButton.selected = all;
    _largeButton.selected = largeOnly && !all && anyLarge;
    for (UIButton *button in @[_allButton, _largeButton]) {
        button.enabled = interactive && eligible.count > 0;
        [button setNeedsUpdateConfiguration];
    }
    _allButton.accessibilityValue = _allButton.selected ? WQML(@"SELECTED", @"已选择") : nil;
    _largeButton.accessibilityValue = _largeButton.selected ? WQML(@"SELECTED", @"已选择") : nil;
}

#pragma mark Figures

/// The centre of the ring: straight to its value, or counting there from what is on screen.
- (void)countPickedTo:(double)target duration:(NSTimeInterval)duration animated:(BOOL)animated
{
    if (target == _pickedTarget && _pickedCounter.running) return;
    _pickedTarget = target;
    WQMCleanRingView *ring = _ring;
    if (!animated || target == _pickedShown) {
        [_pickedCounter stop];
        _pickedShown = target;
        [ring setCenterText:WQMFormatBytes((unsigned long long)target) caption:_centerCaption];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_pickedCounter countFrom:_pickedShown to:target duration:duration update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_pickedShown = value;
        [ring setCenterText:WQMFormatBytes((unsigned long long)value) caption:self->_centerCaption];
    }];
}

- (void)countTotalTo:(double)target duration:(NSTimeInterval)duration animated:(BOOL)animated
{
    if (target == _totalTarget && _totalCounter.running) return;
    _totalTarget = target;
    UILabel *label = _totalLabel;
    if (!animated || target == _totalShown) {
        [_totalCounter stop];
        _totalShown = target;
        label.text = WQMFormatBytes((unsigned long long)target);
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_totalCounter countFrom:_totalShown to:target duration:duration update:^(double value, __unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_totalShown = value;
        label.text = WQMFormatBytes((unsigned long long)value);
    }];
}

- (void)playEntrance
{
    if (_cleaning || !self.window || WQMTheme.shouldReduceMotion) return;
    WQMMotionRiseIn(_card, 0.56, 0);
    WQMMotionRiseIn(_listHeader, 0.56, 0.06);
    WQMMotionRiseIn(_tokens, 0.56, 0.12);
    [_ring drawIn];
    double picked = _pickedTarget, total = _totalTarget;
    if (picked >= 0) {
        _pickedShown = 0;
        _pickedTarget = -1;
        [self countPickedTo:picked duration:0.95 animated:YES];
    }
    if (total >= 0) {
        _totalShown = 0;
        _totalTarget = -1;
        [self countTotalTo:total duration:0.95 animated:YES];
    }
    // The legend comes in an item at a time.
    NSMutableArray<UIView *> *entries = [NSMutableArray new];
    for (UIView *line in _legend.arrangedSubviews) {
        if (line.isAccessibilityElement) {
            [entries addObject:line];
        } else if ([line isKindOfClass:UIStackView.class]) {
            for (UIView *entry in ((UIStackView *)line).arrangedSubviews) {
                if (entry.isAccessibilityElement) [entries addObject:entry];
            }
        }
    }
    CFTimeInterval now = CACurrentMediaTime();
    [entries enumerateObjectsUsingBlock:^(UIView *entry, NSUInteger index, __unused BOOL *stop) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0;
        fade.toValue = @(entry.alpha);
        CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        rise.fromValue = @6;
        rise.toValue = @0;
        CAAnimationGroup *enter = [CAAnimationGroup animation];
        enter.animations = @[fade, rise];
        enter.duration = 0.36;
        enter.beginTime = now + 0.42 + index * 0.07;
        enter.fillMode = kCAFillModeBackwards;
        enter.timingFunction = WQMMotionEaseOutFunction();
        [entry.layer addAnimation:enter forKey:@"wqm.enter"];
    }];
}

#pragma mark Cleaning

- (void)setStageText:(NSString *)text ofLabel:(UILabel *)label
{
    if ([label.text isEqualToString:text]) return;
    WQMMotionSwapText(label, ^{ label.text = text; });
}

- (void)beginCleaningCount:(NSUInteger)count name:(NSString *)name
{
    _cleaning = YES;
    [_ring hideCompletion];
    [_totalCounter stop];
    BOOL animated = self.window && !WQMTheme.shouldReduceMotion;
    // The centre turns from what is picked to what has been freed: it runs down to nothing first.
    _centerCaption = WQML(@"CLEAN_FREED", @"已释放");
    [self countPickedTo:0 duration:0.42 animated:animated];
    [self setStageText:WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理") ofLabel:_captionLabel];
    [self setStageText:[NSString stringWithFormat:@"1 / %lu", (unsigned long)count] ofLabel:_totalLabel];
    [self setStageText:name ?: @"" ofLabel:_countLabel];
    _ring.accessibilityLabel = WQML(@"CLEAN_PROGRESS_TITLE", @"正在清理");
}

- (void)showCleaningIndex:(NSUInteger)index count:(NSUInteger)count name:(NSString *)name
{
    _totalLabel.text = [NSString stringWithFormat:@"%lu / %lu", (unsigned long)(index + 1), (unsigned long)count];
    [self setStageText:name ?: @"" ofLabel:_countLabel];
}

- (void)drainItem:(WQMCleanItem *)item freed:(unsigned long long)freed duration:(NSTimeInterval)duration
{
    [self drainItems:@[item] freed:freed duration:duration];
}

- (void)drainItems:(NSArray<WQMCleanItem *> *)drained freed:(unsigned long long)freed duration:(NSTimeInterval)duration
{
    [_segmentItems enumerateObjectsUsingBlock:^(NSArray<WQMCleanItem *> *items, NSUInteger index, __unused BOOL *stop) {
        unsigned long long bytes = 0;
        for (WQMCleanItem *item in drained) {
            if ([items indexOfObjectIdenticalTo:item] != NSNotFound) bytes += item.selectedBytes;
        }
        if (!bytes || !self->_ringTotal) return;
        [self->_ring shrinkSegmentAtIndex:index byFraction:(CGFloat)bytes / (CGFloat)self->_ringTotal duration:duration];
    }];
    [self countPickedTo:(double)freed duration:duration animated:self.window && !WQMTheme.shouldReduceMotion];
}

- (void)finishCleaningFreed:(unsigned long long)freed cleaned:(NSUInteger)cleaned failed:(NSUInteger)failed
{
    [_pickedCounter stop];
    [_ring showCompletionAnimated:YES];
    [self setStageText:WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成") ofLabel:_captionLabel];
    [self setStageText:WQMFormatBytes(freed) ofLabel:_totalLabel];
    [self setStageText:[NSString stringWithFormat:WQML(@"CLEAN_STAGE_COUNTS", @"成功 %lu 个 · 失败 %lu 个"),
                        (unsigned long)cleaned, (unsigned long)failed] ofLabel:_countLabel];
    // The legend told the ring's segments apart; there are none now.
    UIView *legend = _legend, *rule = _legendRule;
    void (^fade)(void) = ^{
        legend.alpha = 0;
        rule.alpha = 0;
    };
    if (WQMTheme.shouldReduceMotion || !self.window) fade();
    else [UIView animateWithDuration:0.24 animations:fade];
    _ring.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", WQML(@"CLEAN_COMPLETE_TITLE", @"清理完成"), WQMFormatBytes(freed)];
}

- (void)endCleaning
{
    if (!_cleaning) return;
    _cleaning = NO;
    [_ring hideCompletion];
    [_pickedCounter stop];
    [_totalCounter stop];
    _legend.alpha = 1;
    _legendRule.alpha = 1;
    _centerCaption = WQML(@"CLEAN_PICKED", @"已选");
    _pickedShown = _totalShown = 0;
    _pickedTarget = _totalTarget = -1;
}

@end
