#import <Foundation/Foundation.h>
#include <sys/stat.h>
#import "WQMBackupStorage.h"
#import "WQMStorageMigration.h"

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static void WQMWrite(NSString *path, NSString *text)
{
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static BOOL WQMExists(NSString *path)
{
    return [NSFileManager.defaultManager fileExistsAtPath:path];
}

static NSString *WQMRead(NSString *path)
{
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

static void WQMStorageChecks(NSString *home)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [WQMBackupStorage setHomeForTesting:home];
    NSString *hidden = WQMBackupStorage.hiddenLibraryPath;
    NSString *visible = WQMBackupStorage.visibleLibraryPath;

    WQMAssert([hidden isEqualToString:[home stringByAppendingPathComponent:@"Library/Application Support/WQManager/Backups"]],
              @"the library is hidden in Application Support by default");
    WQMAssert([visible isEqualToString:[home stringByAppendingPathComponent:@"Documents/WQManager Backups"]],
              @"the visible library is Documents/WQManager Backups, never AppBackups");
    // Other code may create the folder first (the backup list does): it is still
    // left out of system backups.
    [fm createDirectoryAtPath:hidden withIntermediateDirectories:YES attributes:nil error:NULL];
    [WQMBackupStorage prepareDirectories];
    NSNumber *excluded = nil;
    [[NSURL fileURLWithPath:hidden isDirectory:YES] getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:NULL];
    WQMAssert(excluded.boolValue, @"a library created elsewhere first is still excluded from system backups");
    WQMAssert([WQMBackupStorage.libraryPath isEqualToString:hidden] && !WQMBackupStorage.showsInFiles,
              @"a new library starts hidden");
    WQMAssert(WQMExists([hidden stringByAppendingPathComponent:@".wqmanager-library"]), @"the library carries its marker");
    for (NSString *path in @[WQMBackupStorage.recoveryPath, WQMBackupStorage.stagingPath, WQMBackupStorage.trashPath]) {
        BOOL directory = NO;
        WQMAssert([fm fileExistsAtPath:path isDirectory:&directory] && directory,
                  [@"fixed folder created: " stringByAppendingString:path.lastPathComponent]);
    }
    WQMAssert(!WQMBackupStorage.includedInSystemBackup, @"a new library is left out of system backups");

    NSString *backup = [hidden stringByAppendingPathComponent:@"com.example.a/20260101-120000-000"];
    WQMWrite([backup stringByAppendingPathComponent:@"manifest.plist"], @"m");

    // Shown in Files: one rename, the backups come along, the setting sticks.
    NSError *error = nil;
    WQMAssert([WQMBackupStorage setShowsInFiles:YES error:&error], @"the library can be shown in Files");
    WQMAssert(WQMBackupStorage.showsInFiles && [WQMBackupStorage.libraryPath isEqualToString:visible],
              @"the library is in Documents once shown");
    WQMAssert(!WQMExists(hidden), @"nothing is left in the hidden place");
    WQMAssert(WQMExists([visible stringByAppendingPathComponent:@"com.example.a/20260101-120000-000/manifest.plist"]),
              @"backups move with the library");
    WQMAssert(!WQMBackupStorage.includedInSystemBackup, @"moving does not change the system backup setting");

    // Saved paths follow the library.
    NSString *stored = [WQMBackupStorage storedPathForPath:
                        [visible stringByAppendingPathComponent:@"com.example.a/20260101-120000-000"]];
    WQMAssert([stored isEqualToString:@"backups:com.example.a/20260101-120000-000"], @"library paths are saved relative");
    WQMAssert([WQMBackupStorage setShowsInFiles:NO error:&error] && !WQMBackupStorage.showsInFiles,
              @"the library can be hidden again");
    WQMAssert([[WQMBackupStorage resolvedPathForStoredPath:stored]
               isEqualToString:[hidden stringByAppendingPathComponent:@"com.example.a/20260101-120000-000"]],
              @"a saved path resolves to where the library is now");

    // A folder the user made in Documents is never replaced or taken over.
    WQMWrite([visible stringByAppendingPathComponent:@"mine.txt"], @"user");
    error = nil;
    WQMAssert(![WQMBackupStorage setShowsInFiles:YES error:&error] &&
              error.code == WQMBackupStorageErrorVisibleFolderExists, @"a user folder of the same name blocks showing");
    WQMAssert([WQMRead([visible stringByAppendingPathComponent:@"mine.txt"]) isEqualToString:@"user"] &&
              [WQMBackupStorage.libraryPath isEqualToString:hidden], @"the user folder and the library stay as they were");
    [fm removeItemAtPath:visible error:NULL];

    // Stopped between saving the choice and the rename: the marker wins.
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WQMBackupsShowInFiles"];
    WQMAssert([WQMBackupStorage.libraryPath isEqualToString:hidden], @"an interrupted move finds the library by its marker");
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"WQMBackupsShowInFiles"];

    WQMAssert([WQMBackupStorage setIncludedInSystemBackup:YES error:NULL] && WQMBackupStorage.includedInSystemBackup,
              @"the library can join system backups");
    WQMAssert([WQMBackupStorage setIncludedInSystemBackup:NO error:NULL] && !WQMBackupStorage.includedInSystemBackup,
              @"and leave them again");

    // Paths saved by 0.7.0, from another container path.
    NSString *old = @"/var/mobile/Containers/Data/Application/0000-OLD/Documents/AppBackups/com.example.a/20260101-120000-000";
    WQMAssert([[WQMBackupStorage resolvedPathForStoredPath:old]
               isEqualToString:[hidden stringByAppendingPathComponent:@"com.example.a/20260101-120000-000"]],
              @"0.7.0 backup paths resolve into the library");
    WQMAssert([[WQMBackupStorage resolvedPathForStoredPath:@"/x/Documents/RestoreRecovery/a.plist"]
               isEqualToString:[WQMBackupStorage.recoveryPath stringByAppendingPathComponent:@"a.plist"]],
              @"0.7.0 journal paths resolve into the journal folder");
    WQMAssert([[WQMBackupStorage resolvedPathForStoredPath:@"/x/Shared/AppGroup/G/SpaceLensTrash/s1"]
               isEqualToString:[WQMBackupStorage.trashPath stringByAppendingPathComponent:@"s1"]],
              @"0.7.0 recycle bin paths resolve into the new bin");
    WQMAssert([[WQMBackupStorage resolvedPathForStoredPath:@"backups:../../etc"] isEqualToString:@""] &&
              [[WQMBackupStorage storedPathForPath:[hidden stringByAppendingPathComponent:@"../x"]] hasPrefix:@"/"],
              @"saved paths cannot lead out of their folder");
    WQMAssert([[WQMBackupStorage storedPathForPath:@"/var/mobile/other"] isEqualToString:@"/var/mobile/other"] &&
              [[WQMBackupStorage resolvedPathForStoredPath:@"/var/mobile/other"] isEqualToString:@"/var/mobile/other"],
              @"other paths are kept as they are");
    WQMAssert([[WQMBackupStorage storedPathForPath:[WQMBackupStorage.trashPath stringByAppendingPathComponent:@"s1"]]
               isEqualToString:@"trash:s1"], @"recycle bin paths are saved relative");
}

static void WQMMigrationChecks(NSString *home)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [WQMBackupStorage setHomeForTesting:home];
    NSString *legacyTrash = [home stringByAppendingPathComponent:@"AppGroup/SpaceLensTrash"];
    [WQMStorageMigration setLegacyTrashRootsForTesting:@[legacyTrash]];
    WQMAssert(!WQMStorageMigration.isNeeded, @"a fresh install has nothing to move");

    NSString *legacy = WQMBackupStorage.legacyLibraryPath;
    NSString *library = WQMBackupStorage.hiddenLibraryPath;
    WQMWrite([legacy stringByAppendingPathComponent:@"com.example.a/20260101/manifest.plist"], @"legacy-a");
    WQMWrite([legacy stringByAppendingPathComponent:@"com.example.a/.incomplete-x/Documents/f"], @"partial");
    WQMWrite([legacy stringByAppendingPathComponent:@"com.example.b/20260102/manifest.plist"], @"legacy-b");
    WQMWrite([legacy stringByAppendingPathComponent:@".verification/com.example.a/20260101.plist"], @"verified");
    // Already in the library (a test build of 0.7.1): kept, the old one gets a suffix.
    WQMWrite([library stringByAppendingPathComponent:@"com.example.a/20260101/manifest.plist"], @"new-a");
    NSString *oldRoot = @"/var/mobile/Containers/Data/Application/0000-OLD/Documents/AppBackups";
    NSDictionary *journal = @{@"Format": @"WQMRestoreJournal", @"State": @"Active", @"BundleID": @"com.example.a",
                              @"Container": @"/var/mobile/Containers/Data/Application/APP",
                              @"SourceBackup": [oldRoot stringByAppendingPathComponent:@"com.example.a/20260101"],
                              @"SafetyBackup": [oldRoot stringByAppendingPathComponent:@"com.example.b/20260102"]};
    [fm createDirectoryAtPath:WQMBackupStorage.legacyRecoveryPath withIntermediateDirectories:YES attributes:nil error:NULL];
    [journal writeToFile:[WQMBackupStorage.legacyRecoveryPath stringByAppendingPathComponent:@"j1.plist"] atomically:YES];
    WQMWrite([WQMBackupStorage.legacyRecoveryPath stringByAppendingPathComponent:@"broken.plist"], @"not a plist");
    WQMWrite([legacyTrash stringByAppendingPathComponent:@"s1/manifest.plist"], @"old-bin");
    WQMWrite([WQMBackupStorage.trashPath stringByAppendingPathComponent:@"s1/manifest.plist"], @"new-bin");

    WQMAssert(WQMStorageMigration.isNeeded, @"0.7.0 storage is found");
    NSMutableArray<NSString *> *seen = [NSMutableArray new];
    WQMStorageMigrationProgress *result = [WQMStorageMigration runSynchronouslyWithProgress:^(WQMStorageMigrationProgress *p) {
        [seen addObject:[NSString stringWithFormat:@"%lu/%lu %lu/%lu %lu/%lu", (unsigned long)p.backupsDone,
                         (unsigned long)p.backupsTotal, (unsigned long)p.journalsDone, (unsigned long)p.journalsTotal,
                         (unsigned long)p.trashDone, (unsigned long)p.trashTotal]];
    }];
    WQMAssert(result.failures.count == 0, @"everything moves");
    WQMAssert([seen.firstObject isEqualToString:@"0/2 0/2 0/1"] && [seen.lastObject isEqualToString:@"2/2 2/2 1/1"],
              [@"progress counts each backup, journal and bin session: " stringByAppendingString:[seen componentsJoinedByString:@", "]]);
    WQMAssert(!result.resumed, @"a first run is not a resumed one");

    WQMAssert([WQMRead([library stringByAppendingPathComponent:@"com.example.a/20260101/manifest.plist"]) isEqualToString:@"new-a"],
              @"a backup already in the library is not replaced");
    WQMAssert([WQMRead([library stringByAppendingPathComponent:@"com.example.a/20260101-2/manifest.plist"]) isEqualToString:@"legacy-a"] &&
              [WQMRead([library stringByAppendingPathComponent:@"com.example.b/20260102/manifest.plist"]) isEqualToString:@"legacy-b"],
              @"0.7.0 backups move into the library");
    WQMAssert([WQMRead([library stringByAppendingPathComponent:@".verification/com.example.a/20260101-2.plist"]) isEqualToString:@"verified"],
              @"the verification record follows its backup");
    WQMAssert(WQMExists([WQMBackupStorage.stagingPath stringByAppendingPathComponent:@".incomplete-x/Documents/f"]),
              @"an interrupted backup's copy goes to the staging area for housekeeping");
    WQMAssert(!WQMExists(legacy), @"Documents/AppBackups is gone");

    NSDictionary *moved = [NSDictionary dictionaryWithContentsOfFile:
                           [WQMBackupStorage.recoveryPath stringByAppendingPathComponent:@"j1.plist"]];
    WQMAssert([moved[@"SourceBackup"] isEqualToString:@"backups:com.example.a/20260101-2"] &&
              [moved[@"SafetyBackup"] isEqualToString:@"backups:com.example.b/20260102"],
              @"journals point at the moved backups, relative to the library");
    WQMAssert([moved[@"Container"] isEqualToString:@"/var/mobile/Containers/Data/Application/APP"],
              @"the target app's container stays absolute");
    WQMAssert([WQMRead([WQMBackupStorage.recoveryPath stringByAppendingPathComponent:@"broken.plist"]) isEqualToString:@"not a plist"],
              @"an unreadable journal moves as it is, for the restore page to report");
    WQMAssert(!WQMExists(WQMBackupStorage.legacyRecoveryPath), @"Documents/RestoreRecovery is gone");

    WQMAssert([WQMRead([WQMBackupStorage.trashPath stringByAppendingPathComponent:@"s1/manifest.plist"]) isEqualToString:@"new-bin"] &&
              [WQMRead([WQMBackupStorage.trashPath stringByAppendingPathComponent:@"s1-2/manifest.plist"]) isEqualToString:@"old-bin"],
              @"the old recycle bin moves out of the App Group without replacing anything");
    WQMAssert(!WQMExists(legacyTrash), @"the old recycle bin folder is gone");

    NSSet *legacyBackups = [NSSet setWithArray:WQMStorageMigration.movedLegacyBackups];
    WQMAssert([legacyBackups isEqualToSet:[NSSet setWithArray:@[@"com.example.a/20260101-2", @"com.example.b/20260102"]]],
              @"moved backups are remembered as 0.7.0 ones");
    WQMAssert(!WQMStorageMigration.isNeeded, @"nothing is left to move");
    WQMAssert(WQMStorageMigration.shouldShowSummary, @"the notice is due once");
    [WQMStorageMigration markSummaryShown];
    WQMAssert(!WQMStorageMigration.shouldShowSummary, @"and only once");

    // An earlier launch stopped after one of three backups: totals stay, done grows.
    NSString *state = [WQMBackupStorage.supportRoot stringByAppendingPathComponent:@"StorageMigration.plist"];
    [@{@"Totals": @{@"Backups": @3, @"Journals": @0, @"Trash": @0}, @"Moved": @[]} writeToFile:state atomically:YES];
    WQMWrite([legacy stringByAppendingPathComponent:@"com.example.c/20260103/manifest.plist"], @"legacy-c");
    WQMAssert(WQMStorageMigration.isNeeded, @"an unfinished run is continued");
    WQMStorageMigrationProgress *resumed = [WQMStorageMigration runSynchronouslyWithProgress:nil];
    WQMAssert(resumed.resumed && resumed.backupsTotal == 3 && resumed.backupsDone == 3,
              @"a resumed run keeps the first totals and counts what was already moved");
    WQMAssert(WQMExists([library stringByAppendingPathComponent:@"com.example.c/20260103/manifest.plist"]),
              @"the rest moves on the next launch");
}

/// After a finished move, Documents (visible in the Files app) and the old bin (open
/// to same-certificate apps) must not feed journals or links into private storage.
static void WQMMigrationHardeningChecks(NSString *home)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [WQMBackupStorage setHomeForTesting:home];
    NSString *legacyTrash = [home stringByAppendingPathComponent:@"AppGroup/SpaceLensTrash"];
    [WQMStorageMigration setLegacyTrashRootsForTesting:@[legacyTrash]];
    WQMWrite([WQMBackupStorage.legacyLibraryPath stringByAppendingPathComponent:@"com.example.a/20260101/manifest.plist"], @"legacy-a");
    [WQMStorageMigration runSynchronouslyWithProgress:nil];
    [WQMStorageMigration markSummaryShown];
    WQMWrite([WQMBackupStorage.keysPath stringByAppendingPathComponent:@"device.key"], @"secret-half");

    // A forged journal dropped into Documents later, pointing at a planted backup.
    NSDictionary *forged = @{@"Format": @"WQMRestoreJournal", @"State": @"Active", @"BundleID": @"com.example.a",
                             @"SafetyBackup": @"/x/Documents/AppBackups/com.example.a/20991231"};
    [fm createDirectoryAtPath:WQMBackupStorage.legacyRecoveryPath withIntermediateDirectories:YES attributes:nil error:NULL];
    [forged writeToFile:[WQMBackupStorage.legacyRecoveryPath stringByAppendingPathComponent:@"forged.plist"] atomically:YES];
    WQMWrite([WQMBackupStorage.legacyLibraryPath stringByAppendingPathComponent:@"com.example.a/20991231/manifest.plist"], @"planted");
    // A link in Documents/AppBackups that points at the private key folder.
    [fm createSymbolicLinkAtPath:[WQMBackupStorage.legacyLibraryPath stringByAppendingPathComponent:@"com.link.keys"]
             withDestinationPath:WQMBackupStorage.keysPath error:NULL];
    [fm createSymbolicLinkAtPath:[WQMBackupStorage.legacyLibraryPath stringByAppendingPathComponent:@"com.example.a/20991230"]
             withDestinationPath:WQMBackupStorage.keysPath error:NULL];

    [WQMStorageMigration runSynchronouslyWithProgress:nil];
    WQMAssert(!WQMExists([WQMBackupStorage.recoveryPath stringByAppendingPathComponent:@"forged.plist"]),
              @"journals are moved once: one dropped into Documents later is never taken in");
    WQMAssert([WQMRead([WQMBackupStorage.keysPath stringByAppendingPathComponent:@"device.key"]) isEqualToString:@"secret-half"],
              @"a link in Documents/AppBackups never pulls private files out");
    WQMAssert(!WQMExists([WQMBackupStorage.hiddenLibraryPath stringByAppendingPathComponent:@"com.link.keys"]) &&
              !WQMExists([WQMBackupStorage.hiddenLibraryPath stringByAppendingPathComponent:@"com.example.a/20991230"]),
              @"links are not taken in as backups");
    WQMAssert(WQMExists([WQMBackupStorage.hiddenLibraryPath stringByAppendingPathComponent:@"com.example.a/20991231/manifest.plist"]) &&
              [WQMStorageMigration.movedLegacyBackups containsObject:@"com.example.a/20991231"],
              @"backups dropped in later are still taken in, as 0.7.0 ones");

    // The old bin is read once too: a session put into the App Group later stays out.
    WQMWrite([legacyTrash stringByAppendingPathComponent:@"planted/manifest.plist"], @"planted-bin");
    WQMAssert(!WQMStorageMigration.isNeeded, @"a later bin session alone starts no move");
    [WQMStorageMigration runSynchronouslyWithProgress:nil];
    WQMAssert(!WQMExists([WQMBackupStorage.trashPath stringByAppendingPathComponent:@"planted"]),
              @"the old recycle bin is moved once: later sessions are not taken in");

    // A state file from an earlier 0.7.1 build: finished, without the new flag.
    NSString *statePath = [WQMBackupStorage.supportRoot stringByAppendingPathComponent:@"StorageMigration.plist"];
    [@{@"Totals": @{@"Backups": @1}, @"Finished": NSDate.date, @"SummaryShown": @YES} writeToFile:statePath atomically:YES];
    WQMAssert(!WQMStorageMigration.isNeeded, @"an earlier finished move counts as closed for journals and the bin");
}

/// A bin session and a journal the first move could not move are moved by a later run, by
/// name; what appears in the old places meanwhile is still not taken in.
static void WQMMigrationLeftBehindChecks(NSString *home)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [WQMBackupStorage setHomeForTesting:home];
    NSString *legacyTrash = [home stringByAppendingPathComponent:@"AppGroup/SpaceLensTrash"];
    [WQMStorageMigration setLegacyTrashRootsForTesting:@[legacyTrash]];
    WQMWrite([legacyTrash stringByAppendingPathComponent:@"s1/manifest.plist"], @"old-bin");
    NSDictionary *journal = @{@"Format": @"WQMRestoreJournal", @"State": @"Active", @"BundleID": @"com.example.a"};
    [fm createDirectoryAtPath:WQMBackupStorage.legacyRecoveryPath withIntermediateDirectories:YES attributes:nil error:NULL];
    [journal writeToFile:[WQMBackupStorage.legacyRecoveryPath stringByAppendingPathComponent:@"restore.plist"] atomically:YES];
    // Nothing can be written into the new bin or the new journal folder just now.
    [WQMBackupStorage prepareDirectories];
    chmod(WQMBackupStorage.trashPath.fileSystemRepresentation, 0555);
    chmod(WQMBackupStorage.recoveryPath.fileSystemRepresentation, 0555);
    WQMStorageMigrationProgress *first = [WQMStorageMigration runSynchronouslyWithProgress:nil];
    chmod(WQMBackupStorage.trashPath.fileSystemRepresentation, 0755);
    chmod(WQMBackupStorage.recoveryPath.fileSystemRepresentation, 0755);
    WQMAssert([first.failures containsObject:@"SpaceLensTrash/s1"] && [first.failures containsObject:@"RestoreRecovery/restore.plist"] &&
              WQMExists([legacyTrash stringByAppendingPathComponent:@"s1/manifest.plist"]) &&
              WQMExists([WQMBackupStorage.legacyRecoveryPath stringByAppendingPathComponent:@"restore.plist"]),
              @"a bin session and a journal that cannot be moved stay where they were and are reported");
    WQMAssert(WQMStorageMigration.isNeeded, @"what was left behind asks for another run");
    // Dropped into the old places after the first run: not ours to take in.
    WQMWrite([legacyTrash stringByAppendingPathComponent:@"planted/manifest.plist"], @"planted-bin");
    [journal writeToFile:[WQMBackupStorage.legacyRecoveryPath stringByAppendingPathComponent:@"planted.plist"] atomically:YES];
    WQMStorageMigrationProgress *second = [WQMStorageMigration runSynchronouslyWithProgress:nil];
    WQMAssert(!second.failures.count && [WQMRead([WQMBackupStorage.trashPath stringByAppendingPathComponent:@"s1/manifest.plist"]) isEqualToString:@"old-bin"] &&
              WQMExists([WQMBackupStorage.recoveryPath stringByAppendingPathComponent:@"restore.plist"]),
              @"the next run moves what the first could not");
    WQMAssert(!WQMExists([WQMBackupStorage.trashPath stringByAppendingPathComponent:@"planted"]) &&
              !WQMExists([WQMBackupStorage.recoveryPath stringByAppendingPathComponent:@"planted.plist"]),
              @"and takes in nothing that appeared in the old places since");
    WQMAssert(!WQMStorageMigration.isNeeded, @"after which the old places are closed for good");
    // Left behind three runs in a row: given up, so the move is not asked for at every launch.
    NSString *stuckHome = [home stringByAppendingString:@"-stuck"];
    [WQMBackupStorage setHomeForTesting:stuckHome];
    NSString *stuckTrash = [stuckHome stringByAppendingPathComponent:@"AppGroup/SpaceLensTrash"];
    [WQMStorageMigration setLegacyTrashRootsForTesting:@[stuckTrash]];
    WQMWrite([stuckTrash stringByAppendingPathComponent:@"s1/manifest.plist"], @"old-bin");
    [WQMBackupStorage prepareDirectories];
    chmod(WQMBackupStorage.trashPath.fileSystemRepresentation, 0555);
    for (NSUInteger run = 0; run < 2; run++) {
        [WQMStorageMigration runSynchronouslyWithProgress:nil];
        WQMAssert(WQMStorageMigration.isNeeded, @"still asked for while tries are left");
    }
    [WQMStorageMigration runSynchronouslyWithProgress:nil];
    WQMAssert(!WQMStorageMigration.isNeeded, @"after three runs that left it behind the move is not asked for again");
    chmod(WQMBackupStorage.trashPath.fileSystemRepresentation, 0755);
    [fm removeItemAtPath:stuckHome error:NULL];
}

/// During the first move, links among journals and bin sessions are skipped too.
static void WQMMigrationFirstRunLinkChecks(NSString *home)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    [WQMBackupStorage setHomeForTesting:home];
    NSString *legacyTrash = [home stringByAppendingPathComponent:@"AppGroup/SpaceLensTrash"];
    [WQMStorageMigration setLegacyTrashRootsForTesting:@[legacyTrash]];
    WQMWrite([WQMBackupStorage.keysPath stringByAppendingPathComponent:@"device.key"], @"secret-half");
    [fm createDirectoryAtPath:WQMBackupStorage.legacyRecoveryPath withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createDirectoryAtPath:legacyTrash withIntermediateDirectories:YES attributes:nil error:NULL];
    [fm createSymbolicLinkAtPath:[WQMBackupStorage.legacyRecoveryPath stringByAppendingPathComponent:@"key.plist"]
             withDestinationPath:[WQMBackupStorage.keysPath stringByAppendingPathComponent:@"device.key"] error:NULL];
    [fm createSymbolicLinkAtPath:[legacyTrash stringByAppendingPathComponent:@"keys-session"]
             withDestinationPath:WQMBackupStorage.keysPath error:NULL];
    WQMWrite([WQMBackupStorage.legacyLibraryPath stringByAppendingPathComponent:@"com.example.a/20260101/manifest.plist"], @"legacy-a");
    WQMStorageMigrationProgress *result = [WQMStorageMigration runSynchronouslyWithProgress:nil];
    WQMAssert(result.journalsTotal == 0 && result.trashTotal == 0, @"links are not counted as journals or bin sessions");
    WQMAssert([WQMRead([WQMBackupStorage.keysPath stringByAppendingPathComponent:@"device.key"]) isEqualToString:@"secret-half"] &&
              !WQMExists([WQMBackupStorage.recoveryPath stringByAppendingPathComponent:@"key.plist"]) &&
              !WQMExists([WQMBackupStorage.trashPath stringByAppendingPathComponent:@"keys-session"]),
              @"links among journals and bin sessions are left where they are");
}

int main(void)
{
    @autoreleasepool {
        NSString *scratch = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsInSystemBackup"];
        WQMStorageChecks([scratch stringByAppendingPathComponent:@"storage"]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsInSystemBackup"];
        WQMMigrationChecks([scratch stringByAppendingPathComponent:@"migration"]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        WQMMigrationHardeningChecks([scratch stringByAppendingPathComponent:@"hardening"]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        WQMMigrationFirstRunLinkChecks([scratch stringByAppendingPathComponent:@"first-run-links"]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        WQMMigrationLeftBehindChecks([scratch stringByAppendingPathComponent:@"left-behind"]);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsShowInFiles"];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQMBackupsInSystemBackup"];
        [NSFileManager.defaultManager removeItemAtPath:scratch error:NULL];
        if (gFailures == 0) fprintf(stdout, "WQMBackupStorageTests: all checks passed\n");
        return gFailures == 0 ? 0 : 1;
    }
}
