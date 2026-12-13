#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface WQMFileCatalogCancellation : NSObject
@property (atomic, readonly, getter=isCancelled) BOOL cancelled;
- (void)cancel;
@end
@interface WQMFileEntry : NSObject
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic, strong) NSDate *modifiedAt;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *identity;
/// The content's SHA-256 when already known (an encrypted backup's file table): exact
/// comparisons use it instead of reading the file.
@property (nonatomic, copy, nullable) NSData *contentDigest;
@end
@interface WQMFileCatalog : NSObject
@property (nonatomic, copy) NSString *root;
/// scanRoot returns size-descending order (path breaks ties); searches preserve it.
@property (nonatomic, copy) NSArray<WQMFileEntry *> *files;
@property (nonatomic) BOOL complete;
@property (nonatomic) NSUInteger skippedEntries;
/// Why `complete` is NO: the first place the scan gave up (in English, for
/// logs). Nil for a complete catalog.
@property (nonatomic, copy, nullable) NSString *incompleteReason;
/// Metadata only, bounded to 50,000 files / 100,000 entries / 64 levels.
+ (instancetype)scanRoot:(NSString *)root cancellation:(WQMFileCatalogCancellation *)cancellation;
- (NSArray<WQMFileEntry *> *)filesMatching:(NSString *)query extension:(NSString *)extension
                            minimumBytes:(unsigned long long)minimumBytes limit:(NSUInteger)limit;
/// Returns nil if cancelled, unreadable, changed during reading, or incomplete.
/// Added/removed/changed only; exact mode hashes equal-sized file contents.
+ (nullable NSArray<NSDictionary *> *)compareOlder:(WQMFileCatalog *)older
                                            newer:(WQMFileCatalog *)newer
                                            exact:(BOOL)exact
                                     cancellation:(WQMFileCatalogCancellation *)cancellation;
/// Returns the SHA-256 of a regular file captured by this catalog. The file is
/// reopened without links and its identity and timestamps are checked again
/// after reading; a changed or unreadable file returns nil.
+ (nullable NSData *)digestForEntry:(WQMFileEntry *)entry
                               root:(NSString *)root
                       cancellation:(WQMFileCatalogCancellation *)cancellation;
/// Copies the exact indexed regular file to a new local destination. Removes a
/// partial destination on failure or cancellation.
+ (BOOL)copyEntry:(WQMFileEntry *)entry root:(NSString *)root toURL:(NSURL *)destination
    cancellation:(WQMFileCatalogCancellation *)cancellation;
@end
NS_ASSUME_NONNULL_END
