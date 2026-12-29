"""Set the Wi-Fi address in one of this PC's Apple pairing records, so Apple Mobile Device Service recognises
the device over Wi-Fi when it advertises a private Wi-Fi address instead of its hardware address.
The original record is copied to the backup folder first (only once per record + address).
Usage: python Set-ApplePairMac.py UDID aa:bb:cc:dd:ee:ff BACKUP_DIR
Exit 0 changed, 3 already set."""
import os
import plistlib
import shutil
import sys

udid, mac, backups = sys.argv[1], sys.argv[2].lower(), sys.argv[3]
path = rf"C:\ProgramData\Apple\Lockdown\{udid}.plist"
raw = open(path, "rb").read()
rec = plistlib.loads(raw)
old = rec.get("WiFiMACAddress")
if old == mac:
    print(f"{udid}: already {mac}")
    sys.exit(3)
os.makedirs(backups, exist_ok=True)
bak = os.path.join(backups, f"{udid}.{(old or 'none').replace(':', '')}.plist")
if not os.path.exists(bak):
    shutil.copyfile(path, bak)
rec["WiFiMACAddress"] = mac
fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
tmp = path + ".tmp"
with open(tmp, "wb") as f:
    plistlib.dump(rec, f, fmt=fmt)
os.replace(tmp, path)
print(f"{udid}: WiFiMACAddress {old} -> {mac} (original kept at {bak})")
