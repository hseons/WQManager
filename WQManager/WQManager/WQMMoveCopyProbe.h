#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The on-device checks of docs/SPACE_LENS_MOVE_COPY_PLAN.md §6. They run once,
/// in the background, 10 seconds after launch, when Documents/run-movecopy-probe
/// exists (put it there with devicectl), and delete that file first so they
/// never run twice. The file holds one JSON object:
///
///     {"mode":"write","peer":"<bundle id>"}             moves and copies into the peer
///     {"mode":"write","peer":"<id>","third":"<id>"}     also peer -> third -> peer
///     {"mode":"verify"}                                  this app reads what a peer wrote
///     {"mode":"clean","peer":"<id>","third":"<id>"}     removes every probe folder
///
/// Writes stay inside Documents/WQM-MoveCopyProbe* of this app and the peer, and
/// tmp/WQM-MoveCopyProbe of the third app. Results go to Library/Caches/perf-latest.log
/// as "mcprobe.…" lines. Only in builds with WQMPerf (Debug or WQM_PERF=1);
/// elsewhere this does nothing.
FOUNDATION_EXPORT void WQMMoveCopyProbeRunIfRequested(void);

NS_ASSUME_NONNULL_END
