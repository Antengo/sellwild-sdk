#import <RCTAppDelegate.h>
#import <UIKit/UIKit.h>

@interface AppDelegate : RCTAppDelegate

@end

/// Puts the window React Native made at launch on the screen. iOS 27 does not
/// launch an app without a scene delegate (named in Info.plist), and React
/// Native 0.74 has none of its own.
@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>

@property (nonatomic, strong) UIWindow *window;

@end
