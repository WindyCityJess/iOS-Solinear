"""List the Apple devices this PC's Apple Mobile Device Service sees (read-only): UDID, USB or Network."""
import plistlib
import socket
import struct

s = socket.create_connection(("127.0.0.1", 27015), timeout=5)
body = plistlib.dumps({"MessageType": "ListDevices", "ClientVersionString": "list", "ProgName": "list"})
s.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)
n = struct.unpack("<I", s.recv(16)[:4])[0] - 16
buf = b""
while len(buf) < n:
    buf += s.recv(n - len(buf))
devs = plistlib.loads(buf).get("DeviceList", [])
for d in devs:
    p = d["Properties"]
    print(p.get("SerialNumber"), p.get("ConnectionType"))
print(f"{len(devs)} device(s)")
