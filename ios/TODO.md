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

Also waiting, not in the queue yet: saving a picture of the stream (Screenshot in the stream menu), the controller screen (phone as a desk controller), Peek, the activity log, agent mode, guests and
pairing codes, wake, the updater.
