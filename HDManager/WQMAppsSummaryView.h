#import <UIKit/UIKit.h>
#import "WQMAppModel.h"
#import "WQMDeviceStorage.h"

@class WQMBackupRecord;

NS_ASSUME_NONNULL_BEGIN

/// The tint of the filter controls.
FOUNDATION_EXPORT UIColor *WQMFilterTint(void);
/// Sort orders come in pairs: choosing the chosen one again flips its direction.
FOUNDATION_EXPORT NSString *_Nullable WQMAppSortDirectionText(WQMAppSortOrder order);
/// "占用大小 · 大 → 小", or just "扫描顺序".
FOUNDATION_EXPORT NSString *WQMAppSortSummary(WQMAppSortOrder order);

/// A black capsule above the list for one active filter; tapping it clears
/// that filter. Drawn about 34 pt tall, it answers touches over 44 pt.
@interface WQMAppsFilterToken : UIButton
+ (instancetype)tokenWithTitle:(NSString *)title showsCross:(BOOL)showsCross;
@end

/// A tappable card in the Tools row.
@interface WQMAppsTile : UIControl
/// The figure or headline, e.g. "+104.86 MB" or "185 份备份".
@property (nonatomic, strong, readonly) UILabel *titleLabel;
/// What it is, e.g. "空间变化 · 社交最多".
@property (nonatomic, strong, readonly) UILabel *detailLabel;
- (instancetype)initWithSymbol:(NSString *)symbol tinted:(BOOL)tinted;
- (void)updateFonts;
@end

/// Everything above the list: the App data card, the Tools row and the list's
/// own header (title, sort, legend, active filters).
@interface WQMAppsSummaryView : UIView

@property (nonatomic, strong, readonly) UIButton *rescanButton;
@property (nonatomic, strong, readonly) UIButton *batchButton;
/// The small round button after the two chips: opens the page of every tool.
@property (nonatomic, strong, readonly) UIButton *allToolsButton;
/// The Storage changes chip.
@property (nonatomic, strong, readonly) WQMAppsTile *changesTile;
@property (nonatomic, strong, readonly) WQMAppsTile *backupTile;
/// "⇅ 占用大小": opens the sort menu.
@property (nonatomic, strong, readonly) UIButton *sortButton;

- (void)setStorage:(WQMStorageSplit)split
         fractions:(NSArray<NSNumber *> *)fractions
            status:(nullable NSString *)status
          scanning:(BOOL)scanning
             stale:(BOOL)stale;
/// All measured app data and how many apps it covers, for the top card.
- (void)setAppData:(unsigned long long)total appCount:(NSUInteger)count;
/// The Storage changes card. `delta` is the change of all measured app data
/// since the last comparable scan, nil when there is nothing to compare with;
/// `samples` are the recent totals, oldest first; `grownApp` is the app that
/// grew most, if any did.
- (void)setChange:(nullable NSNumber *)delta
          samples:(NSArray<NSNumber *> *)samples
         grownApp:(nullable NSString *)grownApp;
/// The latest backup, or nil when there is none.
- (void)setLatestBackup:(nullable WQMBackupRecord *)backup count:(NSUInteger)count;
- (void)setListTitle:(NSString *)title sortSummary:(nullable NSString *)sortSummary;
- (void)setLegendShowsGrowth:(BOOL)growth limited:(BOOL)limited;
- (void)setFilterTokens:(NSArray<UIButton *> *)tokens;
/// Stacks the Tools chips and the list header at accessibility text sizes.
- (void)updateForContentSize;
/// While a scan runs the rescan arrow turns and a glint crosses the storage
/// bar. Off, the button shows the system spinner instead.
@property (nonatomic, assign) BOOL continuousScanMotion;
/// The first appearance: the cards rise in one after another, the figures
/// count up and the bars grow. Does nothing the second time.
- (void)playEntrance;
/// While searching only the list header stays: the storage card and the tool
/// chips step aside so the results are not pushed under the keyboard.
@property (nonatomic, assign, readonly, getter=isCardCollapsed) BOOL cardCollapsed;
- (void)setCardCollapsed:(BOOL)collapsed;

@end

NS_ASSUME_NONNULL_END
