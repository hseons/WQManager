#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMWiFiShareViewController : UITableViewController

/// Takes ownership of a disposable copy in its own staging directory.
- (instancetype)initWithStagedFile:(NSURL *)file;
/// A Wi‑Fi migration: the sealed package, its digest and the transfer key that opens it (both
/// go into the code shown here, never over the network).
- (instancetype)initWithStagedFile:(NSURL *)file migrationDigest:(NSString *)digest transferKey:(NSData *)transferKey;

@end

NS_ASSUME_NONNULL_END
