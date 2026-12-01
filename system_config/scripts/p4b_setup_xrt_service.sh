#!/usr/bin/env bash
# P4b: XRoboToolkit PC Service on the host (receives the Pico headset data; the SDK in LXD 'teleop' reaches it
# through the LXD proxy device added by p4_setup_teleop_lxd.sh). Run on PTL as the normal user (needs sudo):
#   bash system_config/scripts/p4b_setup_xrt_service.sh
set -euo pipefail

VERSION=1.0.0
DEB=XRoboToolkit_PC_Service_${VERSION}_ubuntu_24.04_amd64.deb
URL=https://github.com/XR-Robotics/XRoboToolkit-PC-Service/releases/download/v${VERSION}/$DEB
SHA256=bce661f0be0b8a246ceecb2e5f1675a81c26b834648dc7fdf23f8c0bfe2a5d19
DIR=/opt/apps/roboticsservice
UNIT=/etc/systemd/system/xrt-pc-service.service

log() { echo -e "\n=== $* ==="; }

log "Install $DEB"
if ! dpkg -s roboticsservice >/dev/null 2>&1; then
  tmp="$(mktemp -d)"
  curl -fL --max-time 600 -o "$tmp/$DEB" "$URL"
  echo "$SHA256  $tmp/$DEB" | sha256sum -c -
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$tmp/$DEB"
  rm -rf "$tmp"
fi

# Only one instance may run, so the service replaces the desktop launcher (run*.sh); Qt runs headless.
log "systemd unit xrt-pc-service (user $USER)"
sudo tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=XRoboToolkit PC Service (Pico headset data)
After=network-online.target

[Service]
User=$USER
WorkingDirectory=$DIR
Environment=LD_LIBRARY_PATH=$DIR:$DIR/lib:$DIR/SDK/x64
Environment=QT_PLUGIN_PATH=$DIR/plugins
Environment=QT_QML_PATH=$DIR/qml
Environment=QT_QPA_PLATFORM=offscreen
ExecStart=$DIR/RoboticsServiceProcess
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now xrt-pc-service.service

sleep 5
systemctl is-active xrt-pc-service.service
sudo ss -lntup | grep -i RoboticsService | awk '{print $1, $5}'
echo "Fixed ports: TCP 63901 (headset), 127.0.0.1:60061 (SDK gRPC); the UDP port is ephemeral."
