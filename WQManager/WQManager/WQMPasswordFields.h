#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Typing a recovery or export password (mu/WQManager-恢复密码与找回-demo.html screen 2,
/// WQManager-带密码导出与导入-demo.html screens 2 and 5): one field, or two for a new password,
/// shown or hidden together, the one rule under them, and a red line for what is wrong. A new
/// password is acceptable at 8 characters or more with both fields the same; one to open
/// something is acceptable when not empty.
@interface WQMPasswordFields : UIStackView

- (instancetype)initForNewPassword:(BOOL)newPassword placeholder:(NSString *)placeholder;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property (nonatomic, readonly) NSString *password;
@property (nonatomic, readonly) BOOL acceptable;
/// After each change, and when a wait ends.
@property (nonatomic, copy, nullable) void (^changed)(BOOL acceptable);
/// Return on the last field while acceptable.
@property (nonatomic, copy, nullable) void (^submitted)(void);

/// A red line under the fields (nil clears it).
- (void)showError:(nullable NSString *)message;
/// A wrong password: says so, and is not acceptable for `seconds` (counted down in the line).
- (void)rejectWithMessage:(NSString *)message waitSeconds:(NSUInteger)seconds;
/// Seconds left before another try; 0 when none.
@property (nonatomic, readonly) NSUInteger waitLeft;
- (void)focus;
/// Clears what was typed (after use).
- (void)clear;

@end

NS_ASSUME_NONNULL_END
