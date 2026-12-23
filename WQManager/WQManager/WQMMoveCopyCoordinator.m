//
//  WQMMoveCopyCoordinator.m
//  WQManager
//

#import "WQMMoveCopyCoordinator.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQMAppClosedPrompt.h"
#import "WQMAppModel.h"
#import "WQMLanguageManager.h"
#import "WQMLongOperationBanner.h"
#import "WQMMoveCopyConflictViewController.h"
#import "WQMMoveCopyDestinationViewController.h"
#import "WQMOperationStore.h"
#import "WQMSpaceLensViewController.h"
#import "WQMTheme.h"
#import "WQMTrashViewController.h"
#include <stdatomic.h>

/// Flows in progress keep themselves alive until they finish.
static NSMutableSet *gActiveFlows;

@implementation WQMMoveCopyCoordinator {
    WQMMoveCopyMode _mode;
    WQMAppModel *_sourceApp;
    WQMMoveCopyEndpoint *_source;
    NSString *_level;
    NSArray<NSDictionary<NSString *, id> *> *_children;
    __weak UIViewController *_host;
    void (^_finished)(BOOL ran);

    WQMAppModel *_destinationApp;
    WQMMoveCopyRequest *_request;
    NSMutableArray<WQMMoveCopyConflict *> *_queue;
    NSMutableDictionary<NSString *, NSNumber *> *_resolutions;
    NSDictionary<NSString *, NSString *> *_keepBothNames;
    NSNumber *_sticky;
    atomic_bool _cancelled;
}

+ (void)startWithMode:(WQMMoveCopyMode)mode
                  app:(WQMAppModel *)app
                level:(NSString *)level
             children:(NSArray<NSDictionary<NSString *, id> *> *)children
                 host:(UIViewController *)host
             finished:(void (^)(BOOL))finished
{
    WQMMoveCopyCoordinator *flow = [[self alloc] initWithMode:mode app:app level:level children:children
                                                         host:host finished:finished];
    if (!gActiveFlows) gActiveFlows = [NSMutableSet new];
    [gActiveFlows addObject:flow];
    [flow pickDestination];
}

- (instancetype)initWithMode:(WQMMoveCopyMode)mode
                         app:(WQMAppModel *)app
                       level:(NSString *)level
                    children:(NSArray<NSDictionary<NSString *, id> *> *)children
                        host:(UIViewController *)host
                    finished:(void (^)(BOOL))finished
{
    if ((self = [super init])) {
        _mode = mode;
        _sourceApp = app;
        _source = [WQMMoveCopyEndpoint endpointForApp:app];
        _level = [level copy];
        _children = [children copy];
        _host = host;
        _finished = [finished copy];
        _resolutions = [NSMutableDictionary new];
        _queue = [NSMutableArray new];
        atomic_init(&_cancelled, false);
    }
    return self;
}

- (BOOL)move { return _mode == WQMMoveCopyModeMove; }

- (void)end:(BOOL)ran
{
    void (^finished)(BOOL) = _finished;
    _finished = nil;
    if (finished) finished(ran);
    [gActiveFlows removeObject:self];
}

- (void)tell:(NSString *)title message:(NSString *)message ran:(BOOL)ran
{
    UIViewController *host = _host;
    if (!host) { [self end:ran]; return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [self end:ran]; }]];
    [host presentViewController:alert animated:YES completion:nil];
}

- (NSString *)actionTitle
{
    return [self move] ? WQML(@"MOVE_TO", @"移动到…") : WQML(@"COPY_TO", @"复制到…");
}

- (NSString *)placeOf:(WQMMoveCopyEndpoint *)endpoint relative:(NSString *)relative
{
    return relative.length ? [NSString stringWithFormat:@"%@ / %@", endpoint.displayName, relative] : endpoint.displayName;
}

#pragma mark 1. Destination

- (void)pickDestination
{
    UIViewController *host = _host;
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    NSMutableSet<NSString *> *directories = [NSMutableSet new];
    for (NSDictionary<NSString *, id> *child in _children) {
        NSString *name = child[WQChildNameKey];
        if (!name.length) continue;
        [names addObject:name];
        if ([child[WQChildIsDirectoryKey] boolValue]) [directories addObject:name];
    }
    NSString *sourceRelative = _source ? WQRelativePathInside(_source.container.path, _level) : nil;
    if (!host || !names.count) { [self end:NO]; return; }
    if (!_source || !sourceRelative) {
        [self tell:[self actionTitle]
           message:WQML(@"MOVE_SOURCE_UNAVAILABLE", @"无法确认这个 App 的容器。请回到应用页刷新后重试。") ran:NO];
        return;
    }
    WQMMoveCopyEndpoint *source = _source;
    __weak typeof(self) weakSelf = self;
    WQMMoveCopyDestinationViewController *picker = [[WQMMoveCopyDestinationViewController alloc]
        initWithMode:_mode sourceApp:_sourceApp
               check:^WQMMoveCopyDestinationProblem(WQMMoveCopyEndpoint *destination, NSString *relative) {
            return WQMMoveCopyCheckDestination(sourceRelative, names, directories,
                                               [source isSameContainerAs:destination], relative);
        } completion:^(WQMAppModel *app, NSString *relative) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (!app || !relative) { [self end:NO]; return; }
            [self confirmDestinationApp:app relative:relative names:names];
        }];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:picker];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    [WQMTheme configureNavigationBar:navigation.navigationBar];
    [host presentViewController:navigation animated:YES completion:nil];
}

#pragma mark 2. Confirm

- (void)confirmDestinationApp:(WQMAppModel *)app relative:(NSString *)relative names:(NSArray<NSString *> *)names
{
    WQMMoveCopyEndpoint *destination = [WQMMoveCopyEndpoint endpointForApp:app];
    if (!destination) {
        [self tell:[self actionTitle]
           message:WQML(@"MOVE_APP_UNAVAILABLE", @"无法确认这个 App 的容器。请回到应用页刷新后重试。") ran:NO];
        return;
    }
    _destinationApp = app;
    // Pin down exactly what is being confirmed: an item swapped later fails instead of moving something else.
    NSArray<WQMSafeTrashItem *> *items = [WQMSafeTrashMover captureItemsNamed:names inLevel:_level
                                                                   container:_source.container];
    unsigned long long bytes = 0;
    for (NSUInteger i = 0; i < items.count && i < _children.count; i++) {
        for (NSDictionary<NSString *, id> *child in _children) {
            if ([child[WQChildNameKey] isEqualToString:items[i].displayName]) {
                items[i].bytes = [child[WQChildBytesKey] unsignedLongLongValue];
                break;
            }
        }
        bytes += items[i].bytes;
    }
    _request = [[WQMMoveCopyRequest alloc] initWithMode:_mode source:_source sourceLevel:_level items:items
                                            destination:destination destinationRelative:relative];
    NSString *reason = [WQMMoveCopyDestinationViewController reasonForProblem:_request.destinationProblem mode:_mode];
    if (reason) { [self tell:[self actionTitle] message:reason ran:NO]; return; }

    BOOL sameApp = [_source isSameContainerAs:destination];
    NSString *from = [self placeOf:_source relative:_request.sourceRelative];
    NSString *to = [self placeOf:destination relative:relative];
    NSString *apps = sameApp ? _source.displayName
        : [NSString stringWithFormat:WQML(@"MOVE_CONFIRM_TWO_APPS", @"%@ 和 %@"), _source.displayName, destination.displayName];
    NSString *note = [self move]
        ? [NSString stringWithFormat:WQML(@"MOVE_CONFIRM_NOTE",
            @"开始前请在多任务界面完全关闭 %@。移动的是项目本身，不经过回收站；App 可能在别处记着它们原来的位置，移走后可能找不到。"), apps]
        : [NSString stringWithFormat:WQML(@"COPY_CONFIRM_NOTE",
            @"开始前请在多任务界面完全关闭 %@。复制会占用设备空间。"), apps];
    NSString *message = [NSString stringWithFormat:WQML(@"MOVE_CONFIRM_MESSAGE", @"从：%@\n到：%@\n共 %lu 项，约 %@。\n\n%@"),
                         from, to, (unsigned long)items.count, WQMFormatBytes(bytes), note];
    NSString *title = [NSString stringWithFormat:[self move] ? WQML(@"MOVE_CONFIRM_TITLE", @"移动 %lu 项？")
                                                             : WQML(@"COPY_CONFIRM_TITLE", @"复制 %lu 项？"),
                       (unsigned long)items.count];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"COMMON_CANCEL", @"取消") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { [self end:NO]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:[self move] ? WQML(@"MOVE_START", @"移动") : WQML(@"COPY_START", @"复制")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [self checkSpaceAndClashes]; }]];
    UIViewController *host = _host;
    if (!host) { [self end:NO]; return; }
    [host presentViewController:alert animated:YES completion:nil];
}

#pragma mark 3. Space and name clashes

/// The clashes at `subpath`, with the name "keep both" would give each.
- (void)loadConflictsAtSubpath:(NSString *)subpath completion:(void (^)(NSArray<WQMMoveCopyConflict *> *conflicts))completion
{
    WQMMoveCopyRequest *request = _request;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<WQMMoveCopyConflict *> *conflicts = [WQMMoveCopyService conflictsForRequest:request atSubpath:subpath];
        NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary new];
        NSString *base = [request.destination pathForRelative:request.destinationRelative];
        for (WQMMoveCopyConflict *conflict in conflicts ?: @[]) {
            NSString *folder = [base stringByAppendingPathComponent:conflict.subpath.stringByDeletingLastPathComponent];
            names[conflict.subpath] = WQMMoveCopyKeepBothName(conflict.subpath.lastPathComponent, conflict.sourceIsDirectory,
                                                              ^BOOL(NSString *candidate) {
                return [NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:candidate]];
            });
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableDictionary *all = [self->_keepBothNames mutableCopy] ?: [NSMutableDictionary new];
            [all addEntriesFromDictionary:names];
            self->_keepBothNames = all;
            completion(conflicts);
        });
    });
}

- (void)checkSpaceAndClashes
{
    WQMMoveCopyRequest *request = _request;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL fits = request.mode == WQMMoveCopyModeMove || [WQMMoveCopyService copyFits:request];
        NSNumber *available = fits ? nil : [WQMMoveCopyService availableBytesForRequest:request];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!fits) {
                [self tell:WQML(@"COPY_NO_SPACE_TITLE", @"空间不足")
                   message:[NSString stringWithFormat:WQML(@"COPY_NO_SPACE_MESSAGE",
                                @"复制需要约 %@（另留 100 MB 余量），设备现在可用 %@。没有复制任何项目。"),
                            WQMFormatBytes(request.totalBytes),
                            available ? WQMFormatBytes(available.unsignedLongLongValue) : WQML(@"UNKNOWN", @"未知")]
                       ran:NO];
                return;
            }
            [self loadConflictsAtSubpath:@"" completion:^(NSArray<WQMMoveCopyConflict *> *conflicts) {
                if (!conflicts) {
                    [self tell:[self actionTitle]
                       message:WQML(@"MOVE_DEST_UNREADABLE", @"无法读取目标文件夹。请确认两个 App 仍在，然后重试。") ran:NO];
                    return;
                }
                [self->_queue addObjectsFromArray:conflicts];
                [self nextConflict];
            }];
        });
    });
}

- (void)nextConflict
{
    if (!_queue.count) {
        _request.resolutions = _resolutions;
        [self checkApps];
        return;
    }
    WQMMoveCopyConflict *conflict = _queue.firstObject;
    [_queue removeObjectAtIndex:0];
    // "The rest the same way": a merge only where the clash is folder onto folder, and neither a
    // merge nor a replace where the clash holds the source (asked again then).
    if (_sticky && (_sticky.integerValue != WQMMoveCopyResolutionMerge || conflict.canMerge) &&
        (_sticky.integerValue != WQMMoveCopyResolutionReplace || conflict.canReplace)) {
        [self answer:(WQMMoveCopyResolution)_sticky.integerValue for:conflict];
        return;
    }
    UIViewController *host = _host;
    if (!host) { [self end:NO]; return; }
    __weak typeof(self) weakSelf = self;
    NSString *keepBoth = _keepBothNames[conflict.subpath] ?: conflict.subpath.lastPathComponent;
    WQMMoveCopyConflictViewController *sheet = [[WQMMoveCopyConflictViewController alloc]
        initWithConflict:conflict mode:_mode remaining:_queue.count keepBothName:keepBoth
                  answer:^(BOOL cancelled, WQMMoveCopyResolution resolution, BOOL applyToRest) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            if (cancelled) { [self end:NO]; return; }
            if (applyToRest) self->_sticky = @(resolution);
            [self answer:resolution for:conflict];
        }];
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    sheet.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.mediumDetent,
                                                  UISheetPresentationControllerDetent.largeDetent];
    sheet.sheetPresentationController.prefersGrabberVisible = YES;
    [host presentViewController:sheet animated:YES completion:nil];
}

- (void)answer:(WQMMoveCopyResolution)resolution for:(WQMMoveCopyConflict *)conflict
{
    _resolutions[conflict.subpath] = @(resolution);
    if (resolution != WQMMoveCopyResolutionMerge) { [self nextConflict]; return; }
    // What clashes inside the merged folder is asked next, before the rest.
    [self loadConflictsAtSubpath:conflict.subpath completion:^(NSArray<WQMMoveCopyConflict *> *inner) {
        if (!inner) {
            [self tell:[self actionTitle]
               message:WQML(@"MOVE_DEST_UNREADABLE", @"无法读取目标文件夹。请确认两个 App 仍在，然后重试。") ran:NO];
            return;
        }
        [self->_queue insertObjects:inner atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, inner.count)]];
        [self nextConflict];
    }];
}

#pragma mark 4. Apps closed

- (void)checkApps
{
    WQMMoveCopyRequest *request = _request;
    BOOL sameApp = [request.source isSameContainerAs:request.destination];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *running = [NSMutableArray new];
        if ([WQMSafeTrashMover containerAppsState:request.source.container] == WQMSafeTrashAppsRunning) {
            [running addObject:request.source.displayName];
        }
        if (!sameApp && [WQMSafeTrashMover containerAppsState:request.destination.container] == WQMSafeTrashAppsRunning) {
            [running addObject:request.destination.displayName];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (running.count) {
                [self tell:WQML(@"MOVE_APPS_RUNNING_TITLE", @"请先关闭 App")
                   message:[NSString stringWithFormat:WQML(@"MOVE_APPS_RUNNING_MESSAGE",
                                @"%@ 正在运行。请在多任务界面完全关闭后重试，没有改动任何项目。"),
                            [running componentsJoinedByString:@"、"]]
                       ran:NO];
                return;
            }
            NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary new];
            names[request.source.bundleIdentifier] = request.source.displayName;
            names[request.destination.bundleIdentifier] = request.destination.displayName;
            [WQMAppClosedPrompt confirmClosedForApps:names proceed:^(NSSet<NSString *> *confirmedClosed) {
                request.sourceAppConfirmedClosed = [confirmedClosed containsObject:request.source.bundleIdentifier];
                request.destinationAppConfirmedClosed = [confirmedClosed containsObject:request.destination.bundleIdentifier];
                [self run];
            } cancel:^{ [self end:NO]; }];
        });
    });
}

#pragma mark 5. Run

- (void)run
{
    WQMMoveCopyRequest *request = _request;
    BOOL move = [self move];
    __weak typeof(self) weakSelf = self;
    if (![WQMLongOperationBanner startOperationWithTitle:move ? WQML(@"MOVE_PROGRESS", @"正在移动…")
                                                              : WQML(@"COPY_PROGRESS", @"正在复制…")
                                                  status:nil
                                           cancelHandler:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self) atomic_store(&self->_cancelled, true);
    }]) {
        [self end:NO];
        return;
    }
    BOOL sameApp = [request.source isSameContainerAs:request.destination];
    WQMOperationRecord *record = [WQMOperationStore beginOperation:move ? WQMOperationKindMoveFiles : WQMOperationKindCopyFiles
                                                          appName:request.source.displayName
                                                 bundleIdentifier:request.source.bundleIdentifier];
    if (!sameApp) {
        record.targetAppName = request.destination.displayName;
        record.targetBundleIdentifier = request.destination.bundleIdentifier;
    }
    NSString *from = sameApp ? (request.sourceRelative ?: @"") : [self placeOf:request.source relative:request.sourceRelative];
    NSString *to = sameApp ? request.destinationRelative : [self placeOf:request.destination relative:request.destinationRelative];
    record.scope = [NSString stringWithFormat:@"%@ → %@", from.length ? from : @"/", to];
    [WQMOperationStore updateRecord:record];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        WQMMoveCopyResult *result = [WQMMoveCopyService runRequest:request
            progress:^(NSUInteger done, NSUInteger total, NSString *name) {
                NSString *status = [NSString stringWithFormat:@"%lu/%lu · %@", (unsigned long)MIN(done + 1, total),
                                    (unsigned long)total, name];
                dispatch_async(dispatch_get_main_queue(), ^{ [WQMLongOperationBanner.shared updateStatus:status]; });
            } isCancelled:^BOOL {
                __strong typeof(weakSelf) self = weakSelf;
                return self && atomic_load(&self->_cancelled);
            }];
        dispatch_async(dispatch_get_main_queue(), ^{
            [WQMLongOperationBanner.shared hideWithCompletion:^{
                __strong typeof(weakSelf) self = weakSelf;
                [self finishRecord:record result:result];
            }];
        });
    });
}

- (void)finishRecord:(WQMOperationRecord *)record result:(WQMMoveCopyResult *)result
{
    BOOL move = [self move];
    NSString *summary = [result failureSummaryForMode:_mode];
    record.bytes = result.bytes;
    record.finishedAt = NSDate.date;
    record.trashSessionPaths = result.trashSessionPaths ?: @[];
    record.message = [NSString stringWithFormat:move ? WQML(@"MOVE_HISTORY_ITEMS", @"移动 %lu 项")
                                                     : WQML(@"COPY_HISTORY_ITEMS", @"复制 %lu 项"),
                      (unsigned long)result.transferred];
    if (result.insufficientSpace) {
        record.status = WQMOperationStatusFailure;
        record.errorMessage = WQML(@"COPY_NO_SPACE_TITLE", @"空间不足");
    } else if (result.cancelled) {
        record.status = WQMOperationStatusCancelled;
    } else {
        record.status = result.failures.count ? WQMOperationStatusFailure : WQMOperationStatusSuccess;
    }
    if (summary.length) record.errorMessage = summary;
    [WQMOperationStore updateRecord:record];

    // What happened, in the user's terms.
    NSString *title;
    if (result.insufficientSpace) title = WQML(@"COPY_NO_SPACE_TITLE", @"空间不足");
    else if (result.cancelled) title = move ? WQML(@"MOVE_RESULT_STOPPED", @"移动已停止") : WQML(@"COPY_RESULT_STOPPED", @"复制已停止");
    else if (!result.failures.count) title = move ? WQML(@"MOVE_RESULT_DONE", @"已移动") : WQML(@"COPY_RESULT_DONE", @"已复制");
    else if (result.transferred) title = WQML(@"MOVE_RESULT_PARTIAL", @"部分完成");
    else title = move ? WQML(@"MOVE_RESULT_FAILED", @"未能移动") : WQML(@"COPY_RESULT_FAILED", @"未能复制");
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    NSString *to = [self placeOf:_request.destination relative:_request.destinationRelative];
    [lines addObject:[NSString stringWithFormat:move ? WQML(@"MOVE_RESULT_MESSAGE", @"%lu 项（%@）已移动到 %@。")
                                                     : WQML(@"COPY_RESULT_MESSAGE", @"%lu 项（%@）已复制到 %@。"),
                      (unsigned long)result.transferred, WQMFormatBytes(result.bytes), to]];
    if (result.skipped) {
        [lines addObject:[NSString stringWithFormat:WQML(@"MOVE_RESULT_SKIPPED", @"跳过了 %lu 项。"), (unsigned long)result.skipped]];
    }
    if (result.replaced) {
        [lines addObject:[NSString stringWithFormat:WQML(@"MOVE_RESULT_REPLACED", @"目标处原来的 %lu 项已移入回收站，可以找回。"),
                          (unsigned long)result.replaced]];
    }
    if (result.foldersLeftInPlace) {
        [lines addObject:[NSString stringWithFormat:WQML(@"MOVE_RESULT_LEFT", @"%lu 个文件夹里还有跳过的项目，留在了原处。"),
                          (unsigned long)result.foldersLeftInPlace]];
    }
    if (result.specialFilesLeftOut) {
        [lines addObject:[NSString stringWithFormat:WQML(@"COPY_RESULT_SPECIAL", @"%lu 个特殊文件（套接字、管道等）没有复制，App 启动时会自己重建。"),
                          (unsigned long)result.specialFilesLeftOut]];
    }
    if (summary.length) [lines addObject:summary];
    if (result.transferred) [WQMTheme notifyHaptic:UINotificationFeedbackTypeSuccess];

    UIViewController *host = _host;
    if (!host) { [self end:YES]; return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                    message:[lines componentsJoinedByString:@"\n\n"]
                                                             preferredStyle:UIAlertControllerStyleAlert];
    WQMAppModel *destinationApp = _destinationApp;
    NSString *relative = _request.destinationRelative;
    if (result.transferred && destinationApp) {
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"MOVE_RESULT_OPEN", @"打开目标位置")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            [host.navigationController pushViewController:[[WQMSpaceLensViewController alloc] initWithApp:destinationApp
                                                                                             relativePath:relative]
                                                 animated:YES];
            [self end:YES];
        }]];
    }
    if (result.replaced) {
        [alert addAction:[UIAlertAction actionWithTitle:WQML(@"VIEW_TRASH", @"查看回收站")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            [host.navigationController pushViewController:[WQMTrashViewController new] animated:YES];
            [self end:YES];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:WQML(@"OK", @"好") style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { [self end:YES]; }]];
    [host presentViewController:alert animated:YES completion:nil];
}

@end
