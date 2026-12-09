#import <Foundation/Foundation.h>

@class LAContext;

NS_ASSUME_NONNULL_BEGIN

/// What this phone can prove its owner with (docs/BACKUP_ENCRYPTION_PLAN.md §5.4, §5.5).
typedef NS_ENUM(NSInteger, WQMDeviceProof) {
    /// No passcode is set: verification cannot be turned on.
    WQMDeviceProofNone = 0,
    WQMDeviceProofPasscode,
    WQMDeviceProofTouchID,
    WQMDeviceProofFaceID,
    WQMDeviceProofOpticID,
};

/// Asking the owner once per operation before the encryption key is opened, when
/// verification is on: the context it gives is used for every key read of that operation
/// (WQMKeyStore setOperationContext), and goes when the operation ends or the app leaves
/// the foreground.
@interface WQMKeyAuthenticator : NSObject

@property (class, nonatomic, readonly) WQMDeviceProof deviceProof;
/// "面容 ID", "触控 ID", "Optic ID" or "锁屏密码".
@property (class, nonatomic, readonly) NSString *proofName;
/// No passcode is set on this phone (§5.5).
@property (class, nonatomic, readonly) BOOL passcodeMissing;

/// Asks now (Face ID, Touch ID or the passcode), whatever the setting: for turning
/// verification on or off, the first key and a key reset. Completion on the main queue.
+ (void)verifyWithReason:(NSString *)reason completion:(void (^)(LAContext *_Nullable context, NSError *_Nullable error))completion;

/// Starts an operation that will open the key: asks first when verification is on, then
/// keeps the context for the operation. Without verification it just succeeds.
+ (void)beginOperationWithReason:(NSString *)reason completion:(void (^)(BOOL allowed, NSError *_Nullable error))completion;
/// Whether an operation's context is held now.
@property (class, nonatomic, readonly) BOOL operationActive;
+ (void)endOperation;
/// A context the owner has just passed (the first key, turning verification on) becomes the
/// current operation's, so the operation does not ask again.
+ (void)adoptOperationContext:(LAContext *)context;

/// A plain sentence for a failed or cancelled verification.
+ (NSString *)messageForError:(nullable NSError *)error;

@end

NS_ASSUME_NONNULL_END
