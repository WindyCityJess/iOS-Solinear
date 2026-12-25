# Solinear for iOS

Solinear's iPhone and iPad client: upstream [moonlight-ios](https://github.com/moonlight-stream/moonlight-ios)
(GPL-3.0) at commit `58c88dc`, a small patch (`moonlight-ios.patch`), Solinear's own screens (`Solinear/`), the
network helper built into the app as a Go library (`app/helper/mobile`, via gomobile), and
[SwiftTerm](https://github.com/GalaxNet-Ltd/SwiftTerm) (MIT) for the Terminal screen. iOS is a client: it streams
your PCs and Macs, it can't be streamed.

**Status: it builds (GitHub Actions `.github/workflows/ios.yml`, and from the command line with Xcode 27.2) and
runs on real devices — an iPhone 15 Pro Max and an iPad Pro 12.9-inch, both on iOS/iPadOS 27.4 (sideloaded). It
starts, signs in to Tailscale, lists each PC as a glass card, pairs, streams (direct, single-digit-millisecond
latency on a LAN), and takes keyboard, touch, mouse and on-screen-controller input. Streaming, the
quality/resolution settings, multi-display selection, web pages, and file transfer have all been exercised
on-device.** Expect things to keep improving.

## What it does

<p>
  <img src="screenshots/iphone-signin.png" alt="Solinear on an iPhone: the Devices screen before sign-in" height="420">
  &nbsp;
  <img src="screenshots/ipad-signin.png" alt="Solinear on an iPad: the Devices screen before sign-in" height="420">
</p>

*The first screen on an iPhone and an iPad, from the iOS Simulator (not on a network, so they stop at sign-in).*

On real devices (iPad Pro 12.9-inch, iPadOS 27.4):

<p>
  <img src="screenshots/ipad-devices.png" alt="Device list: each PC as a glass card with its wallpaper, connection and a Play button" height="300">
  &nbsp;
  <img src="screenshots/ipad-stream-gamepad.png" alt="Streaming a PC with the on-screen controller overlay and a latency badge" height="300">
</p>
<p>
  <img src="screenshots/ipad-stream-settings.png" alt="In-stream settings: resolution, frame rate, bitrate, codec, HDR" height="260">
  &nbsp;
  <img src="screenshots/ipad-settings.png" alt="Settings: theme and the privacy switches" height="260">
  &nbsp;
  <img src="screenshots/ipad-about.png" alt="About: build and version" height="260">
</p>

*(The signed-in email and the tailnet IP are redacted in these.)*

### Recent client improvements

- **Match-the-device resolution** on connect (4:3 iPads fill correctly); the host follows automatically, with a
  "This screen / 1080p / 1440p / 4K" override.
- **Stays connected across quick app switches**: a short grace window plus a background-audio mode keep a stream
  alive when you tab away briefly, instead of dropping immediately.
- **On-screen cursor** in Touch mode, so you can see where the pointer is on the streamed desktop.
- **Send Photos**: file transfer to the host now offers a Photos picker as well as Files, so screenshots and
  photos send straight from the camera roll.
- **Wake-on-LAN from anywhere** via a Solinear Waker — including a software one you can run on an always-on
  Synology NAS (see [`waker/synology/`](../waker/synology/)).

1. Starts the network node in the app (`SolNode`: `MobileStart(stateDir, hostname)` → `"<port> <token>"`, the
   control API in `app/CONTRACT.md` "Network helper"). No Tailscale app and no VPN slot.
2. Not signed in: **Sign in** opens the login link from `POST /login` on a page inside the app (in the browser
   app, iOS stops Solinear and its node while you sign in, and the node misses the answer). The page closes by
   itself once the node is signed in.
3. Signed in: a glass card for each of the account's online computers whose agent answers `GET /info`: its
   wallpaper, address and name, how it is connected, and the red Play button. One of your own computers that was
   seen before and does not answer now shows as **Asleep**; with a Solinear Waker online (a tailnet device named
   `solinear-waker…`, `waker/`) its card has **Wake**: the helper's `POST /udp` sends `wake <mac> <name>` to each
   waker for each network card the computer reported in `/info` `macs`, then the app waits up to 2 minutes
   (`SolWake`). Under the cards, **Connect with a code** (`SolPairCode.swift`) joins a friend's PC with its 9-digit
   code and password, or a pasted invite (the host's `POST /pair-code`; an invite's Tailscale share link opens on
   a page inside the app); the PC then shows under Shared with you. Next to it, **Web pages** (`SolWeb.swift`)
   opens a web page of a tailnet device that has no screen to stream, such as a NAS's admin page: pick the device,
   give the page's port (`https://nas:5001`), and the helper's `POST /web` forwards a local port to it over the
   tailnet for a web view inside the app. The device needs Tailscale, not Solinear. The pages are kept on this
   device. Because the page is loaded from `127.0.0.1`, the device's certificate is taken without a name check;
   the connection itself runs inside the tailnet.
4. Play (`DevicesViewController.run`): `POST /connect`, `POST /session` (with the privacy picks from Settings), pair
   if needed (Moonlight's `PairManager` makes the PIN, the app posts it to the agent's `/pair`; `/cancel` on
   failure), `POST /keys {"client_os": "mac"}` (an Apple keyboard: Cmd+C copies on a Windows host, the Mac client's
   mapping in `app/src-tauri/src/keys.rs`), then Moonlight's stream screen on the host's "Desktop" app through
   `[::1]:57989`. The paired server certificate is kept per host IP.
5. On the stream (`StreamControls`, only for streams started from the device list):
   - **Ring mouse** (`SolVirtualMouse`, view logic in `SolViewport`): the host pointer's tip is fixed to the grey
     mouse's top-left corner. Drag the centre pad to move it; left/right arcs = tap to click, hold or drag = drag
     with that button; hold the top dot and circle it = scroll, tap = middle click; bottom striped dot = menu;
     padlock pins it; x shrinks it to a dot docked at the edge. Pinch zooms 1x-4x; zoomed, the view follows the mouse.
   - **Touch mode** (or the mouse shrunk or off): a drag within 0.3 s slides the picture (scrolls when it all
     fits), a drag after 0.3 s drags with the left button, a still finger clicks when it lifts and right-clicks
     from 0.75 s. Two fingers scroll or pinch, two-finger tap = right click, three-finger tap = keyboard.
   - **Gaming mode:** drags only move the mouse; a quick tap clicks.
   - **Keyboard** (`SolKeyBar`): the phone's keyboard (any language, autocorrect optional) with Solinear's bar on
     top (Custom, Shortcut, Ctrl, Shift, Alt, Win, •••, ✕). Any bar key swaps in Solinear's own keys (real key
     down/up, several at once); Mac names and shortcuts on a Mac host.
   - **Game pad and controller** (`SolGamePad`): sticks, buttons and touch areas you can move, resize, add and
     re-map, with named presets; the controller is sent as a DualShock on player 1 (analog sticks, triggers,
     touchpad, gyro).
   - **Toolbar and menu:** keyboard, game pad, switch screen, get files, menu, quit; the menu adds Sound on/off, Desktop,
     Lock, Rotate, PC settings, Task Manager, Files, Send files, Get files, Screenshot (your own computers: the
     computer takes the picture, `GET /peek`, at most 1280 px wide, and it is saved to Photos), Ctrl+Alt+Del / Force quit, Power, the
     mouse and keyboard switches, and Quality / resolution / frame rate (each restarts the stream).
   - **Files** (`SolFiles`): sending uses the host's `POST /file/put`. Getting uses the host's `POST /file/list`
     and `/file/get` (512 KB a piece) when that computer has Settings → Files → "Let my other devices get files
     from this computer" on; that call is new in this fork's host app (`app/CONTRACT.md` "Clipboard and files").
     A host without it is read through `POST /ai/run` (AI control with running commands must be on there) in
     small pieces: fine for documents, slow for anything big. Received files are in the Files app under
     Solinear → Received.
   - **A computer with more than one screen** (your own computers): pressing Play first asks which screen to
     show (the host's `POST /screen`) and offers **single display mode**: that PC's other screens go dark while
     you are connected and come back when you disconnect. That mode is new in this fork's host app
     (`POST /display {"single": true}`, Windows hosts; `app/CONTRACT.md`): it sets the streaming server's
     `dd_configuration_option = ensure_only_display`. "Connect, and don't ask again for this PC" stops the
     question; the stream toolbar's switch screen button has the same choices. Written on 2026-12-22; it builds
     and the host's tests pass, and it has not been tried on a device or with a real stream yet.
   - A hardware mouse, trackpad, pencil or keyboard still goes to Moonlight as before.
6. A computer's ⋮ menu: Files, Use as controller, Do it for me, Peek, Activity, Terminal, Restart, Shut down,
   Sleep, Pair again.
   - **Use as controller** (`SolController.swift`, shown when `/info` says `"input": 1`): the phone as a desk
     controller with no stream: a trackpad, a numpad, the macro pad and the controller (the stream's two game pad
     layouts). It sends `POST /input {sid, seq, events}` batches every ~8 ms, at most 3 in flight, and an empty
     batch every 0.8 s while a key is held. The host has no virtual game controller on this path, so the
     controller sends keys and the mouse (left stick W A S D, right stick and gyro the mouse, triggers the mouse
     buttons).
   - **Do it for me** (`SolAgent.swift`, shown when `/info` lists `agents`, i.e. Agent mode is on there): a task
     for an AI agent on that computer and a chat of what it does (`/agent/start`, `/agent/events` long poll,
     `reply`, `permission` with Allow / Deny, `cancel`); Watch starts the stream.
   - **Peek** (`SolExtras.swift`): one still picture of its screen (`GET /peek`), with Refresh.
   - **Activity**: the last 50 entries of its activity log (`GET /activity`).
7. **Terminal** (`TerminalViewController`, SwiftTerm): a command line on one of your own computers. Each line goes
   to the host's `POST /ai/run`, so the host needs This PC → AI control with running commands on. A command runs to
   its end (25 s at most) and then shows its output; there is no live session, so programs that wait for typing
   (editors, `ssh`, a REPL) don't work. The folder is remembered between commands.
8. **Settings:** theme, the two privacy switches, Advanced (Moonlight's own PC list and settings), About, Check
   for updates, Sign out.
9. **A newer build** (`SolUpdate`): the app is signed and installed by hand, so it cannot replace itself. Twice a
   day at most it asks GitHub for this repository's releases; one whose tag starts with `ios-` and whose title
   says `build N` with N above this app's build number (`CFBundleVersion`, the CI run number) is offered once on
   the status strip, and Update opens its page.

Wake, Connect with a code, the controller screen, Do it for me, Peek, Activity, Screenshot and the update notice
were written on 2026-12-21 and build; none of them has been tried on a device yet. Web pages was written on
2026-12-22 and has not been tried on a device either.

Not there yet: approving an AI's commands or a guest from the phone, the clipboard both ways, the app language
switch, home screen shortcuts, and the drag speed and bitrate sliders in Solinear's own Settings. `TODO.md` has
the queue.

## Known issues

- **Sign-in sometimes needs an app restart.** After you sign in to Tailscale in the browser, the app sometimes does
  not notice that the sign-in went through. Close the app (swipe it away in the app switcher) and open it again; it
  then shows as signed in. Builds from 2026-12-20 on open the sign-in page inside the app to avoid this; whether that
  fixes it on a device is not confirmed yet.

## Layout

`SolLayout.swift` holds the device list (`SolDevices`: every iPhone and iPad screen size) and the layout templates
(`SolLayout`: phone upright, phone sideways, iPad upright, iPad sideways). A screen asks for the template that fits
the space it has and takes margins, card columns, key sizes and sheet sizes from it.

## Files

| File | What |
|---|---|
| `moonlight-ios.patch` | The scene shows Solinear's list first; the stream screen lets Solinear's controls on; the bridging header; the app's name; portrait allowed |
| `Solinear/SolNode.*` | Starts the Go node |
| `Solinear/SolStream.*` | Moonlight's side of a connection (server check, pairing, stream settings, stream screen) and `SolInput` (mouse, keys, text to the host) |
| `Solinear/SolRoot.*` | The app's navigation controller |
| `Solinear/SolNet.swift` | The helper's control API and the host agent through it |
| `Solinear/Sol.swift` | The look: palette, fonts, words, glass, buttons, tab bar |
| `Solinear/SolLayout.swift` | Device list and layout templates |
| `Solinear/DevicesViewController.swift` | Sign in, the cards, Play |
| `Solinear/SolSettingsViewController.swift` | Settings |
| `Solinear/StreamControls.swift`, `SolViewport.swift`, `SolVirtualMouse.swift`, `SolKeyBar.swift`, `SolGamePad.swift` | The stream controls |
| `Solinear/SolFiles.swift` | Files to and from a computer |
| `Solinear/SolWeb.swift` | Web pages of tailnet devices (a NAS's admin page) |
| `Solinear/TerminalViewController.swift` | The Terminal screen |
| `Solinear/SolRes`, `Solinear/SolAssets.xcassets`, `AppIcon.appiconset` | Fonts and strings, icons, the app icon |
| `project.rb` | Adds all of it, the Go framework and the SwiftTerm package to Moonlight's Xcode project |
| `build.sh` | The whole build on a Mac |

## Build

Needs a Mac (or a macOS runner) with Xcode 27 (moonlight-ios uses iOS 27 APIs), Go (the version in
`app/helper/go.mod`), Python 3, the `xcodeproj` gem. A fresh Xcode also needs the iOS platform and the
Metal toolchain: `xcodebuild -downloadPlatform iOS` and `xcodebuild -downloadComponent MetalToolchain`.

Xcode 26.6, the newest that runs on an Intel Mac, builds it too (build 30 was made that way). That build
leaves out moonlight-ios's iOS 27 calls: the layout around a fold, the vertical bar setting, and the
display link that follows the app to another display. Its package also says iOS 15 or later where an
Xcode 27 build says iOS 17 or later; nothing older has been tried, so go by the Xcode 27 number.

```sh
sh ios/build.sh            # -> _ios-build/Solinear-unsigned.ipa and Solinear-simulator.zip
```

Don't `go mod tidy` in `app/helper`: nothing there imports `golang.org/x/mobile`, so tidy drops it and
`gomobile bind` fails.

## Install on an iPhone or iPad

The unsigned `.ipa` is on the repository's Releases page (and in the artifacts of every build). The build is
unsigned; iOS only runs signed apps. Without a Mac:

- **Free Apple ID:** sign and install the `.ipa` from a Windows PC with Sideloadly or AltStore. It works for 7 days,
  then has to be signed again. The phone needs Developer Mode on (Settings → Privacy & Security).
- **Apple Developer Program (paid, yearly):** sign in CI with your certificate and profile; the app then lasts a year,
  or goes out through TestFlight.

This iOS port was developed with the assistance of AI.
