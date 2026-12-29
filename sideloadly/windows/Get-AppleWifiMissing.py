"""Print the UDID of each paired Apple device that is awake on Wi-Fi but missing from Apple Mobile Device
Service's list: it advertises Wi-Fi sync (Bonjour) under the address in its pairing record, answers on its sync
port, and the service does not list it. Read-only. Needs dns-sd.exe (Bonjour)."""
import glob
import os
import plistlib
import re
import socket
import struct
import subprocess
import time


def listed():
    s = socket.create_connection(("127.0.0.1", 27015), timeout=5)
    body = plistlib.dumps({"MessageType": "ListDevices", "ClientVersionString": "list", "ProgName": "list"})
    s.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)
    n = struct.unpack("<I", s.recv(16)[:4])[0] - 16
    buf = b""
    while len(buf) < n:
        buf += s.recv(n - len(buf))
    return {d["Properties"].get("SerialNumber") for d in plistlib.loads(buf).get("DeviceList", [])}


def advertised(secs=5):
    p = subprocess.Popen(["dns-sd", "-B", "_apple-mobdev2._tcp", "local"], stdout=subprocess.PIPE, text=True)
    time.sleep(secs)
    p.kill()
    return set(re.findall(r"([0-9a-f:]{17})@fe80", p.stdout.read()))


def ipv4_of(mac):
    out = subprocess.run(["arp", "-a"], capture_output=True, text=True).stdout
    m = re.search(r"(\d+\.\d+\.\d+\.\d+)\s+" + mac.replace(":", "-"), out, re.I)
    return m.group(1) if m else None


def answers(ip):
    try:
        socket.create_connection((ip, 62078), timeout=4).close()
        return True
    except OSError:
        return False


have = listed()
adv = None
for path in glob.glob(r"C:\ProgramData\Apple\Lockdown\0000*.plist"):
    udid = os.path.basename(path)[:-6]
    if udid in have:
        continue
    mac = (plistlib.load(open(path, "rb")).get("WiFiMACAddress") or "").lower()
    if adv is None:
        adv = advertised()
    if mac not in adv:
        continue
    ip = ipv4_of(mac)
    if ip and answers(ip):
        print(udid, ip)
