//
//  SolStream.h
//  Solinear for iOS
//
//  Moonlight's side of one connection: the host's streaming server as seen through the helper's forwarder on
//  [::1] (after POST /connect). Every method except +streamControllerFor... blocks: call them off the main thread.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SolPairState) {
    SolPairStateUnreachable = -1,
    SolPairStateUnpaired = 0,
    SolPairStatePaired = 1,
};

@interface SolStream : NSObject

/// hostKey names the host in the saved pairings (its tailnet IP).
- (instancetype)initWithHostKey:(NSString*)hostKey;

/// YES once the streaming server answers HTTP through the forwarder (it takes a few seconds to start).
- (BOOL)waitForServer:(NSTimeInterval)timeout;

/// Asks the server whether this device is paired.
- (SolPairState)pairState;

/// Pairs. pinHandler gets the PIN Moonlight made up as soon as pairing starts: hand it to the host's agent
/// (POST /pair) until this returns. Returns nil when paired, else why not.
- (nullable NSString*)pairWithPinHandler:(void (^)(NSString* pin))pinHandler;

/// The stream settings for the host's "Desktop" app (the first app if there is no Desktop), sized for `window`.
/// nil and `error` when the app list cannot be read.
- (nullable id)desktopConfigForWindow:(nullable UIWindow*)window error:(NSString* _Nullable * _Nullable)error;

/// Moonlight's stream screen for a config from desktopConfigForWindow. Push it on a navigation controller:
/// it pops to the root when the stream ends. Main thread.
+ (UIViewController*)streamControllerForConfig:(id)config;

/// Forgets the saved pairing certificate for a host.
+ (void)forgetHostKey:(NSString*)hostKey;

@end

/// What Solinear's stream controls send to the host (Moonlight's C library underneath). Any thread.
@interface SolInput : NSObject

/// The pointer to an absolute spot of a picture `width` x `height` host pixels big.
+ (void)mouseX:(int)x y:(int)y width:(int)width height:(int)height;
/// A relative move, in host mouse counts.
+ (void)mouseMoveX:(int)dx y:(int)dy;
/// button: 1 = left, 2 = middle, 3 = right.
+ (void)mouseButton:(int)button down:(BOOL)down;
/// 120 = one wheel notch up, -120 = one down.
+ (void)scroll:(int)amount;
/// A Windows virtual-key code; modifiers: 1 Shift, 2 Ctrl, 4 Alt, 8 Win.
+ (void)key:(int)vk down:(BOOL)down modifiers:(int)modifiers;
/// Text as typed on the phone keyboard (any language).
+ (void)text:(NSString*)text;
/// Moonlight's round trip estimate in ms; 0 before the stream is up.
+ (int)roundTripMs;

/// The on-screen controller is player 1, announced once as a DualShock (touchpad, gyro, analog triggers).
+ (void)controllerArrived;
/// Its whole state: button flags, triggers 0...255, sticks -32767...32767 (y up positive).
+ (void)controllerButtons:(int)buttons leftTrigger:(int)lt rightTrigger:(int)rt
                  leftX:(int)lsx leftY:(int)lsy rightX:(int)rsx rightY:(int)rsy;
/// Its touchpad: phase 0 down, 1 move, 2 up; x, y 0...1.
+ (void)controllerTouch:(int)phase x:(float)x y:(float)y;
/// Its gyro, degrees a second.
+ (void)controllerGyroX:(float)x y:(float)y z:(float)z;

/// The stream's sound on this phone: muted sound is dropped, not played (the host keeps playing or not as set).
+ (void)setMuted:(BOOL)muted;
+ (BOOL)muted;

/// Moonlight's stream settings that Solinear's menu changes: @"width", @"height" (the fixed size),
/// @"match" (YES = the stream is as big as this screen), @"fps", @"bitrate" (kbps).
+ (NSDictionary<NSString*, NSNumber*>*)videoSettings;
/// Saves them (every other Moonlight setting stays). They apply to the next stream.
+ (void)setVideoWidth:(int)width height:(int)height match:(BOOL)match fps:(int)fps bitrate:(int)kbps;
/// YES (the default) when Solinear sizes the stream to this device's own screen, so the stream's aspect
/// matches the device: an iPad streams 4:3 at its native pixels instead of a letterboxed 16:9. The Picture
/// size control turns it off when the user forces a fixed resolution. Backed by the "sol.autores" default.
+ (BOOL)autoMatchResolution;
/// Moonlight's default bitrate (kbps) for a picture size and frame rate.
+ (int)defaultBitrateForWidth:(int)width height:(int)height fps:(int)fps;

@end

/// Solinear's Swift stream controls (StreamControls.swift), as Moonlight's stream screen sees them.
@protocol SolStreamAttaching <NSObject>
+ (BOOL)attachToController:(UIViewController*)controller streamView:(UIView*)streamView width:(int)width height:(int)height;
@end

NS_ASSUME_NONNULL_END

#ifdef __cplusplus
extern "C" {
#endif
/// YES between SolStream's streamControllerForConfig and that stream screen loading: this stream is Solinear's,
/// so Moonlight leaves its own touch extras (zoom scroll view, on-screen gamepad) off.
BOOL SolStreamPending(void);
/// YES while the stream's sound is muted (asked by Moonlight's audio code for every packet).
BOOL SolStreamMuted(void);
/// Called by Moonlight's stream screen once its views exist. YES = Solinear's controls are on it and own the
/// picture's size and position.
BOOL SolStreamAttach(UIViewController* _Nonnull controller, UIView* _Nonnull streamView, int width, int height);
#ifdef __cplusplus
}
#endif
