#import <Foundation/Foundation.h>
#import "WQMFileIndex.h"

static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }

int main(void) { @autoreleasepool {
    WQMFileCatalog *complete = [WQMFileCatalog new];
    complete.complete = YES;
    WQMFileCatalog *capped = [WQMFileCatalog new];
    capped.incompleteReason = @"over 50,000 files";
    WQMFileCatalog *entriesCapped = [WQMFileCatalog new];
    entriesCapped.incompleteReason = @"over 100,000 entries";
    WQMFileCatalog *broken = [WQMFileCatalog new];
    broken.incompleteReason = @"a folder could not be opened (No such file or directory)";

    WQMFileIndexSignature stored = { .device = 1, .inode = 42, .generation = 1486309 };
    WQMFileIndexSignature same = stored;
    WQMFileIndexSignature changed = stored; changed.generation = 1555342;
    WQMFileIndexSignature moved = stored; moved.inode = 43;
    WQMFileIndexSignature unknown = stored; unknown.generation = 0;

    Check(WQMFileIndexCanReuse(stored, complete, same), @"an unchanged container reuses its catalog");
    Check(!WQMFileIndexCanReuse(stored, complete, changed), @"a changed generation count rebuilds");
    Check(!WQMFileIndexCanReuse(stored, complete, moved), @"a replaced container rebuilds");
    Check(!WQMFileIndexCanReuse(unknown, complete, unknown), @"an unknown generation count never reuses");
    Check(!WQMFileIndexCanReuse(stored, nil, same), @"no catalog, nothing to reuse");
    Check(WQMFileIndexCanReuse(stored, capped, same), @"a catalog stopped at the file cap is reused");
    Check(WQMFileIndexCanReuse(stored, entriesCapped, same), @"a catalog stopped at the entry cap is reused");
    Check(!WQMFileIndexCanReuse(stored, broken, same), @"a catalog cut short by an error is built again");
} printf("WQM file index tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
