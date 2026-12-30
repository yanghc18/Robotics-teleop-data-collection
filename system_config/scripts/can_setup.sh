#!/usr/bin/env bash
# Bring up the 4 CAN buses (all classic CAN 1 Mbps): arm_r/arm_l = Anvil OpenArm 2.0, hand_r/hand_l = Linker O6.
# The ros2_control stack runs in the LXD 'control' container, so with --lxd the interfaces are handed to it
# (LXD nic type 'physical': an interface leaves the host while the container runs). Without --lxd they stay on the host,
# which is what the Docker stack uses (host network, docs/docker.md).
# First run: unplug all four adapters and plug them in one by one when prompted (right arm, left arm, right hand, left hand).
# Arm adapters are named by USB serial; the PEAK hand adapters all report FFFFFFFF, so they are named by USB port.
# Usage: sudo ./can_setup.sh                    # real USB-CAN adapters on the host
#        sudo ./can_setup.sh --virtual          # vcan interfaces on the host, for testing without hardware
#        sudo ./can_setup.sh --lxd              # real adapters: host udev names, then pass them to the control container
#        sudo ./can_setup.sh --virtual --lxd    # vcan interfaces inside the control container (host untouched)
# With --lxd the container cannot start while a listed adapter is missing; use --virtual --lxd, or remove the nic devices
# (lxc config device remove control <iface>) when working without hardware. bitrate/up inside the container
# (can-up.service) was verified with one real adapter (the left O6 hand, 2026-12-10).
set -euo pipefail

IFACES=(arm_r arm_l hand_r hand_l)
C=control
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
WS="$(cd "$SCRIPTS/../.." && pwd)/ros2_ws"
ANVIL_SETUP="$WS/third_party/anvil-openarm/scripts/setup_can.sh"
VIRTUAL=0
LXD=0
for a in "$@"; do
  case "$a" in
    --virtual) VIRTUAL=1 ;;
    --lxd) LXD=1 ;;
    *) sed -n '3,12p' "$0" >&2; exit 1 ;;
  esac
done

RULES=/etc/udev/rules.d/90-can.rules

name_hand() {
  local name=$1 found=() dev port match
  if ! ip link show "$name" &>/dev/null; then
    if grep -qs "NAME=\"$name\"" "$RULES"; then
      echo "$name has a udev rule but no adapter: check that it is in the same USB port, or delete its line in $RULES" >&2
      return 1
    fi
    read -r -p "→ Plug in the $name adapter (PEAK), then press Enter: "
    for dev in /sys/class/net/can*; do
      [ "$(basename "$(readlink -f "$dev/device/driver")")" = peak_usb ] && found+=("${dev##*/}")
    done
    [ "${#found[@]}" -eq 1 ] || { echo "expected one unnamed PEAK adapter, found ${#found[@]}; unplug the other hand adapter" >&2; return 1; }
    port="$(basename "$(readlink -f "/sys/class/net/${found[0]}/device")")"   # e.g. 3-4.3:1.0
    match="$port"
    dev=${port%%:*}
    # Behind a hub: ignore the root port, so the hub can move to another PTL socket.
    [[ "$dev" == *.* ]] && match="${dev%%-*}-*.${dev##*.}:${port#*:}"
    ! grep -qsF "KERNELS==\"$match\"" "$RULES" || { echo "USB port $match is already used by the other hand" >&2; return 1; }
    echo "ACTION==\"add\", SUBSYSTEM==\"net\", KERNEL==\"can*\", DRIVERS==\"peak_usb\", KERNELS==\"$match\", NAME=\"$name\"" >> "$RULES"
    udevadm control --reload-rules
    ip link set "${found[0]}" down
    ip link set "${found[0]}" name "$name"
    echo "→ $name = USB port $port"
  fi
  printf '[Match]\nName=%s\n\n[CAN]\nBitRate=1000000\n' "$name" > "/etc/systemd/network/10-${name//_/-}.network"
}

name_adapters() {
  # Anvil's script: persistent names via udev (USB serial) + systemd-networkd at 1 Mbps.
  bash "$ANVIL_SETUP" arm_r arm_l
  name_hand hand_r
  name_hand hand_l
  systemctl restart systemd-networkd
}

# Anvil's setup_can.sh comes from third_party.repos; the host has no checkout when the stack runs in containers.
if [ "$VIRTUAL" -eq 0 ] && [ ! -f "$ANVIL_SETUP" ]; then
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q git python3-vcstool >/dev/null
  mkdir -p "$WS/third_party" && touch "$WS/third_party/COLCON_IGNORE"
  (cd "$WS" && vcs import --skip-existing third_party < third_party.repos)
  [ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER:" "$WS/third_party"
fi

if [ "$LXD" -eq 1 ]; then
  # Kernel modules are loaded by the host; the container only creates / uses the interfaces.
  modprobe can_raw
  [ "$VIRTUAL" -eq 1 ] && modprobe vcan
  lxc info "$C" >/dev/null 2>&1 || { echo "container '$C' missing (run P1)" >&2; exit 1; }
  if [ "$VIRTUAL" -eq 0 ]; then
    # The arm adapters need gs_usb, which the Intel RT kernel lacks (no-op when the module exists).
    bash "$SCRIPTS/p0c_setup_gs_usb.sh" || echo "WARNING: gs_usb driver setup failed; the arm adapters will not appear as CAN interfaces" >&2
    name_adapters
    for i in "${IFACES[@]}"; do
      lxc config device show "$C" | grep -q "^$i:" \
        || lxc config device add "$C" "$i" nic nictype=physical parent="$i" name="$i"
    done
  fi
  lxc file push "$SCRIPTS/can_up.sh" "$C/usr/local/sbin/can-up" --mode 755 < /dev/null
  lxc exec "$C" -- bash -c "cat > /etc/systemd/system/can-up.service <<'EOF'
[Unit]
Description=Bring up CAN interfaces

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/can-up

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload && systemctl enable can-up.service" < /dev/null
  if [ "$VIRTUAL" -eq 1 ]; then
    lxc exec "$C" -- touch /etc/can-up.virtual < /dev/null
  else
    lxc exec "$C" -- rm -f /etc/can-up.virtual < /dev/null
  fi
  lxc restart "$C"
  sleep 3
  lxc exec "$C" -- ip -brief link show < /dev/null | grep -E "^($(IFS='|'; echo "${IFACES[*]}"))\b"
  exit 0
fi

if [ "$VIRTUAL" -eq 1 ]; then
  modprobe vcan
  for i in "${IFACES[@]}"; do
    ip link show "$i" &>/dev/null || ip link add dev "$i" type vcan
    ip link set "$i" up
  done
else
  # The arm adapters need gs_usb, which the Intel RT kernel lacks (no-op when the module exists).
  bash "$SCRIPTS/p0c_setup_gs_usb.sh" || echo "WARNING: gs_usb driver setup failed; the arm adapters will not appear as CAN interfaces" >&2
  name_adapters
fi

ip -brief link show | grep -E "^($(IFS='|'; echo "${IFACES[*]}"))\b"
