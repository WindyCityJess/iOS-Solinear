//
//  SolNode.h
//  Solinear for iOS
//
//  The network node (Tailscale tsnet, built from app/helper/mobile with gomobile) running inside the app.
//  The app talks to it over the same localhost control API as the desktop: "Network helper" in app/CONTRACT.md.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SolNode : NSObject

/// Starts the node once per process (state in Application Support/net). Returns nil when it is up, else why not.
/// Blocks for a moment: call it off the main thread.
+ (nullable NSString*)start;

/// The control API's port on 127.0.0.1 (0 before start).
+ (int)port;

/// The control API's bearer token ("" before start).
+ (NSString*)token;

@end

NS_ASSUME_NONNULL_END
