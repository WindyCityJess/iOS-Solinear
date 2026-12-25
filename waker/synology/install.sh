#!/bin/sh
# Install the Solinear Waker on a Synology NAS (DSM 7). Run with sudo from this directory:
#   sudo sh install.sh
# See README.md for the tailnet-name and Wake-on-LAN prerequisites.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
DEST=/volume1/scripts/solinear-waker
UNIT=/etc/systemd/system/solinear-waker.service

[ "$(id -u)" = "0" ] || { echo "run me with sudo"; exit 1; }

mkdir -p "$DEST"
cp "$HERE/waker.py" "$DEST/waker.py"
chmod 755 "$DEST/waker.py"
cp "$HERE/solinear-waker.service" "$UNIT"

systemctl daemon-reload
systemctl enable solinear-waker.service
systemctl restart solinear-waker.service
sleep 2
systemctl --no-pager status solinear-waker.service | head -6

echo
echo "Installed. Test it:"
echo '  python3 -c '\''import socket;s=socket.socket(2,2);s.settimeout(3);s.sendto(b"ping",("127.0.0.1",9));print(s.recvfrom(100)[0].decode())'\'
echo
echo "Reminder: the NAS Tailscale node name must start with solinear-waker, e.g."
echo "  sudo /var/packages/Tailscale/target/bin/tailscale set --hostname=solinear-waker-<yourname>"
