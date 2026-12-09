#import "WQMBackupSecurityViewController.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

/// One page: an illustration that plays when the page comes into view, a title and a sentence.
@interface WQMSecurityPage : UIView
@property (nonatomic, strong) UIView *art;
@property (nonatomic, strong) UIView *content;
@property (nonatomic, copy) void (^play)(void);
@property (nonatomic, copy) void (^reset)(void);
@end

@implementation WQMSecurityPage
@end

@interface WQMBackupSecurityViewController () <UIScrollViewDelegate>
@end

@implementation WQMBackupSecurityViewController {
    UIScrollView *_pager;
    UIPageControl *_dots;
    NSArray<WQMSecurityPage *> *_pages;
    NSTimer *_timer;
    NSInteger _current;
    UILabel *_title;
    UIButton *_ok;
    NSLayoutConstraint *_pagerHeight;
}

- (instancetype)init
{
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    __weak typeof(self) weakSelf = self;
    self.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"fit"
        resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            return [weakSelf fittingHeightWithin:context.maximumDetentValue];
        }]];
    self.sheetPresentationController.prefersGrabberVisible = YES;
    return self;
}

static UIView *WQMRounded(UIColor *color, CGFloat radius)
{
    UIView *view = [UIView new];
    view.backgroundColor = color;
    view.layer.cornerRadius = radius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    return view;
}

static UILabel *WQMTextLabel(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color)
{
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = WQMScaledFont(size, weight, UIFontTextStyleSubheadline, size + 8);
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    return label;
}

- (WQMSecurityPage *)pageWithTitle:(NSString *)title text:(NSString *)text art:(UIView *)art
{
    WQMSecurityPage *page = [WQMSecurityPage new];
    page.art = art;
    art.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *heading = WQMTextLabel(title, 20, UIFontWeightBold, UIColor.labelColor);
    heading.textAlignment = NSTextAlignmentNatural;
    UILabel *body = WQMTextLabel(text, 15.5, UIFontWeightRegular, UIColor.secondaryLabelColor);
    body.textAlignment = NSTextAlignmentNatural;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[art, heading, body]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    [stack setCustomSpacing:18 afterView:art];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    page.content = stack;
    [page addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [art.heightAnchor constraintEqualToConstant:180],
        [stack.leadingAnchor constraintEqualToAnchor:page.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:page.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:page.topAnchor constant:8],
    ]];
    return page;
}

/// Two halves slide together into a lock.
- (WQMSecurityPage *)keyPage
{
    UIView *art = WQMRounded(UIColor.secondarySystemBackgroundColor, 20);
    UIView *left = WQMRounded(UIColor.tertiarySystemFillColor, 16), *right = WQMRounded(UIColor.tertiarySystemFillColor, 16);
    UILabel *leftText = WQMTextLabel(WQML(@"SECURITY_KEY_HALF_KEYCHAIN", @"钥匙串"), 12.5, UIFontWeightSemibold, UIColor.secondaryLabelColor);
    UILabel *rightText = WQMTextLabel(WQML(@"SECURITY_KEY_HALF_FILE", @"App 私有目录"), 12.5, UIFontWeightSemibold, UIColor.secondaryLabelColor);
    UIImageView *lock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:28 weight:UIImageSymbolWeightSemibold]]];
    lock.tintColor = UIColor.systemBackgroundColor;
    lock.contentMode = UIViewContentModeCenter;
    UIView *disc = WQMRounded(UIColor.labelColor, 33);
    UILabel *caption = WQMTextLabel(WQML(@"SECURITY_KEY_CAPTION", @"两半合起来才是密钥"), 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    for (UIView *view in @[left, right, disc, caption]) { view.translatesAutoresizingMaskIntoConstraints = NO; [art addSubview:view]; }
    for (NSArray *pair in @[@[left, leftText], @[right, rightText], @[disc, lock]]) {
        UIView *box = pair[0], *content = pair[1];
        content.translatesAutoresizingMaskIntoConstraints = NO;
        [box addSubview:content];
        [NSLayoutConstraint activateConstraints:@[[content.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
                                                  [content.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
                                                  [content.widthAnchor constraintLessThanOrEqualToAnchor:box.widthAnchor constant:-8]]];
    }
    [NSLayoutConstraint activateConstraints:@[
        [left.widthAnchor constraintEqualToConstant:96], [left.heightAnchor constraintEqualToConstant:62],
        [right.widthAnchor constraintEqualToConstant:96], [right.heightAnchor constraintEqualToConstant:62],
        [left.leadingAnchor constraintEqualToAnchor:art.leadingAnchor constant:22], [right.trailingAnchor constraintEqualToAnchor:art.trailingAnchor constant:-22],
        [left.centerYAnchor constraintEqualToAnchor:art.centerYAnchor constant:-10], [right.centerYAnchor constraintEqualToAnchor:left.centerYAnchor],
        [disc.widthAnchor constraintEqualToConstant:66], [disc.heightAnchor constraintEqualToConstant:66],
        [disc.centerXAnchor constraintEqualToAnchor:art.centerXAnchor], [disc.centerYAnchor constraintEqualToAnchor:left.centerYAnchor],
        [caption.centerXAnchor constraintEqualToAnchor:art.centerXAnchor], [caption.bottomAnchor constraintEqualToAnchor:art.bottomAnchor constant:-14],
    ]];
    WQMSecurityPage *page = [self pageWithTitle:WQML(@"SECURITY_PAGE_1_TITLE", @"只有这台手机能打开")
                                           text:WQML(@"SECURITY_PAGE_1_TEXT", @"密钥分两半存在手机里，备份被拷走也读不出来。") art:art];
    page.reset = ^{ left.transform = right.transform = CGAffineTransformIdentity; left.alpha = right.alpha = 1;
                    disc.alpha = 0; disc.transform = CGAffineTransformMakeScale(0.4, 0.4); };
    page.play = ^{
        [UIView animateWithDuration:0.6 delay:0.5 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            left.transform = CGAffineTransformMakeTranslation(56, 0); right.transform = CGAffineTransformMakeTranslation(-56, 0);
            left.alpha = right.alpha = 0;
        } completion:nil];
        [UIView animateWithDuration:0.45 delay:0.85 usingSpringWithDamping:0.6 initialSpringVelocity:0.6 options:0 animations:^{
            disc.alpha = 1; disc.transform = CGAffineTransformIdentity;
        } completion:nil];
    };
    return page;
}

/// Segments turn green one by one; one turns red and is caught.
- (WQMSecurityPage *)blocksPage
{
    UIView *art = WQMRounded(UIColor.secondarySystemBackgroundColor, 20);
    UIStackView *row = [UIStackView new];
    row.spacing = 7;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    NSMutableArray<UILabel *> *blocks = [NSMutableArray new];
    for (NSInteger index = 0; index < 6; index++) {
        UILabel *block = [UILabel new];
        block.textAlignment = NSTextAlignmentCenter;
        block.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
        block.textColor = UIColor.whiteColor;
        block.layer.cornerRadius = 9;
        block.clipsToBounds = YES;
        [block.widthAnchor constraintEqualToConstant:34].active = YES;
        [block.heightAnchor constraintEqualToConstant:44].active = YES;
        [blocks addObject:block];
        [row addArrangedSubview:block];
    }
    UILabel *stamp = WQMTextLabel(WQML(@"SECURITY_BLOCKS_STAMP", @"发现改动，停止恢复"), 12.5, UIFontWeightSemibold, UIColor.systemRedColor);
    stamp.backgroundColor = [UIColor.systemRedColor colorWithAlphaComponent:0.14];
    stamp.layer.cornerRadius = 13;
    stamp.clipsToBounds = YES;
    UILabel *caption = WQMTextLabel(WQML(@"SECURITY_BLOCKS_CAPTION", @"恢复前逐段核对"), 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    for (UIView *view in @[row, stamp, caption]) { view.translatesAutoresizingMaskIntoConstraints = NO; [art addSubview:view]; }
    [NSLayoutConstraint activateConstraints:@[
        [row.centerXAnchor constraintEqualToAnchor:art.centerXAnchor], [row.topAnchor constraintEqualToAnchor:art.topAnchor constant:48],
        [stamp.centerXAnchor constraintEqualToAnchor:art.centerXAnchor], [stamp.topAnchor constraintEqualToAnchor:row.bottomAnchor constant:18],
        [stamp.heightAnchor constraintEqualToConstant:26], [stamp.widthAnchor constraintEqualToConstant:150],
        [caption.centerXAnchor constraintEqualToAnchor:art.centerXAnchor], [caption.bottomAnchor constraintEqualToAnchor:art.bottomAnchor constant:-14],
    ]];
    WQMSecurityPage *page = [self pageWithTitle:WQML(@"SECURITY_PAGE_2_TITLE", @"改动会被发现")
                                           text:WQML(@"SECURITY_PAGE_2_TEXT", @"每一段都带校验，改一个字节也不会写进 App。") art:art];
    page.reset = ^{
        for (UILabel *block in blocks) { block.backgroundColor = UIColor.tertiarySystemFillColor; block.text = @""; block.alpha = 1; block.transform = CGAffineTransformIdentity; }
        stamp.alpha = 0;
    };
    page.play = ^{
        for (NSUInteger index = 0; index < 4; index++) {
            UILabel *block = blocks[index];
            BOOL bad = index == 3;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((0.4 + index * 0.22) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [UIView transitionWithView:block duration:0.25 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
                    block.backgroundColor = bad ? UIColor.systemRedColor : UIColor.systemGreenColor;
                    block.text = bad ? @"✕" : @"✓";
                } completion:nil];
                if (bad) {
                    [UIView animateWithDuration:0.12 animations:^{ block.transform = CGAffineTransformMakeTranslation(0, -6); }
                                     completion:^(BOOL finished) {
                        [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.4 initialSpringVelocity:0.8 options:0
                                         animations:^{ block.transform = CGAffineTransformIdentity; } completion:nil];
                    }];
                    [UIView animateWithDuration:0.3 delay:0.35 options:0 animations:^{
                        stamp.alpha = 1; blocks[4].alpha = 0.3; blocks[5].alpha = 0.3;
                    } completion:nil];
                }
            });
        }
    };
    return page;
}

/// Neither the Files app nor iCloud backups hold a copy.
- (WQMSecurityPage *)hiddenPage
{
    UIView *art = WQMRounded(UIColor.secondarySystemBackgroundColor, 20);
    NSMutableArray<UIView *> *slots = [NSMutableArray new];
    UIView *(^box)(NSString *, NSInteger) = ^UIView *(NSString *title, NSInteger slotRow) {
        UIView *panel = WQMRounded(UIColor.tertiarySystemFillColor, 14);
        UILabel *name = WQMTextLabel(title, 12.5, UIFontWeightSemibold, UIColor.labelColor);
        name.textAlignment = NSTextAlignmentNatural;
        UIStackView *rows = [[UIStackView alloc] initWithArrangedSubviews:@[name]];
        rows.axis = UILayoutConstraintAxisVertical;
        rows.spacing = 5;
        for (NSInteger index = 0; index < 3; index++) {
            UILabel *row = [UILabel new];
            row.layer.cornerRadius = 5;
            row.clipsToBounds = YES;
            row.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
            row.textAlignment = NSTextAlignmentCenter;
            [row.heightAnchor constraintEqualToConstant:17].active = YES;
            row.backgroundColor = UIColor.quaternarySystemFillColor;
            if (index == slotRow) { row.text = WQML(@"SECURITY_HIDDEN_SLOT", @"备份"); [slots addObject:row]; }
            [rows addArrangedSubview:row];
        }
        rows.translatesAutoresizingMaskIntoConstraints = NO;
        [panel addSubview:rows];
        [NSLayoutConstraint activateConstraints:@[
            [rows.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:10], [rows.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-10],
            [rows.topAnchor constraintEqualToAnchor:panel.topAnchor constant:9], [rows.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-10],
            [panel.widthAnchor constraintEqualToConstant:128],
        ]];
        return panel;
    };
    UIView *files = box(WQML(@"SECURITY_HIDDEN_FILES", @"「文件」App"), 1), *cloud = box(WQML(@"SECURITY_HIDDEN_ICLOUD", @"iCloud 备份"), 2);
    UILabel *caption = WQMTextLabel(WQML(@"SECURITY_HIDDEN_CAPTION", @"默认两处都没有"), 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    for (UIView *view in @[files, cloud, caption]) { view.translatesAutoresizingMaskIntoConstraints = NO; [art addSubview:view]; }
    [NSLayoutConstraint activateConstraints:@[
        [files.leadingAnchor constraintEqualToAnchor:art.leadingAnchor constant:22], [files.topAnchor constraintEqualToAnchor:art.topAnchor constant:26],
        [cloud.trailingAnchor constraintEqualToAnchor:art.trailingAnchor constant:-22], [cloud.topAnchor constraintEqualToAnchor:files.topAnchor],
        [caption.centerXAnchor constraintEqualToAnchor:art.centerXAnchor], [caption.bottomAnchor constraintEqualToAnchor:art.bottomAnchor constant:-14],
    ]];
    WQMSecurityPage *page = [self pageWithTitle:WQML(@"SECURITY_PAGE_3_TITLE", @"默认不外露")
                                           text:WQML(@"SECURITY_PAGE_3_TEXT", @"不出现在「文件」App，也不随 iCloud 备份。需要时可在设置里打开。") art:art];
    page.reset = ^{ for (UIView *slot in slots) { slot.backgroundColor = UIColor.systemOrangeColor; ((UILabel *)slot).textColor = UIColor.whiteColor; slot.alpha = 1; } };
    page.play = ^{
        [UIView animateWithDuration:0.6 delay:0.6 options:0 animations:^{
            for (UIView *slot in slots) { slot.backgroundColor = UIColor.clearColor; ((UILabel *)slot).textColor = UIColor.tertiaryLabelColor; slot.alpha = 0.7; }
        } completion:nil];
    };
    return page;
}

/// The current data is copied aside before anything is restored: a copy flies across and lands as the kept copy.
- (UIView *)copyBox:(NSString *)symbol text:(NSString *)text tint:(UIColor *)tint fill:(UIColor *)fill
{
    UIView *box = WQMRounded(fill, 18);
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold]]];
    icon.tintColor = tint;
    UILabel *label = WQMTextLabel(text, 12.5, UIFontWeightSemibold, tint == UIColor.labelColor ? UIColor.labelColor : tint);
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, label]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 6;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:box.centerXAnchor], [stack.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToAnchor:box.widthAnchor constant:-8],
        [box.widthAnchor constraintEqualToConstant:96], [box.heightAnchor constraintEqualToConstant:84],
    ]];
    return box;
}

- (WQMSecurityPage *)copyPage
{
    UIView *art = WQMRounded(UIColor.secondarySystemBackgroundColor, 20);
    NSString *nowTitle = WQML(@"SECURITY_COPY_NOW", @"当前数据");
    UIView *now = [self copyBox:@"square.stack.3d.up.fill" text:nowTitle tint:UIColor.labelColor fill:UIColor.tertiarySystemFillColor];
    UIView *ghost = [self copyBox:@"square.stack.3d.up.fill" text:nowTitle tint:UIColor.labelColor fill:UIColor.tertiarySystemFillColor];
    UIView *copy = [self copyBox:@"checkmark.shield.fill" text:WQML(@"SECURITY_COPY_SAVED", @"自动留底") tint:UIColor.systemGreenColor
                            fill:[UIColor.systemGreenColor colorWithAlphaComponent:0.15]];
    UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.right"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightBold]]];
    arrow.tintColor = UIColor.tertiaryLabelColor;
    UILabel *caption = WQMTextLabel(WQML(@"SECURITY_COPY_CAPTION", @"恢复之前先存一份"), 12, UIFontWeightRegular, UIColor.tertiaryLabelColor);
    for (UIView *view in @[arrow, now, copy, ghost, caption]) { view.translatesAutoresizingMaskIntoConstraints = NO; [art addSubview:view]; }
    [NSLayoutConstraint activateConstraints:@[
        [now.trailingAnchor constraintEqualToAnchor:arrow.leadingAnchor constant:-18],
        [copy.leadingAnchor constraintEqualToAnchor:arrow.trailingAnchor constant:18],
        [arrow.centerXAnchor constraintEqualToAnchor:art.centerXAnchor],
        [now.centerYAnchor constraintEqualToAnchor:art.centerYAnchor constant:-12], [copy.centerYAnchor constraintEqualToAnchor:now.centerYAnchor],
        [arrow.centerYAnchor constraintEqualToAnchor:now.centerYAnchor],
        [ghost.centerXAnchor constraintEqualToAnchor:now.centerXAnchor], [ghost.centerYAnchor constraintEqualToAnchor:now.centerYAnchor],
        [caption.centerXAnchor constraintEqualToAnchor:art.centerXAnchor], [caption.bottomAnchor constraintEqualToAnchor:art.bottomAnchor constant:-14],
    ]];
    WQMSecurityPage *page = [self pageWithTitle:WQML(@"SECURITY_PAGE_4_TITLE", @"恢复前先留底")
                                           text:WQML(@"SECURITY_PAGE_4_TEXT", @"恢复前自动保存当前数据，失败会退回原样。") art:art];
    page.reset = ^{
        ghost.alpha = 0; ghost.transform = CGAffineTransformIdentity;
        copy.alpha = 0; copy.transform = CGAffineTransformMakeScale(0.85, 0.85);
        arrow.tintColor = UIColor.tertiaryLabelColor; arrow.transform = CGAffineTransformIdentity;
    };
    page.play = ^{
        CGFloat distance = copy.center.x - now.center.x;
        [UIView animateWithDuration:0.2 delay:0.4 options:0 animations:^{ ghost.alpha = 0.9; } completion:nil];
        [UIView animateWithDuration:0.7 delay:0.55 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            ghost.transform = CGAffineTransformMakeTranslation(distance, -6);
            arrow.transform = CGAffineTransformMakeTranslation(4, 0);
        } completion:nil];
        [UIView animateWithDuration:0.25 delay:1.2 options:0 animations:^{ ghost.alpha = 0; } completion:nil];
        [UIView animateWithDuration:0.5 delay:1.15 usingSpringWithDamping:0.6 initialSpringVelocity:0.6 options:0 animations:^{
            copy.alpha = 1; copy.transform = CGAffineTransformIdentity;
            arrow.tintColor = UIColor.systemGreenColor; arrow.transform = CGAffineTransformIdentity;
        } completion:nil];
    };
    return page;
}

/// Three things to keep in mind, sliding in.
- (WQMSecurityPage *)mindPage
{
    UIView *art = WQMRounded(UIColor.secondarySystemBackgroundColor, 20);
    NSArray<NSString *> *lines = @[WQML(@"SECURITY_MIND_1", @"换手机或重签名，要用恢复密码"),
                                   WQML(@"SECURITY_MIND_2", @"删除 WQManager 会删掉备份"),
                                   WQML(@"SECURITY_MIND_3", @"没有锁屏密码时，保护会变弱")];
    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSMutableArray<UIView *> *rows = [NSMutableArray new];
    [lines enumerateObjectsUsingBlock:^(NSString *line, NSUInteger index, BOOL *stop) {
        UIView *row = WQMRounded([UIColor.systemOrangeColor colorWithAlphaComponent:0.13], 13);
        UILabel *badge = WQMTextLabel([NSString stringWithFormat:@"%lu", (unsigned long)index + 1], 12, UIFontWeightBold, UIColor.whiteColor);
        badge.backgroundColor = UIColor.systemOrangeColor;
        badge.layer.cornerRadius = 10;
        badge.clipsToBounds = YES;
        UILabel *text = WQMTextLabel(line, 13.5, UIFontWeightRegular, UIColor.labelColor);
        text.textAlignment = NSTextAlignmentNatural;
        for (UIView *view in @[badge, text]) { view.translatesAutoresizingMaskIntoConstraints = NO; [row addSubview:view]; }
        [NSLayoutConstraint activateConstraints:@[
            [badge.widthAnchor constraintEqualToConstant:20], [badge.heightAnchor constraintEqualToConstant:20],
            [badge.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:11], [badge.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [text.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:9], [text.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-11],
            [text.topAnchor constraintEqualToAnchor:row.topAnchor constant:10], [text.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-10],
        ]];
        [rows addObject:row];
        [stack addArrangedSubview:row];
    }];
    [art addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:art.leadingAnchor constant:16], [stack.trailingAnchor constraintEqualToAnchor:art.trailingAnchor constant:-16],
        [stack.centerYAnchor constraintEqualToAnchor:art.centerYAnchor],
    ]];
    WQMSecurityPage *page = [self pageWithTitle:WQML(@"SECURITY_PAGE_5_TITLE", @"需要留意")
                                           text:WQML(@"SECURITY_PAGE_5_TEXT", @"建议设置恢复密码，并开启面容 ID 验证。") art:art];
    page.reset = ^{ for (UIView *row in rows) { row.alpha = 0; row.transform = CGAffineTransformMakeTranslation(-10, 0); } };
    page.play = ^{
        [rows enumerateObjectsUsingBlock:^(UIView *row, NSUInteger index, BOOL *stop) {
            [UIView animateWithDuration:0.45 delay:0.3 + index * 0.25 options:UIViewAnimationOptionCurveEaseOut animations:^{
                row.alpha = 1; row.transform = CGAffineTransformIdentity;
            } completion:nil];
        }];
    };
    return page;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *title = WQMTextLabel(WQML(@"SECURITY_TITLE", @"加密如何保护数据"), 22, UIFontWeightBold, UIColor.labelColor);
    _title = title;
    title.textAlignment = NSTextAlignmentNatural;
    UIButton *close = [UIButton systemButtonWithImage:[UIImage systemImageNamed:@"xmark"] target:self action:@selector(done)];
    close.tintColor = UIColor.secondaryLabelColor;
    close.backgroundColor = UIColor.tertiarySystemFillColor;
    close.layer.cornerRadius = 18;
    close.accessibilityLabel = WQML(@"CLOSE", @"关闭");

    _pager = [UIScrollView new];
    _pager.pagingEnabled = YES;
    _pager.showsHorizontalScrollIndicator = NO;
    _pager.delegate = self;
    _pages = @[self.keyPage, self.blocksPage, self.hiddenPage, self.copyPage, self.mindPage];
    UIStackView *strip = [[UIStackView alloc] initWithArrangedSubviews:_pages];
    strip.translatesAutoresizingMaskIntoConstraints = NO;
    [_pager addSubview:strip];

    _dots = [UIPageControl new];
    _dots.numberOfPages = (NSInteger)_pages.count;
    _dots.currentPageIndicatorTintColor = UIColor.labelColor;
    _dots.pageIndicatorTintColor = UIColor.tertiarySystemFillColor;
    [_dots addTarget:self action:@selector(dotChanged) forControlEvents:UIControlEventValueChanged];

    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.title = WQML(@"SECURITY_OK", @"知道了");
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.baseBackgroundColor = WQMTheme.inverseSurfaceColor;
    configuration.baseForegroundColor = WQMTheme.inverseTextColor;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(16, 20, 16, 20);
    UIButton *ok = [UIButton buttonWithConfiguration:configuration primaryAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [self done];
    }]];
    _ok = ok;

    for (UIView *view in @[title, close, _pager, _dots, ok]) { view.translatesAutoresizingMaskIntoConstraints = NO; [self.view addSubview:view]; }
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20], [title.topAnchor constraintEqualToAnchor:safe.topAnchor constant:24],
        [close.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20], [close.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [close.widthAnchor constraintEqualToConstant:36], [close.heightAnchor constraintEqualToConstant:36],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:close.leadingAnchor constant:-12],
        [_pager.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor], [_pager.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_pager.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:16],
        [_pager.bottomAnchor constraintEqualToAnchor:_dots.topAnchor constant:-4],
        [strip.leadingAnchor constraintEqualToAnchor:_pager.contentLayoutGuide.leadingAnchor],
        [strip.trailingAnchor constraintEqualToAnchor:_pager.contentLayoutGuide.trailingAnchor],
        [strip.topAnchor constraintEqualToAnchor:_pager.contentLayoutGuide.topAnchor],
        [strip.bottomAnchor constraintEqualToAnchor:_pager.contentLayoutGuide.bottomAnchor],
        [strip.heightAnchor constraintEqualToAnchor:_pager.frameLayoutGuide.heightAnchor],
        [_dots.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_dots.bottomAnchor constraintEqualToAnchor:ok.topAnchor constant:-10],
        [ok.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20], [ok.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [ok.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
    ]];
    for (UIView *page in _pages) [page.widthAnchor constraintEqualToAnchor:_pager.frameLayoutGuide.widthAnchor].active = YES;
    _pagerHeight = [_pager.heightAnchor constraintEqualToConstant:[self pagerHeightForWidth:CGRectGetWidth(self.view.bounds)]];
    _pagerHeight.priority = UILayoutPriorityDefaultHigh;   // gives way when the screen is too short
    _pagerHeight.active = YES;
}

static CGFloat WQMFitHeight(UIView *view, CGFloat width)
{
    return [view systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
               withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
}

/// The tallest page, so every page fits and the sheet does not jump while paging.
- (CGFloat)pagerHeightForWidth:(CGFloat)width
{
    CGFloat tallest = 0;
    for (WQMSecurityPage *page in _pages) tallest = MAX(tallest, WQMFitHeight(page.content, width - 40) + 8);
    return ceil(tallest + 4);
}

- (CGFloat)fittingHeightWithin:(CGFloat)maximum
{
    [self loadViewIfNeeded];
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) width = CGRectGetWidth(self.presentingViewController.view.bounds);
    CGFloat pager = [self pagerHeightForWidth:width];
    _pagerHeight.constant = pager;
    // title top 24 + title + 16 + pager + 4 + dots + 10 + button + 16
    CGFloat height = 24 + WQMFitHeight(_title, width - 96) + 16 + pager + 4 + _dots.intrinsicContentSize.height + 10
                   + _ok.intrinsicContentSize.height + 16;
    return MIN(ceil(height), maximum);
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    NSInteger first = 0;
#if DEBUG
    if (getenv("WQM_UI_SECURITY_PAGE")) first = MIN(MAX(atoi(getenv("WQM_UI_SECURITY_PAGE")), 0), (int)_pages.count - 1);
#endif
    [self.view layoutIfNeeded];
    [self showPage:first animated:NO];
    [self restartTimer];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
}

- (void)restartTimer
{
    [_timer invalidate];
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:4.8 repeats:YES block:^(__unused NSTimer *timer) {
        typeof(self) self = weakSelf;
        if (self) [self showPage:(self->_current + 1) % (NSInteger)self->_pages.count animated:YES];
    }];
}

- (void)showPage:(NSInteger)index animated:(BOOL)animated
{
    _current = index;
    _dots.currentPage = index;
    [_pager setContentOffset:CGPointMake(index * CGRectGetWidth(_pager.bounds), 0) animated:animated];
    [self playCurrent];
}

/// Each page plays its illustration when it comes into view; with Reduce Motion it shows the end state.
- (void)playCurrent
{
    WQMSecurityPage *page = _pages[(NSUInteger)_current];
    if (page.reset) page.reset();
    if (!page.play) return;
    if (WQMTheme.shouldReduceMotion) {
        [UIView performWithoutAnimation:^{ page.play(); }];
        [page.layer removeAllAnimations];
        for (UIView *view in page.art.subviews) [view.layer removeAllAnimations];
        return;
    }
    page.play();
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView
{
    NSInteger index = (NSInteger)lround(scrollView.contentOffset.x / MAX(CGRectGetWidth(scrollView.bounds), 1));
    if (index != _current) {
        _current = index;
        _dots.currentPage = index;
        [self playCurrent];
    }
    [self restartTimer];
}

- (void)dotChanged
{
    [self showPage:_dots.currentPage animated:YES];
    [self restartTimer];
}

- (void)done
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
