# To-do

The work list for the iOS client. It changes as the work goes on. The iOS code is on the
[`ios` branch](../../tree/ios/ios); what the app does today is in
[`ios/README.md`](../../blob/ios/ios/README.md).

An item is done when it builds **and** has been seen working on a simulator or a device. Until the first run
(item 1), nothing below counts as tested.

## 1. First run

1. **Run it.** Start the app on a simulator, then on an iPhone and an iPad. Sign in, list the computers, pair,
   stream, use the stream controls, the Terminal and Settings. Fix what breaks.
2. **A signed build.** Sign the `.ipa` (a free Apple ID through Sideloadly or AltStore first; the Apple Developer
   Program later) and install it on a device. Write down the steps that worked.
3. **First release.** Post the tested `.ipa` as a release of this repository and point the README at it.

## 2. Enhancement queue

Worked through in this order.

| # | Item | Status |
|---|---|---|
| 4 | On-screen game pad and controller in the stream (the editable pad the Android client has) | queued |
| 5 | Two-way file transfer: send files to the computer, receive files from it | queued |
| 6 | Mute the stream's sound | queued |
| 7 | Stream menu: switch the stream's resolution | queued |
| 8 | Stream menu: switch the stream's frame rate | queued |
| 9 | Stream menu: switch the stream's quality | queued |

## 3. The rest of what the Android client does

The goal is everything upstream's Android client does. Not in the queue yet, in no fixed order:

| # | Item | Upstream has it in |
|---|---|---|
| 10 | **Drag speed slider** for gaming mode and the mouse stick: snaps to the 4 presets (0.75 / 1.5 / 2.5 / 4) and goes past them, up to 10 | Android Settings |
| 11 | **Bitrate slider** (Mbps) in Solinear's own Settings, not only under Advanced | Android Settings |
| 12 | **Clipboard both ways**: text copied on the host lands on the phone, and the other way around | Android, desktop |
| 13 | **Wake** a sleeping PC through a Solinear Waker, and list it as Asleep | Android, desktop |
| 14 | **Guests**: Connect with a code, Invite a friend, the Shared with you section | Android, desktop |
| 15 | **Phone as a desk controller**: trackpad, numpad, macro pad, and the Deck-style controller with gyro | Android |
| 16 | **Approve from the phone**: Allow / Deny for an AI's commands and for a guest connecting | Android |
| 17 | **Agent mode** ("Do it for me"): give a task to an AI agent on the host and watch it work | Android |
| 18 | **Peek** and the **activity log** | Android |
| 19 | **Screenshots** from the stream menu | Android |
| 20 | **Connection line in plain words** ("Direct, 14 ms"), the connect pre-check with specific errors, copy diagnostics | Android |
| 21 | **App language**: System, English, Traditional Chinese | Android |
| 22 | **Home screen shortcuts** for a PC (connect, wake, lock, sleep) | Android |
| 23 | **Updater**: an update strip and beta updates. On iOS this depends on how the app is installed (TestFlight updates itself; a sideloaded build can only say a newer one exists) | Android, desktop |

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
