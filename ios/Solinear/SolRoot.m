//
//  SolRoot.m
//  Solinear for iOS
//

#import "SolRoot.h"

@implementation SolRoot

+ (UIViewController*)makeRootViewController {
    // The device list is Swift (DevicesViewController.swift, exported under this name)
    Class devicesClass = NSClassFromString(@"SolDevicesViewController");
    UIViewController* devices = [[devicesClass alloc] init];
    UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:devices];
    nav.navigationBarHidden = YES;
    nav.view.backgroundColor = [UIColor colorWithRed:0x0b / 255.0 green:0x0b / 255.0 blue:0x0d / 255.0 alpha:1];
    return nav;
}

@end
