//
//  WQMAppIconService.h
//  WQManager
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const WQMAppIconDidResolveNotification;
extern NSString *const WQMAppIconBundleIdentifierKey;

/// Where an app's icon stands, so a list can tell a loading icon from a final letter tile.
typedef NS_ENUM(NSInteger, WQMAppIconState) {
    /// The local lookup or the App Store artwork fetch is still running.
    WQMAppIconStateLoading = 0,
    /// The real icon is in memory.
    WQMAppIconStateReady,
    /// There is no icon to be had (sideloaded, delisted): the letter tile is final.
    WQMAppIconStateUnavailable,
};

@interface WQMAppIconService : NSObject

+ (UIImage *)iconForBundleIdentifier:(NSString *_Nullable)bundleIdentifier
                         displayName:(NSString *_Nullable)displayName;
+ (void)requestIconForBundleIdentifier:(NSString *_Nullable)bundleIdentifier
                           displayName:(NSString *_Nullable)displayName;
+ (WQMAppIconState)iconStateForBundleIdentifier:(NSString *_Nullable)bundleIdentifier;
/// Icons of these apps made ready on disk in the background, at the lowest priority (behind
/// any icon a screen asks for), so any page later finds them without resolving them again.
+ (void)prewarmIconsForBundleIdentifiers:(NSArray<NSString *> *)bundleIdentifiers;
+ (void)cancelPendingRequests;
+ (void)clearCache;

@end

NS_ASSUME_NONNULL_END
