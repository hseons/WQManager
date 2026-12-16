//
//  WQMMoveCopyConflictViewController.h
//  WQManager
//
//  Asks what to do about one name clash of a move or copy: replace (the old
//  item goes into the bin), keep both, skip, or, folder onto folder, merge.
//  A switch applies the answer to the clashes still to come
//  (docs/SPACE_LENS_MOVE_COPY_PLAN.md §3.5).
//

#import <UIKit/UIKit.h>
#import "WQMMoveCopyService.h"

NS_ASSUME_NONNULL_BEGIN

/// `cancelled`: the user stopped the whole operation.
typedef void (^WQMMoveCopyConflictAnswer)(BOOL cancelled, WQMMoveCopyResolution resolution, BOOL applyToRest);

@interface WQMMoveCopyConflictViewController : UIViewController

/// `remaining`: clashes known after this one (0 hides the switch).
/// `keepBothName`: what the new item would be called.
- (instancetype)initWithConflict:(WQMMoveCopyConflict *)conflict
                            mode:(WQMMoveCopyMode)mode
                       remaining:(NSUInteger)remaining
                    keepBothName:(NSString *)keepBothName
                          answer:(WQMMoveCopyConflictAnswer)answer NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
