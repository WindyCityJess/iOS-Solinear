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

Also waiting, not in the queue yet: a first run on a simulator or a device (nothing has been run so far),
screenshots, the controller screen (phone as a desk controller), Peek, the activity log, agent mode, guests and
pairing codes, wake, the updater.
