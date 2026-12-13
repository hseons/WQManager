#import "WQMPasswordFields.h"
#import "WQMFlowKit.h"
#import "WQMLanguageManager.h"
#import "WQMPasswordStrength.h"

@interface WQMPasswordFields () <UITextFieldDelegate>
@end

@implementation WQMPasswordFields {
    BOOL _newPassword;
    UITextField *_first;
    UITextField *_second;
    UIButton *_eye;
    UILabel *_error;
    NSString *_rejection;
    NSTimer *_timer;
    NSUInteger _waitLeft;
}

static UITextField *WQMPasswordField(NSString *placeholder)
{
    UITextField *field = [UITextField new];
    field.placeholder = placeholder;
    field.secureTextEntry = YES;
    // Not offered to the password manager: this is not an account password.
    field.textContentType = nil;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.spellCheckingType = UITextSpellCheckingTypeNo;
    field.font = [UIFont systemFontOfSize:16];
    field.backgroundColor = UIColor.tertiarySystemFillColor;
    field.layer.cornerRadius = 16;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)];
    field.leftViewMode = UITextFieldViewModeAlways;
    [field.heightAnchor constraintEqualToConstant:50].active = YES;
    return field;
}

- (instancetype)initForNewPassword:(BOOL)newPassword placeholder:(NSString *)placeholder
{
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _newPassword = newPassword;
    self.axis = UILayoutConstraintAxisVertical;
    self.spacing = 8;

    _first = WQMPasswordField(placeholder);
    _first.accessibilityIdentifier = @"password.first";
    _first.delegate = self;
    _first.returnKeyType = newPassword ? UIReturnKeyNext : UIReturnKeyDone;
    [_first addTarget:self action:@selector(edited) forControlEvents:UIControlEventEditingChanged];
    UIButtonConfiguration *eyeConfiguration = [UIButtonConfiguration plainButtonConfiguration];
    eyeConfiguration.title = WQML(@"PASSWORD_SHOW", @"显示");
    eyeConfiguration.contentInsets = NSDirectionalEdgeInsetsMake(0, 10, 0, 14);
    _eye = [UIButton buttonWithConfiguration:eyeConfiguration primaryAction:nil];
    _eye.accessibilityIdentifier = @"password.show";
    [_eye addTarget:self action:@selector(toggleShown) forControlEvents:UIControlEventPrimaryActionTriggered];
    [_eye sizeToFit];
    _first.rightView = _eye;
    _first.rightViewMode = UITextFieldViewModeAlways;
    [self addArrangedSubview:_first];

    if (newPassword) {
        _second = WQMPasswordField(WQML(@"PASSWORD_AGAIN", @"再输入一次"));
        _second.accessibilityIdentifier = @"password.second";
        _second.delegate = self;
        _second.returnKeyType = UIReturnKeyDone;
        [_second addTarget:self action:@selector(edited) forControlEvents:UIControlEventEditingChanged];
        [self addArrangedSubview:_second];
    }

    _error = WQMFlowLabel(@"", 13, UIFontWeightRegular, UIColor.systemRedColor);
    _error.accessibilityIdentifier = @"password.error";
    _error.hidden = YES;
    [self addArrangedSubview:_error];
    if (newPassword) {
        UILabel *rule = WQMFlowLabel(WQML(@"PASSWORD_RULE", @"至少 8 个字符，可以用任何字符。"), 12.5, UIFontWeightRegular,
                                     UIColor.secondaryLabelColor);
        [self addArrangedSubview:rule];
    }
    return self;
}

- (void)dealloc
{
    [_timer invalidate];
}

- (void)willMoveToWindow:(UIWindow *)window
{
    [super willMoveToWindow:window];
    if (!window) [_timer invalidate];
}

- (NSString *)password
{
    return _first.text ?: @"";
}

- (NSUInteger)waitLeft
{
    return _waitLeft;
}

- (BOOL)acceptable
{
    if (_waitLeft) return NO;
    NSString *password = self.password;
    if (!_newPassword) return password.length > 0;
    return [WQMPasswordStrength isAcceptable:password] && [_second.text ?: @"" isEqualToString:password];
}

- (void)edited
{
    // While a wait is counting down its line stays (and keeps counting); it goes with the
    // first change after the wait is over.
    if (!_waitLeft) _rejection = nil;
    if (_newPassword) {
        NSString *password = self.password;
        NSString *message = nil;
        if (password.length && ![WQMPasswordStrength isAcceptable:password]) {
            message = WQML(@"PASSWORD_TOO_SHORT", @"至少 8 个字符。");
        } else if (_second.text.length && ![_second.text isEqualToString:password]) {
            message = WQML(@"PASSWORD_MISMATCH", @"两次输入的不一样。");
        }
        [self showError:message];
    } else if (!_waitLeft) {
        [self showError:nil];
    }
    if (self.changed) self.changed(self.acceptable);
}

- (void)toggleShown
{
    BOOL show = _first.secureTextEntry;
    for (UITextField *field in @[_first, _second ?: _first]) {
        // Toggling secure entry drops the text on the next keystroke unless it is set again.
        NSString *text = field.text;
        field.secureTextEntry = !show;
        field.text = text;
    }
    UIButtonConfiguration *configuration = _eye.configuration;
    configuration.title = show ? WQML(@"PASSWORD_HIDE", @"隐藏") : WQML(@"PASSWORD_SHOW", @"显示");
    _eye.configuration = configuration;
}

- (void)showError:(NSString *)message
{
    _error.text = message ?: @"";
    _error.hidden = message.length == 0;
}

- (void)rejectWithMessage:(NSString *)message waitSeconds:(NSUInteger)seconds
{
    _rejection = [message copy];
    _waitLeft = seconds;
    [_timer invalidate];
    [self tick];
    if (!seconds) return;
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        typeof(self) self = weakSelf;
        if (!self) { [timer invalidate]; return; }
        if (self->_waitLeft) self->_waitLeft--;
        [self tick];
        if (!self->_waitLeft) {
            [timer invalidate];
            if (self.changed) self.changed(self.acceptable);
        }
    }];
    if (self.changed) self.changed(NO);
}

- (void)tick
{
    if (!_rejection) return;
    [self showError:_waitLeft
        ? [NSString stringWithFormat:@"%@%@", _rejection,
           [NSString stringWithFormat:WQML(@"PASSWORD_WAIT", @"请 %lu 秒后再试。"), (unsigned long)_waitLeft]]
        : _rejection];
}

- (void)focus
{
    [_first becomeFirstResponder];
}

- (void)clear
{
    _first.text = @"";
    _second.text = @"";
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    if (textField == _first && _second) {
        [_second becomeFirstResponder];
        return NO;
    }
    if (self.acceptable && self.submitted) self.submitted();
    return NO;
}

@end
