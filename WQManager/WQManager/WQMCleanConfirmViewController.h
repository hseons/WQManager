#import <UIKit/UIKit.h>

@class WQMCleanItem;

NS_ASSUME_NONNULL_BEGIN

/// The one confirmation before a clean: the apps, the amount, what is lost,
/// and a button held for a second (or tapped, when the setting is off).
@interface WQMCleanConfirmViewController : UIViewController
- (instancetype)initWithItems:(NSArray<WQMCleanItem *> *)items
                 requiresHold:(BOOL)requiresHold NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
/// Called once the hold completes; the sheet is already dismissing.
@property (nonatomic, copy, nullable) void (^confirmHandler)(void);
/// Called when the sheet goes away without confirming.
@property (nonatomic, copy, nullable) dispatch_block_t cancelHandler;
@end

/// A destructive button that fires only after being held for `duration`.
/// Letting go early fills back and does nothing.
@interface WQMHoldButton : UIControl
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic, copy) NSString *title;
/// Sent when the hold completes (or on tap when `requiresHold` is NO).
@property (nonatomic, copy, nullable) dispatch_block_t completionHandler;
@property (nonatomic) BOOL requiresHold;
/// Sent when assistive technology activates the button while a hold is
/// required. Switch Control, Voice Control and the keyboard cannot hold a
/// touch, so the owner asks for the second confirmation another way.
@property (nonatomic, copy, nullable) dispatch_block_t assistiveActivationHandler;
@end

NS_ASSUME_NONNULL_END
