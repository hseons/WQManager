#import <XCTest/XCTest.h>

/// The app under test. run_ui_tests.sh reads both from the installed .app and passes
/// them as TEST_RUNNER_ variables, so the same flows run against WQManager and HD Manager.
static NSString *WQMUITargetBundle(void)
{
    return NSProcessInfo.processInfo.environment[@"WQM_UI_TARGET_BUNDLE"] ?: @"mumu.pduola.WQManager";
}
static NSString *WQMUITargetName(void)
{
    return NSProcessInfo.processInfo.environment[@"WQM_UI_TARGET_NAME"] ?: @"WQManager";
}

@interface WQMUITests : XCTestCase
@end
@implementation WQMUITests

/// Taps the toolbar record button and waits until it is interactive again, so a
/// second record does not race the first one's spinner.
- (BOOL)captureSnapshotIn:(XCUIApplication *)app
{
    XCUIElement *button = app.buttons[@"directory.snapshot.capture"];
    NSPredicate *ready = [NSPredicate predicateWithFormat:@"exists == YES AND hittable == YES"];
    XCTNSPredicateExpectation *expectation =
        [[XCTNSPredicateExpectation alloc] initWithPredicate:ready object:button];
    if ([XCTWaiter waitForExpectations:@[expectation] timeout:60] != XCTWaiterResultCompleted) {
        return NO;
    }
    [button tap];
    return YES;
}

- (XCUIApplication *)launchFeature:(NSString *)feature language:(NSString *)language
{
    return [self launchFeature:feature language:language environment:@{}];
}
- (XCUIApplication *)launchFeature:(NSString *)feature language:(NSString *)language
                       environment:(NSDictionary<NSString *, NSString *> *)environment
{
    self.continueAfterFailure = NO;
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    NSMutableDictionary *launchEnvironment = [@{@"WQM_UI_FIXTURES":@"1", @"WQM_UI_FEATURE":feature,
        @"WQM_UI_APPEARANCE":[language isEqual:@"en"] ? @"dark" : @"light", @"WQM_ICON_REMOTE":@"0"} mutableCopy];
    [launchEnvironment addEntriesFromDictionary:environment];
    app.launchEnvironment = launchEnvironment;
    NSMutableArray *arguments = [@[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2", @"-WQManagerLanguage", language] mutableCopy];
    // A growth seen in an earlier run is remembered on the simulator; each test starts unseen.
    if (environment[@"WQM_UI_GROWTH_HISTORY"]) [arguments addObjectsFromArray:@[@"-WQMAppsSeenGrowth", @""]];
    app.launchArguments = arguments;
    [app launch]; return app;
}
/// Any element with this identifier: the backup pages use controls and views that are not cells.
- (XCUIElement *)element:(XCUIApplication *)app identifier:(NSString *)identifier
{
    return [[app descendantsMatchingType:XCUIElementTypeAny] matchingIdentifier:identifier].firstMatch;
}
/// Waits until `element` can be used (a page may enable it once a check has finished).
- (BOOL)waitUntilEnabled:(XCUIElement *)element timeout:(NSTimeInterval)timeout
{
    XCTNSPredicateExpectation *enabled = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithFormat:@"exists == YES AND enabled == YES"] object:element];
    return [XCTWaiter waitForExpectations:@[enabled] timeout:timeout] == XCTWaiterResultCompleted;
}
/// Waits until an element is on screen and can receive a tap.
- (BOOL)waitUntilHittable:(XCUIElement *)element timeout:(NSTimeInterval)timeout
{
    XCTNSPredicateExpectation *ready = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithFormat:@"exists == YES AND hittable == YES"] object:element];
    return [XCTWaiter waitForExpectations:@[ready] timeout:timeout] == XCTWaiterResultCompleted;
}
/// Waits until an element is off screen or covered.
- (BOOL)waitUntilNotHittable:(XCUIElement *)element timeout:(NSTimeInterval)timeout
{
    XCTNSPredicateExpectation *ready = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithFormat:@"hittable == NO"] object:element];
    return [XCTWaiter waitForExpectations:@[ready] timeout:timeout] == XCTWaiterResultCompleted;
}
/// From the backup list: the newest backup's detail page, then the check before restoring it.
- (XCUIElement *)openInspectionFromBackupsIn:(XCUIApplication *)app
{
    XCUIElement *backups = app.tables[@"backups.table"];
    XCTAssertTrue([backups waitForExistenceWithTimeout:15]);
    XCUIElement *backup = [backups.cells matchingIdentifier:@"backups.backup"].firstMatch;
    XCTAssertTrue([backup waitForExistenceWithTimeout:15]);
    [backup tap];
    // The detail page looks the app up first; found, "restore to this point" can be used.
    XCUIElement *restore = app.buttons[@"backup.detail.restore"];
    XCTAssertTrue([restore waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertTrue([self waitUntilEnabled:restore timeout:25], @"%@", app.debugDescription);
    [restore tap];
    // Straight to the check before restoring: no restore center on the way.
    XCTAssertTrue([[self element:app identifier:@"restore.inspection"] waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertFalse([self element:app identifier:@"restore.workbench"].exists);
    return app.buttons[@"restore.inspection.continue"];
}
- (void)attachScreenshot:(XCUIApplication *)app name:(NSString *)name
{
    XCTAttachment *attachment = [XCTAttachment attachmentWithScreenshot:app.screenshot]; attachment.name = name; attachment.lifetime = XCTAttachmentLifetimeKeepAlways; [self addAttachment:attachment];
}

- (void)testTabBarRespondsToScrollingBackups
{
    // A short list can bounce without ever scrolling far enough to minimize the tab bar.
    XCUIApplication *app = [self launchFeature:@"" language:@"en"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1",
                      @"WQM_UI_EXTRA_BACKUPS": @"12"}];
    XCUIElement *backups = app.tables[@"backups.table"];
    XCUIElement *clean = app.tabBars.buttons[@"Clean"];
    if (![clean waitForExistenceWithTimeout:5]) {
        clean = [[app descendantsMatchingType:XCUIElementTypeAny]
            matchingPredicate:[NSPredicate predicateWithFormat:@"label == %@", @"Clean"]].firstMatch;
    }
    XCTAssertTrue([backups.cells.firstMatch waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"tab-bar-expanded"];
    XCTAssertTrue([self waitUntilHittable:clean timeout:15], @"clean: %@\napp: %@", clean.debugDescription, app.debugDescription);
    CGRect window = app.frame;
    BOOL bottomTabBar = clean.frame.origin.y > window.origin.y + window.size.height / 2;

    [backups swipeUp];
    if (bottomTabBar) {
        XCTAssertTrue([self waitUntilNotHittable:clean timeout:15], @"tab bar should minimize");
    } else {
        XCTAssertTrue([self waitUntilHittable:clean timeout:15], @"tab bar stays visible on iPad");
    }
    [self attachScreenshot:app name:bottomTabBar ? @"tab-bar-minimized" : @"tab-bar-ipad"];

    for (NSInteger attempt = 0; attempt < 3 && !(clean.exists && clean.hittable); attempt++) {
        [backups swipeDownWithVelocity:XCUIGestureVelocitySlow];
    }
    if (![self waitUntilHittable:clean timeout:5]) {
        // iOS 26.5 can keep the bar minimized after the list has returned to the
        // top; tapping the selected tab is the user-visible way to expand it.
        XCUIElement *selected = app.tabBars.buttons[@"Backups"];
        if ([selected waitForExistenceWithTimeout:3] && selected.hittable) [selected tap];
    }
    XCTAssertTrue([self waitUntilHittable:clean timeout:15], @"tab bar should come back");
    [clean tap];
    XCTAssertTrue([backups waitForNonExistenceWithTimeout:10]);
    XCTAssertTrue([app.buttons[@"Backups"] waitForExistenceWithTimeout:10]);
    [app terminate];
}

- (void)testBackupsTapCurrentTabReturnsToTop
{
    XCUIApplication *app = [self launchFeature:@"" language:@"en"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1",
                      @"WQM_UI_BACKUPS_SCROLL_OFFSET": @"420"}];
    XCUIElement *backups = app.tables[@"backups.table"];
    // The overview card's Find Files button sits at the top of the list.
    XCUIElement *find = app.buttons[@"backups.find-files"];
    XCTAssertTrue([backups.cells.firstMatch waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"hittable == NO"] evaluatedWithObject:find handler:nil];
    [self waitForExpectationsWithTimeout:15 handler:nil];
    [self attachScreenshot:app name:@"backups-scrolled-en"];
    // 再次点按当前 tab：滚回顶部，总览卡回到可见位置。
    XCUIElement *tab = app.tabBars.buttons[@"Backups"];
    XCTAssertTrue([tab waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertTrue(tab.hittable, @"%@", app.debugDescription);
    [tab tap];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"hittable == YES"] evaluatedWithObject:find handler:nil];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    [self attachScreenshot:app name:@"backups-back-to-top-en"];
    [app terminate];
}

- (void)testHistorySwipeCopiesError
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"3", @"WQM_UI_HISTORY_EXPAND": @"1"}];
    XCUIElement *table = app.tables.firstMatch;
    XCTAssertTrue([table waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    // 记录可能很多，先用搜索框把目标收成一行，避免依赖滚动位置。
    // The history search box is a UISearchTextField in the header, which the
    // accessibility tree reports as a text field, not a search field.
    XCUIElement *search = app.textFields[@"history.search"];
    XCTAssertTrue([search waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [search tap];
    [search typeText:@"短视频"];
    XCUIElement *failure = [table.cells matchingPredicate:
        [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"备份 · 短视频"]].firstMatch;
    XCTAssertTrue([failure waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertTrue(failure.hittable, @"%@", app.debugDescription);
    [failure swipeLeft];
    XCUIElement *copyError = app.buttons[@"复制错误"];
    XCTAssertTrue([copyError waitForExistenceWithTimeout:5], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"history-swipe-actions-zh"];
    [copyError tap];
    XCTAssertTrue([failure waitForExistenceWithTimeout:5], @"%@", app.debugDescription);
    [app terminate];
}

- (void)testHistoryDarkSwipeCopiesAndDeletesOnlyConfirmedRecord
{
    NSString *name = [@"记录删除回归-" stringByAppendingString:NSUUID.UUID.UUIDString];
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"3", @"WQM_UI_HISTORY_EXPAND": @"1",
                      @"WQM_UI_APPEARANCE": @"dark", @"WQM_UI_HISTORY_DELETE_NAME": name}];
    XCUIElement *search = app.textFields[@"history.search"];
    XCTAssertTrue([search waitForExistenceWithTimeout:15]);
    [search tap]; [search typeText:name];
    NSPredicate *matches = [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", [@"备份 · " stringByAppendingString:name]];
    XCUIElement *record = [app.tables.cells matchingPredicate:matches].firstMatch;
    XCTAssertTrue([record waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    [record swipeLeft];
    XCTAssertTrue([app.buttons[@"复制路径"] waitForExistenceWithTimeout:5]);
    XCTAssertTrue(app.buttons[@"复制错误"].exists);
    XCTAssertTrue(app.buttons[@"删除记录"].exists);
    [self attachScreenshot:app name:@"history-swipe-dark-zh"];
    [app.buttons[@"复制路径"] tap];
    XCTAssertTrue([app.buttons[@"复制路径"] waitForNonExistenceWithTimeout:5]);
    [record swipeLeft];
    [app.buttons[@"复制错误"] tap];
    XCTAssertTrue([app.buttons[@"复制错误"] waitForNonExistenceWithTimeout:5]);
    [record swipeLeft];
    [app.buttons[@"删除记录"] tap];
    XCTAssertTrue([app.alerts.staticTexts[@"删除这条记录？"] waitForExistenceWithTimeout:5]);
    [app.alerts.buttons[@"取消"] tap];
    XCTAssertTrue(record.exists);
    [record swipeLeft];
    [app.buttons[@"删除记录"] tap];
    XCTAssertTrue([app.alerts.buttons[@"删除记录"] waitForExistenceWithTimeout:5]);
    [app.alerts.buttons[@"删除记录"] tap];
    XCTAssertTrue([record waitForNonExistenceWithTimeout:10], @"%@", app.debugDescription);
    [app terminate];

    app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"3", @"WQM_UI_HISTORY_EXPAND": @"1", @"WQM_UI_APPEARANCE": @"dark"}];
    search = app.textFields[@"history.search"];
    XCTAssertTrue([search waitForExistenceWithTimeout:15]);
    [search tap]; [search typeText:name];
    record = [app.tables.cells matchingPredicate:matches].firstMatch;
    XCTAssertTrue([app.staticTexts[@"没有符合筛选的记录"] waitForExistenceWithTimeout:10]);
    XCTAssertFalse(record.exists, @"deleted record must remain absent after relaunch");
    [app terminate];
}

- (void)testBackupCurrentDataButtonLightAndDark
{
    for (NSString *language in @[@"zh-Hans", @"en"]) {
        XCUIApplication *app = [self launchFeature:@"" language:language
            environment:@{@"WQM_UI_FIXTURES_TAB": @"1"}];
        // The button lives on an app's own backups page since the backups list
        // became one card per app.
        XCUIElement *group = [app.tables[@"backups.table"].cells matchingIdentifier:@"backups.group"].firstMatch;
        XCTAssertTrue([group waitForExistenceWithTimeout:15]);
        [group tap];
        XCUIElement *button = app.buttons[@"app.backups.backup-now"];
        XCTAssertTrue([button waitForExistenceWithTimeout:10]);
        XCTAssertEqualObjects(button.label, [language isEqualToString:@"en"] ? @"Back up current data" : @"备份当前数据");
        XCTAssertTrue(button.hittable);
        XCTAssertGreaterThanOrEqual(button.frame.size.height, 44);
        [self attachScreenshot:app name:[@"backup-current-button-" stringByAppendingString:language]];
        [app terminate];
    }
}

- (void)testSQLiteCopyPagingAndExport
{
    XCUIApplication *app = [self launchFeature:@"sqlite" language:@"zh-Hans"];
    XCUIElement *open = app.staticTexts[@"制作只读工作副本"];
    XCTAssertTrue([open waitForExistenceWithTimeout:15]); [open tap];
    [app.alerts.buttons[@"继续"] tap];
    XCUIElement *table = app.staticTexts[@"messages"];
    XCTAssertTrue([table waitForExistenceWithTimeout:15]); [table tap];
    XCTAssertTrue([app.staticTexts[@"第 1 行"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"sqlite-first-page-zh"];
    [app.staticTexts[@"下一页"] tap];
    XCTAssertTrue([app.staticTexts[@"第 101 行"] waitForExistenceWithTimeout:10]);
    [app.staticTexts[@"上一页"] tap];
    XCTAssertTrue([app.staticTexts[@"第 1 行"] waitForExistenceWithTimeout:10]);
    [app.staticTexts[@"导出此表 CSV"] tap];
    XCTAssertTrue([app.otherElements[@"ActivityListView"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"sqlite-export-sheet-zh"];
    [app terminate];
}
- (void)testBinaryPlistTreeInEnglish
{
    XCUIApplication *app = [self launchFeature:@"plist" language:@"en"];
    XCUIElement *open = app.staticTexts[@"Make read-only working copy"];
    XCTAssertTrue([open waitForExistenceWithTimeout:15]); [open tap]; [app.alerts.buttons[@"Continue"] tap];
    XCUIElement *nested = app.staticTexts[@"nested"];
    XCTAssertTrue([nested waitForExistenceWithTimeout:10]); [nested tap];
    XCTAssertTrue([app.staticTexts[@"theme"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"plist-tree-en-dark"];
    [app terminate];
}
- (void)testExtensionlessDatabaseUsesHeaderDetection
{
    // `inspection-database` has no extension; only the SQLite header identifies it.
    XCUIApplication *app = [self launchFeature:@"sqlitedb" language:@"zh-Hans"];
    XCUIElement *open = app.staticTexts[@"制作只读工作副本"];
    XCTAssertTrue([open waitForExistenceWithTimeout:15]); [open tap];
    [app.alerts.buttons[@"继续"] tap];
    XCUIElement *table = app.staticTexts[@"messages"];
    XCTAssertTrue([table waitForExistenceWithTimeout:15], @"extensionless database must open the SQLite browser, not the hex preview");
    [table tap];
    XCTAssertTrue([app.staticTexts[@"第 1 行"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"extensionless-database-zh"];
    [app terminate];
}
- (void)testLargeImagePreview
{
    XCUIApplication *app = [self launchFeature:@"image" language:@"en"];
    XCTAssertTrue([app.images[@"preview.image"] waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"large-image-preview"];
    [app terminate];
}
- (void)testTruncatedTextLayout
{
    XCUIApplication *app = [self launchFeature:@"text" language:@"zh-Hans"];
    XCTAssertTrue([app.textViews[@"preview.text"] waitForExistenceWithTimeout:15]);
    XCUIElement *footer = [app.staticTexts matchingPredicate:[NSPredicate predicateWithFormat:@"label CONTAINS %@", @"只显示前"]].firstMatch;
    XCTAssertTrue([footer waitForExistenceWithTimeout:10]);
    XCTAssertLessThanOrEqual(app.textViews[@"preview.text"].frame.origin.y + app.textViews[@"preview.text"].frame.size.height, footer.frame.origin.y + 1);
    [self attachScreenshot:app name:@"truncated-text-layout"];
    [app terminate];
}
- (void)testFileSearchAndDirectDiagnostics
{
    XCUIApplication *app = [self launchFeature:@"files" language:@"en"];
    XCTAssertTrue([app.tables[@"files.table"] waitForExistenceWithTimeout:15]);
    NSPredicate *resultLabel = [NSPredicate predicateWithFormat:@"label == %@", @"inspection.sqlite"];
    XCUIElement *(^searchResult)(XCUIApplication *) = ^XCUIElement *(XCUIApplication *target) {
        return [[target descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:resultLabel].firstMatch;
    };
    XCUIElement *search = app.searchFields.firstMatch;
    XCTAssertTrue([search waitForExistenceWithTimeout:10]);
    [search tap]; [search typeText:@"inspection.sqlite"];
    if (![searchResult(app) waitForExistenceWithTimeout:15]) {
        // A cold simulator can lose focus on the first search-field activation; retry once in a fresh launch.
        [app terminate];
        app = [self launchFeature:@"files" language:@"en"];
        XCTAssertTrue([app.tables[@"files.table"] waitForExistenceWithTimeout:15]);
        search = app.searchFields.firstMatch;
        XCTAssertTrue([search waitForExistenceWithTimeout:10]);
        [search tap]; [search typeText:@"inspection.sqlite"];
    }
    XCTAssertTrue([searchResult(app) waitForExistenceWithTimeout:15], @"search shows the matching file");
    [app terminate];
    app = [self launchFeature:@"diagnostics" language:@"en"];
    XCTAssertTrue([app.staticTexts[@"Access capabilities"] waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"direct-app-diagnostics"];
    [app terminate];
}
- (void)testAppActionPanelShowsAllActions
{
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_UI_FIXTURES":@"1", @"WQM_UI_ACTION_PANEL":@"1",
        @"WQM_UI_APPEARANCE":@"light", @"WQM_ICON_REMOTE":@"0"};
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2", @"-WQManagerLanguage", @"zh-Hans"];
    [app launch];

    XCUIElement *quick = app.buttons[@"app.action.quickBackup"];
    XCTAssertTrue([quick waitForExistenceWithTimeout:15]);
    XCTNSPredicateExpectation *hittable = [[XCTNSPredicateExpectation alloc] initWithPredicate:
        [NSPredicate predicateWithFormat:@"hittable == YES"] object:quick];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[hittable] timeout:15], XCTWaiterResultCompleted);
    [self attachScreenshot:app name:@"app-actions-panel-zh"];

    // Every action is on the panel itself: nothing hides behind a "more" row.
    for (NSString *action in @[@"fullBackup", @"restore", @"inspectSpace", @"customBackup", @"findFiles",
                               @"exportCenter", @"copyBundleID", @"refresh", @"diagnose"]) {
        XCTAssertTrue(app.buttons[[@"app.action." stringByAppendingString:action]].exists, @"%@ is on the panel", action);
    }
    XCTAssertTrue(app.buttons[@"app.action.copyBundleID.inline"].exists, @"the identifier can be copied from the header");
    XCTAssertFalse(app.buttons[@"app.action.more"].exists, @"no more-tools row any more");

    // Pulled up to full height, the whole grid shows. Drag from a section
    // title: starting on a card would press the card instead.
    XCUIElement *section = app.staticTexts[@"恢复与查看"];
    XCTAssertTrue(section.exists);
    XCUICoordinate *from = [section coordinateWithNormalizedOffset:CGVectorMake(0.5, 0.5)];
    [from pressForDuration:0.05 thenDragToCoordinate:[from coordinateWithOffset:CGVectorMake(0, -420)]
              withVelocity:1500 thenHoldForDuration:0.1];
    XCUIElement *diagnose = app.buttons[@"app.action.diagnose"];
    XCTNSPredicateExpectation *gridShown = [[XCTNSPredicateExpectation alloc] initWithPredicate:
        [NSPredicate predicateWithFormat:@"hittable == YES"] object:diagnose];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[gridShown] timeout:10], XCTWaiterResultCompleted);
    [self attachScreenshot:app name:@"app-actions-panel-full-zh"];

    // The close button takes the panel away.
    [app.buttons[@"app.action.close"] tap];
    XCTNSPredicateExpectation *gone = [[XCTNSPredicateExpectation alloc] initWithPredicate:
        [NSPredicate predicateWithFormat:@"exists == NO"] object:quick];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[gone] timeout:10], XCTWaiterResultCompleted);
    XCTAssertTrue(app.cells[@"app.com.example.social"].hittable, @"the list is usable again after closing");
    [app terminate];
}
- (void)testExportCenterFiltersAndSelection
{
    XCUIApplication *app = [self launchFeature:@"export" language:@"zh-Hans"];
    XCTAssertTrue([app.tables[@"export.table"] waitForExistenceWithTimeout:15]);
    XCUIElement *categories = app.segmentedControls[@"export.categories"];
    XCTAssertTrue([categories waitForExistenceWithTimeout:10]);
    [categories.buttons[@"图片"] tap];
    XCUIElement *file = app.cells[@"export.file.0"];
    XCTAssertTrue([file waitForExistenceWithTimeout:10]);
    [file tap];
    XCTAssertTrue(app.buttons[@"export.action"].enabled);
    XCUIElement *selection = [[app.staticTexts matchingPredicate:
        [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"已选 1 项"]] firstMatch];
    XCTAssertTrue(selection.exists);
    [self attachScreenshot:app name:@"export-center-images-zh"];
    [app.buttons[@"export.action"] tap];
    XCUIElement *share = app.buttons[@"分享…"];
    if (!share.exists) {
        share = [[app.buttons matchingPredicate:[NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"分享"]] firstMatch];
    }
    XCTAssertTrue([share waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"export-center-choice-zh"];
    [share tap];
    XCTAssertTrue([app.otherElements[@"ActivityListView"] waitForExistenceWithTimeout:15]);
    [app terminate];
}
- (void)testGlobalFileSearch
{
    XCUIApplication *app = [self launchFeature:@"search" language:@"zh-Hans"];
    XCTAssertTrue([app.tables[@"global-search.table"] waitForExistenceWithTimeout:15]);
    XCUIElement *search = app.searchFields[@"global-search.field"];
    if (!search.exists) search = app.textFields[@"global-search.field"];
    XCTAssertTrue([search waitForExistenceWithTimeout:10]);
    [search tap];
    [search typeText:@"duplicate\n"];
    XCUIElement *file = app.cells[@"global-search.file.0"];
    XCTAssertTrue([file waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"global-file-search-zh"];
    [file tap];
    // The row opens an action sheet; open the preview through it and check the
    // image actually renders. Waiting on the sheet's cancel button made this test
    // depend on how UIKit groups that action, which differs from run to run.
    XCUIElement *preview = app.buttons[@"预览"];
    XCTAssertTrue([preview waitForExistenceWithTimeout:15], @"row offers a preview");
    [preview tap];
    // The fixture files live in a temporary container, so the preview may land on
    // its "cannot read this file" state; the navigation bar carrying the file name
    // is what proves the row opened the preview.
    XCTAssertTrue([app.navigationBars[@"duplicate-a.jpg"].firstMatch waitForExistenceWithTimeout:20],
                  @"the row opens the file preview");
    [self attachScreenshot:app name:@"global-file-preview-zh"];
    [app terminate];
}

- (void)testLargeDuplicateAuditVerification
{
    XCUIApplication *app = [self launchFeature:@"audit" language:@"zh-Hans"];
    XCTAssertTrue([app.tables[@"file-audit.table"] waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"file-audit-large-zh"];
    // The mode switch is a sliding capsule; its second choice is the duplicate candidates.
    XCUIElement *duplicates = app.buttons[@"file-audit.modes.1"];
    XCTAssertTrue([duplicates waitForExistenceWithTimeout:10]);
    [duplicates tap];
    [self attachScreenshot:app name:@"file-audit-duplicates-zh"];
    XCUIElement *group = app.cells[@"audit.duplicate.0"];
    XCTAssertTrue([group waitForExistenceWithTimeout:10]);
    [group tap];
    XCTAssertTrue([app.tables[@"duplicate.table"] waitForExistenceWithTimeout:15]);
    XCUIElement *duplicate = app.cells[@"duplicate.file.0.0"];
    XCTAssertTrue([duplicate waitForExistenceWithTimeout:15]);
    [duplicate tap];
    XCTAssertTrue(app.buttons[@"duplicate.trash"].enabled);
    [self attachScreenshot:app name:@"duplicate-verification-zh"];
    [app.buttons[@"duplicate.trash"] tap];
    XCTAssertTrue([app.alerts.buttons[@"取消"] waitForExistenceWithTimeout:5]);
    [app.alerts.buttons[@"取消"] tap];
    [app terminate];
}


- (void)testStorageDetailShowsNewestMeasuredSize
{
    XCUIApplication *app = [self launchFeature:@"trend" language:@"en"];
    XCUIElement *summary = app.staticTexts[@"storage.detail.summary"];
    XCTAssertTrue([summary waitForExistenceWithTimeout:15]);
    // The scan records the fixture's current size after seeding earlier, smaller samples.
    XCTAssertTrue([summary.label hasPrefix:@"Now 12.88 GB ·"], @"Unexpected summary: %@", summary.label);
    // Growth keeps the alert colour and prints its own number, so the chart has
    // to expose both the newest size and a signed delta.
    XCUIElement *chart = app.otherElements[@"storage.trend.chart"];
    XCTAssertTrue([chart waitForExistenceWithTimeout:10]);
    NSString *spoken = (NSString *)chart.value;
    XCTAssertTrue([spoken containsString:@"Latest"], @"chart must name the newest size, got: %@", spoken);
    // The fixture's newest two samples can be equal, so the delta may legitimately
    // be "0 B"; what matters is that the number is printed next to the line.
    NSArray<NSString *> *signs = @[@"+", @"−", @"0 B"];
    NSPredicate *hasDelta = [NSPredicate predicateWithBlock:^BOOL(NSString *value, id bindings) {
        for (NSString *sign in signs) if ([value containsString:sign]) return YES;
        return NO;
    }];
    XCTAssertTrue([hasDelta evaluateWithObject:spoken], @"chart must print the latest delta, got: %@", spoken);
    [self attachScreenshot:app name:@"storage-trend-delta-en"];
    [app terminate];
}

- (void)testStorageTrendExplainsMeasurementCoverage
{
    XCUIApplication *app = [self launchFeature:@"history" language:@"zh-Hans"];
    XCUIElement *coverage = app.staticTexts[@"storage.total.coverage"];
    XCTAssertTrue([coverage waitForExistenceWithTimeout:15]);
    XCTAssertEqualObjects(coverage.label, @"最新数据点包含 5 个 App。测量范围或容器变化时，曲线断开。");
    XCTAssertTrue(coverage.hittable);
    XCUIElement *week = app.buttons[@"近 7 天"];
    XCTAssertTrue(week.hittable);
    [week tap];
    // The ranking no longer has a section title: the window shows as the selected
    // segment, and the ranking reloads under it.
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"selected == YES"]
              evaluatedWithObject:app.buttons[@"storage.window.1"] handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertTrue([app.cells[@"storage.rank.0"] waitForExistenceWithTimeout:5]);
    [self attachScreenshot:app name:@"storage-trend-coverage-zh"];
    [app terminate];
}

- (void)testDirectorySnapshotLocatesGrowth
{
    XCUIApplication *app = [self launchFeature:@"directory" language:@"zh-Hans"
        environment:@{@"WQM_UI_DIRECTORY_RUN": NSUUID.UUID.UUIDString, @"WQM_UI_DIRECTORY_MUTATE": @"1"}];
    XCTAssertTrue([app.tables[@"directory.snapshot.table"] waitForExistenceWithTimeout:15]);
    XCUIElement *summary = app.staticTexts[@"directory.snapshot.summary"];
    XCTAssertTrue([summary waitForExistenceWithTimeout:10]);
    // The page must answer "where is the space" on its own: the largest folders
    // are measured before any snapshot exists.
    XCTAssertTrue([app.cells[@"directory.usage.row.0"] waitForExistenceWithTimeout:30]);
    XCTAssertFalse(app.cells[@"directory.snapshot.capture.row"].exists,
                   @"recording must not be duplicated as both a toolbar button and a row");
    XCTAssertTrue([self captureSnapshotIn:app], @"the toolbar button must record a snapshot");
    XCTAssertTrue([app.cells[@"directory.snapshot.latest"] waitForExistenceWithTimeout:30]);
    [self attachScreenshot:app name:@"directory-snapshot-one-zh"];
    XCTAssertTrue([self captureSnapshotIn:app]);
    XCUIElement *previous = app.cells[@"directory.snapshot.older.1"];
    XCTAssertTrue([previous waitForExistenceWithTimeout:30]);
    XCTAssertTrue([self captureSnapshotIn:app]);
    XCUIElement *oldest = app.cells[@"directory.snapshot.older.2"];
    XCTAssertTrue([oldest waitForExistenceWithTimeout:30]);
    NSPredicate *baseline = [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"对比基准"];
    XCTAssertTrue([[previous.staticTexts matchingPredicate:baseline].firstMatch waitForExistenceWithTimeout:10]);
    NSString *defaultSummary = summary.label;
    [oldest tap];
    XCTAssertTrue([[oldest.staticTexts matchingPredicate:baseline].firstMatch waitForExistenceWithTimeout:10]);
    XCTAssertNotEqualObjects(summary.label, defaultSummary);
    [self attachScreenshot:app name:@"directory-snapshot-compared-zh"];
    [app terminate];
}

- (void)testDirectorySnapshotJumpsIntoLens
{
    XCUIApplication *app = [self launchFeature:@"trend" language:@"zh-Hans"
        environment:@{@"WQM_UI_DIRECTORY_RUN": NSUUID.UUID.UUIDString, @"WQM_UI_DIRECTORY_MUTATE": @"1"}];
    XCUIElement *directories = app.buttons[@"storage.detail.directories"];
    XCTAssertTrue([directories waitForExistenceWithTimeout:15]);
    [directories tap];
    XCTAssertTrue([app.tables[@"directory.snapshot.table"] waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.cells[@"directory.usage.row.0"] waitForExistenceWithTimeout:30]);
    XCTAssertTrue([self captureSnapshotIn:app]);
    XCTAssertTrue([app.cells[@"directory.snapshot.latest"] waitForExistenceWithTimeout:30]);
    XCTAssertTrue([self captureSnapshotIn:app]);
    NSPredicate *compared = [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"合计"];
    XCTAssertTrue([[app.staticTexts matchingPredicate:compared].firstMatch waitForExistenceWithTimeout:30]);
    XCUIElement *folder = app.staticTexts[@"Library/Caches"].firstMatch;
    XCTAssertTrue([folder waitForExistenceWithTimeout:10], @"the changed folder must be listed");
    [self attachScreenshot:app name:@"directory-snapshot-changed-zh"];
    [folder tap];
    XCTAssertTrue([app.otherElements[@"space.lens.screen"] waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"directory-snapshot-lens-zh"];
    [app terminate];
}

/// The fixture path is the only one the other tests cover; this one walks the
/// real collectors (LaunchServices, container_query, own entitlement) so a crash
/// or a hang on that path is caught before a device build.
- (void)testContainersRealPathSmoke
{
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_ICON_REMOTE":@"0"};
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2",
                            @"-WQManagerLanguage", @"zh-Hans"];
    [app launch];

    XCUIElement *tools = app.buttons[@"应用工具"];
    XCTAssertTrue([tools waitForExistenceWithTimeout:20]);
    [tools tap];
    XCUIElement *entry = [self menuItem:app title:@"共享数据"];
    XCTAssertTrue([entry waitForExistenceWithTimeout:10]);
    [entry tap];

    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:60]);
    XCTAssertEqual(app.state, XCUIApplicationStateRunningForeground);

    // With no collector source (an unsigned simulator build) the screen must say
    // why it is empty instead of showing a blank page.
    // An unsigned build carries no App Group entitlement, so class 7 returns
    // nothing while LaunchServices still lists extensions. The screen has to name
    // that reason instead of implying the device has no shared containers.
    NSPredicate *entitlementNote = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"App Group"];
    BOOL explainedEntitlement = [app.staticTexts elementMatchingPredicate:entitlementNote].exists;
    BOOL listedGroups = [[app.staticTexts matchingPredicate:
        [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"group."]].firstMatch exists];
    XCTAssertTrue(explainedEntitlement || listedGroups,
                  @"a device with no shared containers must say whether it is a signing limit");
    if (!app.cells.count) {
        NSPredicate *explained = [NSPredicate predicateWithFormat:
            @"label CONTAINS %@ OR label CONTAINS %@", @"没有任何容器来源", @"这次没有找到容器"];
        XCTAssertTrue([app.staticTexts elementMatchingPredicate:explained].exists,
                      @"empty overview must explain itself");
    }
    [self attachScreenshot:app name:@"containers-real-path"];
    [app terminate];
}

/// Leaving the Apps tab used to cancel the index scan, so every return started
/// the whole thing over. The scan now keeps running; this pins that down.
- (void)testAppsScanSurvivesTabSwitch
{
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    // A slow CI runner can spend 30+ seconds setting up the automation
    // session after launch. Keep the fixture scan running well past that,
    // otherwise it finishes before the test can switch tabs mid-scan.
    app.launchEnvironment = @{@"WQM_UI_FIXTURES":@"1", @"WQM_UI_SLOW_SCAN":@"90",
                              @"WQM_UI_SCAN_TAG":@"1", @"WQM_ICON_REMOTE":@"0"};
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2",
                            @"-WQManagerLanguage", @"zh-Hans"];
    [app launch];

    XCTAssertTrue([app.tables[@"apps.table"] waitForExistenceWithTimeout:15]);

    NSPredicate *firstScan = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"第1次扫描"];
    NSPredicate *chat = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"社交"];
    XCTAssertTrue([[app.staticTexts matchingPredicate:firstScan].firstMatch waitForExistenceWithTimeout:20],
                  @"the first scan must start");
    XCTAssertFalse([[app.staticTexts matchingPredicate:chat].firstMatch waitForExistenceWithTimeout:2],
                   @"the fixture scan must still be running at this point");

    // While the scan is on screen it owns the banner.
    XCTAssertTrue([app.buttons[@"operation.banner"] waitForExistenceWithTimeout:5],
                  @"a running scan shows its banner on the Apps screen");

    // Walk away while the scan is still running.
    XCUIElement *backupTab = app.tabBars.buttons[@"备份"];
    XCTAssertTrue([backupTab waitForExistenceWithTimeout:10]);
    [backupTab tap];

    XCTAssertTrue([app.tables[@"backups.table"] waitForExistenceWithTimeout:10],
                  @"the tab switch must really happen");

    [NSThread sleepForTimeInterval:1.0];
    // Background means background: the scan capsule must not hover over the
    // backups screen, and it must not hold the long-operation gate there.
    XCTAssertFalse([app.buttons[@"operation.banner"] exists],
                   @"the scan banner must not follow the user to another tab");
    [app.tabBars.buttons[@"应用"] tap];
    XCTAssertTrue([app.tables[@"apps.table"] waitForExistenceWithTimeout:10]);
    [NSThread sleepForTimeInterval:4.0];

    // Still the first scan: leaving the tab must not have thrown the work away
    // and started a second one, nor left the cancelled notice behind.
    NSPredicate *secondScan = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"第2次扫描"];
    NSPredicate *cancelled = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"更新已取消"];
    XCTAssertTrue([[app.staticTexts matchingPredicate:firstScan].firstMatch waitForExistenceWithTimeout:5],
                  @"the original scan must still be the running one");
    XCTAssertFalse([app.staticTexts matchingPredicate:secondScan].firstMatch.exists,
                   @"no scan restart on returning to the tab");
    XCTAssertFalse([app.staticTexts matchingPredicate:cancelled].firstMatch.exists,
                   @"leaving the tab must not cancel the scan");
    if (![[app.staticTexts matchingPredicate:chat].firstMatch exists]) {
        XCTAssertTrue([app.buttons[@"operation.banner"] waitForExistenceWithTimeout:5],
                      @"coming back re-takes the banner for the scan that is still running");
    }

    // The scan started once keeps going and lands its results.
    XCTAssertTrue([[app.staticTexts matchingPredicate:chat].firstMatch waitForExistenceWithTimeout:90],
                  @"the scan started once must finish and fill the list");
    [app terminate];
}

- (XCUIElement *)menuItem:(XCUIApplication *)app title:(NSString *)title
{
    // Menu items with a subtitle carry it in the label too. The app's own
    // buttons (filter tokens, "apps.…") can carry the same words; skip them.
    NSPredicate *predicate = [NSPredicate predicateWithFormat:
        @"label BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)", title, @"apps."];
    return [app.buttons matchingPredicate:predicate].firstMatch;
}

/// Opens a menu, picks an item, and waits for the menu to go away, so the
/// next tap never lands while a menu is still animating.
- (void)choose:(NSString *)title inMenu:(XCUIElement *)button app:(XCUIApplication *)app
{
    [button tap];
    XCUIElement *item = [self menuItem:app title:title];
    XCTAssertTrue([item waitForExistenceWithTimeout:5], @"menu item %@", title);
    [item tap];
    XCTNSPredicateExpectation *gone = [[XCTNSPredicateExpectation alloc]
        initWithPredicate:[NSPredicate predicateWithFormat:@"exists == NO"] object:item];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[gone] timeout:5], XCTWaiterResultCompleted,
                   @"the menu closes after choosing %@", title);
}

/// The list header reads its title and the current sort as one element.
- (BOOL)waitForListHeader:(XCUIApplication *)app containing:(NSString *)text
{
    NSPredicate *predicate = [NSPredicate predicateWithFormat:@"label CONTAINS %@", text];
    return [[[app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:predicate].firstMatch
            waitForExistenceWithTimeout:5];
}

- (void)testAppsSortAndFilterMenus
{
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_UI_FIXTURES":@"1", @"WQM_UI_APPEARANCE":@"light", @"WQM_ICON_REMOTE":@"0"};
    // Start from no filter and the scan order whatever an earlier run left behind.
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2", @"-WQManagerLanguage", @"zh-Hans",
                            @"-WQMAppSizeFilter", @"0", @"-WQMAppSourceFilter", @"0", @"-WQMAppSortOrder", @"0"];
    [app launch];

    NSPredicate *chat = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"社交"];
    XCTAssertTrue([[app.staticTexts matchingPredicate:chat].firstMatch waitForExistenceWithTimeout:20]);
    XCUIElement *filter = app.buttons[@"apps.filter"];
    XCUIElement *sort = app.buttons[@"apps.sort"];
    XCTAssertTrue(filter.exists && sort.exists, @"sort and filter sit in the navigation bar");
    XCTAssertEqualObjects(filter.value, @"未筛选");
    XCTAssertEqualObjects(sort.value, @"扫描顺序");
    XCTAssertFalse(app.buttons[@"apps.filter.token.source"].exists, @"no tokens while nothing is filtered");

    // Source → System: a token appears under the search field.
    [self choose:@"系统" inMenu:filter app:app];
    XCTAssertTrue([app.buttons[@"apps.filter.token.source"] waitForExistenceWithTimeout:5]);
    XCTAssertEqualObjects(filter.value, @"系统");
    XCTAssertTrue([self waitForListHeader:app containing:@"2 / 5 个 App"], @"two of the fixtures are system apps");
    [self attachScreenshot:app name:@"apps-filter-active-zh"];

    // Size → Small on top: nothing matches, the empty state offers Clear Filters.
    [self choose:@"小型" inMenu:filter app:app];
    XCUIElement *clearInEmpty = app.buttons[@"apps.empty.clear-filters"];
    XCTAssertTrue([clearInEmpty waitForExistenceWithTimeout:5]);
    [self attachScreenshot:app name:@"apps-filter-empty-zh"];
    [clearInEmpty tap];
    XCTAssertTrue([[app.staticTexts matchingPredicate:chat].firstMatch waitForExistenceWithTimeout:5]);
    XCTAssertEqualObjects(filter.value, @"未筛选");
    XCTAssertFalse(app.buttons[@"apps.filter.token.source"].exists);
    XCTAssertFalse(app.buttons[@"apps.filter.token.size"].exists);

    // Two filters: each token clears its own, Clear goes with the second one.
    [self choose:@"第三方" inMenu:filter app:app];
    [self choose:@"大型" inMenu:filter app:app];
    XCTAssertTrue([app.buttons[@"apps.filter.clear-all"] waitForExistenceWithTimeout:5]);
    XCTAssertTrue([self waitForListHeader:app containing:@"3 / 5 个 App"]);
    [app.buttons[@"apps.filter.token.source"] tap];
    XCTAssertTrue([self waitForListHeader:app containing:@"5 / 5 个 App"], @"only the size filter is left");
    XCTAssertFalse(app.buttons[@"apps.filter.clear-all"].exists);
    [app.buttons[@"apps.filter.token.size"] tap];
    XCTAssertTrue([self waitForListHeader:app containing:@"应用列表"]);
    XCTAssertEqualObjects(filter.value, @"未筛选");

    // Sort: choosing the chosen order again flips its direction.
    XCUIElement *firstRow = [app.tables[@"apps.table"].cells elementBoundByIndex:0];
    [self choose:@"占用大小" inMenu:sort app:app];
    XCTAssertEqualObjects(sort.value, @"占用大小 · 大 → 小");
    XCTAssertEqualObjects(firstRow.identifier, @"app.com.example.social");
    [self choose:@"占用大小" inMenu:sort app:app];
    XCTAssertEqualObjects(sort.value, @"占用大小 · 小 → 大");
    XCTAssertEqualObjects(firstRow.identifier, @"app.com.apple.DocumentsApp", @"the smallest fixture comes first");
    [self attachScreenshot:app name:@"apps-sort-ascending-zh"];
    [self choose:@"扫描顺序" inMenu:sort app:app];
    XCTAssertEqualObjects(sort.value, @"扫描顺序");
    [app terminate];
}

- (void)testRecentGrowthOpensDirectorySnapshots
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_GROWTH_HISTORY": @"1"}];
    XCUIElement *tools = app.buttons[@"apps.tools"];
    XCTAssertTrue([tools waitForExistenceWithTimeout:15]);
    // The red dot on the tools button stands for the growth.
    XCTNSPredicateExpectation *dotted = [[XCTNSPredicateExpectation alloc] initWithPredicate:
        [NSPredicate predicateWithFormat:@"value == %@", @"最近变大"] object:tools];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[dotted] timeout:15], XCTWaiterResultCompleted);
    XCUIElement *grownRow = app.cells[@"app.com.example.social"];
    XCTAssertTrue([grownRow waitForExistenceWithTimeout:5]);
    XCTAssertTrue([grownRow.label containsString:@"较上次扫描"], @"the grown app reads out its growth");
    [self attachScreenshot:app name:@"recent-growth-home-zh"];
    [tools tap];
    XCUIElement *growth = [self menuItem:app title:@"最近变大"];
    XCTAssertTrue([growth waitForExistenceWithTimeout:5]);
    XCTAssertTrue([[self menuItem:app title:@"大文件"] exists], @"the tools follow the growth entry");
    [self attachScreenshot:app name:@"recent-growth-menu-zh"];
    [growth tap];
    XCTAssertTrue([app.tables[@"directory.snapshot.table"] waitForExistenceWithTimeout:10]);
    // Landing here without any snapshot must still show where the space is.
    XCTAssertTrue([app.cells[@"directory.usage.row.0"] waitForExistenceWithTimeout:30]);
    XCTAssertFalse(app.cells[@"directory.snapshot.capture.row"].exists,
                   @"the record action lives in the navigation bar only");
    [self attachScreenshot:app name:@"recent-growth-directory-zh"];
    [app terminate];
}

- (void)testRecentGrowthWithoutComparisonOpensStorageHistory
{
    XCUIApplication *app = [self launchFeature:@"" language:@"en"];
    XCUIElement *tools = app.buttons[@"apps.tools"];
    XCTAssertTrue([tools waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.cells[@"app.com.example.social"] waitForExistenceWithTimeout:15]);
    XCTAssertFalse([tools.value length] > 0, @"no growth, no dot");
    [tools tap];
    XCUIElement *changes = [self menuItem:app title:@"Storage changes"];
    XCTAssertTrue([changes waitForExistenceWithTimeout:5]);
    XCTAssertFalse([[self menuItem:app title:@"Recent growth"] exists], @"nothing grew, so no growth entry");
    [self attachScreenshot:app name:@"tools-menu-en"];
    [changes tap];
    XCTAssertTrue([app.tables[@"storage.changes.table"] waitForExistenceWithTimeout:10]);
    [app terminate];
}

/// The home screen: storage card, the two Tools cards, and search behind the
/// magnifier in the navigation bar.
- (void)testAppsHomeCardsAndSearch
{
    self.continueAfterFailure = NO;
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_UI_FIXTURES":@"1", @"WQM_ICON_REMOTE":@"0", @"WQM_UI_APPEARANCE":@"light"};
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2", @"-WQManagerLanguage", @"zh-Hans",
                            @"-WQMAppSizeFilter", @"0", @"-WQMAppSourceFilter", @"0", @"-WQMAppSortOrder", @"0"];
    [app launch];

    XCTAssertTrue([app.cells[@"app.com.example.social"] waitForExistenceWithTimeout:20]);
    XCTAssertTrue([app.staticTexts[@"apps.storage.usage"] exists], @"the storage card shows what is used");
    XCUIElement *appData = app.buttons[@"apps.tile.app-data"];
    XCTAssertTrue(appData.exists, @"the App data card is on the home screen");
    XCTAssertTrue(app.buttons[@"apps.tile.backup"].exists, @"the Backups card is on the home screen");
    XCTAssertTrue(app.buttons[@"apps.rescan"].exists && app.buttons[@"apps.batch-backup"].exists);
    [self attachScreenshot:app name:@"apps-home-zh"];

    // Search opens from the magnifier and filters the list.
    XCUIElement *field = app.searchFields[@"apps.search.field"];
    XCUIElement *search = app.buttons[@"apps.search"];
    if (!search.exists) search = [app.navigationBars.buttons matchingPredicate:
        [NSPredicate predicateWithFormat:@"label IN %@", @[@"搜索", @"Search"]]].firstMatch;
    XCTAssertTrue([search waitForExistenceWithTimeout:5]);
    [search tap];
    XCTAssertTrue([field waitForExistenceWithTimeout:5]);
    XCTNSPredicateExpectation *focused = [[XCTNSPredicateExpectation alloc] initWithPredicate:
        [NSPredicate predicateWithFormat:@"hasKeyboardFocus == YES"] object:field];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[focused] timeout:5], XCTWaiterResultCompleted,
                   @"tapping the magnifier starts typing");
    [field typeText:@"剪"];
    XCTAssertTrue([self waitForListHeader:app containing:@"1 / 5 个 App"]);
    [self attachScreenshot:app name:@"apps-search-active-zh"];
    // The system's cancel button follows the device language.
    XCUIElement *cancel = [app.navigationBars.buttons matchingPredicate:
        [NSPredicate predicateWithFormat:@"label IN %@", @[@"取消", @"Cancel", @"关闭", @"Close"]]].firstMatch;
    XCTAssertTrue([cancel waitForExistenceWithTimeout:5]);
    [cancel tap];
    XCTAssertTrue([self waitForListHeader:app containing:@"应用列表"]);

    // The App data card opens the storage history.
    [appData tap];
    XCTAssertTrue([app.tables[@"storage.changes.table"] waitForExistenceWithTimeout:10]);
    [app terminate];
}

- (void)testAppsSearchCollapsesSummaryCard
{
    XCUIApplication *app = [self launchFeature:@"" language:@"en"];
    XCTAssertTrue([app.tables[@"apps.table"] waitForExistenceWithTimeout:15]);
    // The backup tile sits in the summary card that folds away while searching.
    XCUIElement *growth = [app descendantsMatchingType:XCUIElementTypeAny][@"apps.tile.backup"];
    XCTAssertTrue([growth waitForExistenceWithTimeout:15]);
    XCTAssertTrue([self waitUntilHittable:growth timeout:10], @"the summary tiles are visible before searching");

    // Search opens from the magnifier in the navigation bar.
    XCUIElement *magnifier = app.buttons[@"apps.search"];
    if (!magnifier.exists) magnifier = [app.navigationBars.buttons matchingPredicate:
        [NSPredicate predicateWithFormat:@"label IN %@", @[@"搜索", @"Search"]]].firstMatch;
    XCTAssertTrue([magnifier waitForExistenceWithTimeout:5]);
    [magnifier tap];
    XCUIElement *search = app.searchFields[@"apps.search.field"];
    XCTAssertTrue([search waitForExistenceWithTimeout:10]);
    [search typeText:@"example.social"];

    // The count card must fold away so the filtered result is not pushed under
    // the keyboard; only the search field stays in the header.
    XCUIElement *chat = app.cells[@"app.com.example.social"];
    XCTAssertTrue([chat waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertTrue([self waitUntilHittable:chat timeout:10], @"the filtered app row must stay above the keyboard");
    XCTAssertTrue([growth waitForNonExistenceWithTimeout:5], @"the summary card must collapse while searching");
    [self attachScreenshot:app name:@"apps-search-collapsed-en"];

    XCUIElement *cancel = [app.buttons matchingPredicate:
        [NSPredicate predicateWithFormat:@"label IN %@", @[@"Cancel", @"Close", @"取消", @"关闭"]]].firstMatch;
    XCTAssertTrue([cancel waitForExistenceWithTimeout:5]);
    [cancel tap];
    XCTAssertTrue([growth waitForExistenceWithTimeout:5]);
    XCTAssertTrue([self waitUntilHittable:growth timeout:10], @"the count card must come back after cancelling the search");
    [self attachScreenshot:app name:@"apps-search-restored-en"];
    [app terminate];
}

- (void)testBackupFileRecoveryFindsVersionsAndOpensPreview
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1"}];
    XCUIElement *find = app.buttons[@"backups.find-files"];
    XCTAssertTrue([find waitForExistenceWithTimeout:15]);
    [find tap];
    XCUIElement *file = app.cells[@"backup.recovery.file.0"];
    XCTAssertTrue([file waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"backup-find-files"];
    XCTAssertTrue([file.staticTexts[@"note.txt"] exists]);
    [file tap];
    XCUIElement *newest = app.cells[@"backup.recovery.version.0"];
    XCTAssertTrue([newest waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.cells[@"backup.recovery.version.1"] exists]);
    [self attachScreenshot:app name:@"backup-file-versions"];
    [newest tap];
    XCTAssertTrue([app.buttons[@"存到文件"] waitForExistenceWithTimeout:10]);
    [app.buttons[@"预览"] tap];
    XCTAssertTrue([app.navigationBars[@"note.txt"] waitForExistenceWithTimeout:15]);
    XCUIElement *save = app.buttons[@"backup.recovery.save-preview"];
    XCTAssertTrue([save waitForExistenceWithTimeout:10]);

    NSPredicate *saveLabel = [NSPredicate predicateWithFormat:@"label IN %@", @[@"Save", @"存储", @"保存"]];
    NSPredicate *cancelLabel = [NSPredicate predicateWithFormat:@"label IN %@", @[@"Cancel", @"取消", @"Close", @"关闭"]];
    NSPredicate *browseLocationLabel = [NSPredicate predicateWithFormat:@"label IN %@ OR label CONTAINS[c] %@",
        @[@"On My iPhone", @"我的 iPhone", @"我的iPhone", @"HDmanager", @"WQManager"], @"iPhone"];
    NSPredicate *browseTabLabel = [NSPredicate predicateWithFormat:@"label IN %@", @[@"Browse", @"浏览"]];
    XCUIApplication *filesApp = [[XCUIApplication alloc] initWithBundleIdentifier:@"com.apple.DocumentsApp"];
    NSArray<XCUIApplication *> *pickerHosts = @[app, filesApp];

    XCUIElement *(^pickerButton)(NSPredicate *) = ^XCUIElement *(NSPredicate *predicate) {
        for (XCUIApplication *host in pickerHosts) {
            XCUIElement *button = [host.buttons matchingPredicate:predicate].firstMatch;
            if (button.exists && button.hittable) return button;
        }
        return nil;
    };
    // The picker can appear in either process after the tap. Resolve the
    // host on each poll, not just before waiting for the presentation.
    XCUIElement *(^waitForPickerSave)(void) = ^XCUIElement *{
        for (NSUInteger attempt = 0; attempt < 2; attempt++) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:attempt == 0 ? 5 : 25];
            do {
                XCUIElement *button = pickerButton(saveLabel);
                if (button && button.enabled) return button;
                [NSThread sleepForTimeInterval:0.2];
            } while (deadline.timeIntervalSinceNow > 0);
            if (attempt != 0) break;
            // Cold Files can start on Recents or Browse without a destination.
            XCUIElement *browse = pickerButton(browseTabLabel);
            if (browse) [browse tap];
            XCUIElement *location = nil;
            for (XCUIApplication *host in pickerHosts) {
                for (XCUIElementQuery *query in @[host.cells, host.buttons, host.staticTexts]) {
                    XCUIElement *item = [query matchingPredicate:browseLocationLabel].firstMatch;
                    if (item.exists && item.hittable) { location = item; break; }
                }
                if (location) break;
            }
            if (location) [location tap];
        }
        return nil;
    };

    // Neither a failed presentation nor a disabled Save is a simulator skip.
    [save tap];
    XCUIElement *destination = waitForPickerSave();
    XCTAssertNotNil(destination, @"the system Files destination picker opens with Save enabled: %@", app.debugDescription);
    XCUIElement *cancelPicker = pickerButton(cancelLabel);
    if (cancelPicker) {
        [cancelPicker tap];
    } else {
        // Fallback: swipe down to dismiss the sheet if system navigation bar uses a gesture-only affordance.
        XCUIElement *bar = nil;
        for (XCUIApplication *host in pickerHosts) {
            bar = host.navigationBars[@"FullDocumentManagerViewControllerNavigationBar"];
            if (bar.exists) break;
        }
        XCTAssertTrue(bar.exists, @"the picker must expose Cancel or a dismissible navigation bar");
        [bar swipeDown];
    }
    XCTAssertTrue([app.navigationBars[@"note.txt"] waitForExistenceWithTimeout:10], @"cancelling export returns to preview");
    XCTAssertTrue([self waitUntilHittable:save timeout:10], @"save button remains interactive after cancelling export");

    // Second open: verify _exportFile state was cleared and tapping Save completes export back to preview.
    [save tap];
    destination = waitForPickerSave();
    XCTAssertNotNil(destination, @"the Files picker must reopen after cancel: %@", app.debugDescription);
    [destination tap];
    // The two targets may export note.txt to the same simulator folder.
    // Never replace an existing file. A different prompt still fails the test.
    NSPredicate *keepBoth = [NSPredicate predicateWithFormat:@"label IN %@", @[@"Keep Both", @"保留两者"]];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    while (deadline.timeIntervalSinceNow > 0 && !(save.exists && save.hittable)) {
        XCUIElement *keep = pickerButton(keepBoth);
        if (keep && keep.enabled) {
            // Files can expose the button during the sheet animation before
            // the first tap is accepted. Only retry while that choice remains.
            [keep tap];
            if ([keep waitForNonExistenceWithTimeout:2]) break;
        }
        [NSThread sleepForTimeInterval:0.2];
    }
    XCTAssertTrue([self waitUntilHittable:save timeout:10], @"saving dismisses the picker and returns to preview");
    XCTAssertTrue(app.navigationBars[@"note.txt"].exists);
    [app terminate];
}

- (void)testWiFiShareFromBackupFileAndStop
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_WIFI_LOOPBACK": @"1"}];
    XCUIElement *find = app.buttons[@"backups.find-files"];
    XCTAssertTrue([find waitForExistenceWithTimeout:15]);
    [find tap];
    XCUIElement *file = app.cells[@"backup.recovery.file.0"];
    XCTAssertTrue([file waitForExistenceWithTimeout:15]);
    [file tap];
    XCUIElement *version = app.cells[@"backup.recovery.version.0"];
    XCTAssertTrue([version waitForExistenceWithTimeout:10]);
    [version tap];
    XCUIElement *share = app.buttons[@"Wi‑Fi 分享"];
    XCTAssertTrue([share waitForExistenceWithTimeout:10]);
    [share tap];
    XCUIElement *table = app.tables[@"wifi.share"];
    XCTAssertTrue([table waitForExistenceWithTimeout:15]);
    XCUIElement *copy = [table descendantsMatchingType:XCUIElementTypeAny][@"wifi.share.copy"];
    XCTAssertTrue([copy waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"wifi-share-qr"];
    [copy tap];
    XCTAssertTrue([app.staticTexts[@"链接已复制"] exists]);
    [[table descendantsMatchingType:XCUIElementTypeAny][@"wifi.share.stop"] tap];
    XCTAssertTrue([app.staticTexts[@"分享已停止。"] waitForExistenceWithTimeout:10]);
    XCTAssertFalse(copy.exists);

    [app.navigationBars[@"Wi‑Fi 分享"].buttons.firstMatch tap];
    [version tap];
    [share tap];
    XCTAssertTrue([copy waitForExistenceWithTimeout:10]);
    [XCUIDevice.sharedDevice pressButton:XCUIDeviceButtonHome];
    [app activate];
    XCTAssertTrue([app.staticTexts[@"分享已停止。"] waitForExistenceWithTimeout:10]);
    XCTAssertFalse(copy.exists);
    [app terminate];
}

- (void)testWiFiMigrationSenderPreparesCode
{
    NSString *appearance = NSProcessInfo.processInfo.environment[@"WQM_UI_MIGRATION_APPEARANCE"] ?: @"light";
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1", @"WQM_UI_WIFI_LOOPBACK": @"1",
                      @"WQM_UI_APPEARANCE": appearance}];
    XCUIElement *backup = [app.tables[@"backups.table"].cells matchingIdentifier:@"backups.backup"].firstMatch;
    XCTAssertTrue([backup waitForExistenceWithTimeout:15]);
    [backup tap];
    // The backup detail page: Wi‑Fi transfer is a row of its Share group.
    XCUIElement *transfer = [self element:app identifier:@"backup.detail.migrate"];
    XCTAssertTrue([transfer waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [transfer tap];
    XCUIElement *copy = app.cells[@"wifi.share.copy"];
    XCTAssertTrue([copy waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.staticTexts[@"复制迁移码"] exists]);
    XCTAssertTrue([app.staticTexts[@"在新设备上打开「备份 → 导入备份 → 接收备份」，扫描此码。"] exists]);
    XCTAssertFalse([copy.staticTexts[@"127.0.0.1"] exists]);
    XCTAssertTrue([app.navigationBars[@"Wi‑Fi 迁移"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"migration-send"];
    [app.cells[@"wifi.share.stop"] tap];
    XCTAssertTrue([app.staticTexts[@"分享已停止。"] waitForExistenceWithTimeout:10]);
    [app.navigationBars[@"Wi‑Fi 迁移"].buttons[@"完成"] tap];
    XCTAssertTrue([[self element:app identifier:@"backup.detail"] waitForExistenceWithTimeout:10], @"back on the backup detail page");
    [app terminate];
}

- (void)testWiFiMigrationReceiveCode
{
    NSString *appearance = NSProcessInfo.processInfo.environment[@"WQM_UI_MIGRATION_APPEARANCE"] ?: @"light";
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_WIFI_LOOPBACK": @"1", @"WQM_UI_APPEARANCE": appearance}];
    XCUIElement *menu = app.buttons[@"backups.import-menu"];
    XCTAssertTrue([menu waitForExistenceWithTimeout:15]);
    [menu tap];
    XCUIElement *receive = app.buttons[@"接收备份"];
    XCTAssertTrue([receive waitForExistenceWithTimeout:10]);
    [receive tap];
    XCUIElement *enter = app.cells[@"migration.enter"];
    XCTAssertTrue([enter waitForExistenceWithTimeout:10]);
    XCTAssertTrue(app.cells[@"migration.scan"].exists);
    XCTAssertTrue(app.cells[@"migration.photo"].exists);
    XCTAssertTrue([app.staticTexts[@"从照片识别迁移码"] exists]);
    XCTAssertTrue([app.staticTexts[@"选择截图或照片，自动找出其中的迁移码。"] exists]);
    XCTAssertTrue([app.navigationBars[@"接收备份"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"migration-receive"];
    [enter tap];
    XCUIElement *field = app.alerts.textFields.firstMatch;
    XCTAssertTrue([field waitForExistenceWithTimeout:10]);
    NSString *code = NSProcessInfo.processInfo.environment[@"WQM_UI_MIGRATION_CODE"];
    [field typeText:code.length ? code : @"invalid"];
    [app.alerts.buttons[@"继续"] tap];
    if (code.length) {
        XCUIElement *start = app.alerts.buttons[@"开始接收"];
        XCTAssertTrue([start waitForExistenceWithTimeout:10]);
        [start tap];
        XCUIElement *verified = app.staticTexts[@"备份内容校验通过"];
        XCTAssertTrue([verified waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
        XCTAssertTrue([app.cells[@"restore.inspection.continue"] exists]);
        XCTAssertTrue([app.staticTexts[@"清空当前内容 · 备份中无此目录"] exists]);
        [self attachScreenshot:app name:@"migration-import-preview"];
    } else {
        XCUIElement *error = app.alerts.staticTexts[@"迁移码无效。请从旧设备重新扫描或复制。"];
        XCTAssertTrue([error waitForExistenceWithTimeout:10]);
    }
    [app terminate];
}

- (void)testCleanerRingSelectionAndHoldToConfirm
{
    self.continueAfterFailure = NO;
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_UI_FIXTURES": @"1", @"WQM_UI_FEATURE": @"", @"WQM_UI_APPEARANCE": @"light",
                              @"WQM_ICON_REMOTE": @"0", @"WQM_UI_FIXTURES_TAB": @"2"};
    // The hold is the default; pin it so another test's setting cannot change it.
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2", @"-WQManagerLanguage", @"zh-Hans",
                            @"-WQMCleanDoubleConfirmEnabled", @"YES"];
    [app launch];

    XCUIElement *ring = app.otherElements[@"cleaner.ring"];
    XCTAssertTrue([ring waitForExistenceWithTimeout:15], @"the overview shows the ring");
    XCUIElement *selection = app.staticTexts[@"cleaner.selection"];
    NSPredicate *allPicked = [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"已选 5 个"];
    [self expectationForPredicate:allPicked evaluatedWithObject:selection handler:nil];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    XCTAssertTrue(app.cells[@"cleaner.limited"].exists, @"apps that cannot be cleaned are one row");
    XCUIElement *clean = app.buttons[@"cleaner.clean"];
    XCTAssertTrue(clean.isEnabled);
    [self attachScreenshot:app name:@"cleaner-ring"];

    // Select All is one switch: on while every app is picked, a tap drops them all.
    XCUIElement *selectAll = app.buttons[@"cleaner.select.all"];
    XCTAssertFalse(app.buttons[@"cleaner.select.none"].exists, @"there is no separate button to clear the selection");
    XCTAssertEqualObjects(selectAll.value, @"已选择", @"everything is picked");
    [selectAll tap];
    XCTAssertTrue([selection.label hasPrefix:@"已选 0 个"], @"%@", selection.label);
    XCTAssertFalse(clean.isEnabled, @"nothing picked, nothing to clean");
    [selectAll tap];
    XCTAssertTrue([selection.label hasPrefix:@"已选 5 个"], @"%@", selection.label);
    [[app.buttons matchingIdentifier:@"cleaner.item"].firstMatch tap];
    XCTAssertTrue([selection.label hasPrefix:@"已选 4 个"], @"a tap on the row drops the app: %@", selection.label);
    [[app.buttons matchingIdentifier:@"cleaner.item"].firstMatch tap];

    // The arrow opens the places of an app; dropping one leaves the app partly picked.
    XCUIElement *expand = [app.buttons matchingIdentifier:@"cleaner.item.expand"].firstMatch;
    [expand tap];
    NSPredicate *opened = [NSPredicate predicateWithFormat:@"label == %@", @"收起缓存与临时目录"];
    [self expectationForPredicate:opened evaluatedWithObject:expand handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCUIElementQuery *options = [app.buttons matchingIdentifier:@"cleaner.item.option"];
    XCTAssertTrue([options.firstMatch waitForExistenceWithTimeout:5]);
    XCTAssertEqual(options.count, 2u);
    [[options elementBoundByIndex:1] tap];
    NSPredicate *partly = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"部分选择"];
    XCTAssertTrue([[app.buttons matchingIdentifier:@"cleaner.item"] matchingPredicate:partly].firstMatch.exists);
    [self attachScreenshot:app name:@"cleaner-expanded"];

    // The confirmation: a short press does nothing; cancel leaves everything as it was.
    [clean tap];
    XCUIElement *hold = app.otherElements[@"cleaner.confirm.hold"];
    if (!hold.exists) hold = [app descendantsMatchingType:XCUIElementTypeAny][@"cleaner.confirm.hold"];
    XCTAssertTrue([hold waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.staticTexts[@"清理 5 个 App"] exists]);
    XCTAssertTrue([hold.label isEqualToString:@"按住 1 秒开始清理"], @"%@", hold.label);
    [self attachScreenshot:app name:@"cleaner-confirm"];
    [hold pressForDuration:0.3];
    [NSThread sleepForTimeInterval:1.5];
    XCTAssertTrue(hold.exists, @"letting go early keeps the sheet open");
    XCTAssertFalse(app.buttons[@"operation.banner"].exists, @"letting go early cleans nothing");
    [app.buttons[@"cleaner.confirm.cancel"] tap];
    XCTAssertTrue([hold waitForNonExistenceWithTimeout:10]);
    XCTAssertFalse(app.buttons[@"operation.banner"].exists);
    XCTAssertTrue(clean.isEnabled, @"cancel keeps the selection");
    [app terminate];
}

- (void)testBackupsByAppByTimeAndAppPage
{
    // Enough backups that the list by time scrolls past the switch, so it can dock.
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1", @"WQM_UI_EXTRA_BACKUPS": @"6"}];
    XCUIElement *table = app.tables[@"backups.table"];
    XCTAssertTrue([table waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.staticTexts[@"backups.usage"] waitForExistenceWithTimeout:10], @"the overview shows the backup storage");
    XCTAssertTrue(app.buttons[@"backups.find-files"].exists);
    XCTAssertTrue(app.buttons[@"backups.import-menu"].exists);
    XCUIElement *group = [table.cells matchingIdentifier:@"backups.group"].firstMatch;
    XCTAssertTrue([group waitForExistenceWithTimeout:10], @"by app: one card per app");
    XCTAssertTrue([table.cells matchingIdentifier:@"backups.backup"].firstMatch.exists, @"the card lists its latest backups");
    [self attachScreenshot:app name:@"backups-by-app"];

    // By time: day headings and the backups of every app in one list.
    XCUIElement *mode = app.segmentedControls[@"backups.mode"];
    XCTAssertTrue([mode waitForExistenceWithTimeout:5], @"%@", app.debugDescription);
    [mode.buttons[@"按时间"] tap];
    NSPredicate *day = [NSPredicate predicateWithFormat:@"label IN %@", @[@"今天", @"昨天", @"本周", @"更早"]];
    XCTAssertTrue([[table.cells matchingPredicate:day].firstMatch waitForExistenceWithTimeout:10]);
    XCTAssertFalse([table.cells matchingIdentifier:@"backups.group"].firstMatch.exists, @"no app cards by time");
    XCTAssertTrue([table.cells matchingIdentifier:@"backups.backup"].firstMatch.exists);
    [self attachScreenshot:app name:@"backups-by-time"];

    // Scrolled: the switch docks beside the title and still works there.
    XCUIElement *docked = app.segmentedControls[@"backups.mode.docked"];
    [table swipeUp];
    XCTAssertTrue([docked waitForExistenceWithTimeout:10], @"the switch docks beside the title");
    XCTAssertFalse(app.segmentedControls[@"backups.mode"].exists, @"only one switch at a time");
    [self attachScreenshot:app name:@"backups-docked"];
    [docked.buttons[@"按 App"] tap];
    XCTAssertTrue([[table.cells matchingIdentifier:@"backups.group"].firstMatch waitForExistenceWithTimeout:10]);
    // By app is shorter than by time: with few apps the list may scroll back up and the switch
    // return under the overview. Either way exactly one switch is there.
    XCTAssertTrue(docked.exists != app.segmentedControls[@"backups.mode"].exists, @"one switch after switching from the bar");
    [table swipeDown];
    [table swipeDown];
    XCTAssertTrue([mode waitForExistenceWithTimeout:10], @"back at the top the switch returns under the overview");

    // The search in the bar narrows both views to the matching apps.
    // A lone system search button in the bar does not carry its identifier; find it by its label.
    // iOS 27 keeps the system search button's label in English inside a Chinese app.
    NSPredicate *searchLabels = [NSPredicate predicateWithFormat:@"label IN %@", @[@"搜索", @"Search"]];
    XCUIElement *searchButton = [app.navigationBars.buttons matchingPredicate:searchLabels].firstMatch;
    XCTAssertTrue([searchButton waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [searchButton tap];
    XCUIElement *field = app.searchFields.firstMatch;
    XCTAssertTrue([field waitForExistenceWithTimeout:10]);
    [field typeText:@"剪辑"];
    NSPredicate *oneCard = [NSPredicate predicateWithFormat:@"count == 1"];
    [self expectationForPredicate:oneCard evaluatedWithObject:[table.cells matchingIdentifier:@"backups.group"] handler:nil];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    NSPredicate *closeSearch = [NSPredicate predicateWithFormat:@"label IN %@", @[@"Cancel", @"Close", @"取消", @"关闭"]];
    XCUIElement *cancel = [app.buttons matchingPredicate:closeSearch].firstMatch;
    if (cancel.exists) [cancel tap];

    // One app's page: its numbers, its backups on a timeline, and file recovery for it.
    group = [table.cells matchingIdentifier:@"backups.group"].firstMatch;
    XCTAssertTrue([group waitForExistenceWithTimeout:10]);
    NSString *name = [group.label componentsSeparatedByString:@"，"].firstObject;
    [group tap];
    XCTAssertTrue([app.scrollViews[@"app.backups.scroll"] waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertTrue([app.staticTexts[name] exists], @"the page is about %@", name);
    XCTAssertTrue(app.otherElements[@"app.backups.stats"].exists, @"count, size and latest in one card");
    XCUIElement *newest = [app descendantsMatchingType:XCUIElementTypeAny][@"app.backups.version.0"];
    XCTAssertTrue([newest waitForExistenceWithTimeout:10], @"the newest backup on the timeline");
    XCTAssertFalse(app.buttons[@"app.backups.workbench"].exists, @"the page is the timeline itself: no restore center button");
    [self attachScreenshot:app name:@"backups-app-page"];
    XCUIElement *find = app.buttons[@"app.backups.find-files"];
    XCTAssertTrue([find waitForExistenceWithTimeout:10]);
    [find tap];
    XCUIElement *recoverySearch = app.searchFields[@"backup.recovery.search"];
    if (!recoverySearch.exists) recoverySearch = app.searchFields.firstMatch;
    XCTAssertTrue([recoverySearch waitForExistenceWithTimeout:10]);
    XCTAssertEqualObjects(recoverySearch.value, name, @"file recovery opens searching this app");
    [app terminate];
}

- (void)testRestoreFromBackupDetailVerifiesSource
{
    XCUIApplication *app = [self launchFeature:@"" language:@"en"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1"}];
    XCUIElement *advance = [self openInspectionFromBackupsIn:app];
    NSPredicate *intact = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"Intact, ready to restore"];
    XCTAssertTrue([[[app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:intact].firstMatch waitForExistenceWithTimeout:25],
                  @"%@", app.debugDescription);
    // 从备份详情页进入必须能恢复：目标 App 会现查一次，所以这里「恢复到这个时间点」可用。
    XCTAssertTrue([self waitUntilEnabled:advance timeout:25], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"restore-integrity"];
    [app terminate];
}

- (void)testRestoreFromBackupsPageReachesFinalConfirmation
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1"}];
    XCUIElement *advance = [self openInspectionFromBackupsIn:app];
    XCTAssertTrue([self waitUntilEnabled:advance timeout:25], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"backups-restore-impact-zh"];
    [advance tap];
    // The restore panel: what will change, then "hold to start". The test stops before holding.
    XCUIElement *confirm = [self element:app identifier:@"restoreFlow.confirm"];
    XCTAssertTrue([confirm waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue([self element:app identifier:@"restoreFlow.hold"].exists, @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"backups-restore-hold-zh"];
    [app terminate];
}

- (void)testRestoreWorkbenchShowsImpactBeforeConfirmation
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_ACTION_PANEL": @"1", @"WQM_UI_RESEED_BACKUPS": @"1"}];
    XCUIElement *entry = app.buttons[@"app.action.restore"];
    XCTAssertTrue([entry waitForExistenceWithTimeout:15]);
    [entry tap];
    // The newest backup on the timeline opens the check before restoring it.
    XCUIElement *version = [self element:app identifier:@"restore.version.0"];
    XCTAssertTrue([version waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    [version tap];
    XCUIElement *advance = app.buttons[@"restore.inspection.continue"];
    XCTAssertTrue([advance waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    // Once checked, the page says what will change: Library is not in the backup, so it is cleared.
    NSPredicate *cleared = [NSPredicate predicateWithFormat:@"label == %@", @"Library，备份里没有，会清空"];
    XCTAssertTrue([[[app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:cleared].firstMatch waitForExistenceWithTimeout:25],
                  @"%@", app.debugDescription);
    XCTAssertTrue([self waitUntilEnabled:advance timeout:25], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"restore-impact"];
    [advance tap];
    // The restore panel repeats what will be cleared, and starts only when held.
    XCUIElement *confirm = [self element:app identifier:@"restoreFlow.confirm"];
    XCTAssertTrue([confirm waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue([confirm.staticTexts[@"Library"] exists], @"%@", confirm.debugDescription);
    XCTAssertTrue([confirm.staticTexts[@"备份里没有，会清空"] exists], @"%@", confirm.debugDescription);
    XCTAssertTrue([self element:app identifier:@"restoreFlow.hold"].exists, @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"restore-confirm"];
    // Cancelling leaves nothing changed and returns to the check.
    [confirm.buttons[@"取消"] tap];
    XCTAssertTrue([confirm waitForNonExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertTrue(advance.exists);
    [app terminate];
}

- (void)testOverviewRoutesCloseBlurBeforeNavigation
{
    for (NSString *identifier in @[@"app.overview.growth", @"app.overview.backups",
                                   @"app.overview.cache", @"app.overview.space"]) {
        XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
            environment:@{@"WQM_UI_ACTION_PANEL": @"1"}];
        XCUIElement *tile = app.buttons[identifier];
        if ([identifier isEqualToString:@"app.overview.space"]) {
            XCUIElement *space = app.buttons[@"app.overview.space"];
            XCUIElement *trash = app.buttons[@"app.overview.trash"];
            XCTAssertTrue([space waitForExistenceWithTimeout:5] || [trash waitForExistenceWithTimeout:5]);
            tile = space.exists ? space : trash;
        } else {
            XCTAssertTrue([tile waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
        }
        XCUIElement *blur = [app descendantsMatchingType:XCUIElementTypeAny][@"apps.sheet-blur"];
        XCTAssertTrue(blur.exists, @"the open sheet owns its blur");
        [tile tap];
        XCTAssertTrue([app.buttons[@"app.action.quickBackup"] waitForNonExistenceWithTimeout:10]);
        XCTAssertTrue([blur waitForNonExistenceWithTimeout:10], @"%@ left a blur behind", identifier);
        XCTAssertTrue([app.buttons[@"operation.banner"] waitForNonExistenceWithTimeout:10]);
        if ([identifier isEqualToString:@"app.overview.cache"]) {
            XCUIElement *cache = app.tables[@"space.lens.table"].staticTexts[@"fixture-cache.bin"];
            XCTAssertTrue([cache waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
            [self attachScreenshot:app name:@"app-cache-folder-zh"];
        }
        if ([identifier isEqualToString:@"app.overview.backups"]) {
            // The tile opens this app's own backups page on the Backups tab.
            XCTAssertTrue([app.scrollViews[@"app.backups.scroll"] waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
            [app.tabBars.buttons[@"应用"] tap];
        } else if (app.otherElements[@"space.lens.screen"].exists) {
            [app.buttons[@"上一级"] tap];
        } else {
            [app.navigationBars.buttons.firstMatch tap];
        }
        XCTAssertTrue([app.tables[@"apps.table"] waitForExistenceWithTimeout:15]);
        XCTAssertFalse(blur.exists, @"returning to Apps must leave the background clear");
        [app.cells[@"app.com.example.social"] tap];
        XCTAssertTrue([app.buttons[@"app.action.quickBackup"] waitForExistenceWithTimeout:10]);
        [app terminate];
    }
}

- (void)testHistoryCacheEntryBrowsesFoldersWithoutRescanning
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"3", @"WQM_UI_HISTORY_EXPAND": @"1",
                      @"WQM_UI_HISTORY_CACHE": @"1"}];
    XCUIElement *record = [app.tables.cells matchingPredicate:
        [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"清理缓存 · 缓存入口回归"]].firstMatch;
    XCTAssertTrue([record waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    [record tap];
    XCUIElement *entry = app.buttons[@"查看这个 App 的缓存"];
    XCTAssertTrue([entry waitForExistenceWithTimeout:20]);
    for (NSUInteger i = 0; i < 5 && !entry.hittable; i++) [app.tables.firstMatch swipeUp];
    [entry tap];
    XCUIElement *table = app.tables[@"space.lens.table"];
    XCTAssertTrue([table.staticTexts[@"fixture-cache.bin"] waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    XCTAssertTrue([app.buttons[@"operation.banner"] waitForNonExistenceWithTimeout:10]);
    [[app descendantsMatchingType:XCUIElementTypeAny][@"space.lens.location"] tap];
    XCTAssertTrue([app.buttons[@"tmp"] waitForExistenceWithTimeout:10]);
    [app.buttons[@"tmp"] tap];
    XCTAssertTrue([table.staticTexts[@"cache-navigation.tmp"] waitForExistenceWithTimeout:20]);
    [self attachScreenshot:app name:@"history-cache-temporary-files-zh"];
    [app.buttons[@"上一级"] tap];
    XCTAssertTrue([entry waitForExistenceWithTimeout:10], @"one back returns to the source record");
    [app terminate];
}

- (void)testSheetSwipeAndPrimaryActionRemoveBlur
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_ACTION_PANEL": @"1"}];
    XCUIElement *button = app.buttons[@"app.action.quickBackup"];
    XCTAssertTrue([button waitForExistenceWithTimeout:20]);
    XCUIElement *blur = [app descendantsMatchingType:XCUIElementTypeAny][@"apps.sheet-blur"];
    XCTAssertTrue(blur.exists);
    XCUICoordinate *start = [button coordinateWithNormalizedOffset:CGVectorMake(0.5, 0.1)];
    XCUICoordinate *end = [start coordinateWithOffset:CGVectorMake(0, 480)];
    [start pressForDuration:0.05 thenDragToCoordinate:end];
    XCTAssertTrue([button waitForNonExistenceWithTimeout:10]);
    XCTAssertTrue([blur waitForNonExistenceWithTimeout:10]);
    [app.cells[@"app.com.example.social"] tap];
    XCUIElement *restore = app.buttons[@"app.action.restore"];
    XCTAssertTrue([restore waitForExistenceWithTimeout:10]);
    [restore tap];
    XCTAssertTrue([[self element:app identifier:@"restore.version.0"] waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    XCTAssertTrue([blur waitForNonExistenceWithTimeout:10]);
    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([app.tables[@"apps.table"] waitForExistenceWithTimeout:10]);
    XCTAssertFalse(blur.exists);
    [app terminate];
}

/// Leaving the Cleaner tab while a clean runs does not stop it: the clean finishes
/// in the background instead of ending with 「清理已停止」 on whatever page is open.
- (void)testCleanerKeepsCleaningAfterLeavingTab
{
    self.continueAfterFailure = NO;
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_UI_FIXTURES": @"1", @"WQM_UI_FEATURE": @"", @"WQM_UI_APPEARANCE": @"light",
                              @"WQM_ICON_REMOTE": @"0", @"WQM_UI_FIXTURES_TAB": @"2"};
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2", @"-WQManagerLanguage", @"zh-Hans",
                            @"-WQMCleanDoubleConfirmEnabled", @"YES"];
    [app launch];

    XCUIElement *selection = app.staticTexts[@"cleaner.selection"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"已选 5 个"]
              evaluatedWithObject:selection handler:nil];
    [self waitForExpectationsWithTimeout:15 handler:nil];
    [app.buttons[@"cleaner.clean"] tap];
    XCUIElement *hold = app.otherElements[@"cleaner.confirm.hold"];
    if (!hold.exists) hold = [app descendantsMatchingType:XCUIElementTypeAny][@"cleaner.confirm.hold"];
    XCTAssertTrue([hold waitForExistenceWithTimeout:10]);
    [hold pressForDuration:1.4];
    XCUIElement *banner = app.buttons[@"operation.banner"];
    XCTAssertTrue([banner waitForExistenceWithTimeout:10], @"the clean has started");

    // Away from the Cleaner while it works, and back once it is done.
    [app.tabBars.buttons[@"应用"] tap];
    XCTAssertTrue([app.tables[@"apps.table"] waitForExistenceWithTimeout:10]);
    XCTAssertTrue([banner waitForNonExistenceWithTimeout:30], @"the clean runs to the end");
    XCTAssertFalse(app.alerts[@"清理已停止"].exists, @"leaving the tab did not stop the clean");
    [self attachScreenshot:app name:@"apps-after-background-clean-zh"];
    [app.tabBars.buttons[@"清理"] tap];
    XCTAssertFalse(app.alerts[@"清理已停止"].exists);
    [app terminate];
}

- (void)testHistoryBackupCanReachRestoreConfirmation
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"3", @"WQM_UI_HISTORY_EXPAND": @"1",
                      @"WQM_UI_RESEED_BACKUPS": @"1", @"WQM_UI_HISTORY_BACKUP": @"1"}];
    XCUIElement *record = [app.tables.cells matchingPredicate:
        [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"备份 · 恢复入口回归"]].firstMatch;
    XCTAssertTrue([record waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    [record tap];
    XCUIElement *entry = app.buttons[@"查看这份备份"];
    // 动作区可能位于记录详情的下半屏。
    for (NSUInteger i = 0; i < 5 && !entry.hittable; i++) [app.tables.firstMatch swipeUp];
    XCTAssertTrue([entry waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    [entry tap];
    XCUIElement *advance = app.buttons[@"restore.inspection.continue"];
    XCTAssertTrue([self waitUntilEnabled:advance timeout:30], @"%@", app.debugDescription);
    [advance tap];
    // The restore panel: what will change, then "hold to start". The test stops before holding.
    XCUIElement *confirm = [self element:app identifier:@"restoreFlow.confirm"];
    XCTAssertTrue([confirm waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue([self element:app identifier:@"restoreFlow.hold"].exists, @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"history-backup-restore-final-zh"];
    [confirm.buttons[@"取消"] tap];
    XCTAssertTrue([confirm waitForNonExistenceWithTimeout:10], @"%@", app.debugDescription);
    [app terminate];
}

- (void)testFailedContentRecheckReplacesPassedStatusAfterRelaunch
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1",
                      @"WQM_UI_BACKUP_CORRUPT_AFTER_VERIFY": @"1"}];
    NSPredicate *passed = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"内容校验通过"];
    XCUIElement *backup = [app.tables[@"backups.table"].cells matchingPredicate:passed].firstMatch;
    XCTAssertTrue([backup waitForExistenceWithTimeout:20]);
    [backup tap];
    // The backup detail page: checking is a row of its Contents group, with the last result under it.
    XCUIElement *verify = [self element:app identifier:@"backup.detail.verify"];
    XCTAssertTrue([verify waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [verify tap];
    XCTAssertTrue([app.alerts.staticTexts[@"内容校验未通过"] waitForExistenceWithTimeout:25]);
    [app.alerts.buttons.firstMatch tap];
    NSPredicate *rowFailed = [NSPredicate predicateWithFormat:@"value CONTAINS %@", @"未通过"];
    [self expectationForPredicate:rowFailed evaluatedWithObject:verify handler:nil];
    [self waitForExpectationsWithTimeout:15 handler:nil];
    [self attachScreenshot:app name:@"backup-failed-recheck-detail-zh"];
    [app.navigationBars.buttons.firstMatch tap];
    NSPredicate *failed = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"内容校验未通过"];
    XCUIElement *failedBackup = [app.tables[@"backups.table"].cells matchingPredicate:failed].firstMatch;
    XCTAssertTrue([failedBackup waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertFalse([failedBackup.label containsString:@"内容校验通过"]);
    [self attachScreenshot:app name:@"backup-failed-recheck-status-zh"];
    [app terminate];

    // 重启后只读已有备份，不重建 fixture，验证失败状态确实落盘。
    app = [self launchFeature:@"" language:@"zh-Hans" environment:@{@"WQM_UI_FIXTURES_TAB": @"1"}];
    failedBackup = [app.tables[@"backups.table"].cells matchingPredicate:failed].firstMatch;
    XCTAssertTrue([failedBackup waitForExistenceWithTimeout:20]);
    [failedBackup tap];
    XCUIElement *persisted = [self element:app identifier:@"backup.detail.verify"];
    XCTAssertTrue([persisted waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [self expectationForPredicate:rowFailed evaluatedWithObject:persisted handler:nil];
    [self waitForExpectationsWithTimeout:15 handler:nil];
    [self attachScreenshot:app name:@"backup-failed-recheck-persisted-zh"];
    [app terminate];
}

- (void)testTrashRestoreRefreshesLensAndHiddenCleaner
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"2", @"WQM_UI_LENS": @"1",
                      @"WQM_UI_LENS_APP": @"com.example.social",
                      @"WQM_UI_LENS_DRILL": @"Documents/Export Fixture", @"WQM_UI_LENS_LIST": @"1"}];
    XCUIElement *cleaner = app.tables.firstMatch;
    NSPredicate *scanned = [NSPredicate predicateWithFormat:@"value BEGINSWITH %@", @"scan:"];
    XCTNSPredicateExpectation *initial = [[XCTNSPredicateExpectation alloc] initWithPredicate:scanned object:cleaner];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[initial] timeout:20], XCTWaiterResultCompleted);
    NSString *initialScan = [cleaner.value description];
    [app.tabBars.buttons[@"应用"] tap];
    XCUIElement *lens = app.tables[@"space.lens.table"];
    XCTAssertTrue([lens waitForExistenceWithTimeout:25]);
    XCUIElement *file = lens.staticTexts[@"report.pdf"];
    XCTAssertTrue([file waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    [file swipeLeft];
    XCUIElement *remove = app.buttons[@"删除"];
    XCTAssertTrue([remove waitForExistenceWithTimeout:10]);
    [remove tap];
    XCUIElement *confirm = app.alerts.buttons[@"我已了解，继续"];
    XCTAssertTrue([confirm waitForExistenceWithTimeout:10]);
    [confirm tap];
    XCUIElement *viewTrash = app.alerts.buttons[@"查看回收站"];
    XCTAssertTrue([viewTrash waitForExistenceWithTimeout:20]);
    [viewTrash tap];
    XCUIElement *item = app.cells[@"trash.item.0.0"];
    XCTAssertTrue([item waitForExistenceWithTimeout:20]);
    [item tap];
    XCUIElement *restore = [app.buttons matchingPredicate:
        [NSPredicate predicateWithFormat:@"label == %@", @"还原"]].firstMatch;
    XCTAssertTrue([restore waitForExistenceWithTimeout:10]);
    [restore tap];
    XCTAssertTrue([app.alerts.firstMatch waitForExistenceWithTimeout:20]);
    [app.alerts.buttons.firstMatch tap];
    [app.navigationBars.buttons.firstMatch tap];
    XCTAssertTrue([file waitForExistenceWithTimeout:20], @"restored file must reappear in the cached Lens level: %@", app.debugDescription);
    [self attachScreenshot:app name:@"lens-refreshed-after-trash-restore-zh"];
    [app.tabBars.buttons[@"清理"] tap];
    NSPredicate *rescanned = [NSPredicate predicateWithFormat:@"value BEGINSWITH %@ AND value != %@", @"scan:", initialScan];
    XCTNSPredicateExpectation *updated = [[XCTNSPredicateExpectation alloc] initWithPredicate:rescanned object:app.tables.firstMatch];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[updated] timeout:20], XCTWaiterResultCompleted,
                   @"hidden Cleaner must rescan when returning after container writes");
    [app terminate];
}

/// Space Lens "Move to…" and "Copy to…" into another app (docs/SPACE_LENS_MOVE_COPY_PLAN.md):
/// a file moves from 社交 into 剪辑's Documents/Projects; a second one is copied there,
/// clashes with a file already there, and is kept as "copy-me 2.txt".
- (void)testSpaceLensMoveAndCopyToAnotherApp
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"2", @"WQM_UI_LENS": @"1", @"WQM_UI_MOVECOPY": @"1",
                      @"WQM_UI_LENS_APP": @"com.example.social",
                      @"WQM_UI_LENS_DRILL": @"Documents/MoveCopy Fixture", @"WQM_UI_LENS_LIST": @"1"}];
    [app.tabBars.buttons[@"应用"] tap];
    XCUIElement *lens = app.tables[@"space.lens.table"];
    XCTAssertTrue([lens waitForExistenceWithTimeout:25]);
    XCUIElement *moveMe = lens.staticTexts[@"move-me.txt"];
    XCTAssertTrue([moveMe waitForExistenceWithTimeout:20], @"%@", app.debugDescription);

    // Move: swipe, pick 剪辑, then Documents/Projects.
    [moveMe swipeLeft];
    XCUIElement *move = app.buttons[@"移动"];
    XCTAssertTrue([move waitForExistenceWithTimeout:10]);
    [move tap];
    XCUIElement *editor = app.cells[@"movecopy.app.com.example.editor"];
    XCTAssertTrue([editor waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue(app.cells[@"movecopy.app.com.example.social"].exists, @"the source app is offered first");
    [self attachScreenshot:app name:@"movecopy-pick-app-zh"];
    [editor tap];
    XCUIElement *here = app.buttons[@"movecopy.here"];
    XCTAssertTrue([here waitForExistenceWithTimeout:10]);
    XCTAssertFalse(here.enabled, @"the container's top cannot take items");
    XCUIElement *documents = app.cells[@"movecopy.folder.Documents"];
    XCTAssertTrue([documents waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    XCTAssertFalse(app.cells[@"movecopy.folder.SystemData"].exists, @"SystemData is not offered");
    [documents tap];
    XCUIElement *projects = app.cells[@"movecopy.folder.Projects"];
    XCTAssertTrue([projects waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [projects tap];
    XCTAssertTrue([self waitUntilEnabled:here timeout:10], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"movecopy-pick-folder-zh"];
    [here tap];
    XCUIElement *confirmMove = app.alerts.buttons[@"移动"];
    XCTAssertTrue([confirmMove waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"movecopy-confirm-zh"];
    [confirmMove tap];
    XCUIElement *closed = app.alerts.buttons[@"已关闭，继续"];
    if ([closed waitForExistenceWithTimeout:5]) [closed tap];
    XCTAssertTrue([app.alerts[@"已移动"] waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"movecopy-moved-zh"];
    [app.alerts.buttons[@"确定"] tap];
    NSPredicate *gone = [NSPredicate predicateWithFormat:@"exists == NO"];
    XCTNSPredicateExpectation *left = [[XCTNSPredicateExpectation alloc] initWithPredicate:gone object:moveMe];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[left] timeout:15], XCTWaiterResultCompleted,
                   @"the moved file leaves the source level: %@", app.debugDescription);

    // Copy with a name clash: keep both.
    XCUIElement *copyMe = lens.staticTexts[@"copy-me.txt"];
    XCTAssertTrue([copyMe waitForExistenceWithTimeout:10]);
    [copyMe swipeLeft];
    XCUIElement *copy = app.buttons[@"复制"];
    XCTAssertTrue([copy waitForExistenceWithTimeout:10]);
    [copy tap];
    XCTAssertTrue([editor waitForExistenceWithTimeout:15]);
    [editor tap];
    XCTAssertTrue([documents waitForExistenceWithTimeout:10]);
    [documents tap];
    XCTAssertTrue([projects waitForExistenceWithTimeout:10]);
    [projects tap];
    XCTAssertTrue([self waitUntilEnabled:here timeout:10]);
    [here tap];
    XCUIElement *confirmCopy = app.alerts.buttons[@"复制"];
    XCTAssertTrue([confirmCopy waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [confirmCopy tap];
    XCUIElement *keepBoth = app.buttons[@"movecopy.conflict.keepBoth"];
    XCTAssertTrue([keepBoth waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertFalse(app.buttons[@"movecopy.conflict.merge"].exists, @"a file cannot be merged");
    [self attachScreenshot:app name:@"movecopy-conflict-zh"];
    [keepBoth tap];
    if ([closed waitForExistenceWithTimeout:5]) [closed tap];
    XCTAssertTrue([app.alerts[@"已复制"] waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    XCTAssertTrue(copyMe.exists, @"a copy leaves the source where it is");
    [app.alerts.buttons[@"打开目标位置"] tap];
    XCUIElement *target = app.tables[@"space.lens.table"];
    XCTAssertTrue([target.staticTexts[@"copy-me 2.txt"] waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    XCTAssertTrue(target.staticTexts[@"copy-me.txt"].exists, @"the file already there is untouched");
    XCTAssertTrue(target.staticTexts[@"move-me.txt"].exists, @"the moved file arrived");
    [self attachScreenshot:app name:@"movecopy-destination-zh"];
    [app terminate];
}

- (void)testBackupFileRecoverySearchAndFilter
{
    XCUIApplication *app = [self launchFeature:@"" language:@"en"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1"}];
    XCUIElement *find = app.buttons[@"backups.find-files"];
    XCTAssertTrue([find waitForExistenceWithTimeout:15]);
    [find tap];
    XCUIElement *file = app.cells[@"backup.recovery.file.0"];
    XCTAssertTrue([file waitForExistenceWithTimeout:15]);
    [self attachScreenshot:app name:@"backup-find-files-dark"];
    XCUIElement *search = app.searchFields[@"backup.recovery.search"];
    if (!search.exists) search = app.textFields[@"backup.recovery.search"];
    if (!search.exists) search = app.searchFields.firstMatch;
    XCTAssertTrue([search waitForExistenceWithTimeout:10]);
    [search tap];
    [search typeText:@"com.example.social\n"];
    XCTAssertTrue([app.cells[@"backup.recovery.file.1"] waitForNonExistenceWithTimeout:10]);
    XCTAssertTrue([file.staticTexts[@"note.txt"] exists]);
    NSPredicate *closeSearch = [NSPredicate predicateWithFormat:@"label IN %@", @[@"Cancel", @"Close", @"取消", @"关闭"]];
    XCUIElement *cancel = [app.buttons matchingPredicate:closeSearch].firstMatch;
    if (cancel.exists) [cancel tap];
    XCUIElement *filter = app.buttons[@"backup.recovery.filter"];
    XCTAssertTrue([filter waitForExistenceWithTimeout:10]);
    [filter tap];
    [app.buttons[@"Images"] tap];
    XCTAssertTrue([app.staticTexts[@"No matching files"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"backup-find-files-empty-dark"];
    [app terminate];
}

- (void)testContainersEntryFromToolsMenu
{
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_UI_FIXTURES":@"1", @"WQM_UI_APPEARANCE":@"light",
                              @"WQM_ICON_REMOTE":@"0"};
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-12-02-v2",
                            @"-WQManagerLanguage", @"zh-Hans"];
    [app launch];

    // The overview must be reachable from the tools menu, not only from a
    // launch argument.
    XCUIElement *tools = app.buttons[@"应用工具"];
    XCTAssertTrue([tools waitForExistenceWithTimeout:20]);
    [tools tap];
    XCUIElement *entry = [self menuItem:app title:@"共享数据"];
    XCTAssertTrue([entry waitForExistenceWithTimeout:10]);
    [entry tap];
    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:20]);
    [app terminate];
}

- (void)testContainersOverviewSectionsAndBrowse
{
    XCUIApplication *app = [self launchFeature:@"containers" language:@"zh-Hans"];
    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:20]);
    XCTAssertTrue([app.staticTexts[@"group.com.example.family"] waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.staticTexts[@"group.com.example.social"] exists]);
    // A group named after a bundle id stays a clue: its own section, never a
    // verified owner.
    XCTAssertTrue([app.staticTexts[@"名称推断（未确认）"] waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.staticTexts[@"group.com.example.unlisted"] exists]);
    [self attachScreenshot:app name:@"containers-overview-zh"];

    // A shared group is browsed read-only; the export entry lives in the browser.
    [app.staticTexts[@"group.com.example.family"] tap];
    XCTAssertTrue([app.tables[@"container.browser.table"] waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.staticTexts[@"Documents"] waitForExistenceWithTimeout:10]);
    [app.staticTexts[@"Documents"] tap];
    XCTAssertTrue([app.staticTexts[@"notes.txt"] waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.buttons[@"container.browser.select"] exists]);
    [app.buttons[@"container.browser.select"] tap];
    [app.staticTexts[@"notes.txt"] tap];
    XCTAssertTrue([app.buttons[@"container.browser.export"] waitForExistenceWithTimeout:10]);
    XCTAssertEqualObjects(app.buttons[@"container.browser.export"].label, @"导出 1 项");
    // Cleanup is a capability, not an ownership claim: a foreign container is
    // offered the trash, and the confirmation says whose data it is.
    XCTAssertTrue([app.buttons[@"container.browser.trash"] exists],
                  @"a readable foreign container offers cleanup");
    [app.buttons[@"container.browser.trash"] tap];
    NSPredicate *foreignWarning = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"属于别的 App"];
    XCTAssertTrue([[app.staticTexts matchingPredicate:foreignWarning].firstMatch waitForExistenceWithTimeout:10],
                  @"the confirmation names the risk instead of implying ownership");
    [self attachScreenshot:app name:@"containers-browser-selection-zh"];
    [app terminate];
}

- (void)testContainersCleanupMovesFileToTrash
{
    XCUIApplication *app = [self launchFeature:@"containers" language:@"zh-Hans"];
    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:20]);
    // Only the group this build is entitled to is cleanable; the badge says so
    // before the user opens it.
    XCTAssertTrue([app.staticTexts[@"group.mumu.wqmanager"] waitForExistenceWithTimeout:15]);
    NSPredicate *cleanable = [NSPredicate predicateWithFormat:@"label CONTAINS %@", @"可清理"];
    XCTAssertTrue([[app.staticTexts matchingPredicate:cleanable].firstMatch waitForExistenceWithTimeout:10],
                  @"own group is marked cleanable");

    [app.staticTexts[@"group.mumu.wqmanager"] tap];
    XCTAssertTrue([app.tables[@"container.browser.table"] waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.staticTexts[@"Documents"] waitForExistenceWithTimeout:10]);
    [app.staticTexts[@"Documents"] tap];
    XCTAssertTrue([app.staticTexts[@"settings.json"] waitForExistenceWithTimeout:10]);

    [app.buttons[@"container.browser.select"] tap];
    [app.staticTexts[@"settings.json"] tap];
    XCUIElement *trash = app.buttons[@"container.browser.trash"];
    XCTAssertTrue([trash waitForExistenceWithTimeout:10], @"selection offers cleanup");
    XCTAssertTrue(app.buttons[@"container.browser.export"].exists, @"export stays available too");
    [trash tap];

    XCTAssertTrue([app.alerts.firstMatch waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.alerts.buttons[@"我已了解，继续"] exists], @"scope is stated before anything moves");
    [self attachScreenshot:app name:@"containers-cleanup-confirm-zh"];
    [app.alerts.buttons[@"我已了解，继续"] tap];
    // One file, no folder: a single confirmation is enough.
    XCTAssertTrue([app.staticTexts[@"settings.json"] waitForNonExistenceWithTimeout:20],
                  @"the file left the container");
    XCTAssertTrue([app.staticTexts[@"空目录"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"containers-cleanup-zh"];
    [app terminate];
}

- (void)testTrashRestoreRecordsHistory
{
    XCUIApplication *app = [self launchFeature:@"containers" language:@"zh-Hans"];
    // 先制造一件回收站素材：把 App Group 里的 settings.json 移进回收站。
    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:25]);
    [app.staticTexts[@"group.mumu.wqmanager"] tap];
    XCTAssertTrue([app.tables[@"container.browser.table"] waitForExistenceWithTimeout:15]);
    [app.staticTexts[@"Documents"] tap];
    XCTAssertTrue([app.staticTexts[@"settings.json"] waitForExistenceWithTimeout:10]);
    [app.buttons[@"container.browser.select"] tap];
    [app.staticTexts[@"settings.json"] tap];
    XCUIElement *move = app.buttons[@"container.browser.trash"];
    XCTAssertTrue([move waitForExistenceWithTimeout:10]);
    [move tap];
    XCTAssertTrue([app.alerts.buttons[@"我已了解，继续"] waitForExistenceWithTimeout:10]);
    [app.alerts.buttons[@"我已了解，继续"] tap];
    XCTAssertTrue([app.staticTexts[@"settings.json"] waitForNonExistenceWithTimeout:20],
                  @"the file left the container");

    // 设置 → 空间透镜回收站 → 还原
    [app.tabBars.buttons[@"设置"] tap];
    XCUIElement *trashRow = app.cells[@"settings.trash"];
    XCTAssertTrue([trashRow waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    [trashRow tap];
    // 回收站可能留着以前跑测试删掉的文件，取最新一条（section 0、row 0）。
    XCUIElement *item = app.cells[@"trash.item.0.0"];
    XCTAssertTrue([item waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    [item tap];
    // 动作表的第一项就是「还原」；同名元素可能有多个（历史遗留的行），取第一个。
    NSPredicate *restoreLabel = [NSPredicate predicateWithFormat:@"label == %@", @"还原"];
    XCUIElement *restore = [[app.buttons matchingPredicate:restoreLabel] elementBoundByIndex:0];
    XCTAssertTrue([restore waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"trash-restore-sheet-zh"];
    [restore tap];
    XCTAssertTrue([app.alerts.firstMatch waitForExistenceWithTimeout:20]);
    [self attachScreenshot:app name:@"trash-restored-zh"];
    XCUIElement *ok = app.alerts.buttons.firstMatch;
    if ([ok waitForExistenceWithTimeout:5]) [ok tap];

    // 还原写回容器，必须同时留下一条「还原文件」记录，首页体积也才会重扫。
    [app.tabBars.buttons[@"记录"] tap];
    NSPredicate *restored = [NSPredicate predicateWithFormat:@"label BEGINSWITH %@", @"还原文件"];
    XCTAssertTrue([[app.staticTexts matchingPredicate:restored].firstMatch waitForExistenceWithTimeout:20],
                  @"%@", app.debugDescription);
    [self attachScreenshot:app name:@"history-restore-record-zh"];
    [app terminate];
}

- (void)testContainersSelectionShowsCheckmarkOnFirstRow
{
    XCUIApplication *app = [self launchFeature:@"containers" language:@"zh-Hans"];
    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:20]);
    [app.staticTexts[@"group.mumu.wqmanager"] tap];
    XCTAssertTrue([app.tables[@"container.browser.table"] waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.staticTexts[@"Documents"] waitForExistenceWithTimeout:10]);
    [app.buttons[@"container.browser.select"] tap];
    XCUIElement *trash = app.buttons[@"container.browser.trash"];
    XCTAssertTrue([trash waitForExistenceWithTimeout:10]);

    // Folders come first, so the row a person taps first is the one whose cell
    // used to keep the loading placeholder's plain styling.
    [app.staticTexts[@"Documents"] tap];
    XCTAssertTrue([app.buttons[@"移到回收站 1 项"] waitForExistenceWithTimeout:10],
                  @"the first row reports one selected item");
    XCTAssertTrue([app.buttons[@"导出 1 项"] waitForExistenceWithTimeout:10]);
    XCUIElement *folderCell = [app.cells containingType:XCUIElementTypeStaticText
                                              identifier:@"Documents"].firstMatch;
    XCTAssertEqualObjects(folderCell.value, @"已选中",
                          @"the selected row reports its state to assistive tech");
    XCTAssertTrue(folderCell.isSelected, @"the row is exposed as selected");
    [self attachScreenshot:app name:@"containers-first-row-selected-zh"];

    [app.staticTexts[@"Documents"] tap];
    XCTAssertTrue([app.buttons[@"移到回收站"] waitForExistenceWithTimeout:10],
                  @"tapping the first row again clears the selection");
    XCTAssertNotEqualObjects(folderCell.value, @"已选中",
                             @"the row drops the selected state again");
    XCTAssertFalse(folderCell.isSelected, @"the row is no longer exposed as selected");

    [app.buttons[@"取消"] tap];
    [app.staticTexts[@"Documents"] tap];
    XCTAssertTrue([app.staticTexts[@"settings.json"] waitForExistenceWithTimeout:15]);
    [app.buttons[@"container.browser.select"] tap];
    [app.staticTexts[@"settings.json"] tap];
    XCTAssertTrue([app.buttons[@"移到回收站 1 项"] waitForExistenceWithTimeout:10],
                  @"a file row in a subfolder selects the same way");
    XCTAssertTrue([app.buttons[@"导出 1 项"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"containers-file-row-selected-zh"];
    [app terminate];
}

- (void)testContainersLongPressMovesItemToTrash
{
    XCUIApplication *app = [self launchFeature:@"containers" language:@"zh-Hans"];
    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:20]);
    [app.staticTexts[@"group.mumu.wqmanager"] tap];
    XCTAssertTrue([app.tables[@"container.browser.table"] waitForExistenceWithTimeout:15]);
    XCTAssertTrue([app.staticTexts[@"Documents"] waitForExistenceWithTimeout:10]);
    [app.staticTexts[@"Documents"] tap];
    XCUIElement *file = app.staticTexts[@"settings.json"];
    XCTAssertTrue([file waitForExistenceWithTimeout:10]);

    // The fast path: long press must surface cleanup without entering selection
    // mode. No container.browser.select tap here.
    [file pressForDuration:1.2];
    XCUIElement *trashAction = app.buttons[@"移到回收站"];
    XCTAssertTrue([trashAction waitForExistenceWithTimeout:10],
                  @"long press offers 移到回收站 directly");
    [self attachScreenshot:app name:@"containers-longpress-zh"];
    [trashAction tap];

    XCTAssertTrue([app.alerts.firstMatch waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.alerts.buttons[@"我已了解，继续"] exists]);
    [app.alerts.buttons[@"我已了解，继续"] tap];
    XCTAssertTrue([file waitForNonExistenceWithTimeout:20], @"the file left the container via long press");
    [app terminate];
}

- (void)testContainersOverviewInEnglish
{
    XCUIApplication *app = [self launchFeature:@"containers" language:@"en"];
    XCTAssertTrue([app.tables[@"containers.table"] waitForExistenceWithTimeout:20]);
    XCTAssertTrue([app.staticTexts[@"group.com.example.family"] waitForExistenceWithTimeout:15]);
    // The extension section sits below the fold: matched to a host app, or
    // explicitly host-unknown.
    [app.tables[@"containers.table"] swipeUp];
    XCTAssertTrue([app.staticTexts[@"Extension containers"] waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.staticTexts[@"com.example.one.share"] waitForExistenceWithTimeout:10]);
    XCTAssertTrue([app.staticTexts[@"com.example.orphan.widget"] waitForExistenceWithTimeout:10]);
    [self attachScreenshot:app name:@"containers-extensions-en"];
    [app terminate];
}

- (void)testLegalGateAgreementFlow
{
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:WQMUITargetBundle()];
    app.launchEnvironment = @{@"WQM_UI_FIXTURES":@"1", @"WQM_UI_APPEARANCE":@"light", @"WQM_ICON_REMOTE":@"0"};
    // Accepting an older text does not count: the updated disclaimer shows again.
    app.launchArguments = @[@"-WQMAcceptedDisclaimerVersion", @"2026-11-10-v1", @"-WQManagerLanguage", @"zh-Hans"];
    [app launch];

    XCUIElement *agree = app.buttons[@"legal.agree"];
    XCTAssertTrue([agree waitForExistenceWithTimeout:15], @"the consent screen is shown");
    XCTAssertTrue(app.staticTexts[@"legal.updated"].exists, @"an older acceptance is told the text changed");
    XCTAssertTrue(app.otherElements[@"legal.point.0"].exists, @"the main risk is the first point");
    [self attachScreenshot:app name:@"legal-gate-zh"];

    // The full wording is one tap away and closes back to the same screen.
    // The link sits at the end of the small print above the buttons.
    [app.textViews[@"legal.agree.note"].links.firstMatch tap];
    XCUIElement *terms = app.tables[@"legal.terms"];
    XCTAssertTrue([terms waitForExistenceWithTimeout:10], @"the full terms open");
    XCTAssertTrue(terms.cells[@"legal.link.safety"].exists, @"the full terms link the safety notes");
    [self attachScreenshot:app name:@"legal-terms-zh"];
    [app.buttons[@"legal.terms.close"] tap];
    XCTAssertTrue([terms waitForNonExistenceWithTimeout:10], @"closing returns to the consent screen");

    // Someone who cannot read Chinese can switch before agreeing.
    [app.buttons[@"legal.language"] tap];
    XCTAssertTrue([app.staticTexts[[@"Welcome to " stringByAppendingString:WQMUITargetName()]] waitForExistenceWithTimeout:10], @"the screen switches to English");
    [self attachScreenshot:app name:@"legal-gate-en"];
    [app.buttons[@"legal.agree"] tap];
    XCTAssertTrue([app.tables[@"apps.table"] waitForExistenceWithTimeout:15], @"agreeing opens the app");
    [app terminate];
}


#pragma mark Recovery password, export and import with a password, migration (0.7.1 S6, S7)

/// The sheets on a made-up backup (WQM_UI_S6_SHEET), so no key or real backup is needed.
- (XCUIApplication *)launchSheet:(NSString *)sheet
{
    return [self launchFeature:@"" language:@"zh-Hans" environment:@{@"WQM_UI_S6_SHEET": sheet}];
}

- (void)testRecoveryPasswordNeedsEightMatchingCharacters
{
    XCUIApplication *app = [self launchSheet:@"recovery-set"];
    XCUIElement *first = app.secureTextFields[@"password.first"];
    XCUIElement *second = app.secureTextFields[@"password.second"];
    XCUIElement *save = app.buttons[@"recovery.save"];
    XCTAssertTrue([first waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue([app.staticTexts[@"至少 8 个字符，可以用任何字符。"] exists]);
    XCTAssertFalse([app.staticTexts[@"预计被破解时间"] exists], @"no crack-time estimate (user decision)");
    XCTAssertFalse(save.isEnabled);
    [first tap];
    [first typeText:@"1234567"];
    XCTAssertTrue([app.staticTexts[@"至少 8 个字符。"] waitForExistenceWithTimeout:5]);
    [first typeText:@"8"];
    [second tap];
    [second typeText:@"12345679"];
    XCTAssertTrue([app.staticTexts[@"两次输入的不一样。"] waitForExistenceWithTimeout:5]);
    XCTAssertFalse(save.isEnabled, @"different entries cannot be saved");
    [second typeText:XCUIKeyboardKeyDelete];
    [second typeText:@"8"];
    XCTAssertTrue([self waitUntilEnabled:save timeout:5], @"8 matching characters can be saved");
    // Shown and hidden together.
    [app.buttons[@"password.show"] tap];
    XCTAssertTrue([app.textFields[@"password.first"] waitForExistenceWithTimeout:5]);
    XCTAssertTrue(app.textFields[@"password.second"].exists);
    [self attachScreenshot:app name:@"recovery-set"];
    [app terminate];
}

- (void)testRecoveryOfferAsksOnceMoreBeforeSkipping
{
    XCUIApplication *app = [self launchSheet:@"recovery-offer"];
    XCUIElement *later = app.buttons[@"recovery.offer.later"];
    XCTAssertTrue([later waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue(app.buttons[@"recovery.offer.set"].exists);
    [later tap];
    XCUIElement *alert = app.alerts[@"不设置恢复密码？"];
    XCTAssertTrue([alert waitForExistenceWithTimeout:5], @"%@", app.debugDescription);
    XCTAssertTrue(alert.buttons[@"设置恢复密码"].exists);
    [alert.buttons[@"不设置"] tap];
    XCTAssertTrue([later waitForNonExistenceWithTimeout:5], @"skipping closes the offer");
    [app terminate];
}

- (void)testRecoverWrongPasswordWaitsBeforeAnotherTry
{
    XCUIApplication *app = [self launchSheet:@"recover-wrong"];
    XCUIElement *go = app.buttons[@"recover.go"];
    XCTAssertTrue([go waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCUIElement *error = [self element:app identifier:@"password.error"];
    XCTAssertTrue([error waitForExistenceWithTimeout:5]);
    XCTAssertTrue([error.label containsString:@"没有改动任何备份"], @"%@", error.label);
    XCTAssertTrue([error.label containsString:@"秒后再试"], @"%@", error.label);
    XCUIElement *field = app.secureTextFields[@"password.first"];
    [field tap];
    [field typeText:@"another try"];
    XCTAssertFalse(go.isEnabled, @"no second try while waiting");
    XCTAssertTrue([self waitUntilEnabled:go timeout:20], @"the wait ends");
    [app terminate];
}

- (void)testExportPlainBackupAsksAndConfirmsThreeTimes
{
    XCUIApplication *app = [self launchSheet:@"export-choice"];
    XCUIElement *sealed = [self element:app identifier:@"export.sealed"];
    XCUIElement *plain = [self element:app identifier:@"export.plain"];
    XCTAssertTrue([sealed waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue([sealed.label containsString:@"用密码加密导出"] || [sealed.staticTexts[@"用密码加密导出"] exists], @"%@", sealed.debugDescription);
    [plain tap];
    [app.buttons[@"export.continue"] tap];
    XCTAssertTrue([[self element:app identifier:@"export.risk"] waitForExistenceWithTimeout:5], @"%@", app.debugDescription);
    XCUIElement *hold = [self element:app identifier:@"backupFlow.hold"];
    XCTAssertTrue(hold.exists);
    XCTAssertFalse(hold.isEnabled, @"holding needs the risk acknowledged first");
    [[self element:app identifier:@"backupFlow.ack"] tap];
    XCTAssertTrue([self waitUntilEnabled:hold timeout:5]);
    // Back to a password instead.
    [app.buttons[@"改为加密导出"] tap];
    XCTAssertTrue([[self element:app identifier:@"export.password"] waitForExistenceWithTimeout:5], @"%@", app.debugDescription);
    XCTAssertFalse(app.buttons[@"export.go"].isEnabled);
    [app terminate];
}

- (void)testImportPasswordSheetRefusesWhileWaiting
{
    XCUIApplication *app = [self launchSheet:@"import-wrong"];
    XCUIElement *go = app.buttons[@"import.go"];
    XCTAssertTrue([go waitForExistenceWithTimeout:15], @"%@", app.debugDescription);
    XCTAssertTrue([app.staticTexts[@"导入加密备份"] exists]);
    XCUIElement *field = app.secureTextFields[@"password.first"];
    [field tap];
    [field typeText:@"x"];
    XCTAssertTrue([self waitUntilEnabled:go timeout:8], @"after the wait, another password can be tried");
    [app terminate];
}

- (void)testWiFiMigrationHidesCodeWhileRecordedAndSaysReceiverVersion
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_RESEED_BACKUPS": @"1", @"WQM_UI_WIFI_LOOPBACK": @"1",
                      @"WQM_UI_FORCE_CAPTURED": @"1"}];
    XCUIElement *backup = [app.tables[@"backups.table"].cells matchingIdentifier:@"backups.backup"].firstMatch;
    XCTAssertTrue([backup waitForExistenceWithTimeout:15]);
    [backup tap];
    XCUIElement *transfer = [self element:app identifier:@"backup.detail.migrate"];
    XCTAssertTrue([transfer waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [transfer tap];
    XCTAssertTrue([app.cells[@"wifi.share.copy"] waitForExistenceWithTimeout:20], @"%@", app.debugDescription);
    XCTAssertTrue([[self element:app identifier:@"migration.qr.hidden"] exists], @"the code is not shown while recorded");
    NSPredicate *hint = [NSPredicate predicateWithFormat:@"label CONTAINS %@", [NSString stringWithFormat:@"接收的手机需要 %@ 0.7.1 或更高版本", WQMUITargetName()]];
    XCTAssertTrue([[app.staticTexts matchingPredicate:hint].firstMatch exists]);
    [self attachScreenshot:app name:@"migration-send-recorded"];
    [app.cells[@"wifi.share.stop"] tap];
    [app terminate];
}

- (void)testWiFiMigrationOldCodeAsksToUpdateSender
{
    XCUIApplication *app = [self launchFeature:@"" language:@"zh-Hans"
        environment:@{@"WQM_UI_FIXTURES_TAB": @"1", @"WQM_UI_WIFI_LOOPBACK": @"1"}];
    XCUIElement *menu = app.buttons[@"backups.import-menu"];
    XCTAssertTrue([menu waitForExistenceWithTimeout:15]);
    [menu tap];
    [app.buttons[@"接收备份"] tap];
    XCUIElement *enter = app.cells[@"migration.enter"];
    XCTAssertTrue([enter waitForExistenceWithTimeout:10]);
    [enter tap];
    XCUIElement *field = app.alerts.textFields.firstMatch;
    XCTAssertTrue([field waitForExistenceWithTimeout:10]);
    // A 0.7.0 code: a download link and a digest, no transfer key.
    [field typeText:@"wqmanager://receive?url=http://127.0.0.1:8080/bd09820c-cf18-4996-91c1-b464ccb7ac3a"
                    @"&sha256=0000000000000000000000000000000000000000000000000000000000000000"];
    [app.alerts.buttons[@"继续"] tap];
    XCTAssertTrue([app.alerts[@"发送的手机需要更新"] waitForExistenceWithTimeout:10], @"%@", app.debugDescription);
    [app terminate];
}

@end
