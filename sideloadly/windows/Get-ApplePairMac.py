"""Print the Wi-Fi address stored in each of this PC's Apple pairing records (read-only; no keys printed).
Apple Mobile Device Service finds a device over Wi-Fi by matching this address to its Bonjour name."""
import glob
import os
import plistlib

for path in glob.glob(r"C:\ProgramData\Apple\Lockdown\0000*.plist"):
    rec = plistlib.load(open(path, "rb"))
    print(os.path.basename(path)[:-6], "WiFiMACAddress =", rec.get("WiFiMACAddress"), "| modified",
          __import__("time").strftime("%m-%d %H:%M", __import__("time").localtime(os.path.getmtime(path))))
