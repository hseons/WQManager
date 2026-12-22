//
//  WQMMoveCopyService.h
//  WQManager
//
//  Space Lens' "Move to…" and "Copy to…" (docs/SPACE_LENS_MOVE_COPY_PLAN.md):
//  items of one app's data container go into a folder of the same app's or
//  another app's data container. Shared App Group containers and extension
//  containers are neither a source nor a destination (§3.9).
//
//  A move is one rename per item through WQMSafeTrashMover, with every check a
//  move into the bin makes; it never falls back to copy-and-delete. A copy goes
//  into a hidden staging folder next to its destination and is renamed into
//  place when complete, so a destination never holds half a copy; a staging
//  folder left by a killed copy is removed on the next launch. Nothing at the
//  destination is ever overwritten: "replace" first moves the old item into
//  the Space Lens bin, where it can be restored.
//
//  Everything here except the pure helpers blocks: call it off the main thread.
//

#import <Foundation/Foundation.h>
#import "WQMSafeTrashMover.h"

@class WQMAppModel;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMMoveCopyMode) {
    WQMMoveCopyModeMove = 0,
    WQMMoveCopyModeCopy,
};

/// Why a folder cannot take the items, or None when it can.
typedef NS_ENUM(NSInteger, WQMMoveCopyDestinationProblem) {
    WQMMoveCopyDestinationProblemNone = 0,
    /// The container's top level: only the system's own folders belong there.
    WQMMoveCopyDestinationProblemContainerRoot,
    /// SystemData or below, which the system manages.
    WQMMoveCopyDestinationProblemSystemData,
    /// The folder the items are in now.
    WQMMoveCopyDestinationProblemSameFolder,
    /// One of the chosen folders, or a folder inside one.
    WQMMoveCopyDestinationProblemIntoItself,
    /// Not a plain path below the container ("..", empty parts).
    WQMMoveCopyDestinationProblemInvalid,
};

/// What to do when the destination already has something of the same name.
typedef NS_ENUM(NSInteger, WQMMoveCopyResolution) {
    /// The old item goes into the Space Lens bin, then the new one takes its place.
    WQMMoveCopyResolutionReplace = 0,
    /// The new item gets the next free "name 2.ext".
    WQMMoveCopyResolutionKeepBoth,
    WQMMoveCopyResolutionSkip,
    /// Folder onto folder only: the contents go into the existing folder, item
    /// by item, each name clash inside asked about in turn.
    WQMMoveCopyResolutionMerge,
};

/// Why an item did not reach the destination.
typedef NS_ENUM(NSInteger, WQMMoveCopyFailure) {
    WQMMoveCopyFailureAppRunning = 0,
    WQMMoveCopyFailureAppStateUnknown,
    /// Either container was replaced or could not be opened.
    WQMMoveCopyFailureContainerChanged,
    /// A folder on the way is a link, or the path left the container.
    WQMMoveCopyFailureUnsafePath,
    /// The item changed or vanished after the user confirmed it.
    WQMMoveCopyFailureItemChanged,
    /// The two containers are on different volumes (a move never copies instead).
    WQMMoveCopyFailureCrossDevice,
    /// A name clash appeared after the user was asked; nothing was overwritten.
    WQMMoveCopyFailureNameTaken,
    /// The old item could not be moved into the bin, so the new one did not go in.
    WQMMoveCopyFailureReplaceFailed,
    /// Reading the source or writing the copy failed; the destination is unchanged.
    WQMMoveCopyFailureCopyFailed,
    /// The clashing item at the destination is the item itself or a folder it is in (moving
    /// Documents/X/Y/X into Documents): it is neither replaced nor merged.
    WQMMoveCopyFailureHoldsSource,
    /// The old item went into the bin, placing the new one failed, and putting the old one back
    /// also failed: the user can restore the old item from the Space Lens recycle bin.
    WQMMoveCopyFailureReplaceRollbackFailed,
    /// Keep last: the summary counts failures up to this one.
    WQMMoveCopyFailureFailed,
};

#pragma mark - Pure helpers

/// The name "keep both" gives a new item: "name 2.ext", then 3, 4… until
/// `taken` says no. Folders and names without an extension get " 2" at the end;
/// a leading dot is part of the name, not an extension (".config 2").
FOUNDATION_EXPORT NSString *WQMMoveCopyKeepBothName(NSString *name, BOOL directory,
                                                    BOOL (^taken)(NSString *candidate));

/// Whether the folder at `destinationRelative` (below its container, "" for the
/// container itself) may take the items `names` from `sourceRelative`. The
/// same-folder and into-itself rules apply only when both are in one container.
/// `directories` holds, of `names`, the folders.
FOUNDATION_EXPORT WQMMoveCopyDestinationProblem
WQMMoveCopyCheckDestination(NSString *sourceRelative, NSArray<NSString *> *names, NSSet<NSString *> *directories,
                            BOOL sameContainer, NSString *destinationRelative);

/// Whether a folder may be created under this name: one plain entry, not
/// hidden, no slash, no control characters, at most 255 UTF-8 bytes.
FOUNDATION_EXPORT BOOL WQMMoveCopyFolderNameValid(NSString *name);

#pragma mark - One side of a transfer

/// An app's data container, pinned to the identity the scan recorded.
@interface WQMMoveCopyEndpoint : NSObject

@property (nonatomic, strong, readonly) WQMSafeTrashContainer *container;
@property (nonatomic, copy, readonly) NSString *bundleIdentifier;
@property (nonatomic, copy, readonly) NSString *displayName;

/// Nil when the scan never established the container's identity: nothing may
/// leave it or go into it.
+ (nullable instancetype)endpointForApp:(WQMAppModel *)app;
/// Tests: a container without a scan behind it.
- (instancetype)initWithContainer:(WQMSafeTrashContainer *)container
                 bundleIdentifier:(NSString *)bundleIdentifier
                      displayName:(NSString *)displayName NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Both are the same container (path, device and inode).
- (BOOL)isSameContainerAs:(WQMMoveCopyEndpoint *)other;
/// `relative` ("" for the top) as an absolute path in this container.
- (NSString *)pathForRelative:(NSString *)relative;

@end

#pragma mark - Name clashes

@interface WQMMoveCopyConflict : NSObject

/// Below the folder the items come from: "a.txt", or "Photos/a.txt" inside a merge.
@property (nonatomic, copy, readonly) NSString *subpath;
@property (nonatomic, readonly) BOOL sourceIsDirectory;
@property (nonatomic, readonly) BOOL destinationIsDirectory;
/// The item at the destination is what is being moved or copied, or a folder it is in
/// (same container): replacing it would put the source into the bin, merging into it
/// would move things into their own folder. Only "keep both" and "skip" are offered.
@property (nonatomic, readonly) BOOL destinationHoldsSource;
/// Not when the destination holds the source.
@property (nonatomic, readonly) BOOL canReplace;
/// Folder onto folder, and not when the destination holds the source.
@property (nonatomic, readonly) BOOL canMerge;

- (instancetype)initWithSubpath:(NSString *)subpath
              sourceIsDirectory:(BOOL)sourceIsDirectory
         destinationIsDirectory:(BOOL)destinationIsDirectory
         destinationHoldsSource:(BOOL)destinationHoldsSource NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

#pragma mark - The request

@interface WQMMoveCopyRequest : NSObject

@property (nonatomic, readonly) WQMMoveCopyMode mode;
@property (nonatomic, strong, readonly) WQMMoveCopyEndpoint *source;
/// The folder the items are in, absolute, inside the source container.
@property (nonatomic, copy, readonly) NSString *sourceLevel;
/// Exactly as the user confirmed them (WQMSafeTrashMover captureItemsNamed:…).
@property (nonatomic, copy, readonly) NSArray<WQMSafeTrashItem *> *items;
@property (nonatomic, strong, readonly) WQMMoveCopyEndpoint *destination;
/// The folder they go into, below the destination container.
@property (nonatomic, copy, readonly) NSString *destinationRelative;

/// Answers to name clashes, by subpath. A clash without an answer fails as NameTaken.
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *resolutions;
/// The user said the source's / destination's app is closed where the system could not tell.
@property (nonatomic) BOOL sourceAppConfirmedClosed;
@property (nonatomic) BOOL destinationAppConfirmedClosed;

- (instancetype)initWithMode:(WQMMoveCopyMode)mode
                      source:(WQMMoveCopyEndpoint *)source
                 sourceLevel:(NSString *)sourceLevel
                       items:(NSArray<WQMSafeTrashItem *> *)items
                 destination:(WQMMoveCopyEndpoint *)destination
         destinationRelative:(NSString *)destinationRelative NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// The source folder below its container, or nil when it is not inside it.
@property (nonatomic, copy, readonly, nullable) NSString *sourceRelative;
/// WQMMoveCopyCheckDestination for this request.
- (WQMMoveCopyDestinationProblem)destinationProblem;
/// Sum of the items' measured sizes.
@property (nonatomic, readonly) unsigned long long totalBytes;

@end

#pragma mark - The result

@interface WQMMoveCopyResult : NSObject

/// Entries that reached the destination (a merged folder counts each entry put into it).
@property (nonatomic) NSUInteger transferred;
/// Entries the user chose to skip.
@property (nonatomic) NSUInteger skipped;
/// Old items moved into the bin by "replace".
@property (nonatomic) NSUInteger replaced;
/// Sockets, pipes and device nodes a copy left out.
@property (nonatomic) NSUInteger specialFilesLeftOut;
/// Source folders of a merged move left in place because something in them stayed.
@property (nonatomic) NSUInteger foldersLeftInPlace;
/// Bytes of what reached the destination, as far as they were known.
@property (nonatomic) unsigned long long bytes;
/// One WQMMoveCopyFailure per entry that did not reach the destination.
@property (nonatomic, copy) NSArray<NSNumber *> *failures;
@property (nonatomic) BOOL cancelled;
/// The last bin session the replaced items went into, when there was one.
@property (nonatomic, copy, nullable) NSString *trashSessionPath;
/// Every non-empty bin session created during this run (including nested merges), in order.
@property (nonatomic, copy) NSArray<NSString *> *trashSessionPaths;
/// Refused before anything moved: not enough free space for a copy.
@property (nonatomic) BOOL insufficientSpace;

/// One localized line per kind of failure, with its count. Nil without failures.
- (nullable NSString *)failureSummaryForMode:(WQMMoveCopyMode)mode;

@end

#pragma mark - The service

@interface WQMMoveCopyService : NSObject

/// The name clashes at `subpath` below the source folder ("" for the chosen
/// items themselves, a merged folder's subpath for what is inside it). Nil
/// when either side cannot be read.
+ (nullable NSArray<WQMMoveCopyConflict *> *)conflictsForRequest:(WQMMoveCopyRequest *)request
                                                       atSubpath:(NSString *)subpath;

/// Bytes free on the destination's volume, or nil when unknown.
+ (nullable NSNumber *)availableBytesForRequest:(WQMMoveCopyRequest *)request;
/// Whether the copy fits: its size plus a margin of 100 MB, measured against
/// the free space now. Clones may take less, but are not counted on.
+ (BOOL)copyFits:(WQMMoveCopyRequest *)request;

/// Carries the request out. `progress` gets the entries done so far and the
/// name being worked on; `isCancelled` is asked before every entry.
+ (WQMMoveCopyResult *)runRequest:(WQMMoveCopyRequest *)request
                         progress:(nullable void (^)(NSUInteger done, NSUInteger total, NSString *name))progress
                      isCancelled:(nullable BOOL (^)(void))isCancelled;

/// The folders inside `relative` of the app's container, sorted by name, for
/// picking a destination. At the top only Documents, Library and tmp. Nil when
/// the container cannot be opened or is no longer the one scanned.
+ (nullable NSArray<NSString *> *)foldersInEndpoint:(WQMMoveCopyEndpoint *)endpoint relative:(NSString *)relative;
/// Creates the folder `name` inside `relative`. NO with a localized reason otherwise.
+ (BOOL)createFolderNamed:(NSString *)name
               inEndpoint:(WQMMoveCopyEndpoint *)endpoint
                 relative:(NSString *)relative
                    error:(NSString *_Nullable *_Nullable)error;

/// Removes staging folders a killed copy left in containers, after checking
/// each container is still the one it was. Only records written before
/// `cutoff` (the launch), so a copy started meanwhile is never touched. Call
/// once at launch, off the main thread.
+ (void)cleanUpInterruptedCopiesRecordedBefore:(NSDate *)cutoff;

/// Tests: where the staging records go (default Application Support/WQManager/MoveCopy).
+ (void)setJournalRootForTesting:(nullable NSString *)root;
/// Tests: the staging records now.
+ (NSArray<NSString *> *)pendingJournalPaths;

@end

NS_ASSUME_NONNULL_END
