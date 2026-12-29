# Sideloadly auto-sideload for Solinear (iOS)

Hands-off installation of fresh Solinear iOS builds onto your own iPhone and iPad, plus automatic renewal of the
free Apple-team signing before its 7-day limit runs out. Two cooperating halves:

1. **Windows / PC (primary installer)** — a scheduled task drives [Sideloadly](https://sideloadly.io/)'s CLI to
   sign and install each new build over USB or Wi-Fi.
2. **macOS build VM (fallback installer + signer)** — a LaunchAgent on the Mac that produces the builds
   auto-installs anything the PC did not get to, and re-provisions the signing profile every ~6 days.

Both halves sign for the **same bundle id and Apple team**, so either can install over the other. The PC gets
first turn; the VM installs a build only if a device still lacks it 30 minutes after the build finished.

This project was developed with the assistance of AI.

---

## How it works

### Windows side (`windows/`)

Every 10 minutes the scheduled task **`Sideloadly Solinear Sync`** runs `Sync-SideloadlyIpa.ps1`, which:

1. Asks the build VM over SSH (read-only) whether its last rebuild finished (`REBUILD OK`) and which unsigned
   `.ipa` is newest. A new file is downloaded, checksum-verified, and swapped into Sideloadly's local store
   (`sideloadly_store.py` edits Sideloadly's `installations.db` and copies the `.ipa` into its cache).
2. For each saved device the PC can reach right now (USB or Wi-Fi sync), asks Sideloadly to sign + install when
   the device is missing the stored build, or its last install is older than the refresh window (96 h). It does
   this through Sideloadly's undocumented silent mode: queue the row in the DB, then run
   `sideloadly.exe --silent --enqueue <token>` (no window).
3. Repairs Wi-Fi reachability: Apple Mobile Device Service drops Wi-Fi devices from its list after they sleep,
   and only recognizes a device over Wi-Fi when the `WiFiMACAddress` in its pairing record matches the private
   Wi-Fi address the device advertises. The script fixes a changed address in the pairing record and restarts
   the service (without a UAC prompt, using a one-time permission grant) when a due device is awake but unlisted.
4. Shows Windows notifications when a device is within 48 h of its signing expiring, or after two failed installs.

> Sideloadly's own background daemon does **not** reliably install on recent iOS on its own; the `--silent
> --enqueue` path is what actually drives it. That behavior is undocumented and was found by trial, so a
> Sideloadly update could change it.

| File | Role |
|------|------|
| `Sync-SideloadlyIpa.ps1` | Main sync + install loop (run by the scheduled task). |
| `sideloadly_store.py` | Reads/edits Sideloadly's `installations.db`; swaps the cached `.ipa`; queues rows. |
| `Register-SideloadlySyncTask.ps1` | Registers (or replaces) the `Sideloadly Solinear Sync` scheduled task. |
| `Sideloadly-Solinear-Sync.task.xml` | Reference export of the task (placeholders; prefer the register script). |
| `Get-AppleDevices.py` | Lists devices Apple Mobile Device Service currently sees (USB/Network). |
| `Get-AppleWifiDevices.py` | Lists devices advertising Wi-Fi sync over Bonjour and asks each its UDID. |
| `Get-AppleWifiMissing.py` | Devices awake on Wi-Fi but missing from the service's list. |
| `Get-ApplePairMac.py` | Prints the Wi-Fi address stored in each pairing record. |
| `Set-ApplePairMac.py` | Sets the Wi-Fi address in one pairing record (backs up the original). |
| `Repair-ApplePairMac.py` | Auto-updates pairing records to the devices' current advertised Wi-Fi addresses. |
| `Restart-AppleMobileDevice.ps1` | Restarts Apple Mobile Device Service (one UAC prompt). |
| `Grant-AppleServiceRestart.ps1` | One-time: lets this account restart that one service without a prompt. |
| `Show-Toast.ps1` | Shows a Windows notification (used for expiry / failure warnings). |
| `Wait-AppleDevice.ps1` | Waits for a device UDID to appear (helper). |
| `Wait-TahoeVm.ps1` | Waits for the build VM to answer over SSH and reports the agent state. |
| `Watch-AppleWifiReach.py` | Logs, over time, whether devices answer on their Wi-Fi sync port (diagnostic). |
| `Update-VmAutoSideload.ps1` | Pushes updated VM scripts to the build VM and restarts its agent. |

### macOS build-VM side (`macos-vm/`)

A LaunchAgent **`com.solinear.autosideload`** runs `auto-sideload.sh` in the GUI login session (so `codesign`
and `devicectl` have the login keychain and the Apple ID session). Every 45 s it:

1. Re-provisions the free-team signing profile every ~6 days (`signprobe-core.sh`, which builds a tiny app with
   automatic signing via `signprobe.rb` so Xcode mints a fresh cert + 7-day profile), before the 7-day limit.
2. Installs the latest finished build to each device in range that is not already on it, signing headlessly
   (`x27-install-core.sh`) — but only after giving the PC a 30-minute head start (`PC_GRACE`).

| File | Role |
|------|------|
| `auto-sideload.sh` | The agent loop (reprovision + fallback install). |
| `x27-install-core.sh` | Headless sign + install of the built app to one device. |
| `signprobe-core.sh` | Headless re-provision (mints a fresh cert + 7-day profile). |
| `signprobe.rb` | Generates the minimal SignProbe Xcode project used for provisioning. |
| `com.solinear.autosideload.plist` | The LaunchAgent definition. |
| `autosideload-update.command` | Visible job to replace the agent scripts on the VM and restart the agent. |

---

## Prerequisites

- **Solinear iOS build pipeline on a Mac** (or macOS VM) that produces unsigned `.ipa`s at
  `~/solinear-ios-build/...` and writes `~/x27-rebuild-local.status` (`REBUILD OK`). This repo's `ios/` build is
  one such pipeline. An Apple ID added to Xcode with a free personal team is enough (7-day signing).
- **SSH** from the PC to the Mac, key-based (no password prompt): `ssh user@host` must just work.
- **Windows**: PowerShell 7 (`pwsh`), Python 3, Apple's iTunes/Apple Devices stack (provides Apple Mobile
  Device Service and Bonjour's `dns-sd`), and **Sideloadly** installed under
  `%LOCALAPPDATA%\Sideloadly`. Install Solinear once from the Sideloadly window first so a saved installation
  row exists for your devices.
- Each device: paired/trusted, Developer Mode on, and Wi-Fi sync enabled if you want wireless installs.

## Plug in your own values (the placeholders)

Nothing here contains real device, account, or network identifiers — you supply those:

| Placeholder | Where | What to set it to |
|-------------|-------|-------------------|
| `macuser@MAC_VM_IP` | `Sync-SideloadlyIpa.ps1`, `Wait-TahoeVm.ps1`, `Update-VmAutoSideload.ps1` | Your Mac's SSH `user@host`. Override with env var `SOLINEAR_VM`. |
| `com.solinear.client.YOURTEAMID` / `YOURTEAMID` | `sideloadly_store.py`, `auto-sideload.sh`, `x27-install-core.sh`, `signprobe-core.sh` | Your signed Solinear bundle id and 10-character Apple team id. Env: `SOLINEAR_BUNDLE_ID`, `SOLINEAR_TEAM_ID`. |
| `/Users/macuser/...` | `com.solinear.autosideload.plist` | Your macOS home folder. |
| `COMPUTER\User`, the SID, the command paths | `Sideloadly-Solinear-Sync.task.xml` | Your account / install paths (or just use the register script, which fills these in). |
| `NAMES = {}` (optional) | `Watch-AppleWifiReach.py` | Optional friendly names for your device UDIDs. |

The work/data folder (logs, `state.json`, downloaded `.ipa`s, DB backups) defaults to
`%LOCALAPPDATA%\SolinearSideloadSync`; override with env var `SOLINEAR_SYNC_DIR`.

Unsigned sample builds ship under `sideloadly/ipa/`, so you can try the install side without the Mac pipeline;
Sideloadly signs them with your own free team on install.

## Install

**Windows**

```powershell
# from the windows/ folder
pwsh -File .\Register-SideloadlySyncTask.ps1      # registers "Sideloadly Solinear Sync" (every 10 min)
pwsh -File .\Grant-AppleServiceRestart.ps1        # one-time: lets the task restart the Apple service w/o UAC
```

Set `SOLINEAR_VM` and `SOLINEAR_BUNDLE_ID` (machine or user environment variables) before the task runs, or edit
the defaults at the top of the scripts.

**macOS build VM**

```sh
# copy the macos-vm/ files into the Mac's home folder, then:
cp com.solinear.autosideload.plist ~/Library/LaunchAgents/     # after editing /Users/macuser -> your home
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.solinear.autosideload.plist
# stop with: launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.solinear.autosideload.plist
```

Set `SOLINEAR_BUNDLE_ID` / `SOLINEAR_TEAM_ID` in the LaunchAgent's environment (or edit the defaults).

## Notes & caveats

- **Free-team signing lasts 7 days.** The app stops opening after that until a device is reached and re-signed.
  The reprovision runs every ~6 days; a device must be awake/reachable around renewal time.
- A **locked, sleeping** device may answer on its Wi-Fi port yet never appear in Apple Mobile Device Service's
  list even after a restart; the script backs off in that case. Wireless installs need the device awake.
- The Sideloadly silent CLI behavior is undocumented and may break with Sideloadly updates.
- This repo includes **unsigned** sample `.ipa` builds under `sideloadly/ipa/` (no provisioning profile, code
  signature, developer cert, team id, or device UDIDs — Sideloadly signs them with your own free team on
  install). It contains **no** Sideloadly binary, no pairing records, no device UDIDs/serials, no Apple ID, and
  no logs or local state — those are produced or supplied locally on your own machines.
