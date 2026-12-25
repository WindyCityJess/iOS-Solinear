#!/usr/bin/env python3
# Solinear Waker, Synology NAS edition.
# A faithful stand-in for the ESP32 Solinear Waker (see solinear/waker/README.md): an always-on tailnet node
# that listens on UDP 9 and, on "wake <MAC>", broadcasts a Wake-on-LAN magic packet on the LAN so Solinear's
# "Wake" works from anywhere. Also tracks host presence (here/bye) and reports state/ping/log.
#
# Solinear finds the waker by a tailnet device whose NAME starts with "solinear-waker" and sends to it on UDP 9,
# so the NAS's Tailscale node must be named accordingly (see the installer notes). This daemon binds 0.0.0.0:9,
# which covers the tailnet (tailscale0) and the LAN.
#
# Protocol (one text line per datagram), matching the ESP32:
#   wake <MAC> [name]            -> ok | busy | fail        (busy = same MAC within 1 s)
#   ping                         -> solinear-waker 2
#   here <lan-ip> <host> [client]-> ok | bad
#   bye sleep | bye off          -> ok | bad
#   state                        -> one line per host: <tailnet-ip> <on|sleep|off|quiet|gone> <secs> [arp=0|1]
#   log                          -> uptime + recent events
import socket, time, re, subprocess, collections, sys

PORT = 9
START = time.monotonic()
EVENTS = collections.deque(maxlen=40)
HOSTS = {}            # tailnet_ip -> {lan, host, client, last, said, state}
LAST_WAKE = {}        # mac -> monotonic (1 s debounce)
MAX_HOSTS = 8

def log(msg):
    EVENTS.append((time.strftime("%H:%M:%S"), msg))

def uptime():
    s = int(time.monotonic() - START)
    return f"{s//86400}d{(s%86400)//3600}h{(s%3600)//60}m{s%60}s"

def norm_mac(m):
    h = re.sub(r"[^0-9A-Fa-f]", "", m)
    return h.upper() if len(h) == 12 else None

def send_wol(mac_hex):
    # magic packet: 6x 0xFF + 16x the 6-byte MAC
    data = b"\xff" * 6 + bytes.fromhex(mac_hex) * 16
    ok = False
    for bcast in ("192.168.255.255", "255.255.255.255"):
        for port in (9, 7):
            try:
                s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                s.sendto(data, (bcast, port))
                s.close()
                ok = True
            except OSError as e:
                log(f"wol send error {bcast}:{port}: {e}")
    return ok

def arp_alive(lan_ip):
    # a reachable LAN host has a resolved (non-incomplete) ARP entry; prod it first
    try:
        subprocess.run(["ping", "-c", "1", "-W", "1", lan_ip], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2)
    except Exception:
        pass
    try:
        with open("/proc/net/arp") as f:
            for line in f.readlines()[1:]:
                p = line.split()
                if len(p) >= 4 and p[0] == lan_ip and p[3] != "00:00:00:00:00:00":
                    return True
    except Exception:
        pass
    return False

def refresh_states():
    now = time.monotonic()
    for ip, h in HOSTS.items():
        age = now - h["last"]
        if h.get("said") == "sleep":
            h["state"], h["arp"] = "sleep", None
        elif h.get("said") == "off":
            h["state"], h["arp"] = "off", None
        elif age < 150:
            h["state"], h["arp"] = "on", None
        else:
            alive = arp_alive(h["lan"]) if h.get("lan") else False
            h["state"], h["arp"] = ("quiet" if alive else "gone"), (1 if alive else 0)

def handle(line, addr):
    peer_ip = addr[0]
    parts = line.strip().split()
    if not parts:
        return None
    cmd = parts[0].lower()
    if cmd == "ping":
        return "solinear-waker 2"
    if cmd == "wake":
        if len(parts) < 2:
            return "fail"
        mac = norm_mac(parts[1])
        if not mac:
            return "fail"
        name = " ".join(parts[2:]) if len(parts) > 2 else "?"
        now = time.monotonic()
        if mac in LAST_WAKE and now - LAST_WAKE[mac] < 1.0:
            return "busy"
        LAST_WAKE[mac] = now
        ok = send_wol(mac)
        log(f"WAKE {name} {parts[1]} -> {'sent' if ok else 'fail'}")
        return "ok" if ok else "fail"
    if cmd == "here":
        if len(parts) < 3:
            return "bad"
        if peer_ip not in HOSTS and len(HOSTS) >= MAX_HOSTS:
            return "bad"
        lan, host = parts[1], parts[2]
        client = " ".join(parts[3:]) if len(parts) > 3 else ""
        prev = HOSTS.get(peer_ip, {})
        if prev.get("state") in ("sleep", "off", "gone", None) or peer_ip not in HOSTS:
            log(f"HERE {host} ({lan}) {client}")
        HOSTS[peer_ip] = {"lan": lan, "host": host, "client": client, "last": time.monotonic(), "said": None, "state": "on", "arp": None}
        return "ok"
    if cmd == "bye":
        if peer_ip not in HOSTS or len(parts) < 2 or parts[1] not in ("sleep", "off"):
            return "bad"
        HOSTS[peer_ip]["said"] = parts[1]
        HOSTS[peer_ip]["last"] = time.monotonic()
        log(f"BYE {HOSTS[peer_ip]['host']} {parts[1]}")
        return "ok"
    if cmd == "state":
        refresh_states()
        now = time.monotonic()
        lines = []
        for ip, h in HOSTS.items():
            secs = int(now - h["last"])
            tail = f" arp={h['arp']}" if h.get("arp") is not None else ""
            lines.append(f"{ip} {h['state']} {secs}{tail}")
        return "\n".join(lines) if lines else ""
    if cmd == "log":
        out = [f"solinear-waker uptime {uptime()}  hosts {len(HOSTS)}"]
        out += [f"{t} {m}" for t, m in list(EVENTS)[-12:]]
        return "\n".join(out)
    return None

def main():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", PORT))
    log("started")
    print("solinear-waker listening on UDP 9", flush=True)
    while True:
        try:
            data, addr = s.recvfrom(2048)
            reply = handle(data.decode("utf-8", "replace"), addr)
            if reply is not None:
                s.sendto(reply.encode("utf-8"), addr)
        except Exception as e:
            log(f"error: {e}")

if __name__ == "__main__":
    main()
