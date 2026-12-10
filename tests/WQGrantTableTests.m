#import <Foundation/Foundation.h>
#import "WQGrantTable.h"

static NSUInteger failures;
static void Check(BOOL ok, NSString *message) { if (!ok) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); } }

int main(void) { @autoreleasepool {
    NSMutableArray<NSNumber *> *released = [NSMutableArray new];
    WQGrantTable *table = [[WQGrantTable alloc] initWithLimit:3 releaseHandler:^(int64_t handle) { [released addObject:@(handle)]; }];

    // Legacy use: store, touch, drop.
    [table store:1 forKey:@"/a"];
    Check([table touch:@"/a"] && ![table touch:@"/missing"], @"touch answers whether a grant is held");
    [table drop:@"/a"];
    Check(![table holds:@"/a"] && [released isEqual:@[@1]], @"an unborrowed grant is released by drop");

    // A borrow survives a legacy drop; the last give-back releases it.
    [released removeAllObjects];
    [table store:2 forKey:@"/b"];
    Check([table borrow:@"/b"] && [table borrow:@"/b"] && [table borrowsForKey:@"/b"] == 2, @"borrows are counted");
    [table drop:@"/b"];
    Check([table holds:@"/b"] && released.count == 0, @"drop leaves a borrowed grant alone");
    [table giveBack:@"/b"];
    Check([table holds:@"/b"] && [table borrowsForKey:@"/b"] == 1, @"one of two borrows ending keeps the grant");
    [table giveBack:@"/b"];
    Check(![table holds:@"/b"] && [released isEqual:@[@2]], @"the last give-back releases the grant");
    [table giveBack:@"/b"];
    Check(released.count == 1, @"a give-back without a borrow does nothing");
    Check(![table borrow:@"/never"], @"a path without a grant cannot be borrowed");

    // Making room evicts the least recently used grant nobody borrows.
    [released removeAllObjects];
    [table store:10 forKey:@"/x"];
    [table store:11 forKey:@"/y"];
    [table store:12 forKey:@"/z"];
    [table borrow:@"/x"];
    [table touch:@"/y"];                       // /z is now the least recently used unborrowed one
    [table makeRoom];
    Check([released isEqual:@[@12]] && [table holds:@"/x"] && [table holds:@"/y"], @"room is made by evicting the oldest unborrowed grant");
    [table store:13 forKey:@"/w"];
    [table borrow:@"/y"];
    [table borrow:@"/w"];
    [released removeAllObjects];
    [table makeRoom];
    Check(released.count == 0 && table.count == 3, @"when every grant is borrowed, nothing is evicted and the table goes over its limit");
    [table store:14 forKey:@"/v"];
    Check(table.count == 4, @"a new grant is still stored over the limit");
} printf("WQ grant table tests: %s\n", failures ? "FAILED" : "passed"); return failures ? 1 : 0; }
