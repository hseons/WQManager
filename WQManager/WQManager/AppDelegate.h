//
//  AppDelegate.h
//  WQManager
//
//  Created by 木木 on 2026/11/10.
//

#import <UIKit/UIKit.h>

@interface AppDelegate : UIResponder <UIApplicationDelegate>

/// The crash report an earlier run left and History does not have yet (WQMCrashRecorder),
/// read at launch. The scene records it in History once storage is ready, marks it
/// recorded in `crashFolder`, offers it once, then clears it.
@property (nonatomic, copy, nullable) NSString *previousCrashReport;
/// Where the crash recorder keeps its files.
@property (nonatomic, copy, readonly) NSString *crashFolder;

@end

