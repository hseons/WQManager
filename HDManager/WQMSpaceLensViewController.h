//
//  WQMSpaceLensViewController.h
//  WQManager
//
//  Space lens: browse what fills an app's data container as bubbles, one level
//  at a time. Read only.
//

#import <UIKit/UIKit.h>

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface WQMSpaceLensViewController : UIViewController

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithApp:(WQMAppModel *)app NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithApp:(WQMAppModel *)app relativePath:(NSString *)relativePath;
/// 直接列出这个 App 的 Library/Caches，沿用空间透镜的查看与回收站操作。
- (instancetype)initWithCacheForApp:(WQMAppModel *)app;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil
    NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
