#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const WQMEncryptedBackupErrorDomain;

typedef NS_ENUM(NSInteger, WQMEncryptedBackupError) {
    /// Not an encrypted backup, or a container version this build does not know.
    WQMEncryptedBackupErrorFormat = 1,
    /// Made with another device key (its KeyID differs): not damage.
    WQMEncryptedBackupErrorOtherKey,
    /// Something does not authenticate, is missing, or is there without being listed.
    WQMEncryptedBackupErrorDamaged,
    /// A listed path would lead out of the backup or through a link.
    WQMEncryptedBackupErrorUnsafePath,
    WQMEncryptedBackupErrorIO,
    WQMEncryptedBackupErrorCancelled,
};

typedef NS_ENUM(NSInteger, WQMEncryptedEntryType) {
    WQMEncryptedEntryTypeFile = 0,
    WQMEncryptedEntryTypeDirectory,
    WQMEncryptedEntryTypeLink,
};

/// One row of the file table (docs/BACKUP_ENCRYPTION_PLAN.md §6.3).
@interface WQMEncryptedEntry : NSObject
/// Relative to the backup, e.g. "Documents/notes.txt".
@property (nonatomic, copy) NSString *path;
@property (nonatomic) WQMEncryptedEntryType type;
@property (nonatomic) unsigned long long size;
@property (nonatomic) long long modifiedSeconds;
@property (nonatomic) long modifiedNanoseconds;
@property (nonatomic) unsigned short mode;
@property (nonatomic, copy, nullable) NSString *linkTarget;
@property (nonatomic, copy) NSDictionary<NSString *, NSData *> *extendedAttributes;
/// The file's data protection class, or -1 when it could not be read.
@property (nonatomic) NSInteger protectionClass;
/// The harmless user flags (hidden, no dump, opaque); 0 when none. Not recorded by
/// containers written before 0.7.1's fidelity check, which then simply leave them unset.
@property (nonatomic) unsigned int flags;
/// Creation time; 0 when not recorded.
@property (nonatomic) long long createdSeconds;
@property (nonatomic) long createdNanoseconds;
/// Files: the data block, a random 32-character hex identifier.
@property (nonatomic, copy, nullable) NSString *blockID;
/// Files: SHA-256 of the plaintext.
@property (nonatomic, copy, nullable) NSData *sha256;
@end

/// Where the time of one write went: for the timing log and tuning.
@interface WQMEncryptedBackupStats : NSObject
@property (nonatomic) NSUInteger files;
@property (nonatomic) unsigned long long bytes;
@property (nonatomic) NSUInteger width;
@property (nonatomic) double wallSeconds;
@property (nonatomic) double walkSeconds;
/// Wall time of the parallel file pass.
@property (nonatomic) double encryptWallSeconds;
/// Summed over all files (across workers): opening sources and reading their
/// attributes, creating blocks, encrypting and writing.
@property (nonatomic) double openSeconds;
@property (nonatomic) double createSeconds;
@property (nonatomic) double encryptSeconds;
/// Time spent in the caller's progress block (load pacing), across workers.
@property (nonatomic) double progressSeconds;
@property (nonatomic) double metadataSeconds;
/// Reading the written container back and checking it before it is published.
@property (nonatomic) double verifySeconds;
@end

/// What -handOverContainerAtPath:… did with one backup.
typedef NS_ENUM(NSInteger, WQMKeyHandover) {
    /// The header now also holds K sealed with the new key.
    WQMKeyHandoverAdded = 1,
    /// It already did.
    WQMKeyHandoverAlreadyThere,
    /// The old key does not open this backup (it is sealed with another key, or its wrap does
    /// not authenticate): there is nothing to hand over, and nothing is lost by switching.
    WQMKeyHandoverNotOpened,
    /// The old key opens it, but the new wrap could not be written. The backup is as it was;
    /// switching now would leave it without a key.
    WQMKeyHandoverFailed,
};

/// An encrypted backup (§6): header.plist in the clear, summary.enc and index.enc,
/// and one data block per regular file under data/. Each piece has its own key derived
/// from the backup's content key K, which only the header's key wraps give out.
@interface WQMEncryptedBackup : NSObject

@property (nonatomic, copy, readonly) NSString *path;
@property (nonatomic, copy, readonly) NSString *backupID;
/// What the unencrypted backup keeps in manifest.plist.
@property (nonatomic, copy, readonly) NSDictionary *summary;
/// The content key K, for re-wrapping (export, key reset): a copy each time, to use and let
/// go at once. The one this object works with is wiped when the object goes.
@property (nonatomic, copy, readonly) NSData *contentKey;

/// Folder name under the library that holds encrypted backups.
@property (class, nonatomic, readonly) NSString *libraryFolderName;

+ (BOOL)isContainerAtPath:(NSString *)path;
/// header.plist when it reads as a container's (no key needed: it is in the clear). Its
/// BackupID is the UUID this app gave the backup, written as NSUUID writes it: the BackupID
/// names the backup's folder in the library, so a header naming anything else is not one.
+ (nullable NSDictionary *)headerAtPath:(NSString *)path;
/// The KeyID of the device wrap, read without any key; nil without one. While the key is
/// being switched a backup holds two (-handOverContainerAtPath:…): this is the newer one.
+ (nullable NSData *)deviceKeyIDAtPath:(NSString *)path;
/// The KeyIDs of every device wrap, newest first.
+ (NSArray<NSData *> *)deviceKeyIDsAtPath:(NSString *)path;
/// The key versions of every device wrap, in the same order (0 where none is recorded).
+ (NSArray<NSNumber *> *)deviceKeyVersionsAtPath:(NSString *)path;

/// Switching the device key (§5.6): K is sealed with the new key *beside* the wrap of the old
/// one, which stays until the new key is the key. At every moment the backup opens with
/// whichever of the two is in use; an interruption, or a header that cannot be written,
/// costs nothing. Only the header is read and rewritten (in one rename).
+ (WQMKeyHandover)handOverContainerAtPath:(NSString *)path fromDeviceKey:(NSData *)oldKey toDeviceKey:(NSData *)newKey
                               keyVersion:(NSUInteger)keyVersion error:(NSError *_Nullable *_Nullable)error;
/// Removes the device wraps `superseded` answers YES for, unless that would leave no device
/// wrap at all (never the last way in). `changed`: the header was rewritten.
+ (BOOL)removeDeviceWrapsAtPath:(NSString *)path where:(BOOL (^)(NSDictionary *wrap))superseded
                        changed:(nullable BOOL *)changed error:(NSError *_Nullable *_Nullable)error;

/// Encrypts the `parts` of `source` (a staging tree) into a new container built in
/// `staging`, flushes it, reads it all back and checks it, and only then moves it to
/// <library>/_encrypted/<BackupID>. Returns that path; nil when any step fails.
/// `summary` is stored as given; the caller puts PartHashes and the rest in it.
/// Files are encrypted in parallel. `progress` gets plaintext bytes done, from one
/// worker at a time; returning NO cancels. `stats`, when given, is filled in.
+ (nullable NSString *)writeFromDirectory:(NSString *)source
                                    parts:(NSArray<NSString *> *)parts
                                  summary:(NSDictionary *)summary
                                deviceKey:(NSData *)deviceKey
                               keyVersion:(NSUInteger)keyVersion
                                  library:(NSString *)library
                                  staging:(NSString *)staging
                                    stats:(nullable WQMEncryptedBackupStats *)stats
                                 progress:(nullable BOOL (^)(int64_t bytes))progress
                                    error:(NSError *_Nullable *_Nullable)error;

/// As the method above, with K sealed by `wrappingKey` as one wrap of `wrapKind` ("password" for
/// an export, "transfer" for a Wi‑Fi migration) carrying `wrapFields` in the clear, and the
/// finished container moved to `destination(backupID)` (its folder is made; the path itself must
/// not exist) instead of into a library.
+ (nullable NSString *)writeFromDirectory:(NSString *)source
                                    parts:(NSArray<NSString *> *)parts
                                  summary:(NSDictionary *)summary
                                 wrapKind:(NSString *)wrapKind
                              wrappingKey:(NSData *)wrappingKey
                               wrapFields:(NSDictionary *)wrapFields
                              destination:(NSString *(^)(NSString *backupID))destination
                                  staging:(NSString *)staging
                                    stats:(nullable WQMEncryptedBackupStats *)stats
                                 progress:(nullable BOOL (^)(int64_t bytes))progress
                                    error:(NSError *_Nullable *_Nullable)error;

/// Opens with this device's key M.
+ (nullable instancetype)openAtPath:(NSString *)path deviceKey:(NSData *)deviceKey
                              error:(NSError *_Nullable *_Nullable)error;
/// Opens with K, already taken from a password or transfer wrap.
+ (nullable instancetype)openAtPath:(NSString *)path contentKey:(NSData *)contentKey
                              error:(NSError *_Nullable *_Nullable)error;

/// A key wrap for the header: K sealed with `wrappingKey`, bound to the backup and
/// the kind. `fields` adds kind-specific entries (KeyVersion and KeyID; KDF, Salt
/// and Iterations).
+ (nullable NSDictionary *)wrapContentKey:(NSData *)contentKey backupID:(NSString *)backupID
                                     kind:(NSString *)kind wrappingKey:(NSData *)wrappingKey
                                   fields:(nullable NSDictionary *)fields error:(NSError *_Nullable *_Nullable)error;
+ (nullable NSData *)unwrapContentKey:(NSDictionary *)wrap backupID:(NSString *)backupID
                          wrappingKey:(NSData *)wrappingKey error:(NSError *_Nullable *_Nullable)error;

- (nullable NSArray<WQMEncryptedEntry *> *)entriesWithError:(NSError *_Nullable *_Nullable)error;
/// One file, decrypted to `destination` (which must not exist), with its attributes.
- (BOOL)extractEntry:(WQMEncryptedEntry *)entry toPath:(NSString *)destination
               error:(NSError *_Nullable *_Nullable)error;
/// Everything, into the empty folder `destination`, with modes, times, extended
/// attributes and protection classes as they were.
- (BOOL)restoreToDirectory:(NSString *)destination progress:(nullable BOOL (^)(int64_t bytes))progress
                     error:(NSError *_Nullable *_Nullable)error;
/// As above; `attributeFailures` lists the entries whose mode, time, extended attributes
/// or protection class could not be set. Their contents are restored all the same; the
/// caller reports them (§14).
- (BOOL)restoreToDirectory:(NSString *)destination progress:(nullable BOOL (^)(int64_t bytes))progress
         attributeFailures:(NSArray<NSString *> *_Nullable *_Nullable)attributeFailures
                     error:(NSError *_Nullable *_Nullable)error;
/// Decrypts every block without writing it out and checks size and SHA-256 against
/// the file table; refuses blocks that are missing or not listed (§6.5).
- (BOOL)verifyWithProgress:(nullable BOOL (^)(int64_t bytes))progress error:(NSError *_Nullable *_Nullable)error;
/// Nothing in the folder but the container's own header, summary, file table and blocks, each
/// a plain file in a plain folder (no links, nothing else beside them). Asked of a package from
/// elsewhere before it is kept: the whole folder moves into the library.
- (BOOL)holdsOnlyItsOwnFilesWithError:(NSError *_Nullable *_Nullable)error;

/// New summary (note, protected flag), under a new random identifier (§6.3).
- (BOOL)replaceSummary:(NSDictionary *)summary error:(NSError *_Nullable *_Nullable)error;
/// The header's key wraps as they are (the device wrap, later password wraps).
@property (nonatomic, readonly) NSArray<NSDictionary *> *keyWraps;
/// New key wraps (export, key reset), made with +wrapContentKey:… for this backup.
- (BOOL)replaceKeyWraps:(NSArray<NSDictionary *> *)wraps error:(NSError *_Nullable *_Nullable)error;

/// SHA-256 of header.plist and summary.enc: changes when either does (§6.3).
- (nullable NSData *)fingerprint;

/// A file-table path that stays inside the backup.
+ (BOOL)isSafeRelativePath:(NSString *)path;

/// Tests: called with the finished container, before it is read back and published.
+ (void)setBeforeVerifyHookForTesting:(nullable void (^)(NSString *container))hook;
/// Tests: setting the attributes of an entry whose path this returns YES for fails.
+ (void)setAttributeFailureHookForTesting:(nullable BOOL (^)(NSString *path))hook;

@end

NS_ASSUME_NONNULL_END
