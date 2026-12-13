#import "WQMEncryptedCatalog.h"
#import "WQMBackupStore.h"
#import "WQMEncryptedBackup.h"
#import "WQMEncryptedBackupReader.h"

@implementation WQMEncryptedCatalog

+ (WQMFileCatalog *)catalogForBackup:(WQMBackupRecord *)backup error:(NSString **)error
{
    NSError *failure = nil;
    WQMEncryptedBackupReader *reader = [WQMEncryptedBackupReader readerForBackup:backup error:&failure];
    NSArray<WQMEncryptedEntry *> *entries = reader ? [reader entriesWithError:&failure] : nil;
    if (!entries) {
        if (error) *error = [WQMEncryptedBackupReader messageForError:failure];
        return nil;
    }
    NSMutableArray<WQMFileEntry *> *files = [NSMutableArray new];
    for (WQMEncryptedEntry *entry in entries) {
        if (entry.type != WQMEncryptedEntryTypeFile) continue;
        WQMFileEntry *file = [WQMFileEntry new];
        file.relativePath = entry.path;
        file.bytes = entry.size;
        file.modifiedAt = [NSDate dateWithTimeIntervalSince1970:(double)entry.modifiedSeconds + entry.modifiedNanoseconds / 1e9];
        file.identity = @{};
        file.contentDigest = entry.sha256;
        [files addObject:file];
    }
    [files sortUsingComparator:^NSComparisonResult(WQMFileEntry *a, WQMFileEntry *b) {
        if (a.bytes != b.bytes) return a.bytes > b.bytes ? NSOrderedAscending : NSOrderedDescending;
        return [a.relativePath compare:b.relativePath];
    }];
    WQMFileCatalog *catalog = [WQMFileCatalog new];
    catalog.root = backup.path;
    catalog.files = files;
    catalog.complete = YES;
    return catalog;
}

+ (BOOL)copyFile:(NSString *)relativePath ofBackup:(WQMBackupRecord *)backup toURL:(NSURL *)destination error:(NSString **)error
{
    NSError *failure = nil;
    WQMEncryptedBackupReader *reader = [WQMEncryptedBackupReader readerForBackup:backup error:&failure];
    WQMEncryptedEntry *entry = reader ? [reader entryAtPath:relativePath error:&failure] : nil;
    NSURL *plain = entry ? [reader temporaryCopyOfEntry:entry error:&failure] : nil;
    BOOL copied = plain && [NSFileManager.defaultManager copyItemAtURL:plain toURL:destination error:&failure];
    // The decrypted working copy never outlives this call.
    [reader discardTemporaryCopies];
    if (!copied && error) *error = [WQMEncryptedBackupReader messageForError:failure];
    return copied;
}

@end
