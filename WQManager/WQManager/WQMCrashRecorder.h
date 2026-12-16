#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Crash recorder: an uncaught exception or a fatal signal leaves a short report in a
/// file, which the next launch takes and puts into History, where it can be copied into
/// a bug report. iOS keeps its own crash reports, but few people find them.
///
/// A report holds the header (version, build, iOS, device model, where the code was
/// loaded), then either the exception's name and the stack where it was raised, or the
/// signal, the faulting address and the crashed thread's registers. Never the
/// exception's reason: it can carry an app's name or a file path.
///
/// Adapted from WQFiles' WQCrash (GPL-3.0-or-later, see THIRD_PARTY_NOTICES.md).

/// The report an earlier run left in `directory` that is not in History yet, or nil.
/// It is returned on every launch until WQMCrashMarkRecorded, so a run that ends before
/// recording it does not lose it; when a newer report comes first, the newer one is kept.
/// Call it before WQMCrashInstall, which starts the next report afresh.
FOUNDATION_EXPORT NSString *_Nullable WQMCrashUnrecordedReport(NSString *directory);

/// The report WQMCrashUnrecordedReport returned is in History: it is kept as
/// last-crash.txt in `directory` and not returned again.
FOUNDATION_EXPORT void WQMCrashMarkRecorded(NSString *directory);

/// Starts recording into `directory` (made when missing), once per process. `header` is
/// written at the top of a report. Handlers installed before still run afterwards, so
/// iOS writes its own crash report as usual.
FOUNDATION_EXPORT void WQMCrashInstall(NSString *directory, NSString *header);

/// The header for this process: app version and build, iOS version and build, device model.
FOUNDATION_EXPORT NSString *WQMCrashDefaultHeader(void);

/// The first line of a report that says what happened ("Uncaught exception NSRangeException",
/// "Crashed with SIGSEGV at address 0x0"), or nil when there is none.
FOUNDATION_EXPORT NSString *_Nullable WQMCrashSummaryLine(NSString *report);

NS_ASSUME_NONNULL_END
