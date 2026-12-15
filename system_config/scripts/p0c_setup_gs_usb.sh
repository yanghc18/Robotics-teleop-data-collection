#!/usr/bin/env bash
# Make sure the gs_usb CAN driver (candleLight / "canable2 gs_usb" adapters, USB 1d50:606f; used by the arm adapters)
# exists for the running kernel. The Intel RT kernel is built without CONFIG_CAN_GS_USB, so the module is built from the
# matching upstream kernel source with DKMS (rebuilt on kernel updates). No-op if the module is already available.
# Needs internet (git.kernel.org; the proxy is read from /etc/environment), dkms and the kernel headers.
# Usage: bash system_config/scripts/p0c_setup_gs_usb.sh      (run automatically by can_setup.sh for real adapters)
# Override the source tag if it differs from the kernel version: GS_USB_SRC_TAG=6.17.11 bash ...
set -euo pipefail

[ "$(id -u)" -eq 0 ] || exec sudo -E bash "$0" "$@"

KVER="$(uname -r)"
if modinfo gs_usb >/dev/null 2>&1; then
  echo "gs_usb already available for $KVER"
  modprobe gs_usb
  exit 0
fi

[ -f /etc/environment ] && { set -a; . /etc/environment; set +a; }

VER="${GS_USB_SRC_TAG:-${KVER%%-*}}"
# Upstream tags are v7.0 (not v7.0.0) for x.y.0 kernels.
[[ "$VER" =~ ^([0-9]+\.[0-9]+)\.0$ ]] && VER="${BASH_REMATCH[1]}"

command -v dkms >/dev/null || apt-get install -y dkms
[ -e "/lib/modules/$KVER/build" ] || { echo "kernel headers for $KVER missing (/lib/modules/$KVER/build)" >&2; exit 1; }

D="/usr/src/gs_usb-$VER"
if ! dkms status -m gs_usb -v "$VER" -k "$KVER" 2>/dev/null | grep -q installed; then
  mkdir -p "$D"
  SRC="$(mktemp)"
  curl -sSf -m 120 -o "$SRC" \
    "https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain/drivers/net/can/usb/gs_usb.c?h=v$VER"
  grep -q MODULE_LICENSE "$SRC" || { echo "downloaded gs_usb.c looks wrong (tag v$VER)" >&2; exit 1; }
  install -m 644 "$SRC" "$D/gs_usb.c"
  rm -f "$SRC"
  echo 'obj-m := gs_usb.o' > "$D/Kbuild"
  cat > "$D/dkms.conf" <<EOF
PACKAGE_NAME="gs_usb"
PACKAGE_VERSION="$VER"
BUILT_MODULE_NAME[0]="gs_usb"
DEST_MODULE_LOCATION[0]="/updates/dkms"
AUTOINSTALL="yes"
EOF
  dkms status -m gs_usb -v "$VER" 2>/dev/null | grep -q . || dkms add -m gs_usb -v "$VER"
  dkms build -m gs_usb -v "$VER" -k "$KVER"
  dkms install -m gs_usb -v "$VER" -k "$KVER"
fi

modprobe gs_usb
dkms status -m gs_usb
