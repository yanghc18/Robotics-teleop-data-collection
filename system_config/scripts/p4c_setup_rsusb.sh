#!/usr/bin/env bash
# P4c: librealsense with the RSUSB (libusb) backend, built inside LXD 'perception-ai'.
# Why: the apt / ROS librealsense packages use the V4L2 backend and need /dev/video*, which LXD does not pass through
# (only the usb device is passed), so they see no camera in the container. RSUSB talks to the camera over libusb only.
# Run on PTL as the normal user (needs sudo, container 'perception-ai' running):
#   [https_proxy=http://host:port] bash system_config/scripts/p4c_setup_rsusb.sh
# Result: /opt/librealsense-rsusb/{bin,lib,py} in the container. Use it with
#   LD_LIBRARY_PATH=/opt/librealsense-rsusb/lib PYTHONPATH=/opt/librealsense-rsusb/py
# The RealSense usb devices are only attached when perception-ai starts: after plugging a camera, run
#   sudo lxc restart perception-ai
set -euo pipefail

VERSION=2.58.4   # same minor version as ros-jazzy-realsense2-camera 4.58.x, so the ROS node can load this library
PREFIX=/opt/librealsense-rsusb
CT=perception-ai
PROXY="${https_proxy:-${HTTPS_PROXY:-}}"

log() { echo -e "\n=== $* ==="; }

sudo lxc info "$CT" >/dev/null || { echo "container $CT not found (run p1_setup_lxd.sh first)"; exit 1; }

if sudo lxc exec "$CT" -- test -x "$PREFIX/bin/rs-enumerate-devices" </dev/null; then
  log "RSUSB librealsense already installed in $CT"
else
  log "Build librealsense v$VERSION (RSUSB) in $CT"
  sudo lxc exec "$CT" --env "https_proxy=$PROXY" --env "VERSION=$VERSION" --env "PREFIX=$PREFIX" -- bash -s <<'EOF'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get install -y -q git cmake make g++ pkg-config python3-dev libusb-1.0-0-dev libudev-dev libssl-dev
rm -rf /tmp/rs-src
git clone --depth 1 --branch "v$VERSION" https://github.com/IntelRealSense/librealsense.git /tmp/rs-src
cd /tmp/rs-src
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DFORCE_RSUSB_BACKEND=ON \
  -DBUILD_EXAMPLES=OFF -DBUILD_GRAPHICAL_EXAMPLES=OFF -DBUILD_TOOLS=ON \
  -DBUILD_PYTHON_BINDINGS=ON -DPYTHON_EXECUTABLE=/usr/bin/python3 \
  -DCHECK_FOR_UPDATES=OFF -DBUILD_WITH_DDS=OFF -DCMAKE_INSTALL_PREFIX="$PREFIX"
cmake --build build -j"$(nproc)"
cmake --install build
# The python bindings are not part of 'install'; copy them next to the library.
mkdir -p "$PREFIX/py"
cp -a build/Release/pyrealsense2.cpython-*.so* build/Release/pyrsutils.cpython-*.so* "$PREFIX/py/"
rm -rf /tmp/rs-src
EOF
fi

log "Enumerate cameras in $CT (needs the cameras plugged in before the container started)"
sudo lxc exec "$CT" --env "LD_LIBRARY_PATH=$PREFIX/lib" -- "$PREFIX/bin/rs-enumerate-devices" -s </dev/null || true
