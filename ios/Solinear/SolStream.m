//
//  SolStream.m
//  Solinear for iOS
//
//  The stream settings below follow MainFrameViewController's prepareToStreamApp (Moonlight, GPL-3.0).
//

#import "SolStream.h"

#import "CryptoManager.h"
#import "HttpManager.h"
#import "PairManager.h"
#import "Utils.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import "TemporaryApp.h"
#import "TemporaryHost.h"
#import "AppListResponse.h"
#import "ServerInfoResponse.h"
#import "StreamConfiguration.h"
#import "StreamFrameViewController.h"
#import "ControllerSupport.h"

#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>

#include <Limelight.h>

// The helper's forwarder: IPv6 loopback, Solinear's own base port (app/CONTRACT.md "Ports")
static NSString* const SOL_ADDRESS = @"[::1]:57989";
static NSString* const SOL_CERT_PREFIX = @"solinear.cert.";

static BOOL solStreamPending = NO;

BOOL SolStreamPending(void) {
    return solStreamPending;
}

static volatile BOOL solStreamMuted = NO;

BOOL SolStreamMuted(void) {
    return solStreamMuted;
}

BOOL SolStreamAttach(UIViewController* controller, UIView* streamView, int width, int height) {
    if (!solStreamPending) {
        return NO; // a stream started from Moonlight's own PC list: unchanged
    }
    solStreamPending = NO;
    Class<SolStreamAttaching> controls = NSClassFromString(@"SolStreamControls");
    return controls != nil && [controls attachToController:controller streamView:streamView width:width height:height];
}

@implementation SolInput

+ (void)mouseX:(int)x y:(int)y width:(int)width height:(int)height {
    LiSendMousePositionEvent((short)x, (short)y, (short)width, (short)height);
}

+ (void)mouseMoveX:(int)dx y:(int)dy {
    LiSendMouseMoveEvent((short)dx, (short)dy);
}

+ (void)mouseButton:(int)button down:(BOOL)down {
    LiSendMouseButtonEvent(down ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, button);
}

+ (void)scroll:(int)amount {
    LiSendHighResScrollEvent((short)amount);
}

+ (void)key:(int)vk down:(BOOL)down modifiers:(int)modifiers {
    LiSendKeyboardEvent((short)(0x8000 | (vk & 0xFF)), down ? KEY_ACTION_DOWN : KEY_ACTION_UP, (char)modifiers);
}

+ (void)text:(NSString*)text {
    const char* utf8 = [text UTF8String];
    if (utf8 != NULL) {
        LiSendUtf8TextEvent(utf8, (unsigned int)strlen(utf8));
    }
}

+ (int)roundTripMs {
    uint32_t rtt = 0, variance = 0;
    return LiGetEstimatedRttInfo(&rtt, &variance) ? (int)rtt : 0;
}

+ (void)controllerArrived {
    uint32_t buttons = A_FLAG | B_FLAG | X_FLAG | Y_FLAG | UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG | LB_FLAG | RB_FLAG
        | PLAY_FLAG | BACK_FLAG | LS_CLK_FLAG | RS_CLK_FLAG | SPECIAL_FLAG | TOUCHPAD_FLAG;
    LiSendControllerArrivalEvent(0, 1, LI_CTYPE_PS, buttons, LI_CCAP_ANALOG_TRIGGERS | LI_CCAP_TOUCHPAD | LI_CCAP_GYRO);
}

+ (void)controllerButtons:(int)buttons leftTrigger:(int)lt rightTrigger:(int)rt
                  leftX:(int)lsx leftY:(int)lsy rightX:(int)rsx rightY:(int)rsy {
    LiSendMultiControllerEvent(0, 1, buttons, (unsigned char)lt, (unsigned char)rt, (short)lsx, (short)lsy, (short)rsx, (short)rsy);
}

+ (void)controllerTouch:(int)phase x:(float)x y:(float)y {
    uint8_t type = phase == 0 ? LI_TOUCH_EVENT_DOWN : phase == 1 ? LI_TOUCH_EVENT_MOVE : LI_TOUCH_EVENT_UP;
    LiSendControllerTouchEvent(0, type, 0, x, y, 1.0f);
}

+ (void)controllerGyroX:(float)x y:(float)y z:(float)z {
    LiSendControllerMotionEvent(0, LI_MOTION_TYPE_GYRO, x, y, z);
}

+ (void)setMuted:(BOOL)muted {
    solStreamMuted = muted;
}

+ (BOOL)muted {
    return solStreamMuted;
}

// Solinear sizes the stream to the connecting device's own screen by default, so the aspect matches it (an
// iPad gets 4:3 at native pixels, not a letterboxed 16:9). This is the source of truth for "match": it holds
// even on a fresh install, where Moonlight's own resolutionMode is still the FIXED 16:9 default.
static NSString* const SolAutoResKey = @"sol.autores";

+ (BOOL)autoMatchResolution {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    return [d objectForKey:SolAutoResKey] == nil ? YES : [d boolForKey:SolAutoResKey];
}

+ (NSDictionary<NSString*, NSNumber*>*)videoSettings {
    TemporarySettings* s = [[[DataManager alloc] init] getSettings];
    return @{@"width": s.width ?: @1920, @"height": s.height ?: @1080,
             @"match": @([self autoMatchResolution]),
             @"fps": s.framerate ?: @60, @"bitrate": s.bitrate ?: @10000};
}

+ (void)setVideoWidth:(int)width height:(int)height match:(BOOL)match fps:(int)fps bitrate:(int)kbps {
    // Remember the user's choice: match this device's screen (the default) or a fixed resolution (the override).
    [[NSUserDefaults standardUserDefaults] setBool:match forKey:SolAutoResKey];
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* s = [dataMan getSettings];
    // matching the screen keeps the kind of matching Moonlight's own settings chose (whole screen or safe area)
    ResolutionMode mode = !match ? RESOLUTION_MODE_FIXED
        : (s.resolutionMode == RESOLUTION_MODE_SAFE_AREA ? RESOLUTION_MODE_SAFE_AREA : RESOLUTION_MODE_FULL);
    [dataMan saveSettingsWithBitrate:kbps
                           framerate:fps
                              height:match ? [s.height integerValue] : height
                               width:match ? [s.width integerValue] : width
                      resolutionMode:mode
                         audioConfig:[s.audioConfig integerValue]
                    onscreenControls:[s.onscreenControls integerValue]
                       optimizeGames:s.optimizeGames
                     multiController:s.multiController
                     swapABXYButtons:s.swapABXYButtons
                           audioOnPC:s.playAudioOnPC
                      preferredCodec:(uint32_t)s.preferredCodec
                      useFramePacing:s.useFramePacing
                           enableHdr:s.enableHdr
                   absoluteTouchMode:s.absoluteTouchMode
                        statsOverlay:s.statsOverlay
                    videoScalingMode:(uint32_t)s.videoScalingMode];
}

+ (int)defaultBitrateForWidth:(int)width height:(int)height fps:(int)fps {
    // Moonlight's table (the values the Shield used), interpolated between sizes
    static const int pixelVals[] = {640 * 360, 854 * 480, 1280 * 720, 1920 * 1080, 2560 * 1440, 3840 * 2160};
    static const int factorVals[] = {1, 2, 5, 10, 20, 40};
    // Don't scale bitrate linearly beyond 60 FPS
    double frameRateFactor = (fps <= 60 ? fps : (sqrt(fps / 60.0) * 60.0)) / 30.0;
    double resolutionFactor = factorVals[5];
    int pixels = width * height;
    for (int i = 0; i < 6; i++) {
        if (pixels == pixelVals[i]) {
            resolutionFactor = factorVals[i];
            break;
        }
        if (pixels < pixelVals[i]) {
            if (i == 0) {
                resolutionFactor = factorVals[0];
            } else {
                resolutionFactor = (double)(pixels - pixelVals[i - 1]) / (pixelVals[i] - pixelVals[i - 1])
                    * (factorVals[i] - factorVals[i - 1]) + factorVals[i - 1];
            }
            break;
        }
    }
    return (int)lround(resolutionFactor * frameRateFactor) * 1000;
}

@end

@interface SolPairWaiter : NSObject <PairCallback>
@property (copy) void (^pinHandler)(NSString*);
@property (atomic) BOOL done;
@property (atomic) BOOL paired;
@property (atomic, nullable) NSData* cert;
@property (atomic, nullable) NSString* message;
@end

@implementation SolPairWaiter

- (void)startPairing:(NSString*)PIN {
    if (PIN != nil && self.pinHandler != nil) {
        self.pinHandler(PIN);
    }
}

- (void)pairSuccessful:(NSData*)serverCert {
    self.cert = serverCert;
    self.paired = YES;
    self.done = YES;
}

- (void)pairFailed:(NSString*)message {
    self.message = message ?: @"Pairing failed.";
    self.done = YES;
}

- (void)alreadyPaired {
    self.paired = YES;
    self.done = YES;
}

@end

@implementation SolStream {
    NSString* _hostKey;
    TemporaryHost* _host;
}

- (instancetype)initWithHostKey:(NSString*)hostKey {
    self = [super init];
    _hostKey = hostKey;
    _host = [[TemporaryHost alloc] init];
    _host.address = SOL_ADDRESS;
    _host.activeAddress = SOL_ADDRESS;
    _host.name = hostKey;
    _host.uuid = hostKey;
    _host.serverCert = [[NSUserDefaults standardUserDefaults] dataForKey:[SOL_CERT_PREFIX stringByAppendingString:hostKey]];
    return self;
}

+ (void)forgetHostKey:(NSString*)hostKey {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:[SOL_CERT_PREFIX stringByAppendingString:hostKey]];
}

- (BOOL)waitForServer:(NSTimeInterval)timeout {
    // An HTTP answer, not a TCP connect: the forwarder accepts connections even while the host is down
    NSURL* url = [NSURL URLWithString:@"http://[::1]:57989/serverinfo"];
    NSDate* end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    NSURLSessionConfiguration* cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 3;
    NSURLSession* session = [NSURLSession sessionWithConfiguration:cfg];
    BOOL up = NO;
    while (!up && [end timeIntervalSinceNow] > 0) {
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block BOOL answered = NO;
        [[session dataTaskWithURL:url completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
            answered = [response isKindOfClass:[NSHTTPURLResponse class]];
            dispatch_semaphore_signal(sem);
        }] resume];
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)));
        up = answered;
        if (!up) {
            [NSThread sleepForTimeInterval:0.5];
        }
    }
    [session invalidateAndCancel];
    return up;
}

- (SolPairState)askPairState {
    HttpManager* hMan = [[HttpManager alloc] initWithHost:_host];
    ServerInfoResponse* resp = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resp
                                                       withUrlRequest:[hMan newServerInfoRequest:false]
                                                        fallbackError:401
                                                      fallbackRequest:[hMan newHttpServerInfoRequest]]];
    if (![resp isStatusOk]) {
        return SolPairStateUnreachable;
    }
    [resp populateHost:_host];
    // populateHost may learn other addresses: this host is only ever reached through the forwarder
    _host.activeAddress = SOL_ADDRESS;
    return [[resp getStringTag:TAG_PAIR_STATUS] isEqualToString:@"1"] ? SolPairStatePaired : SolPairStateUnpaired;
}

- (SolPairState)pairState {
    SolPairState state = [self askPairState];
    if (state == SolPairStateUnreachable && _host.serverCert != nil) {
        // The saved certificate may be from before the host's server was set up again: ask without it
        _host.serverCert = nil;
        _host.httpsPort = 0;
        state = [self askPairState];
        if (state != SolPairStateUnreachable) {
            [SolStream forgetHostKey:_hostKey];
        }
    }
    return state;
}

- (NSString*)pairWithPinHandler:(void (^)(NSString*))pinHandler {
    [CryptoManager generateKeyPairUsingSSL];
    NSData* clientCert = [CryptoManager readCertFromFile];
    if (clientCert == nil) {
        return @"This device could not make its pairing key.";
    }

    SolPairWaiter* waiter = [[SolPairWaiter alloc] init];
    waiter.pinHandler = pinHandler;

    HttpManager* hMan = [[HttpManager alloc] initWithHost:_host];
    PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:clientCert callback:waiter];
    // A plain NSOperation: start runs it here, on this thread, and returns when it is finished
    [pMan start];

    if (!waiter.paired) {
        return waiter.message ?: @"Pairing failed.";
    }
    if (waiter.cert != nil) {
        _host.serverCert = waiter.cert;
        [[NSUserDefaults standardUserDefaults] setObject:waiter.cert forKey:[SOL_CERT_PREFIX stringByAppendingString:_hostKey]];
    }
    return nil;
}

- (id)desktopConfigForWindow:(UIWindow*)window error:(NSString**)error {
    HttpManager* hMan = [[HttpManager alloc] initWithHost:_host];
    AppListResponse* appListResp = [[AppListResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:appListResp withUrlRequest:[hMan newAppListRequest]]];
    if (![appListResp isStatusOk]) {
        if (error) {
            *error = @"That PC did not send its app list.";
        }
        return nil;
    }

    TemporaryApp* desktop = nil;
    for (TemporaryApp* app in [appListResp getAppList]) {
        if (desktop == nil || [app.name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame) {
            desktop = app;
        }
        if ([app.name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame) {
            break;
        }
    }
    if (desktop == nil) {
        if (error) {
            *error = @"That PC has nothing to stream.";
        }
        return nil;
    }

    __block StreamConfiguration* config = nil;
    void (^build)(void) = ^{
        config = [self configForApp:desktop window:window];
    };
    // Screen, window and audio session questions belong on the main thread
    if ([NSThread isMainThread]) {
        build();
    } else {
        dispatch_sync(dispatch_get_main_queue(), build);
    }
    return config;
}

- (StreamConfiguration*)configForApp:(TemporaryApp*)app window:(UIWindow*)window {
    StreamConfiguration* streamConfig = [[StreamConfiguration alloc] init];
    streamConfig.host = _host.activeAddress;
    streamConfig.httpsPort = _host.httpsPort;
    streamConfig.appID = app.id;
    streamConfig.appName = app.name;
    streamConfig.serverCert = _host.serverCert;

    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];

    streamConfig.frameRate = [streamSettings.framerate intValue];
    // Don't stream more FPS than the display can show
    UIScreen* screen = window.windowScene.screen ?: [UIScreen mainScreen];
    if (streamConfig.frameRate > screen.maximumFramesPerSecond) {
        streamConfig.frameRate = (int)screen.maximumFramesPerSecond;
    }

    if ([SolInput autoMatchResolution] ||
        streamSettings.resolutionMode == RESOLUTION_MODE_FULL ||
        streamSettings.resolutionMode == RESOLUTION_MODE_SAFE_AREA) {
        // Match the display we're about to stream on. getDisplayResolutionForWindow reports native pixels, so an
        // iPad Pro 12.9" in full screen asks for 2732x2048 (4:3): the host's dd_resolution_option = auto then
        // switches its desktop to 4:3 and the picture fills the iPad instead of being letterboxed. We honour
        // autoMatchResolution even in the FIXED default so a fresh install already matches this device.
        CGSize displayResolution = [Utils getDisplayResolutionForWindow:window
                                                               safeArea:streamSettings.resolutionMode == RESOLUTION_MODE_SAFE_AREA];
        streamConfig.width = displayResolution.width;
        streamConfig.height = displayResolution.height;
    }
    else {
        streamConfig.height = [streamSettings.height intValue];
        streamConfig.width = [streamSettings.width intValue];
    }

    streamConfig.bitRate = [streamSettings.bitrate intValue];
    streamConfig.optimizeGameSettings = streamSettings.optimizeGames;
    streamConfig.playAudioOnPC = streamSettings.playAudioOnPC;
    streamConfig.useFramePacing = streamSettings.useFramePacing;
    streamConfig.swapABXYButtons = streamSettings.swapABXYButtons;

    // multiController must be set before calling getConnectedGamepadMask
    streamConfig.multiController = streamSettings.multiController;
    streamConfig.gamepadMask = [ControllerSupport getConnectedGamepadMask:streamConfig];

    // Probe for supported channel configurations
    int physicalOutputChannels = (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels;
    int numberOfChannels = MIN([streamSettings.audioConfig intValue], physicalOutputChannels);
    if (numberOfChannels >= 8) {
        streamConfig.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        streamConfig.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }

    streamConfig.serverCodecModeSupport = _host.serverCodecModeSupport;

    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
            // Fall-through

        case CODEC_PREF_AUTO:
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through

        case CODEC_PREF_H264:
            streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }

    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((streamConfig.width > 4096 || streamConfig.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;

        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }

    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }

    return streamConfig;
}

+ (UIViewController*)streamControllerForConfig:(id)config {
    solStreamPending = YES;
    StreamFrameViewController* controller = [[StreamFrameViewController alloc] init];
    controller.streamConfig = (StreamConfiguration*)config;
    return controller;
}

@end
