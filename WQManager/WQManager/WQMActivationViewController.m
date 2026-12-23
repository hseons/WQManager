#import "WQMActivationViewController.h"
#import "WQMLanguageManager.h"
#import "WQMSandboxTokenStore.h"
#import "WQMSettingsCell.h"
#import "WQMTheme.h"

typedef NS_ENUM(NSInteger, WQMActivationSection) {
    WQMActivationSectionHelper = 0,
    WQMActivationSectionImport,
    WQMActivationSectionPaths,
    WQMActivationSectionLinks,
};

@interface WQMActivationViewController ()
@property (nonatomic, copy) NSArray<NSString *> *activePaths;
@property (nonatomic, assign) BOOL canClear;
@property (nonatomic, weak) UIView *toast;
@property (nonatomic, assign) BOOL working;
@end

@implementation WQMActivationViewController

- (instancetype)init
{
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = WQML(@"ACTIVATION_TITLE", @"沙盒 Token");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    UIBarButtonItem *help = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"info.circle"]
        style:UIBarButtonItemStylePlain target:self action:@selector(showHelp)];
    help.accessibilityLabel = WQML(@"ACTIVATION_HELP", @"使用说明");
    help.accessibilityIdentifier = @"activation.help";
    self.navigationItem.rightBarButtonItem = help;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [self.tableView registerClass:WQMSettingsCell.class forCellReuseIdentifier:@"activation"];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self refreshPaths];
}

- (void)refreshPaths
{
    WQMSandboxTokenStore *store = WQMSandboxTokenStore.sharedStore;
    self.activePaths = store.activePaths;
    self.canClear = self.activePaths.count || store.tokens.count;
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return self.activePaths.count ? 4 : 3;
}

- (WQMActivationSection)sectionAtIndex:(NSInteger)index
{
    if (!self.activePaths.count && index == WQMActivationSectionPaths) return WQMActivationSectionLinks;
    return (WQMActivationSection)index;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch ([self sectionAtIndex:section]) {
        case WQMActivationSectionHelper: return 1;
        case WQMActivationSectionImport: return self.canClear ? 2 : 1;
        case WQMActivationSectionPaths: return self.activePaths.count;
        case WQMActivationSectionLinks: return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    switch ([self sectionAtIndex:section]) {
        case WQMActivationSectionHelper: return WQML(@"ACTIVATION_SECTION_HELPER", @"激活助手");
        case WQMActivationSectionImport: return WQML(@"ACTIVATION_SECTION_IMPORT", @"导入 Token");
        case WQMActivationSectionPaths: return WQML(@"ACTIVATION_SECTION_PATHS", @"已激活路径");
        case WQMActivationSectionLinks: return WQML(@"ACTIVATION_SECTION_LINKS", @"相关项目");
    }
    return nil;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section
{
    WQMStyleSettingsHeader(view, tableView, section, [self tableView:tableView titleForHeaderInSection:section]);
}

- (void)showHelp
{
    NSString *message = WQML(@"ACTIVATION_HELP_BODY", @"Token 涵盖 App 容器、Media 和 Library 三个根目录。\n\n助手的 App ID 需与描述文件一致，目标 App 的 Bundle ID 不限。\n\n导入仅影响 hotd0g 访问。分享扩展、App Group 和私有权限仍取决于目标 App 的签名。");
    [self showAlertWithTitle:WQML(@"ACTIVATION_HELP", @"使用说明") message:message];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    WQMSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:@"activation" forIndexPath:indexPath];
    NSString *title = nil, *detail = nil, *symbol = nil;
    UIImage *image = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryView = nil;
    cell.titleLabel.textColor = UIColor.labelColor;

    switch ([self sectionAtIndex:indexPath.section]) {
        case WQMActivationSectionHelper:
            title = WQML(@"ACTIVATION_GENERATE", @"生成并复制 Token");
            detail = WQML(@"ACTIVATION_GENERATE_DESC", @"自动复制到剪贴板");
            symbol = @"key.horizontal";
            if (self.working) {
                UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
                    initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
                [spinner startAnimating];
                cell.accessoryView = spinner;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
            break;
        case WQMActivationSectionImport:
            if (indexPath.row == 0) {
                title = WQML(@"ACTIVATION_IMPORT_CLIPBOARD", @"从剪贴板导入");
                detail = WQML(@"ACTIVATION_IMPORT_DESC", @"支持一次导入多个 Token");
                symbol = @"doc.on.clipboard";
            } else {
                title = WQML(@"ACTIVATION_CLEAR", @"清除已导入 Token");
                cell.titleLabel.textColor = WQMTheme.dangerColor;
                symbol = @"trash";
                image = [[UIImage systemImageNamed:symbol] imageWithTintColor:WQMTheme.dangerColor
                    renderingMode:UIImageRenderingModeAlwaysOriginal];
            }
            break;
        case WQMActivationSectionPaths:
            title = self.activePaths[(NSUInteger)indexPath.row];
            detail = WQML(@"ACTIVATION_PATH_ACTIVE", @"可读写");
            symbol = @"checkmark.shield.fill";
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        case WQMActivationSectionLinks:
            title = @"blobswap";
            detail = @"YangJiiii";
            image = [UIImage imageNamed:@"GitHubMark"];
            symbol = @"arrow.up.right.square";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
    }

    cell.titleLabel.text = title;
    [cell setDetail:detail animated:NO];
    [cell setSymbol:symbol image:image animated:NO];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    switch ([self sectionAtIndex:indexPath.section]) {
        case WQMActivationSectionHelper:
            if (!self.working) [self generateTokens];
            break;
        case WQMActivationSectionImport:
            if (indexPath.row == 0) {
                [self importFromClipboard];
            } else if (self.canClear) {
                [self confirmClear];
            }
            break;
        case WQMActivationSectionPaths:
            break;
        case WQMActivationSectionLinks:
            [self openURL:@"https://github.com/YangJiiii/blobswap"];
            break;
    }
}

- (void)generateTokens
{
    self.working = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary<NSString *, id> *result = [WQMSandboxTokenStore.sharedStore issueActivationTokens];
        dispatch_async(dispatch_get_main_queue(), ^{
            WQMActivationViewController *self = weakSelf;
            if (!self) return;
            self.working = NO;
            [self refreshPaths];
            NSArray<NSString *> *tokens = result[@"tokens"];
            NSArray<NSString *> *failed = result[@"failed"];
            if (tokens.count) {
                UIPasteboard.generalPasteboard.string = result[@"text"];
                NSString *message = [NSString stringWithFormat:
                    WQML(@"ACTIVATION_GENERATE_SUCCESS", @"已生成并复制 %lu 个 Token。你可以在 Facet 或其他支持的 App 中从剪贴板导入。"),
                    (unsigned long)tokens.count];
                if (failed.count) {
                    message = [message stringByAppendingFormat:@"\n\n%@",
                        [failed componentsJoinedByString:@"\n"]];
                }
                if (failed.count) [self showMessage:message];
                else [self showSuccess:message];
            } else {
                NSString *detail = failed.count ? [failed componentsJoinedByString:@"\n"] : nil;
                [self showMessage:[NSString stringWithFormat:
                    WQML(@"ACTIVATION_GENERATE_FAILED", @"没有生成 Token。助手需要先能连接 hotd0g：%@"),
                    detail ?: WQML(@"ACTIVATION_UNKNOWN_ERROR", @"未知错误")]];
            }
        });
    });
}

- (void)importFromClipboard
{
    NSString *raw = UIPasteboard.generalPasteboard.string;
    if (!raw.length) {
        [self showMessage:WQML(@"ACTIVATION_CLIPBOARD_EMPTY", @"剪贴板是空的。")];
        return;
    }
    NSDictionary<NSString *, id> *result = [WQMSandboxTokenStore.sharedStore importTokens:raw];
    NSUInteger consumed = [result[@"consumed"] unsignedIntegerValue];
    NSUInteger rejected = [result[@"rejected"] unsignedIntegerValue];
    [self refreshPaths];
    if (consumed) {
        NSString *message = [NSString stringWithFormat:
            WQML(@"ACTIVATION_IMPORT_SUCCESS", @"已导入并激活 %lu 个 Token。"), (unsigned long)consumed];
        if (rejected) {
            message = [message stringByAppendingFormat:@"\n%@",
                [NSString stringWithFormat:WQML(@"ACTIVATION_IMPORT_REJECTED", @"另有 %lu 个 Token 无效或已过期。"),
                 (unsigned long)rejected]];
        }
        if (rejected) [self showMessage:message];
        else [self showSuccess:message];
    } else {
        [self showMessage:WQML(@"ACTIVATION_IMPORT_FAILED", @"没有可用的 Token；请重新生成后再粘贴。")];
    }
}

- (void)confirmClear
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:
        WQML(@"ACTIVATION_CLEAR_TITLE", @"清除导入的 Token？")
        message:WQML(@"ACTIVATION_CLEAR_BODY", @"会立即撤销当前进程的沙盒扩展，并删除已保存的 Token。")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"ACTIVATION_CLEAR", @"清除已导入 Token")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        [WQMSandboxTokenStore.sharedStore clear];
        [weakSelf refreshPaths];
        [weakSelf showSuccess:WQML(@"ACTIVATION_CLEARED", @"已清除 Token。")];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showSuccess:(NSString *)message
{
    if (!self.viewIfLoaded.window) return;
    [self.toast removeFromSuperview];
    [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];
    UIView *toast = [UIView new];
    toast.backgroundColor = WQMTheme.inverseSurfaceColor;
    toast.layer.cornerRadius = WQMTheme.mediumRadius;
    toast.userInteractionEnabled = NO;
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = WQMMakeLabel(WQMScaledFont(14, UIFontWeightMedium, UIFontTextStyleSubheadline, 22),
                                  WQMTheme.inverseTextColor, 0);
    label.text = message;
    label.textAlignment = NSTextAlignmentCenter;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [toast addSubview:label];
    [self.tableView addSubview:toast];
    self.toast = toast;
    UILayoutGuide *frame = self.tableView.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [toast.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor],
        [toast.widthAnchor constraintLessThanOrEqualToAnchor:frame.widthAnchor constant:-40],
        [toast.widthAnchor constraintLessThanOrEqualToConstant:420],
        [toast.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor constant:-self.tableView.adjustedContentInset.bottom - 16],
        [label.topAnchor constraintEqualToAnchor:toast.topAnchor constant:12],
        [label.bottomAnchor constraintEqualToAnchor:toast.bottomAnchor constant:-12],
        [label.leadingAnchor constraintEqualToAnchor:toast.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:toast.trailingAnchor constant:-16],
    ]];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
    [UIView animateWithDuration:0.2 delay:message.length > 28 ? 4 : 2 options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ toast.alpha = 0; }
                     completion:^(__unused BOOL finished) { [toast removeFromSuperview]; }];
}

- (void)showMessage:(NSString *)message
{
    [self showAlertWithTitle:self.title message:message];
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message
{
    [self.toast removeFromSuperview];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                    message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)openURL:(NSString *)string
{
    NSURL *url = [NSURL URLWithString:string];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

@end
