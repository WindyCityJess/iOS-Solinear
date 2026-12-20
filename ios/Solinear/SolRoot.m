//
//  SolRoot.m
//  Solinear for iOS
//

#import "SolRoot.h"
#import "StreamFrameViewController.h"

/// Solinear's screens turn with the phone; Moonlight's stream screen stays sideways, as upstream has it.
@interface SolNavigationController : UINavigationController
@end

@implementation SolNavigationController

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    if ([self.topViewController isKindOfClass:[StreamFrameViewController class]]) {
        return UIInterfaceOrientationMaskLandscape;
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
