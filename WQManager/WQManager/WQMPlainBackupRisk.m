#import "WQMPlainBackupRisk.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMTheme.h"

@implementation WQMPlainBackupRisk

+ (UIView *)pageInSheet:(WQMFlowSheetViewController *)sheet title:(NSString *)title dataLine:(NSString *)dataLine
           alertMessage:(NSString *)alertMessage confirmed:(void (^)(void))confirmed useEncryption:(void (^)(void))useEncryption
{
    return [self pageInSheet:sheet title:title dataLine:dataLine
                       risks:@[WQML(@"BACKUP_FLOW_RISK_1", @"在「文件」App 中显示时，拿到手机或连接电脑就能拷走"),
                               WQML(@"BACKUP_FLOW_RISK_2", @"导出或发给别人的副本，谁拿到都能读"),
                               WQML(@"BACKUP_FLOW_RISK_3", @"被改动后无法察觉")]
                   holdTitle:WQML(@"BACKUP_FLOW_HOLD", @"按住 3 秒，不加密备份")
                  alertTitle:WQML(@"BACKUP_FLOW_PLAIN_CONFIRM_TITLE", @"确认不加密备份？")
                alertMessage:alertMessage
                 alertAction:WQML(@"BACKUP_FLOW_PLAIN_CONFIRM", @"不加密备份")
                   backTitle:WQML(@"BACKUP_FLOW_USE_ENCRYPTION", @"改为加密备份")
                   confirmed:confirmed useEncryption:useEncryption];
}

+ (UIView *)pageInSheet:(WQMFlowSheetViewController *)sheet title:(NSString *)title dataLine:(NSString *)dataLine
                  risks:(NSArray<NSString *> *)risks holdTitle:(NSString *)holdTitle alertTitle:(NSString *)alertTitle
           alertMessage:(NSString *)alertMessage alertAction:(NSString *)alertAction backTitle:(NSString *)backTitle
              confirmed:(void (^)(void))confirmed useEncryption:(void (^)(void))useEncryption
{
    UIView *header = [sheet headerWithTitle:title subtitle:nil closable:YES];
    UIView *warning = WQMFlowChip(UIColor.systemOrangeColor, @"!", dataLine,
                                  WQML(@"BACKUP_FLOW_RISK_DATA_DETAIL", @"可能有聊天记录、登录状态和照片"));
    UIStackView *list = [UIStackView new];
    list.axis = UILayoutConstraintAxisVertical;
    list.spacing = 10;
    list.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    list.layoutMarginsRelativeArrangement = YES;
    list.backgroundColor = UIColor.tertiarySystemFillColor;
    list.layer.cornerRadius = 20;
    [risks enumerateObjectsUsingBlock:^(NSString *risk, NSUInteger index, BOOL *stop) {
        UILabel *number = WQMFlowLabel([NSString stringWithFormat:@"%lu", (unsigned long)index + 1], 12, UIFontWeightBold, UIColor.secondaryLabelColor);
        number.textAlignment = NSTextAlignmentCenter;
        number.backgroundColor = UIColor.systemBackgroundColor;
        number.layer.cornerRadius = 11;
        number.clipsToBounds = YES;
        [number.widthAnchor constraintEqualToConstant:22].active = YES;
        [number.heightAnchor constraintEqualToConstant:22].active = YES;
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[number, WQMFlowLabel(risk, 14, UIFontWeightRegular, UIColor.labelColor)]];
        row.spacing = 10;
        row.alignment = UIStackViewAlignmentTop;
        [list addArrangedSubview:row];
    }];

    WQMFlowHoldButton *hold = [[WQMFlowHoldButton alloc] initWithTitle:holdTitle
                                                                   tint:UIColor.systemRedColor duration:3];
    hold.enabled = NO;
    hold.accessibilityIdentifier = @"backupFlow.hold";
    UIButtonConfiguration *checkConfiguration = [UIButtonConfiguration grayButtonConfiguration];
    checkConfiguration.title = WQML(@"BACKUP_FLOW_RISK_ACK", @"我已了解不加密的风险");
    checkConfiguration.image = [UIImage systemImageNamed:@"square"];
    checkConfiguration.imagePadding = 10;
    checkConfiguration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    checkConfiguration.baseForegroundColor = UIColor.labelColor;
    checkConfiguration.contentInsets = NSDirectionalEdgeInsetsMake(13, 14, 13, 14);
    UIButton *check = [UIButton buttonWithConfiguration:checkConfiguration primaryAction:nil];
    check.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    check.accessibilityIdentifier = @"backupFlow.ack";
    __weak UIButton *weakCheck = check;
    __weak WQMFlowHoldButton *weakHold = hold;
    [check addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        UIButton *button = weakCheck;
        BOOL on = !weakHold.enabled;
        UIButtonConfiguration *configuration = button.configuration;
        configuration.image = [UIImage systemImageNamed:on ? @"checkmark.square.fill" : @"square"];
        button.configuration = configuration;
        weakHold.enabled = on;
        [weakHold reset];
        [WQMTheme impactHaptic:UIImpactFeedbackStyleLight];
    }] forControlEvents:UIControlEventPrimaryActionTriggered];
    void (^done)(void) = [confirmed copy];
    __weak WQMFlowSheetViewController *weakSheet = sheet;
    hold.completed = ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:alertTitle
                                                                       message:alertMessage preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"CANCEL", @"取消") style:UIAlertActionStyleCancel
                                                handler:^(__unused UIAlertAction *action) { [weakHold reset]; }]];
        [alert addAction:[UIAlertAction actionWithTitle:alertAction style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *action) { done(); }]];
        [weakSheet presentViewController:alert animated:YES completion:nil];
    };
    UIButton *back = WQMFlowButton(backTitle, NO, useEncryption);
    UIStackView *page = [sheet column:@[header, warning, list, sheet.spacer, check, hold, back]];
    page.accessibilityIdentifier = @"backupFlow.risk";
    return page;
}

@end
