//
//  WQMMoveCopyConflictViewController.m
//  WQManager
//

#import "WQMMoveCopyConflictViewController.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

@implementation WQMMoveCopyConflictViewController {
    WQMMoveCopyConflict *_conflict;
    WQMMoveCopyMode _mode;
    NSUInteger _remaining;
    NSString *_keepBothName;
    WQMMoveCopyConflictAnswer _answer;
    UISwitch *_applyToRest;
}

- (instancetype)initWithConflict:(WQMMoveCopyConflict *)conflict
                            mode:(WQMMoveCopyMode)mode
                       remaining:(NSUInteger)remaining
                    keepBothName:(NSString *)keepBothName
                          answer:(WQMMoveCopyConflictAnswer)answer
{
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _conflict = conflict;
        _mode = mode;
        _remaining = remaining;
        _keepBothName = [keepBothName copy];
        _answer = [answer copy];
        // An answer is needed: swiping the sheet away would leave the flow hanging.
        self.modalInPresentation = YES;
    }
    return self;
}

- (UIButton *)optionWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                       symbol:(NSString *)symbol
                   resolution:(WQMMoveCopyResolution)resolution
                   identifier:(NSString *)identifier
{
    UIButtonConfiguration *configuration = [UIButtonConfiguration grayButtonConfiguration];
    configuration.title = title;
    configuration.subtitle = subtitle;
    configuration.image = [UIImage systemImageNamed:symbol];
    configuration.imagePadding = 12;
    configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(12, 14, 12, 14);
    configuration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    __weak typeof(self) weakSelf = self;
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:
        [UIAction actionWithHandler:^(__unused UIAction *action) { [weakSelf finish:NO resolution:resolution]; }]];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.accessibilityIdentifier = identifier;
    return button;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = WQMTheme.canvasColor;
    self.view.accessibilityIdentifier = @"movecopy.conflict";
    BOOL move = _mode == WQMMoveCopyModeMove;
    NSString *name = _conflict.subpath.lastPathComponent;

    UILabel *title = [UILabel new];
    title.text = [NSString stringWithFormat:WQML(@"MOVE_CONFLICT_TITLE", @"「%@」已存在"), name];
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    UILabel *message = [UILabel new];
    NSString *where = _conflict.subpath.stringByDeletingLastPathComponent;
    NSString *kind = _conflict.destinationIsDirectory ? WQML(@"MOVE_CONFLICT_FOLDER", @"文件夹")
                                                      : WQML(@"MOVE_CONFLICT_FILE", @"文件");
    message.text = where.length
        ? [NSString stringWithFormat:WQML(@"MOVE_CONFLICT_MESSAGE_IN", @"合并「%@」时，目标里已经有同名的%@。"), where, kind]
        : [NSString stringWithFormat:WQML(@"MOVE_CONFLICT_MESSAGE", @"目标文件夹里已经有同名的%@。"), kind];
    message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    message.adjustsFontForContentSizeCategory = YES;
    message.textColor = WQMTheme.textSecondaryColor;
    message.numberOfLines = 0;

    if (_conflict.destinationHoldsSource) {
        // Replacing would put the source itself into the bin; merging would move it into its own folder.
        message.text = [message.text stringByAppendingFormat:@"\n%@",
            WQML(@"MOVE_CONFLICT_HOLDS_SOURCE", @"这个同名项目就是它自己或它所在的文件夹，所以不能替换或合并。")];
    }

    NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObjects:title, message, nil];
    if (_conflict.canReplace) {
        [rows addObject:[self optionWithTitle:WQML(@"MOVE_CONFLICT_REPLACE", @"替换")
                                     subtitle:WQML(@"MOVE_CONFLICT_REPLACE_DETAIL", @"原来的移入空间透镜回收站，可以找回")
                                       symbol:@"arrow.triangle.2.circlepath"
                                   resolution:WQMMoveCopyResolutionReplace
                                   identifier:@"movecopy.conflict.replace"]];
    }
    [rows addObject:[self optionWithTitle:WQML(@"MOVE_CONFLICT_KEEP_BOTH", @"保留两者")
                                 subtitle:[NSString stringWithFormat:WQML(@"MOVE_CONFLICT_KEEP_BOTH_DETAIL",
                                                                          @"新的改名为「%@」"), _keepBothName]
                                   symbol:@"plus.square.on.square"
                               resolution:WQMMoveCopyResolutionKeepBoth
                               identifier:@"movecopy.conflict.keepBoth"]];
    if (_conflict.canMerge) {
        [rows addObject:[self optionWithTitle:WQML(@"MOVE_CONFLICT_MERGE", @"合并")
                                     subtitle:move ? WQML(@"MOVE_CONFLICT_MERGE_DETAIL",
                                                          @"把里面的内容放进已有的文件夹，同名的再逐个询问")
                                                   : WQML(@"COPY_CONFLICT_MERGE_DETAIL",
                                                          @"把里面的内容复制进已有的文件夹，同名的再逐个询问")
                                       symbol:@"folder"
                                   resolution:WQMMoveCopyResolutionMerge
                                   identifier:@"movecopy.conflict.merge"]];
    }
    [rows addObject:[self optionWithTitle:WQML(@"MOVE_CONFLICT_SKIP", @"跳过")
                                 subtitle:move ? WQML(@"MOVE_CONFLICT_SKIP_DETAIL", @"这一项留在原处")
                                               : WQML(@"COPY_CONFLICT_SKIP_DETAIL", @"这一项不复制")
                                   symbol:@"arrow.turn.up.right"
                               resolution:WQMMoveCopyResolutionSkip
                               identifier:@"movecopy.conflict.skip"]];

    if (_remaining > 0) {
        UILabel *applyLabel = [UILabel new];
        applyLabel.text = [NSString stringWithFormat:WQML(@"MOVE_CONFLICT_APPLY_REST", @"其余 %lu 个冲突也这样处理"),
                           (unsigned long)_remaining];
        applyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        applyLabel.adjustsFontForContentSizeCategory = YES;
        applyLabel.numberOfLines = 0;
        _applyToRest = [UISwitch new];
        _applyToRest.accessibilityIdentifier = @"movecopy.conflict.applyToRest";
        _applyToRest.accessibilityLabel = applyLabel.text;
        UIStackView *apply = [[UIStackView alloc] initWithArrangedSubviews:@[applyLabel, _applyToRest]];
        apply.alignment = UIStackViewAlignmentCenter;
        apply.spacing = 12;
        [rows addObject:apply];
    }

    UIButtonConfiguration *cancelConfiguration = [UIButtonConfiguration plainButtonConfiguration];
    cancelConfiguration.title = move ? WQML(@"MOVE_CONFLICT_CANCEL", @"取消移动") : WQML(@"COPY_CONFLICT_CANCEL", @"取消复制");
    cancelConfiguration.baseForegroundColor = WQMTheme.dangerColor;
    __weak typeof(self) weakSelf = self;
    UIButton *cancel = [UIButton buttonWithConfiguration:cancelConfiguration primaryAction:
        [UIAction actionWithHandler:^(__unused UIAction *action) {
            [weakSelf finish:YES resolution:WQMMoveCopyResolutionSkip];
        }]];
    cancel.accessibilityIdentifier = @"movecopy.conflict.cancel";
    [rows addObject:cancel];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    [stack setCustomSpacing:16 afterView:message];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = NO;
    [scroll addSubview:stack];
    [self.view addSubview:scroll];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20],
    ]];
}

- (void)finish:(BOOL)cancelled resolution:(WQMMoveCopyResolution)resolution
{
    WQMMoveCopyConflictAnswer answer = _answer;
    _answer = nil;
    BOOL applyToRest = _applyToRest.isOn;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        if (answer) answer(cancelled, resolution, applyToRest);
    }];
}

@end
