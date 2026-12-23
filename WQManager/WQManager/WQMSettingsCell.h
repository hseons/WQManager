#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One setting: a symbol on a white disc, a title and what it is set to.
@interface WQMSettingsCell : UITableViewCell
@property (nonatomic, strong, readonly) UILabel *titleLabel;
- (void)setSymbol:(nullable NSString *)symbol image:(nullable UIImage *)image animated:(BOOL)animated;
/// Animated, a new value slides in where the old one was.
- (void)setDetail:(nullable NSString *)detail animated:(BOOL)animated;
@end

FOUNDATION_EXPORT void WQMStyleSettingsHeader(UIView *view, UITableView *tableView, NSInteger section, NSString *title);

NS_ASSUME_NONNULL_END
