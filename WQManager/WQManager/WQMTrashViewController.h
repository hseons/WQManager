//
//  WQMTrashViewController.h
//  WQManager
//
//  Lists everything the Space Lens moved to its recycle bin.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMTrashViewController : UITableViewController

/// Opens the recycle bin and highlights/scrolls to the sessions produced by a specific operation.
- (instancetype)initWithHighlightedSessionPaths:(nullable NSArray<NSString *> *)sessionPaths;

@end

NS_ASSUME_NONNULL_END
