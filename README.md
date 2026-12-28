<div align="center">

<img src="app/src-tauri/icons/128x128@2x.png" width="96" alt="Solinear logo">

# Solinear for iOS

**An iPhone and iPad client for [Solinear](https://github.com/v7ren/solinear): game-grade remote desktop for your own devices. Free, open source, and no servers in the way.**

[![iOS build](https://github.com/WindyCityJess/iOS-Solinear/actions/workflows/ios.yml/badge.svg)](https://github.com/WindyCityJess/iOS-Solinear/actions/workflows/ios.yml)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

**[Features](#what-this-fork-adds) · [iOS client](#the-ios-client) · [What works](#what-works-today) · [Install](#install-it-on-an-iphone-or-ipad) · [Host setup](#install-the-host-and-the-other-clients) · [Build](#build-it)**

<img src="ios/screenshots/iphone-devices.png" alt="Solinear on iPhone: your PCs as glass cards with a Play button" height="360">
&nbsp;
<img src="ios/screenshots/ipad-stream-gamepad.png" alt="Solinear on iPad: streaming a PC with the on-screen controller" height="360">

</div>

---

## What this fork adds

[v7ren/solinear](https://github.com/v7ren/solinear) bundles **Moonlight + Apollo/Sunshine + Tailscale** into one app for streaming your own computers. This fork adds:

- **An iPhone and iPad client** — the focus of this repo. [Jump to The iOS client ↓](#the-ios-client)
- **Two-way file sharing** and **single display mode** in the Windows and Mac host app.

Everything else here (the rest of the desktop app, the Android client, the Waker) is upstream's work, kept in step with upstream.

> [!NOTE]
> **iOS client status.** Builds on GitHub Actions / Xcode 27.2 and runs on real devices — iPhone 15 Pro Max and iPad Pro 12.9-inch (iOS/iPadOS 27.4). See the [status table](#what-works-today) for feature maturity. **Install:** the unsigned `.ipa` is on the [Releases page](../../releases) — [sideload it](#install-it-on-an-iphone-or-ipad) (works on a free Apple ID). You also need a [host](#which-host-build-do-i-need) on the PC you stream from.

<details>
<summary><b>Upstream Solinear features</b> — Windows, Mac and Android (the iOS client already has many of these; see <a href="#the-ios-client">The iOS client</a> for exactly what works)</summary>

<img src="docs/images/devices.png" width="760" alt="Solinear's device list on the desktop app: each PC's card shows its wallpaper, a Play button, the connection type and the delay">

- **Game-streaming quality.** Hardware encoding and decoding, high frame rates (capped at the host screen's refresh rate, e.g. 120 Hz on a MacBook Pro) and low latency. It's the same technology people use to stream games from their PC to their TV.
- **One-click connect.** Your devices find each other through your Tailscale account. Pairing happens automatically, and only devices signed in to *your* account can connect.
- **Works anywhere.** At home, from work or on mobile data. Connections go directly device to device whenever possible.
- **Zero servers of Solinear's.** No relay, no account database, no telemetry. The only outside service is Tailscale's coordination, under your own account.
- **Your PCs, at a glance.** Each device card shows that PC's own wallpaper (only to you), how it's connected and the delay. Light and dark themes, or follow the system.
- **An in-stream toolbar** for fullscreen, gaming mode (captured mouse for 3D games), switching between the host's screens, quality and resolution, and lock / restart / shut down / Task Manager on the host.
- **Mac and Windows, both ways.** Stream a Mac from a PC or a PC from a Mac. Keyboard shortcuts carry across, so on a Mac streaming a Windows PC, Cmd+C copies.
- **Touch and controller input** (Android and iOS). A ring mouse, a keyboard bar, and a **game pad you can edit**: move and resize controls, add buttons for any key or mouse button, hold or toggle, an 8-way stick or a mouse stick, and look around in gaming mode.
- **Clipboard and file sending** between your devices.
- **Invite a friend.** Let someone else stream your PC as a guest: **This PC → Guests → Invite a friend** copies one message with your Tailscale share link and the PC's 9-digit code. They paste it into **Devices → Connect with a code** (desktop or iOS), accept the share, and you press Allow (or give them the password). You choose what guests may do and for how long.
- **Wake sleeping PCs from anywhere** with an optional [Solinear Waker](#solinear-waker-optional): a small ESP32 stick, or a service on a NAS you already leave on, that stays on your home network and sends Wake-on-LAN when you press **Wake**.
- **AI control (opt-in).** A built-in MCP server lets an AI agent such as Claude look at and operate your own machines. It's off by default and switched on per machine, with a separate switch for running commands.
- **Looks after itself.** Updates install themselves (signed, and never mid-stream), **Check for updates** is in Settings, and a host whose streaming server stops restarts it on its own.
- **Plays nicely with what you have.** Solinear uses its own ports and its own network node, so it doesn't clash with a Tailscale, Moonlight, Sunshine or Apollo you already run.

<p align="center">
  <img src="docs/images/this-pc.png" width="49%" alt="This PC: let my other devices stream this PC, this PC's code and guests">
  <img src="docs/images/settings.png" width="49%" alt="The desktop app Settings: theme, language and help">
</p>

</details>

## Platform and Privacy Features Built In

**Moonlight**, **Sunshine/Apollo** and **Tailscale** are a great way to reach your own computers: game-streaming latency, full frame rate, your own private network. But that is three apps to install and configure, with ports, pairing PINs, settings files and permissions on every machine. (See the [architecture diagram](#how-it-works) further down.)

Solinear puts the three together in one app. Install it, sign in once, and every computer on your account shows up with a **Play** button. No port forwarding, no PINs, no config files, and no subscription.

- Solinear runs **no servers**. Nothing about your devices or sessions is sent to the project.
- Your devices connect over your own Tailscale tailnet. Tailscale's coordination service sees which of your devices exist (as with any Tailscale setup); the stream itself is end-to-end encrypted by WireGuard and goes directly between devices whenever possible.
- Hosts only pair with devices signed in to the same account, or with a guest you invited (your share link, the PC's code, and your Allow or password).

## The iOS client

This is a new client for iOS: it streams your PCs and Macs to be viewed on your phone or tablet. It doesn't work the other way — you cannot stream from your phone to Windows, Mac or Android. It is upstream [moonlight-ios](https://github.com/moonlight-stream/moonlight-ios) with a small patch, Solinear's own screens, the Solinear network helper built into the app (no Tailscale app and no VPN slot needed), and [SwiftTerm](https://github.com/GalaxNet-Ltd/SwiftTerm) for the Terminal screen.

> [!NOTE]
> **Can iOS stream *to* a PC?** No — an iPhone or iPad can only be a client, and that's an iOS limitation, not a missing feature. Solinear's host (Apollo/Sunshine) captures the whole desktop and injects mouse and keyboard; iOS lets a sideloaded app do neither. A sandboxed app can capture only its own view or a user-started system broadcast (ReplayKit), never other apps or the home screen in the background, and Apple provides no way to inject input into iOS from another device — so a PC cannot drive an iPhone. If you only need to *view* an iOS screen on a PC, use built-in AirPlay mirroring to a third-party AirPlay receiver on Windows, or QuickTime over USB on a Mac — view-only, and outside Solinear.

**On real devices** — iPhone 15 Pro Max · iPad Pro 12.9-inch (iOS/iPadOS 27.4):

<p>
  <img src="ios/screenshots/iphone-stream.png" alt="iPhone streaming a Windows PC, with the in-stream toolbar" height="230">
  &nbsp;
  <img src="ios/screenshots/iphone-stream-menu.png" alt="iPhone in-stream menu: keyboard, screen, sound, files, power and more" height="230">
  &nbsp;
  <img src="ios/screenshots/ipad-stream-settings.png" alt="iPad in-stream settings: resolution, frame rate, bitrate, codec, HDR" height="230">
  &nbsp;
  <img src="ios/screenshots/ipad-settings.png" alt="iPad Settings: theme and the privacy switches" height="230">
</p>

<details>
<summary><b>More iPhone &amp; iPad screenshots</b> (sign-in, device lists, screen picker, on-screen controller, about)</summary>

<p>
  <img src="ios/screenshots/iphone-signin.png" alt="Solinear on an iPhone: the Devices screen before sign-in" height="430">
  &nbsp;
  <img src="ios/screenshots/iphone-devices.png" alt="iPhone device list: a PC as a glass card with its wallpaper, connection and a Play button" height="430">
  &nbsp;
  <img src="ios/screenshots/iphone-screens.png" alt="iPhone: picking which of a PC's screens to stream, with single display mode" height="430">
</p>
<p>
  <img src="ios/screenshots/iphone-stream-gamepad.png" alt="iPhone streaming with the on-screen controller overlay and a latency badge" height="230">
  &nbsp;
  <img src="ios/screenshots/iphone-stream-mouse.png" alt="iPhone in-stream input settings: Cursor or Touch, and Show cursor" height="230">
</p>
<p>
  <img src="ios/screenshots/ipad-signin.png" alt="Solinear on an iPad: the Devices screen before sign-in" height="300">
  &nbsp;
  <img src="ios/screenshots/ipad-devices.png" alt="iPad device list: each PC as a glass card with its wallpaper, connection and a Play button" height="300">
  &nbsp;
  <img src="ios/screenshots/ipad-stream-gamepad.png" alt="iPad streaming a PC with the on-screen controller overlay and a latency badge" height="300">
</p>
<p>
  <img src="ios/screenshots/ipad-about.png" alt="iPad About: build and version" height="260">
</p>

</details>

### What works today

| Area | Status | Notes |
|---|---|---|
| Streaming · multi-display · touch / gamepad / keyboard input | ✅ Exercised on-device | Direct LAN, single-digit-ms latency |
| Quality / resolution / frame-rate settings | ✅ Exercised on-device | |
| Web pages (a tailnet device's admin page) | ✅ Exercised on-device | NAS, router, etc. over the tailnet |
| File transfer, phone ↔ PC | ✅ Exercised on-device | Getting files needs this fork's host build |
| Controller screen · Do it for me (incl. approving its actions from the phone) · Peek · Activity · Screenshot · update notice | 🧪 Lightly tested | Builds and runs; less on-device use |
| Single display mode (Windows host) | 🧪 Unit-tested | Picking a screen works; not yet verified in a live stream |
| Two-way clipboard · app language switch · approving guests (or external push AI requests) from the phone · home-screen shortcuts · drag-speed & bitrate sliders | 🚧 Not in iOS yet | Available on desktop / Android |

<details>
<summary><b>Every iOS feature, one by one</b> (the subsections below cover the big ones in depth)</summary>

- **Sign in and device list.** A card for each of your online computers, with its wallpaper, how it is connected, and Play.
- **One-tap connect.** Pairing happens by itself; an Apple keyboard maps the way the Mac client does (Cmd+C copies on a Windows host).
- **Sign-in inside the app.** The Tailscale sign-in page opens in the app, so the app keeps running while you sign in.
- **Stream controls.** A ring mouse, touch mode (with an on-screen cursor — shown in Touch mode only — so you can see where the pointer is on the streamed desktop), gaming mode, pinch to zoom, Solinear's keyboard bar, an on-screen game pad and controller, and a toolbar and menu (switch screen, get files, Desktop, Lock, Task Manager, Ctrl+Alt+Del, Power, sound on/off, quality, resolution, frame rate and more).
- **Files, both ways.** Send files from the phone to a computer — from the Files app, or straight from the camera roll with the Photos picker, so screenshots and photos go across in a tap — and browse a computer's folders and get files from it (the ⇩ button on the stream toolbar, or the menu). They land in the Files app under On My iPhone → Solinear → Received. Getting files needs this fork's host build on that computer, see below.
- **More than one screen.** Pressing Play on a computer with several screens asks which one to show, and offers single display mode (the PC's other screens go dark while you stream; see below). Picking a screen works on a device; the host-side single-display switch on Windows is covered by tests but not yet tried with a real stream.
- **Web pages.** Opens the web page of a tailnet device that has no screen to stream — a NAS's admin page, a router — inside the app, tunneled over your tailnet. See [Web pages](#web-pages-a-devices-admin-page-inside-the-app) below.
- **A computer's menu.** Files, Use as controller, Do it for me, Peek, Activity, Terminal, Restart, Shut down, Sleep, Pair again.
- **Wake.** One of your computers that is asleep shows as Asleep, with a Wake button when a Solinear Waker is online at home.
- **Connect with a code.** Join a friend's PC with its 9-digit code and password, or paste their invite. It then shows under Shared with you.
- **Phone as a controller.** With no stream: a trackpad, a numpad, the macro pad and the controller. The controller sends keys and the mouse (tilt to aim), because the computer has no virtual game controller on this path.
- **Do it for me.** Hand a task in plain words to an AI agent on one of your computers (Agent mode switched on there) and approve what it does from the phone. See [Do it for me](#do-it-for-me-an-ai-agent-on-your-pc-driven-from-the-phone) below.
- **Peek and Activity.** One still picture of a computer's screen without starting a stream, and its activity log.
- **Screenshot.** A tile in the stream menu saves a picture of the computer's screen to Photos (the computer takes it, up to 1280 px wide; your own computers only).
- **A newer build.** The app says when a newer build is on the Releases page and opens it. It is signed and installed by hand, so it cannot install the build itself.
- **Terminal.** Runs one command at a time on one of your own computers (the host needs AI control with running commands switched on).
- **Settings.** Theme, the two privacy switches, Moonlight's own settings under Advanced.

</details>

> [!WARNING]
> **Known issue:** after signing in to Tailscale in the browser, the app sometimes does not see that the sign-in went through. Close the app and open it again.

### On the stream: the toolbar

A small glass toolbar floats at the bottom center of the stream. It hides while the keyboard or the game pad is open.

| Button | What it does |
|---|---|
| ⌨ Keyboard | Opens the device's keyboard (any language) with Solinear's bar on top: Custom, Shortcut, Ctrl, Shift, Alt, Win and more. A bar key swaps in Solinear's own keys, which can be held several at once. A Mac host gets Mac names and shortcuts. |
| ✚ Game pad | An on-screen game pad: sticks, buttons and touch areas you can move, resize, add and re-map, saved as named presets. The computer sees a DualShock controller. |
| ⇄ Switch screen | Picks which of the computer's screens you see (your own computers only). |
| ⇩ Get files | Browse the computer's folders and tap a file to copy it to the device. It lands in the Files app under On My iPhone (or iPad) → Solinear → Received. The computer needs this fork's build with **Settings → Files → Let my other devices get files from this computer** switched on (your own computers only). |
| ••• Menu | Everything else: Sound on/off, Desktop, Lock, Rotate, PC settings, Task Manager, Files (opens the computer's file manager), Send files, Get files, Screenshot, Ctrl+Alt+Del or Force quit, Power, the mouse and keyboard switches, and Quality, resolution and frame rate (each of these three restarts the stream). The top of the menu says whether the connection is direct or relayed, and the round trip in ms. |
| ✕ Quit (red) | Ends the stream and goes back to the device list. |

### On the stream: mouse and touch

- **Popup Ring Mouse.** A grey ring you move around the picture; the computer's pointer sits at its top-left corner. Drag the center to move it. Tap the left or right arc to click, hold or drag an arc to drag with that button. Hold the top dot and circle it to scroll, tap it for a middle click. The bottom striped dot opens the menu, the padlock pins the ring in place, and x shrinks it to a dot at the edge of the screen.
- **Touch mode** (or with the ring shrunk or off). Tap to click, hold still for about a second to right-click. A quick drag slides the picture; a drag that starts after a short hold drags with the left button. Two fingers scroll or pinch, a two-finger tap is a right click, a three-finger tap opens the keyboard.
- **Gaming mode.** Drags only move the mouse, a quick tap clicks.
- **Zoom.** Pinch to zoom from 1x to 4x; zoomed in, the picture follows the mouse.
- A hardware mouse, trackpad, Apple Pencil or keyboard works as in Moonlight. An Apple keyboard maps the way the Mac client does (Cmd+C copies on a Windows host).

The details, file by file, are in [`ios/README.md`](ios/README.md).

### Choosing resolution

Resolution is set **on the device you're streaming from** — the iPhone or iPad — not on the host PC. The host just streams whatever the client asks for (it only caps the frame rate to its own refresh rate), so there's nothing to change on the PC. The **Auto** you see in the Windows/Mac and Android apps is *that* app's own setting and only affects streams started from that computer.

On iOS, open **Settings → Advanced** (Moonlight's own settings) and the **Resolution** selector at the top offers:

> **360p · 720p · 1080p · 4K · Safe Area · Auto · Custom**

**Auto** and **Safe Area** are the match-my-screen choices: both are measured live from the display you're actually on (and re-measured if you move the app to another display, like an external monitor). **Auto** is your device's full native resolution — the same idea as the *Auto* option in the desktop and Android apps; **Safe Area** trims the rounded-corner / notch inset. Pick one of those to match your iPhone or iPad. (The in-stream ••• → Picture menu has the same **Auto** choice for a quick change mid-session.)

> [!NOTE]
> Resolution is a saved setting applied to the **next** stream, not a prompt that appears while you connect. **4K** is disabled on older devices, and the host (Apollo/Sunshine) still has to accept the requested mode — if **Auto** on a high-DPI iPad looks wrong, fall back to **1080p**. Changing resolution mid-stream from the toolbar restarts the stream.

### Web pages: a device's admin page inside the app

Besides streaming a PC, Solinear can open the **web page of a tailnet device that has no screen to stream** — a NAS's admin panel, a router, a Pi — inside the app, in its own tab, tunneled over your tailnet. Tap **Web pages** under the device cards, pick the device, and give its address and port; for a Synology NAS's DSM desktop that is `https://<nas>:5001`. The device needs only Tailscale, not Solinear, and the pages you add stay on that iPhone or iPad.

<p>
  <img src="ios/screenshots/ipad-webpage-devices.png" alt="Web pages: picking which tailnet device has the page; the NAS's Solinear Waker (solinear-waker-windycityjess) is in the list" height="300">
  &nbsp;
  <img src="ios/screenshots/ipad-webpage-add.png" alt="Add a web page: the device address and port (5001 for a Synology NAS)" height="300">
  &nbsp;
  <img src="ios/screenshots/ipad-webpage-menu.png" alt="The Web pages menu with a saved NAS admin page" height="300">
</p>

The picker lists every device on your tailnet, including the always-on **Solinear Waker** on the NAS (`solinear-waker-windycityjess` above). That same NAS both serves its DSM page here and runs the software [Solinear Waker](#solinear-waker-optional) that wakes your sleeping PCs.

The device list's **Connect with a code** (a friend's shared PC) looks like this:

<p>
  <img src="ios/screenshots/ipad-connect-code.png" alt="Connect with a code: type the 9-digit code and password, or paste an invite" height="300">
</p>

### Do it for me: an AI agent on your PC, driven from the phone

**Do it for me** (a computer's ⋮ menu, shown when that computer has **AI control / Agent mode** switched on) hands a task to an AI agent running *on that computer* — not on the phone. The phone is the remote control and the approval screen.

- **Type the task in plain words** — "clean up my Downloads folder", "find and summarize the error in app.log" — and it goes to the AI agent (such as Claude Code) on that PC.
- **A chat shows what it's doing** in real time: the steps, its output, and any questions.
- **Approve or deny** each sensitive action it asks for (**Allow / Deny**), so when the host is set to ask, it can't run commands without your OK.
- **Watch** opens the live stream so you can see the screen while it works.
- Under the hood it uses the host's `/agent/start`, `/agent/events` (long-poll), `reply`, `permission` and `cancel` calls over the tailnet.

Approving those permission prompts from the phone is built but has had less on-device testing so far.

### Build it

Every push builds the iOS client on GitHub Actions ([`ios.yml`](.github/workflows/ios.yml)) and uploads a `Solinear-ios` artifact with a simulator build and an unsigned `.ipa`. On your own Mac, with Xcode 27, Go, Python 3 and the `xcodeproj` gem:

```sh
sh ios/build.sh     # -> _ios-build/Solinear-unsigned.ipa and Solinear-simulator.zip
```

### Install it on an iPhone or iPad

**Requires iOS/iPadOS 17.0 or later** (tested on 27.4). The build is unsigned, and iOS only runs signed apps:

- **Free Apple ID (no paid developer account):** sign and install the `.ipa` from a Windows PC or a Mac with **Sideloadly, AltStore or SideStore**. It works for 7 days, then re-sign (AltStore/SideStore can refresh it automatically over Wi-Fi). The device needs Developer Mode on (Settings → Privacy & Security). This works because Solinear's network helper runs Tailscale (`tsnet`) *in-process* — no VPN slot and no Network Extension entitlement — so nothing here needs a paid Apple entitlement to sideload.
- **Apple Developer Program (paid, yearly):** sign with your own certificate and profile; the app then lasts a year, or goes out through TestFlight.

The unsigned `.ipa` of the latest preview is on the [Releases page](../../releases).

## Two-way files in the Windows and Mac app

Upstream's app sends files to your other devices. This fork adds the other direction and a dialog for each ([`app/`](app/)); it is not in upstream's releases, so build the app from this fork to get it. The host calls are covered by tests and the dialogs have been checked in the app's browser mock; a transfer between two desktop computers has not been tried yet (the iOS client's file transfer to and from a PC has — see above).

- **Get files from another of your computers.** A device card has **Get files**: browse that computer's folders and drives, tick files and folders, and they come into this computer's Received files folder (a folder with everything in it, never over an existing file).
- **Send files dialog.** **Send files** on a device card opens a list: add files and folders as often as you like, remove any, see the total, then send. Dropping files on a card still works.
- **The host side.** Two new owner-only calls, `/file/list` and `/file/get`, serve the phone and the desktop app. They are off by default: turn on **Settings → Files → Let my other devices get files from this computer** on the computer that has the files. Guests never get them. Each file taken is written to the activity log. See [`app/CONTRACT.md`](app/CONTRACT.md).

## Single display mode and picking a screen

For a Windows computer with more than one screen. The host's tests pass and the desktop controls were checked in the app's browser mock; it has not been tried with a real stream yet.

- **Single display mode.** While someone is connected, the computer's other screens go dark and only the one being streamed stays on. They come back when the stream ends. Solinear's streaming server does the switching (`dd_configuration_option = ensure_only_display`). Off by default.
- **Three places to switch it.** On the computer itself: **This PC → Screens → Single display mode**. From another of your computers: the **Single display** button next to the screen picker on its card. From the iOS app: the question it asks when you press Play.
- **The iOS question.** Pressing Play on one of your own computers that has several screens asks which screen to show, with the check mark on the computer's main display by default, and offers single display mode. "Connect, and don't ask again for this PC" stops the question; the stream toolbar's switch screen button has the same choices.
- **The host side.** A new owner-only call, `POST /display {"single": true|false}`; guests never get it. See [`app/CONTRACT.md`](app/CONTRACT.md).

## How it works

```mermaid
flowchart LR
    subgraph You["Device you stream TO"]
        A["Solinear app<br/>+ Moonlight (patched)"]
    end
    subgraph Host["PC or Mac you stream FROM"]
        B["Solinear app<br/>+ Apollo / Sunshine"]
    end
    A <-- "your private Tailscale network<br/>(direct when possible)" --> B
    W["Solinear Waker<br/>(optional · ESP32 or NAS)"] -. "Wake-on-LAN" .-> B
    A -. "wake request" .-> W
```

1. **Network.** A small helper embeds a Tailscale node (`tsnet`), so your devices reach each other on your private tailnet without port forwarding.
2. **Host.** On the computer you stream from, Solinear sets up and runs the streaming server: a patched [Apollo](https://github.com/ClassicOldSong/Apollo) on Windows, [Sunshine](https://github.com/LizardByte/Sunshine) on Mac. On Windows it runs as a SYSTEM service, so the sign-in screen and admin prompts stream too.
3. **Client.** On the device you stream to, a patched Moonlight plays the stream ([moonlight-qt](https://github.com/moonlight-stream/moonlight-qt) on Windows and Mac, moonlight-android, moonlight-ios), with Solinear's controls on top.
4. **Pairing.** A small Solinear agent on each host does the pairing handshake over the tailnet, and only for devices on the same account.

## Install the host and the other clients

To use the iOS client you need Solinear on the computer you stream **from**.

### Which host build do I need?

| Host build | Where to get it | What it supports |
|---|---|---|
| **Upstream host** | [v7ren/solinear releases](https://github.com/v7ren/solinear/releases/latest) | Streaming, multi-display, AI control, and sending files **phone → PC** |
| **This fork's host** | build from [`app/`](app/) | Everything above, plus **PC → phone** file pull (*Get files*) and **single display mode** |

> [!CAUTION]
> Solinear is early software. Builds aren't code-signed yet, so Windows SmartScreen and macOS Gatekeeper will warn the first time.

### Windows

1. Download `Solinear-windows.msi` from [upstream's latest release](https://github.com/v7ren/solinear/releases/latest) and run it. If SmartScreen warns, click **More info → Run anyway**. Later builds update themselves (signed; never while a stream is running), or press **Settings → Check for updates**. To get new features early, turn on **Beta updates** in Settings.
2. Open Solinear and click **Sign in with Tailscale**.
3. On the PC you want to stream **from**, open **This PC** and turn on **Let my other devices stream this PC**.
4. On the device you want to stream **to**, click **Play** next to that PC.

### Mac

1. Download `Solinear-mac.zip` from [upstream's latest release](https://github.com/v7ren/solinear/releases/latest), unzip it and drag Solinear into Applications. It updates itself.
2. To stream **from** this Mac, also install Sunshine: `brew install lizardbyte/homebrew/sunshine`.
3. Open Solinear, sign in, and allow **Screen Recording** and **Accessibility** when macOS asks. Solinear re-asks by itself after an update if macOS forgot them.

### Android

Download `Solinear.apk` from [upstream's latest release](https://github.com/v7ren/solinear/releases/latest) and install it. It updates itself. Android is a client: it streams your PCs and Macs, it can't be streamed.

### iOS

Download `Solinear-unsigned.ipa` from the [Releases page](../../releases), then sign and install it; see [Install it on an iPhone or iPad](#install-it-on-an-iphone-or-ipad) above.

### Solinear Waker (optional)

A Solinear Waker joins your tailnet and sends Wake-on-LAN to sleeping PCs on its home network, so **Wake** works from anywhere. Two kinds:

- **Hardware:** an always-on [ESP32-S3](waker/) (built and tested on a LilyGO T-Dongle-S3). Its screen shows each step — who asked, which PC, packets sent. See [`waker/`](waker/) to build and flash it.
- **Software, on a NAS:** if you already run an always-on Synology NAS with Tailscale ([how to install Tailscale on Synology](https://tailscale.com/docs/integrations/synology)), [`waker/synology/`](waker/synology/) installs the same waker there as a small `systemd` service — no extra hardware. It then joins your tailnet as `solinear-waker-…`, ready for **Wake**. See its [README](waker/synology/README.md).

The PC to wake needs a wired network connection, Wake-on-LAN switched on in its BIOS and network-card settings, and Fast Startup turned off if you want to wake it from shutdown.

## Connect an AI

An AI app on one of your computers can look at and use your **other** computers. Both need Solinear, signed in to the same account.

1. On the computer the AI will use: **This PC → AI control → Let AI agents use this computer**. Running commands is a separate switch, and **Ask my phone first** makes it wait for your OK.
2. On the computer where the AI runs: **This PC → Connect an AI**. Press **Add** for Claude Code, or **Copy setup** and paste it into another app's MCP settings.
3. Start a new AI session and ask, for example, "take a screenshot of my office PC". Keep Solinear open.

By hand, for Claude Code on Windows (on a Mac the path is `/Applications/Solinear.app/Contents/MacOS/solinear`):

```powershell
claude mcp add --scope user solinear -- "C:\Program Files\Solinear\solinear.exe" mcp
```

## Build from source

| Part | Where | Notes |
|---|---|---|
| iOS client | [`ios/`](ios/) | moonlight-ios plus a patch and Solinear's screens; `sh ios/build.sh` on a Mac with Xcode 27. |
| Desktop app (Windows, Mac) | [`app/`](app/) | Tauri 2 (Rust) and plain HTML/JS. On Windows: `app\stage-windows.ps1`, then `npx @tauri-apps/cli@2 build` in `app/src-tauri`. |
| Network helper | [`app/helper/`](app/helper/) | Go, embeds Tailscale's `tsnet`. Also built as the Android and iOS library with `gomobile`. |
| Streaming server (Windows) | [`apollo-patches/`](apollo-patches/) | Patches on Apollo 0.4.6, with build steps. |
| Player | [`moonlight-patches/`](moonlight-patches/) | Patches on moonlight-qt. |
| Android | [`android-patches/`](android-patches/) | Patches on moonlight-android, plus `release.ps1`. |
| Waker | [`waker/`](waker/) · [`waker/synology/`](waker/synology/) | ESP32 firmware (ESP-IDF 5.3, via [MicroLink](https://github.com/CamM2325/microlink)); or the NAS edition — a Python `systemd` service for an always-on Synology NAS. |

The design notes are in [app/CONTRACT.md](app/CONTRACT.md).

## Contributing

Solinear is early software and moving fast — expect rough edges. Bug reports and pull requests are welcome. See the [status table](#what-works-today) for what's working on iOS today.

## License

Solinear is free software under the **GNU General Public License v3.0**; see [LICENSE](LICENSE). The iOS client is under the same license.

It builds on, and ships modified versions of, these projects:

| Project | License |
|---|---|
| [Solinear](https://github.com/v7ren/solinear) (v7ren), the project this fork follows | GPL-3.0 |
| [Moonlight](https://github.com/moonlight-stream) (moonlight-qt, moonlight-android, moonlight-ios) | GPL-3.0 |
| [Apollo](https://github.com/ClassicOldSong/Apollo) / [Sunshine](https://github.com/LizardByte/Sunshine) | GPL-3.0 |
| [Tailscale](https://github.com/tailscale/tailscale) (`tsnet`) | BSD-3-Clause |
| [SwiftTerm](https://github.com/GalaxNet-Ltd/SwiftTerm) (the iOS Terminal screen) | MIT |
| [MicroLink](https://github.com/CamM2325/microlink) (Waker firmware) | MIT |
| [Potato Workspace](https://github.com/Potato-dev-inc) (Potato-dev-inc), ACP client code in `app/src-tauri/src/acp/` | MIT |

Source code changes are in [`moonlight-patches/`](moonlight-patches/), [`apollo-patches/`](apollo-patches/), [`android-patches/`](android-patches/) and [`ios/`](ios/).

This project is not affiliated with Moonlight, Sunshine, Apollo, Tailscale, SwiftTerm or Apple. All trademarks belong to their owners.

This project was developed with the assistance of AI.
