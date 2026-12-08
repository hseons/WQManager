#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The S0 checks of docs/BACKUP_ENCRYPTION_PLAN.md §12: whether the keychain,
/// the Secure Enclave and file protection behave as the encryption plan needs,
/// under the install method this build was signed with. Runs once per launch,
/// in the background, a few seconds after launch, and appends its findings to
/// Documents/s0-results.log (kept across launches, so a later launch can say
/// what survived a relaunch or a reinstall).
///
/// Only in builds made with WQM_S0=1 (on top of WQM_PERF=1); elsewhere this
/// does nothing. It only reads other apps' data: nothing is written into
/// another app's container.
FOUNDATION_EXPORT void WQMSecurityProbeRunIfBuilt(void);

NS_ASSUME_NONNULL_END
