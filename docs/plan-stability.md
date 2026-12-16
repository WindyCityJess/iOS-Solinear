# Stability plan, December 2026

Aim: a tap on Play connects, a drop mends itself, and the picture does not stall. Sources: ten desktop stream logs
(30 Nov to 5 Dec), a day of network helper log, a read of every connect path on desktop and Android, and the loss
harness from `perf-2026-12.md`. Nothing here has been tried on a real phone-to-PC stream yet.

## What goes wrong

| # | Cause | Evidence | Fix |
|---|---|---|---|
| 1 | The network helper gets too little CPU when the PC is busy (a game, a build) | Harness, all cores loaded, 60 Mbps: 5 to 54% packets lost and p99 delay 110 to 540 ms. At above-normal priority: 0 to 0.13% and 5 to 10 ms | Helper runs at above-normal priority on Windows |
| 2 | Bitrate ignores a slow path that is not relayed | The three sessions with 42 to 107 ms round trips ran at about 60 Mbps, and each ended in a timeout. One lost about a third of its frames for 2.5 minutes | Over 30 ms: automatic bitrate at most 20 Mbps. Halved for each automatic reconnect in a row (desktop only so far) |
| 3 | Android: every call was cut at 10 s, whatever timeout the code asked for | OkHttp's default read timeout was never changed | Read and write timeouts follow the caller's |
| 4 | Android: the network node learns of a Wi-Fi/mobile switch up to 10 minutes late | Tailscale polls every 10 min on Android and expects the app to tell it | The app posts `/netchange`; the node re-binds at once |
| 5 | Reconnect waits a fixed few seconds, then gives up | Desktop 2, 5, 10 s; Android 1.5, 3, 4.5 s. Neither re-opened the forwarding | Re-open it, wait for the host to answer, then start |
| 6 | One failed first request is final | Single attempts at `/info`, `/connect`, `is_paired` | Up to three tries, only where the failure is a missing answer |
| 7 | The helper is not restarted if it dies, and a restart forgets the client's forwarding | `net.rs` never looks at the child again | Supervise, restart, replay |
| 8 | Dead kept-alive connections after sleep each use up a whole timeout | One pool shared by all peers, up to 8 connections each | One client per peer, emptied when a call fails |
| 9 | The host restarts its streaming server after someone else's failed pairing, or when one network call fails | `cancel()`, `start_hosting()` | Not while streaming; keep a server that works |
| 10 | A PC that answers after 3 s is shown as offline or asleep | 3 s info probe on both apps | A longer second try; Android waits about 12 s before calling it asleep |
| 11 | Offline PCs are dialled all day | About 17,000 failed handshakes in 26 h | Back off while offline |
| 12 | Settings locks held during slow web calls stall `/info` | `commands.rs` | Copy first, then call |
| 13 | Android: choosing a file to send ended the stream and lost the choice | `Game.onStop` finished the activity that waits for the picker | The stream stops while the picker is open, the files are sent, and it reconnects |

## Tried and dropped

- **A 4 MiB UDP buffer inside the tunnel** (proposal 3 in `perf-2026-12.md`). On a quiet PC the default already lost
  nothing in the harness. With the larger one, some runs queued for 300 to 480 ms instead of dropping. No gain shown, so not shipped.

## Not done

- **Android bitrate by path.** The phone app still uses the quality you picked, whatever the round trip.
- **Moonlight's decode queue.** When it overflows it asks for a new keyframe each time, and those make the next
  overflow likelier. Needs a player patch and a real stream to tune.
- **Desktop toolbar over the stream.** It may cost a frame of delay by forcing composition. Measure with PresentMon first.
- **A Mac host gives about 90 fps when asked for 120.** 60 may look smoother. Needs a look on the real Mac.
- **Priority on a Mac.** Only root may raise it.

## Worth knowing

- On a direct path over 30 ms, "Sharper" now behaves like "Auto". Many people streaming from away will notice. A bitrate
  typed in by hand is not touched.
- The cause of three of the four fatal drops is inferred from the round trip, not proven: the logs do not name the path.

## Check on real devices

1. Phone streaming on Wi-Fi, switch to mobile: the picture should return by itself within about 20 s.
2. Stream from a PC while a game or a build uses every core.
3. Put the host to sleep during a stream and wake it: the desktop app should reconnect.
4. Play as a guest and let the owner wait 20 s before allowing.
5. Ring mouse: hold a drag at the phone's edge. It should move at one steady speed.
6. Send a file from the stream menu: the stream comes back and the file arrives.

How #1 was measured: both tunnel ends, the sender and the receiver ran in one process, so all four got the higher
priority, not only the helper. The gain on a real PC may be smaller.
