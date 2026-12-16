#import "WQMSettingsCell.h"
#import "WQMTheme.h"

@implementation WQMSettingsCell {
    UIImageView *_icon;
    UILabel *_detailLabel;
    NSString *_symbol;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = WQMSoftFillColor();
        UIView *pressed = [UIView new];
        pressed.backgroundColor = UIColor.tertiarySystemFillColor;
        self.selectedBackgroundView = pressed;
        self.separatorInset = UIEdgeInsetsMake(0, 58, 0, 14);

        UIView *disc = [UIView new];
        disc.backgroundColor = UIColor.systemBackgroundColor;
        disc.layer.cornerRadius = 18;
        disc.translatesAutoresizingMaskIntoConstraints = NO;
        _icon = [UIImageView new];
        _icon.tintColor = UIColor.labelColor;
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _icon.preferredSymbolConfiguration =
            [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        [disc addSubview:_icon];

        _titleLabel = [UILabel new];
        _titleLabel.font = WQMScaledFont(16, UIFontWeightMedium, UIFontTextStyleBody, 30);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _detailLabel = [UILabel new];
        _detailLabel.font = WQMScaledFont(12.5, UIFontWeightRegular, UIFontTextStyleFootnote, 24);
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = UIColor.secondaryLabelColor;
        _detailLabel.numberOfLines = 0;
        UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 1;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[disc, texts]];
        stack.spacing = 12;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        NSLayoutConstraint *height = [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:58];
        height.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [disc.widthAnchor constraintEqualToConstant:36],
            [disc.heightAnchor constraintEqualToConstant:36],
            [_icon.centerXAnchor constraintEqualToAnchor:disc.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:disc.centerYAnchor],
            [_icon.widthAnchor constraintLessThanOrEqualToConstant:24],
            [_icon.heightAnchor constraintLessThanOrEqualToConstant:24],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:10],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],
            [stack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [stack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:9],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-9],
            height,
        ]];
    }
    return self;
}

- (void)setSymbol:(NSString *)symbol image:(UIImage *)image animated:(BOOL)animated
{
    NSString *name = symbol ?: @"";
    UIImage *picture = image ?: (symbol.length ? [UIImage systemImageNamed:symbol] : nil);
    BOOL changed = ![name isEqualToString:_symbol ?: @""];
    _symbol = name;
    if (!animated || !changed || !self.window || WQMTheme.shouldReduceMotion) {
        _icon.image = picture;
        return;
    }
    // The old symbol shrinks away and the new one pops in its place.
    UIImageView *icon = _icon;
    [UIView animateWithDuration:0.12 delay:0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        icon.alpha = 0;
        icon.transform = CGAffineTransformMakeScale(0.5, 0.5);
    } completion:^(__unused BOOL finished) {
        icon.image = picture;
        icon.alpha = 1;
        icon.transform = CGAffineTransformIdentity;
        WQMMotionPopIn(icon, 0.5, 0);
    }];
}

- (void)setDetail:(NSString *)detail animated:(BOOL)animated
{
    NSString *text = detail ?: @"";
    BOOL changed = ![text isEqualToString:_detailLabel.text ?: @""];
    BOOL wasHidden = _detailLabel.hidden;
    _detailLabel.hidden = text.length == 0;
    if (!changed) return;
    if (animated && !wasHidden && text.length && self.window) {
        UILabel *label = _detailLabel;
        WQMMotionSwapText(label, ^{ label.text = text; });
    } else {
        _detailLabel.text = text;
    }
}

@end

void WQMStyleSettingsHeader(UIView *view, UITableView *tableView, NSInteger section, NSString *title)
{
    if (![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    UIListContentConfiguration *content;
#if __IPHONE_OS_VERSION_MIN_REQUIRED >= 180000
    content = [UIListContentConfiguration headerConfiguration];
#else
    // Only builds that still run before iOS 18 (HD Manager) need the older header.
    if (@available(iOS 18.0, *)) {
        content = [UIListContentConfiguration headerConfiguration];
    } else {
        content = [UIListContentConfiguration groupedHeaderConfiguration];
    }
#endif
    content.text = title;
    content.textProperties.font = WQMScaledFont(13.5, UIFontWeightMedium, UIFontTextStyleFootnote, 26);
    content.textProperties.color = UIColor.secondaryLabelColor;
    content.textProperties.transform = UIListContentTextTransformNone;
    // In line with the day headings of the other lists: a little inside the group's edge.
    CGFloat edge = 16;
    if ([tableView numberOfRowsInSection:section] > 0) {
        edge = CGRectGetMinX([tableView rectForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:section]]);
    }
    content.axesPreservingSuperviewLayoutMargins = UIAxisNeither;
    NSDirectionalEdgeInsets margins = content.directionalLayoutMargins;
    margins.leading = edge + 4;
    margins.trailing = edge + 4;
    content.directionalLayoutMargins = margins;
    header.contentConfiguration = content;
}
