"""Find Apple devices advertising Wi-Fi sync (Bonjour _apple-mobdev2._tcp) and ask each who it is.
Prints: advertised address, link-local IPv6, UDID (asked from the device without a session). Read-only.
Needs dns-sd.exe (Bonjour). Usage: python Get-AppleWifiDevices.py [seconds]
"""
import plistlib
import re
import socket
import struct
import subprocess
import sys
import time

secs = float(sys.argv[1]) if len(sys.argv) > 1 else 6
p = subprocess.Popen(["dns-sd", "-B", "_apple-mobdev2._tcp", "local"], stdout=subprocess.PIPE, text=True)
time.sleep(secs)
p.kill()
found = {}
for line in p.stdout.read().splitlines():
    m = re.search(r"Add\s+\d+\s+(\d+)\s+\S+\s+\S+\s+([0-9a-f:]{17})@(fe80::[0-9a-f:]+)", line)
    if m:
        found[m.group(2)] = (m.group(3), int(m.group(1)))


def ask(sock, msg):
    body = plistlib.dumps(dict(msg, Label="who"))
    sock.sendall(struct.pack(">I", len(body)) + body)
    n = struct.unpack(">I", sock.recv(4))[0]
    buf = b""
    while len(buf) < n:
        buf += sock.recv(n - len(buf))
    return plistlib.loads(buf)


for mac, (addr, ifindex) in found.items():
    udid = "?"
    try:
        s = socket.socket(socket.AF_INET6)
        s.settimeout(6)
        s.connect((addr, 62078, 0, ifindex))
        udid = ask(s, {"Request": "GetValue", "Key": "UniqueDeviceID"}).get("Value", "?")
        s.close()
    except Exception as e:  # noqa: BLE001
        udid = f"? ({type(e).__name__}: {e})"
    print(mac, addr, ifindex, udid)
print(f"{len(found)} advertised")
