//
//  WQMTextDocumentViewController.h
//  WQManager
//
//  Shows one bundled document (Markdown or plain text). Implemented in
//  WQMSettingsViewController.m; declared here so the consent screen can open
//  the same documents.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQMTextDocumentViewController : UIViewController

@property (nonatomic, copy) NSString *documentTitle;
@property (nonatomic, copy) NSString *documentText;
@property (nonatomic) BOOL reflowPlainText;

@end

NS_ASSUME_NONNULL_END
