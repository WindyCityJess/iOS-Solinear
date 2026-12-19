//! An NSWindow with a layer-backed view; each decoded picture is shown by making its IOSurface the layer's contents (Core Animation converts the 4:2:0 surface).
//! Everything here runs on the main thread: the `MainThreadMarker` is proof.
use super::decode::Picture;
use crate::Result;
use objc2::rc::Retained;
use objc2::runtime::AnyObject;
use objc2::{msg_send, MainThreadMarker};
use objc2_app_kit::{NSApplication, NSApplicationActivationPolicy, NSBackingStoreType, NSColor, NSEvent, NSEventMask, NSEventType, NSScreen, NSView, NSWindow, NSWindowOcclusionState, NSWindowStyleMask};
use objc2_foundation::{NSDate, NSDefaultRunLoopMode, NSPoint, NSRect, NSSize, NSString};
use objc2_quartz_core::{CALayer, CATransaction};

pub struct Window {
    app: Retained<NSApplication>,
    window: Retained<NSWindow>,
    view: Retained<NSView>,
    layer: Retained<CALayer>,
    /// The picture on screen: held so VideoToolbox does not reuse its surface under the layer.
    shown: Option<Picture>,
}

impl Window {
    /// `secondary`: Some(true) puts the window on the second screen, Some(false) on the first (the one with the menu bar), None where the system would. `fullscreen` is the system's fullscreen (a borderless
    /// window of its own space), not a window made to cover the screen: a borderless NSWindow cannot become the key window without a subclass.
    pub fn new(mtm: MainThreadMarker, size: (u32, u32), secondary: Option<bool>, fullscreen: bool) -> Result<Window> {
        let app = NSApplication::sharedApplication(mtm);
        if !app.setActivationPolicy(NSApplicationActivationPolicy::Regular) {
            eprintln!("warning: macOS refused to make this a regular app (started outside the desktop session?); the window may not appear");
        } // a program that is not in an app bundle is background only until it says so
        app.finishLaunching();
        let rect = NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(f64::from(size.0), f64::from(size.1)));
        let style = NSWindowStyleMask::Titled | NSWindowStyleMask::Closable | NSWindowStyleMask::Miniaturizable | NSWindowStyleMask::Resizable;
        let window = unsafe { NSWindow::initWithContentRect_styleMask_backing_defer(mtm.alloc(), rect, style, NSBackingStoreType::Buffered, false) };
        unsafe { window.setReleasedWhenClosed(false) }; // the Retained owns it
        let view = NSView::initWithFrame(mtm.alloc(), rect);
        // A layer-hosting view: the layer is ours, set before wantsLayer, and AppKit leaves its contents alone.
        let layer = CALayer::new();
        view.setLayer(Some(&layer));
        view.setWantsLayer(true);
        layer.setContentsGravity(&NSString::from_str("resizeAspect")); // the letterbox: the picture keeps its shape, the window's black shows around it
        window.setBackgroundColor(Some(&NSColor::blackColor()));
        window.setContentView(Some(&view));
        window.setTitle(&NSString::from_str("solclient"));
        window.setAcceptsMouseMovedEvents(true);
        match secondary {
            None => window.center(),
            Some(second) => {
                let screens = NSScreen::screens(mtm);
                let screen = screens.objectAtIndex(usize::from(second && screens.count() > 1));
                let (s, w) = (screen.frame(), window.frame());
                window.setFrameOrigin(NSPoint::new(s.origin.x + (s.size.width - w.size.width) / 2.0, s.origin.y + (s.size.height - w.size.height) / 2.0));
            }
        }
        let _: () = unsafe { msg_send![&app, activateIgnoringOtherApps: true] }; // activate() is macOS 14 and later
        window.makeKeyAndOrderFront(None);
        window.orderFrontRegardless(); // in front even when the app was started in the background and activation is refused
        if fullscreen {
            window.toggleFullScreen(None);
        }
        Ok(Window { app, window, view, layer, shown: None })
    }

    /// Hands every pending event to `each` (which may keep it), then to AppKit, except key events: nothing in the view takes them, and AppKit would answer each with the system alert sound.
    /// False once the window is closed.
    pub fn pump(&mut self, mut each: impl FnMut(&NSEvent)) -> bool {
        loop {
            let event = unsafe { self.app.nextEventMatchingMask_untilDate_inMode_dequeue(NSEventMask::Any, Some(&NSDate::distantPast()), NSDefaultRunLoopMode, true) };
            let Some(event) = event else { break };
            each(&event);
            if !matches!(event.r#type(), NSEventType::KeyDown | NSEventType::KeyUp) {
                self.app.sendEvent(&event);
            }
        }
        self.app.updateWindows();
        self.window.isVisible() || self.window.isMiniaturized()
    }

    /// The view's size in points.
    pub fn client(&self) -> (f64, f64) {
        let s = self.view.frame().size;
        (s.width, s.height)
    }

    pub fn foreground(&self) -> bool {
        self.window.isKeyWindow()
    }

    pub fn show(&mut self, picture: Picture) {
        let ptr = picture.surface() as *const AnyObject;
        if ptr.is_null() {
            return; // a buffer without an IOSurface cannot be shown: the frame is skipped
        }
        // SAFETY: an IOSurfaceRef is an object Core Animation takes as `contents`; the surface is alive as long as `picture` is.
        let surface = unsafe { &*ptr };
        unsafe {
            CATransaction::begin();
            CATransaction::setDisableActions(true); // no cross-fade between pictures
            self.layer.setContents(Some(surface));
            CATransaction::commit();
        }
        self.shown = Some(picture);
    }

    /// (visible, the `--stats` window line): what the system says about the window right now.
    pub fn probe(&self) -> (bool, String) {
        let (w, f) = (&self.window, self.window.frame());
        let screen = w.screen().map_or("none".into(), |s| s.localizedName().to_string());
        let (vis, occ) = (w.isVisible(), w.occlusionState().contains(NSWindowOcclusionState::Visible));
        (vis && occ, format!("window: visible {vis}, on screen \"{screen}\" {}x{} at {},{}, occlusion visible {occ}, refresh {} Hz", f.size.width, f.size.height, f.origin.x, f.origin.y, self.refresh_hz()))
    }

    /// The refresh rate of the window's screen (`maximumFramesPerSecond`), 60 when it has none.
    pub fn refresh_hz(&self) -> u32 {
        // maximumFramesPerSecond is macOS 12+: asked only where the screen answers it, else 60; 0 is taken as 60
        let hz = self.window.screen().map_or(0, |s| if unsafe { msg_send![&*s, respondsToSelector: objc2::sel!(maximumFramesPerSecond)] } { s.maximumFramesPerSecond() } else { 0 });
        (if hz == 0 { 60 } else { hz }).clamp(24, 360) as u32
    }

    pub fn occluded(&self) -> bool {
        !self.window.occlusionState().contains(NSWindowOcclusionState::Visible)
    }

    pub fn close(&self) {
        self.window.close();
    }
}
