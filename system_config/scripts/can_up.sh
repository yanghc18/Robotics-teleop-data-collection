#!/usr/bin/env bash
# Bring up the CAN interfaces inside the LXD 'control' container (installed there as /usr/local/sbin/can-up by
# can_setup.sh --lxd and run by can-up.service at every container start). Classic CAN 1 Mbps; vcan if /etc/can-up.virtual exists.
for i in arm_r arm_l hand_r hand_l; do
  if [ -f /etc/can-up.virtual ]; then
    ip link show "$i" &>/dev/null || ip link add dev "$i" type vcan
  fi
  ip link show "$i" &>/dev/null || continue
  if ! ip -d link show "$i" | grep -qw vcan; then
    ip link set "$i" down
    ip link set "$i" type can bitrate 1000000
  fi
  ip link set "$i" up
done
