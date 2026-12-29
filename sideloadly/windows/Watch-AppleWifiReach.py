"""Log, every few minutes, whether each paired Apple device answers on its Wi-Fi sync port (62078), to learn
when a sleeping / charging device is reachable from this PC. Read-only: opens and closes a TCP connection.

Usage: python Watch-AppleWifiReach.py LOG_CSV HOURS [MINUTES_BETWEEN] [NAME=IP ...]
  NAME=IP gives a starting address per device name (the address is otherwise found by Wi-Fi address in the
  ARP table). Columns: time, device, ip, answers (yes/no), listed by Apple Mobile Device Service (USB/Network/no).

Optionally map your own device UDIDs to friendly names in NAMES below; otherwise the last 6 characters of the
UDID are used as the name. Example:
  NAMES = {"00000000-0000000000000000": "iPad", "00000000-0000000000000000": "iPhone"}
"""
import glob
import os
import plistlib
import re
import socket
import struct
import subprocess
import sys
import time

NAMES = {}
log, hours = sys.argv[1], float(sys.argv[2])
every = float(sys.argv[3]) if len(sys.argv) > 3 and "=" not in sys.argv[3] else 5
last_ip = dict(a.split("=") for a in sys.argv[3:] if "=" in a)


def listed():
    try:
        s = socket.create_connection(("127.0.0.1", 27015), timeout=5)
        body = plistlib.dumps({"MessageType": "ListDevices", "ClientVersionString": "w", "ProgName": "w"})
        s.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)
        n = struct.unpack("<I", s.recv(16)[:4])[0] - 16
        buf = b""
        while len(buf) < n:
            buf += s.recv(n - len(buf))
        return {d["Properties"].get("SerialNumber"): d["Properties"].get("ConnectionType")
                for d in plistlib.loads(buf).get("DeviceList", [])}
    except OSError:
        return {}


def arp_ip(mac):
    out = subprocess.run(["arp", "-a"], capture_output=True, text=True).stdout
    m = re.search(r"(\d+\.\d+\.\d+\.\d+)\s+" + mac.replace(":", "-"), out, re.I)
    return m.group(1) if m else None


def answers(ip):
    try:
        socket.create_connection((ip, 62078), timeout=5).close()
        return True
    except OSError:
        return False


end = time.time() + hours * 3600
if not os.path.exists(log):
    open(log, "w").write("time,device,ip,answers,listed\n")
while time.time() < end:
    have = listed()
    for path in glob.glob(r"C:\ProgramData\Apple\Lockdown\0000*.plist"):
        udid = os.path.basename(path)[:-6]
        name = NAMES.get(udid, udid[-6:])
        mac = (plistlib.load(open(path, "rb")).get("WiFiMACAddress") or "").lower()
        ip = arp_ip(mac) or last_ip.get(name)
        ok = bool(ip) and answers(ip)
        if ip:
            last_ip[name] = ip
        with open(log, "a") as f:
            f.write(f"{time.strftime('%m-%d %H:%M')},{name},{ip or ''},{'yes' if ok else 'no'},{have.get(udid, 'no')}\n")
    time.sleep(every * 60)
