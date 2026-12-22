# iOS app: enhancement queue

Worked through in this order. An item is done when it builds and its row here says what was verified.

| # | Item | Status |
|---|---|---|
| 1 | On-screen game pad and controller in the stream | done: builds (`SolGamePad.swift`); not yet tried on a device |
| 2 | Two-way file transfer (send files to the computer, receive files from it) | written (`SolFiles.swift`); builds. Sending uses the host's file call. Getting uses the host's new `/file/list` and `/file/get` (a switch in that computer's Settings → Files, off by default; host tests pass, the call has not been used from a phone yet); a host without them is read through the run-a-command call, which is slow |
| 3 | Mute the stream's sound | written (Sound tile in the stream menu); builds |
| 4 | Stream menu: switch stream resolution | written (Phone / 1080p / 1440p / 4K; restarts the stream); builds |
| 5 | Stream menu: switch stream frame rate | written (30 / 60 / 120 fps; restarts the stream); builds |
| 6 | Stream menu: switch stream quality | written (Smooth / Auto / Sharp = 0.6x / 1x / 1.6x of the default bitrate; restarts the stream); builds |

First run on an iPhone, 2026-12-20: the app starts and signs in to Tailscale (only after closing and reopening
it: signing in through the browser app stopped the node; Sign in is now a page inside the app, not yet tried on the
device). Same day: the PC shows up as a card, pairing goes through (the first time only after restarting the app,
cause not known yet), the stream plays and keyboard typing reaches the PC. Also connects and works on an iPad Pro (5th generation,
iPadOS 27.4), with the build that has Get files on the toolbar. Not tried on a device yet: getting files, the mouse
and touch modes, the stream menu.

Written on 2026-12-21, all build, none tried on a device yet:

| # | Item | Status |
|---|---|---|
| 7 | Screenshot in the stream menu | written: the computer takes the picture (`GET /peek`, at most 1280 px wide) and it is saved to Photos; your own computers only |
| 8 | Phone as a desk controller | written (`SolController.swift`): trackpad, numpad, macro pad, controller as keys and mouse with gyro aim |
| 9 | Peek | written (`SolExtras.swift`) |
| 10 | Activity log | written (`SolExtras.swift`) |
| 11 | Agent mode ("Do it for me") | written (`SolAgent.swift`) |
| 12 | Guests and pairing codes | written (`SolPairCode.swift`): Connect with a code and pasted invites; Shared with you was there already |
| 13 | Wake | written (`SolWake`): Asleep cards and Wake through a Solinear Waker |
| 14 | Updater | written (`SolUpdate`): says a newer build is out and opens its release page; it cannot install it |
| 15 | More than one screen on the host | written 2026-12-22: on Play, pick the screen and offer single display mode (host `POST /display`, Windows hosts, new in this fork); not tried on a device |

Still waiting: approving an AI's commands or a guest from the phone, the clipboard both ways, the app language
switch, home screen shortcuts, the drag speed and bitrate sliders in Solinear's own Settings, copy diagnostics.
