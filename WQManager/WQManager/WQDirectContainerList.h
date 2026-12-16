#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Lists only direct, non-symlink directory children. Nil means the listing was
/// denied, incomplete or cancelled; an empty array means a complete empty list.
NSArray<NSString *> *_Nullable WQDirectContainerList(NSString *root,
                                                     BOOL (^_Nullable cancelled)(void));

NS_ASSUME_NONNULL_END
