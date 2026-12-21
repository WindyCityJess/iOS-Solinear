# To-do

The work list for the iOS client. It changes as the work goes on. The iOS code is on the
[`ios` branch](../../tree/ios/ios); what the app does today is in
[`ios/README.md`](../../blob/ios/ios/README.md).

An item is done when it builds **and** has been seen working on a simulator or a device.

Seen working on an iPhone and an iPad Pro (2026-12-20): signing in, the device list, pairing, the stream, keyboard
typing. Everything else below that says "written" builds and has not been tried on a device yet.

## 1. First run

1. **Run it.** Done in part: it runs on an iPhone and an iPad Pro (iPadOS 27.4) and signs in, lists the
   computers, pairs and streams, and keyboard typing works. Still to try on a device: the mouse and touch modes,
   the stream menu, getting and sending files, the game pad, the Terminal, Settings, and everything written on
   2026-12-21 (section 3). Known issue: after signing in, the app sometimes has to be restarted to see it.
2. **A signed build.** Done with a free Apple ID through Sideloadly on Windows (lasts 7 days; the device needs
   Developer Mode on). The Apple Developer Program is for later.
3. **First release.** Done: the preview `.ipa` is on the [Releases page](../../releases). The next release's title
   must say `build N` (the CI run number) for the app's update notice to find it.

## 2. Enhancement queue

Worked through in this order.

| # | Item | Status |
|---|---|---|
| 4 | On-screen game pad and controller in the stream (the editable pad the Android client has) | written |
| 5 | Two-way file transfer: send files to the computer, receive files from it | written; getting files uses new host calls in this fork's desktop app, which also got Get files and Send files dialogs |
| 6 | Mute the stream's sound | written |
| 7 | Stream menu: switch the stream's resolution | written |
| 8 | Stream menu: switch the stream's frame rate | written |
| 9 | Stream menu: switch the stream's quality | written |

## 3. The rest of what the Android client does

The goal is everything upstream's Android client does. In no fixed order; "written 2026-12-21" builds and has not
been tried on a device:

| # | Item | Upstream has it in, and where iOS is |
|---|---|---|
| 10 | **Drag speed slider** for gaming mode and the mouse stick: snaps to the 4 presets (0.75 / 1.5 / 2.5 / 4) and goes past them, up to 10 | Android Settings |
| 11 | **Bitrate slider** (Mbps) in Solinear's own Settings, not only under Advanced | Android Settings |
| 12 | **Clipboard both ways**: text copied on the host lands on the phone, and the other way around | Android, desktop |
| 13 | **Wake** a sleeping PC through a Solinear Waker, and list it as Asleep | Android, desktop. **iOS: written 2026-12-21** |
| 14 | **Guests**: Connect with a code, Invite a friend, the Shared with you section | Android, desktop. **iOS: written 2026-12-21** (Connect with a code and pasted invites; Invite a friend is the host's side) |
| 15 | **Phone as a desk controller**: trackpad, numpad, macro pad, and the Deck-style controller with gyro | Android. **iOS: written 2026-12-21** (the controller sends keys and the mouse) |
| 16 | **Approve from the phone**: Allow / Deny for an AI's commands and for a guest connecting | Android |
| 17 | **Agent mode** ("Do it for me"): give a task to an AI agent on the host and watch it work | Android. **iOS: written 2026-12-21** |
| 18 | **Peek** and the **activity log** | Android. **iOS: written 2026-12-21** |
| 19 | **Screenshots** from the stream menu | Android. **iOS: written 2026-12-21** (the computer takes the picture, up to 1280 px wide; saved to Photos) |
| 20 | **Connection line in plain words** ("Direct, 14 ms"), the connect pre-check with specific errors, copy diagnostics | Android |
| 21 | **App language**: System, English, Traditional Chinese | Android |
| 22 | **Home screen shortcuts** for a PC (connect, wake, lock, sleep) | Android |
| 23 | **Updater**: an update strip and beta updates. On iOS this depends on how the app is installed (TestFlight updates itself; a sideloaded build can only say a newer one exists) | Android, desktop. **iOS: written 2026-12-21** (says a newer build is out and opens its page; no beta switch) |

"Upstream has it in" was read from the patch subjects in [`android-patches/`](android-patches/) and from
[app/CONTRACT.md](app/CONTRACT.md) on 2026-12-19. It was not re-tested here.

## 4. iOS only

24. **Hardware keyboard, mouse, trackpad and Pencil** already go to Moonlight; check them against Solinear's
    controls on an iPad (Magic Keyboard, pointer capture in gaming mode).
25. **A live Terminal.** Today each command runs to its end and then shows its output, so programs that wait for
    typing don't work. A real session needs a streaming endpoint on the host, which is an upstream change.

## Upstream's own list

This file used to carry upstream's to-do list for Windows, Mac and Android. Most of it has shipped upstream since
(Settings and Advanced pages, privacy mode, guests, the updater, restart and shut down from the phone, phone as a
controller, phone approvals, autocorrect, agent mode, the "someone connected" notification, fleet tasks and the
fuller computer-use tools). Those items now appear above only as iOS work.

Ideas from that list with no sign of having shipped yet, kept here so they aren't lost. They belong upstream, not
to the iOS client:

- **Auto-reconnect**: after a disconnect caused by an error, retry up to 3 times; never after quitting on purpose.
- **Switch the host's input language** from the game bar and the keyboard's extra buttons (Windows: Win+Space;
  Mac: Ctrl+Space or the host's own shortcut).
- **Windows key icon**: the real 4-pane logo on the keyboard bar.
- **Waker senses the room**: tell whether the PC is on, asleep or unplugged (LAN ping, ARP, USB power).
- **Phone as the PC's webcam and mic**, which needs a virtual camera and mic driver on Windows and Mac.
- **"Why is it laggy?"**: a tap that names the cause (relay, Wi-Fi, encoder, decoder).
