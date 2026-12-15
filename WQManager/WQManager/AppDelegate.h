//
//  AppDelegate.h
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import <UIKit/UIKit.h>

@interface AppDelegate : UIResponder <UIApplicationDelegate>

/// The crash report the previous run left (WQMCrashRecorder), taken at launch. The scene
/// records it in History once storage is ready, offers it once, then clears it.
@property (nonatomic, copy, nullable) NSString *previousCrashReport;

@end

