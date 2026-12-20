# Solinear for iOS (first milestone, not yet compiled)

Solinear's iPhone and iPad client: upstream [moonlight-ios](https://github.com/moonlight-stream/moonlight-ios)
(GPL-3.0) at commit `58c88dc`, a small patch (`moonlight-ios.patch`), Solinear's own screens (`Solinear/`), the
network helper built into the app as a Go library (`app/helper/mobile`, via gomobile, the same package the Android
app uses), and [SwiftTerm](https://github.com/GalaxNet-Ltd/SwiftTerm) (MIT) for the Terminal screen. Like Android,
iOS is a client: it streams your PCs and Macs, it can't be streamed.

**Status: written on Windows, never built.** Nothing here has been through a compiler or run on a device yet. The
first macOS build (GitHub Actions, `.github/workflows/ios.yml`) will show what needs fixing.

## What it does

1. Starts the node in the app (`SolNode`: `MobileStart(stateDir, hostname)` → `"<port> <token>"`, the control API in
   `app/CONTRACT.md` "Network helper"). No Tailscale app and no VPN slot.
2. Not signed in: **Sign in with Tailscale** opens the login link from `POST /login` in the browser.
3. Signed in: lists the account's online computers whose agent answers `GET /info`.
4. Tap one (`DevicesViewController.connect`): `POST /connect`, `POST /session`, pair if needed (Moonlight's
   `PairManager` makes the PIN, the app posts it to the agent's `/pair`; `/cancel` on failure),
   `POST /keys {"client_os": "mac"}` (an Apple keyboard: Cmd+C copies on a Windows host, the Mac client's mapping in
   `app/src-tauri/src/keys.rs`), then Moonlight's stream screen on the host's "Desktop" app through `[::1]:57989`.
   The paired server certificate is kept per host IP.
5. A computer's ••• menu: Play, Terminal, Lock, Sleep, Pair again. The list's ••• menu: Refresh, Moonlight PCs
   (advanced), Sign out.
6. **Terminal** (`TerminalViewController`, SwiftTerm): a command line on one of your own computers. Each line goes
   to the host's `POST /ai/run`, so the host needs This PC → AI control with running commands on. A command runs to
   its end (25 s at most) and then shows its output; there is no live session, so programs that wait for typing
   (editors, `ssh`, a REPL) don't work. The folder is remembered between commands.

Not there yet (Android has them): Solinear's stream controls (ring mouse, keyboard bar, game pad, menu), screen
switching, wake, guests and pairing codes, clipboard and files, wallpapers, the updater, portrait. The stream screen
is stock Moonlight.

## Files

| File | What |
|---|---|
| `moonlight-ios.patch` | The scene shows Solinear's list first; the bridging header; the app's name |
| `Solinear/SolNode.*` | Starts the Go node |
| `Solinear/SolStream.*` | Moonlight's side of a connection: server check, pairing, stream settings, stream screen |
| `Solinear/SolNet.swift` | The helper's control API and the host agent through it |
| `Solinear/DevicesViewController.swift` | Sign in, the list, Play |
| `Solinear/TerminalViewController.swift` | The Terminal screen |
| `project.rb` | Adds all of it, the Go framework and the SwiftTerm package to Moonlight's Xcode project |
| `build.sh` | The whole build on a Mac |

## Build

Needs a Mac (or a macOS runner): Xcode, Go (the version in `app/helper/go.mod`), Python 3, the `xcodeproj` gem.

```sh
sh ios/build.sh            # -> _ios-build/Solinear-unsigned.ipa and Solinear-simulator.zip
```

Don't `go mod tidy` in `app/helper` (see `android-patches/README.md`).

## Install on an iPhone or iPad

The build is unsigned; iOS only runs signed apps. Without a Mac:

- **Free Apple ID:** sign and install the `.ipa` from a Windows PC with Sideloadly or AltStore. It works for 7 days,
  then has to be signed again. The phone needs Developer Mode on (Settings → Privacy & Security).
- **Apple Developer Program (paid, yearly):** sign in CI with your certificate and profile; the app then lasts a year,
  or goes out through TestFlight.

This iOS port was developed with the assistance of AI.
