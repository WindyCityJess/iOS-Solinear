//
//  SolNode.m
//  Solinear for iOS
//

#import "SolNode.h"

#import <UIKit/UIKit.h>
#import <Mobile/Mobile.h>

@implementation SolNode

static int nodePort = 0;
static NSString* nodeToken = @"";

+ (NSString*)start {
    @synchronized (self) {
        if (nodePort != 0) {
            return nil;
        }

        NSURL* support = [[[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory
                                                                 inDomains:NSUserDomainMask] firstObject];
        NSString* dir = [[support URLByAppendingPathComponent:@"net"] path];

        // The tailnet name of this device: letters, digits and dashes only
        NSString* model = [[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPad ? @"ipad" : @"iphone";
        NSString* host = [NSString stringWithFormat:@"solinear-%@", model];

        NSError* error = nil;
        NSString* answer = MobileStart(dir, host, &error);
        if (answer == nil || error != nil) {
            return error.localizedDescription ?: @"The network helper did not start.";
        }

        // "<control port> <token>"
        NSArray<NSString*>* parts = [answer componentsSeparatedByString:@" "];
        if (parts.count != 2 || [parts[0] intValue] <= 0) {
            return @"The network helper gave an answer Solinear does not understand.";
        }
        nodePort = [parts[0] intValue];
        nodeToken = parts[1];
        return nil;
    }
}

+ (int)port {
    return nodePort;
}

+ (NSString*)token {
    return nodeToken;
}

@end
