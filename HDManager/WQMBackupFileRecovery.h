#import <Foundation/Foundation.h>
#import "WQMFileAudit.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupFileVersion : NSObject
@property (nonatomic, readonly) WQMBackupRecord *backup;
@property (nonatomic, readonly) WQMFileEntry *entry;
@end

@interface WQMBackupFileRecovery : NSObject
@property (nonatomic, readonly) BOOL partial;
@property (nonatomic, readonly) NSUInteger backupCount;

+ (instancetype)indexBackups:(NSArray<WQMBackupRecord *> *)backups
                cancellation:(WQMFileCatalogCancellation *)cancellation;

/// Each group represents one Bundle ID and relative path. Versions are newest first.
- (NSArray<NSArray<WQMBackupFileVersion *> *> *)groupsMatchingQuery:(NSString *)query
                                                           category:(WQMFileCategory)category
                                                              limit:(NSUInteger)limit
                                                            hasMore:(BOOL *)hasMore;

/// Returns a disposable local copy with the original filename.
+ (nullable NSURL *)stageVersion:(WQMBackupFileVersion *)version
                    cancellation:(WQMFileCatalogCancellation *)cancellation;
+ (void)removeStagedFile:(nullable NSURL *)file;
@end

NS_ASSUME_NONNULL_END
