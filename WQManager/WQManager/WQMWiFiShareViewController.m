#import "WQMWiFiShareViewController.h"
#import "WQMBackupFileRecovery.h"
#import "WQMLanguageManager.h"
#import "WQMMigrationTransfer.h"
#import "WQMTheme.h"
#import "WQMWiFiShareSession.h"
#import <CoreImage/CoreImage.h>

@implementation WQMWiFiShareViewController {
    NSURL *_file;
    NSURL *_link;
    NSString *_migrationDigest;
    NSData *_transferKey;
    NSString *_migrationCode;
    NSString *_name;
    NSString *_size;
    NSString *_status;
    UIImage *_qr;
    WQMWiFiShareSession *_session;
    BOOL _copied;
    BOOL _keepsScreenAwake;
}

- (instancetype)initWithStagedFile:(NSURL *)file
{
    return [self initWithFile:file migrationDigest:nil transferKey:nil];
}

- (instancetype)initWithStagedFile:(NSURL *)file migrationDigest:(NSString *)digest transferKey:(NSData *)transferKey
{
    return [self initWithFile:file migrationDigest:digest transferKey:transferKey];
}

- (instancetype)initWithFile:(NSURL *)file migrationDigest:(nullable NSString *)digest transferKey:(nullable NSData *)transferKey
{
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _file = file;
        _migrationDigest = [digest copy];
        _transferKey = [transferKey copy];
        _name = digest ? file.lastPathComponent.stringByDeletingPathExtension : file.lastPathComponent;
        if (digest) self.preferredContentSize = CGSizeMake(540, 700);
        NSNumber *size = nil;
        if ([file getResourceValue:&size forKey:NSURLFileSizeKey error:nil]) _size = WQMFormatBytes(size.unsignedLongLongValue);
        self.hidesBottomBarWhenPushed = YES;
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = _migrationDigest ? WQML(@"MIGRATION_SEND", @"Wi‑Fi 迁移") : WQML(@"WIFI_SHARE", @"Wi‑Fi 分享");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (_migrationDigest) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:WQML(@"DONE", @"完成")
            style:UIBarButtonItemStylePlain target:self action:@selector(closeMigration)];
    }
    self.tableView.accessibilityIdentifier = @"wifi.share";
    self.tableView.backgroundColor = WQMTheme.canvasColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didEnterBackground:)
                                               name:UIApplicationDidEnterBackgroundNotification object:nil];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (!_file || _session) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
        return;
    }
    _session = [[WQMWiFiShareSession alloc] initWithFile:_file];
    __weak typeof(self) weakSelf = self;
    [_session startWithUpdate:^(NSURL *link, NSString *message) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !self->_session) return;
        if (link) {
            if (self->_migrationDigest) {
                self->_migrationCode = [WQMMigrationCode codeWithDownloadURL:link digest:self->_migrationDigest transferKey:self->_transferKey];
                if (!self->_migrationCode) {
                    [self endSession:WQML(@"MIGRATION_NETWORK_SCOPE", @"此网络地址不适合迁移，请切换到私有 Wi‑Fi 后重试。")];
                    return;
                }
            }
            if (!UIApplication.sharedApplication.idleTimerDisabled) {
                UIApplication.sharedApplication.idleTimerDisabled = YES;
                self->_keepsScreenAwake = YES;
            }
            self->_link = link;
            self->_qr = [self QRImageForText:self->_migrationCode ?: link.absoluteString];
            [self.tableView reloadData];
        } else {
            [self endSession:message];
        }
    }];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
}

- (void)closeMigration
{
    [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)didEnterBackground:(NSNotification *)notification
{
    [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_session stop];
    [WQMBackupFileRecovery removeStagedFile:_file];
    if (_keepsScreenAwake) UIApplication.sharedApplication.idleTimerDisabled = NO;
}

- (void)endSession:(NSString *)message
{
    if (!_file && !_session) return;
    [_session stop];
    _session = nil;
    if (_keepsScreenAwake) {
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        _keepsScreenAwake = NO;
    }
    [WQMBackupFileRecovery removeStagedFile:_file];
    _file = nil;
    _link = nil;
    _migrationCode = nil;
    _qr = nil;
    _status = message;
    [self.tableView reloadData];
}

- (UIImage *)QRImageForText:(NSString *)text
{
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *code = filter.outputImage;
    if (!code) return nil;
    CIImage *scaled = [code imageByApplyingTransform:CGAffineTransformMakeScale(8, 8)];
    CGImageRef image = [[CIContext contextWithOptions:nil] createCGImage:scaled fromRect:scaled.extent];
    if (!image) return nil;
    UIImage *result = [UIImage imageWithCGImage:image];
    CGImageRelease(image);
    return result;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (section == 0) return 1;
    if (_link) return _qr ? 3 : 2;
    return _session || _file ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (section == 1 && _migrationDigest && _link) {
        return WQML(@"MIGRATION_SCAN_INSTRUCTION", @"在新设备上打开「备份 → 导入备份 → 接收备份」，扫描此码。");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section != 1 || !_file) return nil;
    if (_migrationDigest) return WQML(@"MIGRATION_SEND_HINT", @"请保持本页打开。迁移码 15 分钟后失效，传输未加密，请使用信任的 Wi‑Fi。");
    return WQML(@"WIFI_INSTRUCTIONS", @"接收设备连接同一 Wi‑Fi 后，可扫码或在浏览器打开链接。链接 15 分钟后失效，离开本页也会停止分享。HTTP 传输未加密，请在信任的网络使用。");
}

- (UITableViewCell *)QRCodeCell
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIImageView *code = [[UIImageView alloc] initWithImage:_qr];
    code.translatesAutoresizingMaskIntoConstraints = NO;
    code.contentMode = UIViewContentModeScaleAspectFit;
    code.layer.magnificationFilter = kCAFilterNearest;
    code.layer.minificationFilter = kCAFilterNearest;
    UIView *paper = [UIView new];
    paper.translatesAutoresizingMaskIntoConstraints = NO;
    paper.backgroundColor = UIColor.whiteColor;
    paper.layer.cornerRadius = WQMTheme.smallRadius;
    [paper addSubview:code];
    [cell.contentView addSubview:paper];
    [NSLayoutConstraint activateConstraints:@[
        [paper.centerXAnchor constraintEqualToAnchor:cell.contentView.centerXAnchor],
        [paper.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:18],
        [paper.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-18],
        [paper.widthAnchor constraintEqualToConstant:184],
        [paper.heightAnchor constraintEqualToAnchor:paper.widthAnchor],
        [code.leadingAnchor constraintEqualToAnchor:paper.leadingAnchor constant:18],
        [code.trailingAnchor constraintEqualToAnchor:paper.trailingAnchor constant:-18],
        [code.topAnchor constraintEqualToAnchor:paper.topAnchor constant:18],
        [code.bottomAnchor constraintEqualToAnchor:paper.bottomAnchor constant:-18],
    ]];
    code.isAccessibilityElement = YES;
    code.accessibilityLabel = _migrationDigest ? WQML(@"MIGRATION_QR", @"迁移二维码") : WQML(@"WIFI_QR", @"下载链接二维码");
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.section == 1 && indexPath.row == 0 && _link && _qr) return [self QRCodeCell];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.color = WQMTheme.textPrimaryColor;
    content.secondaryTextProperties.color = WQMTheme.textSecondaryColor;
    content.imageProperties.tintColor = WQMTheme.highlightColor;
    content.imageProperties.reservedLayoutSize = CGSizeMake(25, 25);
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    content.secondaryTextProperties.lineBreakMode = NSLineBreakByCharWrapping;
    cell.backgroundColor = WQMTheme.surfaceColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.section == 0) {
        content.text = _name;
        content.secondaryText = _size;
        content.image = [UIImage systemImageNamed:_migrationDigest ? @"archivebox" : @"doc"];
        if (_migrationDigest) content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    } else if (_link && indexPath.row == (_qr ? 1 : 0)) {
        if (_migrationDigest) {
            content.text = _copied ? WQML(@"MIGRATION_COPIED", @"迁移码已复制") : WQML(@"MIGRATION_COPY", @"复制迁移码");
        } else {
            content.text = _copied ? WQML(@"WIFI_COPIED", @"链接已复制") : WQML(@"WIFI_COPY", @"复制下载链接");
            content.secondaryText = _link.absoluteString;
        }
        content.image = [UIImage systemImageNamed:_copied ? @"checkmark" : @"link"];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityIdentifier = @"wifi.share.copy";
        cell.accessibilityTraits |= UIAccessibilityTraitButton;
    } else if (indexPath.row == 0 && !_link) {
        content.text = _status ?: WQML(@"WIFI_STARTING", @"正在启动 Wi‑Fi 分享…");
        content.image = [UIImage systemImageNamed:@"wifi"];
        cell.accessibilityIdentifier = @"wifi.share.status";
    } else {
        content.text = WQML(@"WIFI_STOP", @"停止分享");
        content.image = [UIImage systemImageNamed:@"stop.circle"];
        content.textProperties.color = _migrationDigest ? WQMTheme.textPrimaryColor : WQMTheme.dangerColor;
        content.imageProperties.tintColor = _migrationDigest ? WQMTheme.textSecondaryColor : WQMTheme.dangerColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityIdentifier = @"wifi.share.stop";
        cell.accessibilityTraits |= UIAccessibilityTraitButton;
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1) return;
    if (_link && indexPath.row == (_qr ? 1 : 0)) {
        [UIPasteboard.generalPasteboard setItems:@[@{@"public.utf8-plain-text": _migrationCode ?: _link.absoluteString}]
            options:@{UIPasteboardOptionLocalOnly: @YES,
                      UIPasteboardOptionExpirationDate: [NSDate dateWithTimeIntervalSinceNow:15 * 60]}];
        _copied = YES;
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    } else if (_file && indexPath.row > 0) {
        [self endSession:WQML(@"WIFI_STOPPED", @"分享已停止。")];
    }
}

@end
