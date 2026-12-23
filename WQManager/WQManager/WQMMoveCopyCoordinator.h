//
//  WQMMoveCopyCoordinator.h
//  WQManager
//
//  The whole of Space Lens' "Move to…" / "Copy to…", from the destination
//  picker to the result (docs/SPACE_LENS_MOVE_COPY_PLAN.md §3.1): confirm,
//  name clashes one by one, the apps closed, the run under the long-operation
//  banner, the history record, and what happened.
//

#import <UIKit/UIKit.h>
#import "WQMMoveCopyService.h"

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface WQMMoveCopyCoordinator : NSObject

/// `children` are Space Lens rows (WQChildNameKey, WQChildBytesKey,
/// WQChildIsDirectoryKey) in `level` of `app`'s container. `finished` runs once
/// the flow is over: `ran` is YES when anything was attempted.
+ (void)startWithMode:(WQMMoveCopyMode)mode
                  app:(WQMAppModel *)app
                level:(NSString *)level
             children:(NSArray<NSDictionary<NSString *, id> *> *)children
                 host:(UIViewController *)host
             finished:(nullable void (^)(BOOL ran))finished;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
