//
//  SolRoot.m
//  Solinear for iOS
//

#import "SolRoot.h"
#import "StreamFrameViewController.h"

/// Solinear's screens turn with the phone. The stream follows its menu's Rotate setting
/// ("sol.rotation": 0 = follows the phone, 1 = upright, 2 = sideways).
@interface SolNavigationController : UINavigationController
@end

@implementation SolNavigationController

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    if ([self.topViewController isKindOfClass:[StreamFrameViewController class]]) {
        switch ([[NSUserDefaults standardUserDefaults] integerForKey:@"sol.rotation"]) {
            case 1: return UIInterfaceOrientationMaskPortrait;
            case 2: return UIInterfaceOrientationMaskLandscape;
            default: break;
        }
    }
    return UIInterfaceOrientationMaskAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return [self.topViewController prefersHomeIndicatorAutoHidden];
}

- (UIViewController*)childViewControllerForHomeIndicatorAutoHidden {
    return self.topViewController;
}

- (UIViewController*)childViewControllerForScreenEdgesDeferringSystemGestures {
    return self.topViewController;
}

- (UIViewController*)childViewControllerForPointerLock {
    return self.topViewController;
}

- (void)turnIfNeeded {
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
    }
}

- (void)pushViewController:(UIViewController*)viewController animated:(BOOL)animated {
    [super pushViewController:viewController animated:animated];
    [self turnIfNeeded];
}

- (UIViewController*)popViewControllerAnimated:(BOOL)animated {
    UIViewController* popped = [super popViewControllerAnimated:animated];
    [self turnIfNeeded];
    return popped;
}

- (NSArray<UIViewController*>*)popToRootViewControllerAnimated:(BOOL)animated {
    NSArray<UIViewController*>* popped = [super popToRootViewControllerAnimated:animated];
    [self turnIfNeeded];
    return popped;
}

@end

@implementation SolRoot

+ (UIViewController*)makeRootViewController {
    // The device list is Swift (DevicesViewController.swift, exported under this name)
    Class devicesClass = NSClassFromString(@"SolDevicesViewController");
    UIViewController* devices = [[devicesClass alloc] init];
    UINavigationController* nav = [[SolNavigationController alloc] initWithRootViewController:devices];
    nav.navigationBarHidden = YES;
    return nav;
}

@end
