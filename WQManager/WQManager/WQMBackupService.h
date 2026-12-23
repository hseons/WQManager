#import <Foundation/Foundation.h>
#import "WQMBackupRegistry.h"

@class WQMAppModel;

/// Where a backup is, for a progress display (docs/BACKUP_ENCRYPTION_PLAN.md §7).
typedef NS_ENUM(NSInteger, WQMBackupPhase) {
    /// Cloning into staging and re-reading entries that changed.
    WQMBackupPhaseCopy = 0,
    /// The content signature (PartHashes).
    WQMBackupPhaseCheck,
    /// Encrypting into a container (encrypted backups only).
    WQMBackupPhaseEncrypt,
    /// Reading the container back before it is published (encrypted backups only).
    WQMBackupPhaseVerify,
};
@class WQMBackupRecord;
@class WQMBackupScopeDescriptor;

NS_ASSUME_NONNULL_BEGIN

@interface WQMBackupService : NSObject

/// Write the backup as an encrypted container (docs/BACKUP_ENCRYPTION_PLAN.md §6.7).
/// Off by default; on in WQM_S0 test builds until the choice UI (S5) exists.
@property (nonatomic) BOOL encrypt;
/// How the new backup is registered (§9.3): Local, or Safety before a restore.
@property (nonatomic) WQMBackupOrigin origin;
/// A safety backup's RestoreID, written into the manifest and the registry (§9.3).
@property (nonatomic, copy, nullable) NSString *safetyFor;
/// Publish the plaintext backup at exactly this path (which must not exist) instead of
/// the library: a restore keeps its safety backup in Staging/Safety-<RestoreID> (§9.1).
@property (nonatomic, copy, nullable) NSString *destinationPath;
/// Phase and how far it is (0–1), on the main queue. Fractions only grow.
@property (nonatomic, copy, nullable) void (^phaseHandler)(WQMBackupPhase phase, double fraction);
/// Called on the main queue when a critical thermal wait pauses (`YES`) or resumes (`NO`) the backup.
@property (nonatomic, copy, nullable) void (^thermalPauseHandler)(BOOL paused);
@property (nonatomic, readonly, getter=isCancelled) BOOL cancelled;

/// Cancels an in-flight backup before it is published, including while paused for thermal cooldown.
- (void)cancel;

- (void)backupApp:(WQMAppModel *)app
            scope:(NSInteger)scope
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

- (void)backupApp:(WQMAppModel *)app
        selection:(WQMBackupScopeDescriptor *)selection
           reason:(nullable NSString *)reason
         progress:(nullable void (^)(NSString *status))progress
       completion:(void (^)(WQMBackupRecord *_Nullable backup, NSError *_Nullable error))completion;

/// An unencrypted backup in the library turned into an encrypted one: its content is
/// checked against its manifest, encrypted, read back and checked, registered as it was
/// (where it came from, which restore it was saved for), and only then the plaintext goes.
/// A backup an interrupted restore still needs is left alone. `progress` (0–1) and
/// `completion` run on the main queue. Both `encrypted` and `error` set: the encrypted backup
/// exists but the plaintext could not be removed (it stays in the list, still registered).
+ (void)encryptExistingBackup:(WQMBackupRecord *)backup
                     progress:(nullable void (^)(double fraction))progress
                   completion:(void (^)(WQMBackupRecord *_Nullable encrypted, NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

