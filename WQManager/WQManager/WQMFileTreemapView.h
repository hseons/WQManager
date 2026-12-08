#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One block of the treemap: its weight, colour and the two lines drawn in it.
@interface WQMTreemapItem : NSObject
@property (nonatomic) double value;
@property (nonatomic, strong) UIColor *color;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *detail;
@end

/// Files as blocks whose area is their size (squarified layout). Blocks are
/// tappable; while there is nothing to show yet it draws a shimmering skeleton.
@interface WQMFileTreemapView : UIView

/// Items largest first. `animated` pops the blocks in, largest first.
- (void)setItems:(NSArray<WQMTreemapItem *> *)items animated:(BOOL)animated;
/// Grey placeholder blocks with a light sweeping across them.
@property (nonatomic, getter=isLoading) BOOL loading;
/// Outlines one block and gives it a small pop; NSNotFound clears the outline.
- (void)highlightItemAtIndex:(NSUInteger)index;
/// Runs when a block is tapped, with the index of its item.
@property (nonatomic, copy, nullable) void (^selectionHandler)(NSUInteger index);

@end

NS_ASSUME_NONNULL_END
