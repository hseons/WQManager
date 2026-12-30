#import <Foundation/Foundation.h>
#import "WQMBackupArchiveService.h"
#import "WQMMigrationArchive.h"
#import "WQMBackupStore.h"
#import "WQMOperationStore.h"
#import "WQAppsSupport.h"

static NSUInteger gFailures = 0;
// The access log is not linked here.
void wq_log(NSString *format, ...) { }

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static BOOL WQMWaitUntil(BOOL (^condition)(void))
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    while (!condition() && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return condition();
}

int main(void)
{
    @autoreleasepool {
        NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *backupRoot = [base stringByAppendingPathComponent:@"AppBackups"];
        NSString *operationRoot = [base stringByAppendingPathComponent:@"Operations"];
        [WQMBackupStore setBackupRootForTesting:backupRoot];
        [WQMOperationStore setStorageRootForTesting:operationRoot];
        [WQMOperationStore clear];

        NSString *backupPath = [backupRoot stringByAppendingPathComponent:
                                @"com.example.archive/20261111-120000-000"];
        NSString *documents = [backupPath stringByAppendingPathComponent:@"Documents"];
        [NSFileManager.defaultManager createDirectoryAtPath:documents
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:nil];
        [@"archive fixture" writeToFile:[documents stringByAppendingPathComponent:@"note.txt"]
                              atomically:YES
                                encoding:NSUTF8StringEncoding
                                   error:nil];
        BOOL exists = NO;
        NSString *hash = WQAppsSupportTreeContentSignature(documents, &exists, nil);
        NSDictionary *manifest = @{
            @"Complete": @YES,
            @"Format": @2,
            @"BundleID": @"com.example.archive",
            @"DisplayName": @"Archive Test",
            @"Scope": @"快速备份",
            @"ScopeCode": @"quick",
            @"Reason": @"test",
            @"Created": NSDate.date,
            @"Parts": @[@"Documents"],
            @"PartHashes": @{@"Documents": hash ?: @""},
            @"TotalBytes": @15,
            @"SystemVersion": @"26.0",
        };
        [manifest writeToFile:[backupPath stringByAppendingPathComponent:@"manifest.plist"] atomically:YES];
        WQMBackupRecord *source = [WQMBackupRecord recordAtPath:backupPath error:nil];
        WQMAssert(source != nil, @"source fixture should be valid");
        NSError *metadataError = nil;
        WQMAssert([WQMBackupStore updateBackup:source note:@"更新前" protected:YES error:&metadataError], @"metadata update succeeds");
        source = [WQMBackupRecord recordAtPath:backupPath error:nil];
        WQMAssert(source.protectedBackup && [source.note isEqual:@"更新前"], @"metadata persists");

        WQMBackupArchiveService *service = [WQMBackupArchiveService new];
        __block NSURL *exportURL = nil;
        __block NSError *exportError = nil;
        [service prepareExportForBackup:source completion:^(NSURL *url, NSError *error) {
            exportURL = url;
            exportError = error;
        }];
        WQMAssert(WQMWaitUntil(^BOOL { return exportURL != nil || exportError != nil; }),
                  @"export should complete");
        WQMAssert(exportURL != nil, exportError.localizedDescription ?: @"export should produce a package");
        BOOL exportIsDirectory = YES;
        BOOL exportExists = exportURL && [NSFileManager.defaultManager fileExistsAtPath:exportURL.path isDirectory:&exportIsDirectory];
        WQMAssert(exportExists && !exportIsDirectory, @"plain export is a single .wqbackup file, not a folder");
        NSNumber *plainMarker = exportURL ? [WQMMigrationArchive backupExportSealedAtFile:exportURL] : nil;
        WQMAssert(plainMarker && !plainMarker.boolValue, @"plain export carries its plain marker");

        // The archive preserves symbolic links.
        NSString *archiveSource = [base stringByAppendingPathComponent:@"ArchiveSource"];
        NSString *archiveTarget = [base stringByAppendingPathComponent:@"ArchiveUnpacked"];
        NSURL *linkArchive = [NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"links.wqbackup"] isDirectory:NO];
        [NSFileManager.defaultManager createDirectoryAtPath:[archiveSource stringByAppendingPathComponent:@"sub"]
                                               withIntermediateDirectories:YES attributes:nil error:nil];
        [@"payload" writeToFile:[archiveSource stringByAppendingPathComponent:@"sub/file.txt"] atomically:YES
                       encoding:NSUTF8StringEncoding error:nil];
        BOOL linked = [NSFileManager.defaultManager createSymbolicLinkAtPath:[archiveSource stringByAppendingPathComponent:@"sub/link"]
                                                          withDestinationPath:@"file.txt" error:nil];
        NSString *linkDigest = [WQMMigrationArchive packBackupDirectory:[NSURL fileURLWithPath:archiveSource isDirectory:YES]
                                                                   sealed:NO toFile:linkArchive
                                                             cancellation:[NSProgress discreteProgressWithTotalUnitCount:1] error:nil];
        BOOL unpackedLinks = linkDigest && [WQMMigrationArchive unpackBackupFile:linkArchive
                                                                   toNewDirectory:[NSURL fileURLWithPath:archiveTarget isDirectory:YES]
                                                                     cancellation:[NSProgress discreteProgressWithTotalUnitCount:1] error:nil];
        NSString *linkTarget = unpackedLinks ? [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:
                                                 [archiveTarget stringByAppendingPathComponent:@"sub/link"] error:nil] : nil;
        WQMAssert(linked && unpackedLinks && [linkTarget isEqualToString:@"file.txt"], @"archive preserves symbolic links");

        __block WQMBackupRecord *imported = nil;
        __block NSError *importError = nil;
        [service importBackupAtURL:exportURL completion:^(WQMBackupRecord *backup, NSError *error) {
            imported = backup;
            importError = error;
        }];
        WQMAssert(WQMWaitUntil(^BOOL { return imported != nil || importError != nil; }),
                  @"import should complete");
        WQMAssert(imported != nil, importError.localizedDescription ?: @"import should create a backup");
        WQMAssert([imported.bundleIdentifier isEqualToString:@"com.example.archive"],
                  @"import should preserve the bundle id");

        WQMAssert(imported.protectedBackup && [imported.note isEqual:@"更新前"], @"export/import preserves note and protection");

        // A legacy .wqbackup directory still imports.
        NSString *legacyPath = [base stringByAppendingPathComponent:@"Legacy.wqbackup"];
        BOOL unpackedLegacy = exportURL && [WQMMigrationArchive unpackBackupFile:exportURL
              toNewDirectory:[NSURL fileURLWithPath:legacyPath isDirectory:YES]
                cancellation:[NSProgress discreteProgressWithTotalUnitCount:1] error:nil];
        __block WQMBackupRecord *legacyImported = nil;
        __block NSError *legacyError = nil;
        if (unpackedLegacy) {
            [service importBackupAtURL:[NSURL fileURLWithPath:legacyPath isDirectory:YES]
                           completion:^(WQMBackupRecord *backup, NSError *error) { legacyImported = backup; legacyError = error; }];
        }
        WQMAssert(unpackedLegacy && WQMWaitUntil(^BOOL { return legacyImported != nil || legacyError != nil; }) &&
                  legacyImported != nil, legacyError.localizedDescription ?: @"legacy directory backup should import");
        if (legacyImported) [WQMBackupStore removeBackupAtPath:legacyImported.path error:NULL];

        __block BOOL rejected = NO;
        [service deleteBackup:imported completion:^(BOOL success, NSError *error) { rejected = !success && error != nil; }];
        WQMAssert(WQMWaitUntil(^BOOL { return rejected; }), @"protected backup deletion rejected in service");
        WQMAssert([NSFileManager.defaultManager fileExistsAtPath:imported.path], @"protected payload survives");
        WQMAssert([WQMBackupStore updateBackup:imported note:imported.note protected:NO error:nil], @"protection can be explicitly removed");
        imported = [WQMBackupRecord recordAtPath:imported.path error:nil];
        __block BOOL deleted = NO;
        __block NSError *deleteError = nil;
        [service deleteBackup:imported completion:^(BOOL success, NSError *error) {
            deleted = success;
            deleteError = error;
        }];
        WQMAssert(WQMWaitUntil(^BOOL { return deleted || deleteError != nil; }),
                  @"delete should complete");
        WQMAssert(deleted, deleteError.localizedDescription ?: @"delete should remove imported backup");
        WQMAssert(![NSFileManager.defaultManager fileExistsAtPath:imported.path],
                  @"deleted backup path should be gone");

        if (exportURL) [NSFileManager.defaultManager removeItemAtURL:exportURL.URLByDeletingLastPathComponent error:nil];
        [NSFileManager.defaultManager removeItemAtPath:base error:nil];
        [WQMBackupStore setBackupRootForTesting:nil];
        [WQMOperationStore setStorageRootForTesting:nil];
    }

    if (gFailures) {
        fprintf(stderr, "%lu archive test(s) failed\n", (unsigned long)gFailures);
        return 1;
    }
    printf("WQM backup archive tests passed\n");
    return 0;
}

