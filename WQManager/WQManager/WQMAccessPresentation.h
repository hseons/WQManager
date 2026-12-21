#import "WQAccess.h"
#import "WQMLanguageManager.h"
#import "WQMProjectLinks.h"

// Only WQ can use this build-specific explanation. It is not a device-wide verdict.
static inline BOOL WQMShowWQRestriction(void)
{
#ifdef HD_MANAGER
    return NO;
#else
    return wq_worse_query_patched();
#endif
}

static inline NSString *WQMCachedIndexStatus(BOOL cancelled, BOOL enumerationFailed, BOOL *stale)
{
    *stale = YES;
    if (cancelled) return WQML(@"APP_INDEX_UPDATE_CANCELLED", @"更新已取消，继续显示缓存索引");
    if (enumerationFailed && WQMShowWQRestriction()) {
        *stale = NO;
        return WQML(@"APP_INDEX_SYSTEM_PATCHED", @"这个 iOS 版本已不允许读取其他 App 的数据，显示的是上次的索引");
    }
    return WQML(@"APP_INDEX_REFRESH_FAILED", @"刷新失败，继续显示上次索引");
}

static inline NSString *WQMAccessReportName(NSUUID *uuid)
{
    return [NSString stringWithFormat:WQM_REPOSITORY_NAME @"-access-%@.json", uuid.UUIDString];
}
