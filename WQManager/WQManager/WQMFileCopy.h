#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Sockets, named pipes and device nodes: they only mean something while the app that
/// made them runs (it makes them again when it starts), and they cannot be copied.
/// Backups leave them out; tree listings and content signatures skip them the same way.
FOUNDATION_EXPORT BOOL WQMIsSpecialFileAtPath(NSString *path);

/// A file manager whose copies leave out special files (and copy everything else as
/// -copyItemAtPath:toPath:error: does). One per copy: it carries its own delegate.
FOUNDATION_EXPORT NSFileManager *WQMCopyingFileManager(void);

NS_ASSUME_NONNULL_END
