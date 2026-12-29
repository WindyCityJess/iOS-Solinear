"""Keep this PC's Apple pairing records in step with the private Wi-Fi addresses the devices advertise.

Apple Mobile Device Service lists a device over Wi-Fi only when WiFiMACAddress in its pairing record equals the
address in the device's Bonjour name (_apple-mobdev2._tcp). A device that pairs again over USB, or whose private
address changes, drops out. This finds advertised addresses no record holds, works out which paired device each
belongs to (the device accepts a lockdown StartSession only for its own record's HostID; the session is not
used and nothing is changed on the device), and writes the address into that record (original backed up).

Usage: python Repair-ApplePairMac.py BACKUP_DIR [--probe]
  --probe  change nothing; identify every advertised device, matching or not (to test the identification)
Exit 0 = a record was changed (restart Apple Mobile Device Service), 3 = nothing to do, 1 = error.
Needs dns-sd.exe (Bonjour)."""
import glob
import os
import plistlib
import re
import shutil
import socket
import struct
import subprocess
import sys
import time

LOCKDOWN = r"C:\ProgramData\Apple\Lockdown"


def advertised(secs=5):
    p = subprocess.Popen(["dns-sd", "-B", "_apple-mobdev2._tcp", "local"], stdout=subprocess.PIPE, text=True)
    time.sleep(secs)
    p.kill()
    return set(re.findall(r"([0-9a-f:]{17})@fe80", p.stdout.read()))


def ipv4_of(mac):
    out = subprocess.run(["arp", "-a"], capture_output=True, text=True).stdout
    m = re.search(r"(\d+\.\d+\.\d+\.\d+)\s+" + mac.replace(":", "-"), out, re.I)
    return m.group(1) if m else None


def accepts(ip, rec):
    """True when the device at ip accepts a session for this pairing record."""
    try:
        s = socket.create_connection((ip, 62078), timeout=5)
        s.settimeout(8)
        body = plistlib.dumps({"Label": "pairmac", "Request": "StartSession",
                               "HostID": rec["HostID"], "SystemBUID": rec["SystemBUID"]})
        s.sendall(struct.pack(">I", len(body)) + body)
        n = struct.unpack(">I", s.recv(4))[0]
        buf = b""
        while len(buf) < n:
            buf += s.recv(n - len(buf))
        s.close()
        return "SessionID" in plistlib.loads(buf)
    except (OSError, struct.error, KeyError):
        return False


def main():
    backups = sys.argv[1]
    probe = "--probe" in sys.argv
    records = {}
    for path in glob.glob(os.path.join(LOCKDOWN, "0000*.plist")):
        raw = open(path, "rb").read()
        records[os.path.basename(path)[:-6]] = (path, raw, plistlib.loads(raw))
    stored = {(r[2].get("WiFiMACAddress") or "").lower() for r in records.values()}
    adv = advertised()
    todo = adv if probe else adv - stored
    changed = False
    for mac in sorted(todo):
        ip = ipv4_of(mac)
        if not ip:
            print(f"{mac}: no IPv4 address known yet")
            continue
        owner = next((u for u, r in records.items() if accepts(ip, r[2])), None)
        if not owner:
            print(f"{mac} ({ip}): not one of this PC's paired devices, or asleep")
            continue
        path, raw, rec = records[owner]
        old = (rec.get("WiFiMACAddress") or "").lower()
        if probe or old == mac:
            print(f"{mac} ({ip}): {owner}, record holds {old}")
            continue
        os.makedirs(backups, exist_ok=True)
        bak = os.path.join(backups, f"{owner}.{(old or 'none').replace(':', '')}.plist")
        if not os.path.exists(bak):
            shutil.copyfile(path, bak)
        rec["WiFiMACAddress"] = mac
        tmp = path + ".tmp"
        with open(tmp, "wb") as f:
            plistlib.dump(rec, f, fmt=plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML)
        os.replace(tmp, path)
        print(f"{owner}: WiFiMACAddress {old} -> {mac} (original kept at {bak})")
        changed = True
    sys.exit(0 if changed else 3)


try:
    main()
except Exception as e:  # noqa: BLE001
    print(f"error: {type(e).__name__}: {e}")
    sys.exit(1)
