# Solinear Waker — Synology NAS edition

This project was developed with the assistance of AI.

A software stand-in for the [ESP32 Solinear Waker](../README.md), for people who already run an
**always-on Synology NAS** on their tailnet. It does the same job — receive `wake <MAC>` over the tailnet and
broadcast a Wake-on-LAN magic packet on the LAN so **Wake** in Solinear works from anywhere — as a small
Python service managed by systemd, with no extra hardware.

It speaks the exact same protocol as the ESP32 Waker (tailnet UDP 9), so Solinear treats it identically.

## Requirements

- A Synology NAS (DSM 7) that is **wired** to the same LAN as the PCs you want to wake, and left on.
- **Tailscale** installed on the NAS (Package Center) and signed in to the same tailnet as your other devices.
- The NAS's Tailscale device name must **start with `solinear-waker`** — Solinear only talks to a tailnet peer
  whose name begins with that. Either rename the NAS's node, or run the service on a dedicated node:
  ```
  sudo /var/packages/Tailscale/target/bin/tailscale set --hostname=solinear-waker-<yourname>
  ```
  (The NAS keeps its IP; only the tailnet name changes. Turn off key expiry for the node in the Tailscale
  admin console so it stays signed in.)
- The PC you want to wake needs Wake-on-LAN enabled (same as for the ESP32 Waker):
  - **wired** connection,
  - Wake-on-LAN on in the **BIOS**,
  - *Wake on Magic Packet* + *Allow this device to wake the computer* on the **network card** in Windows,
  - **Fast Startup off** to wake from a full shutdown (not just sleep).

## Install

From the NAS (SSH), as a user who can `sudo`:

```
sudo sh install.sh
```

This copies `waker.py` to `/volume1/scripts/solinear-waker/`, installs the `solinear-waker.service` systemd
unit (auto-starts at boot, restarts on failure, runs as root because UDP 9 is privileged), and starts it.

Check it:
```
systemctl status solinear-waker
python3 - <<'PY'
import socket; s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.settimeout(3)
s.sendto(b"ping",("127.0.0.1",9)); print(s.recvfrom(100)[0].decode())   # -> solinear-waker 2
PY
```

Logs: `journalctl -u solinear-waker`, or send the `log` command (see below).

## How Solinear uses it

Solinear learns each PC's network cards while the PC is online and remembers them. When you tap **Wake** for a
sleeping PC, Solinear finds the online tailnet peer named `solinear-waker*` and sends it `wake <MAC> <PC name>`;
the NAS broadcasts the magic packet on the LAN. Hosts also send `here`/`bye` heartbeats so Solinear can show
each PC as on / asleep / off.

## Protocol (tailnet UDP 9, one text line per message)

| Send | Reply |
|---|---|
| `wake <MAC> [<PC name>]` | `ok`, `busy` (same MAC within 1 s) or `fail` |
| `ping` | `solinear-waker 2` |
| `log` | uptime and recent events |
| `here <lan-ip> <host-name> [<client name>]` | `ok` (`bad` if malformed or the table is full) |
| `bye sleep` / `bye off` | `ok` (`bad` from a host that never said `here`) |
| `state` | one line per host: `<tailnet-ip> <on\|sleep\|off\|quiet\|gone> <seconds-since> [arp=0\|1]` |

Host state: `on` = heartbeat within 150 s; `sleep`/`off` = a goodbye after the last heartbeat; otherwise the
NAS ARPs the host's LAN IP — an answer is `quiet` (`arp=1`), none is `gone` (`arp=0`). The table keeps 8 hosts
(by tailnet IP; cleared on restart).

## Files

- `waker.py` — the daemon.
- `solinear-waker.service` — the systemd unit.
- `install.sh` — installs and starts both.

## Notes / limitations

- The NAS firewall must allow UDP 9 on the Tailscale interface (it usually treats `tailscale0` as trusted) and
  on the LAN.
- A custom systemd unit in `/etc/systemd/system` can be removed by a major DSM upgrade; re-run `install.sh` if
  the Waker stops starting after an update.
- Waking over Wi-Fi rarely works; use a wired PC.
