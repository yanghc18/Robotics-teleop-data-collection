#!/usr/bin/env bash
# Provision a new PTL with the whole host setup.
# Default (Docker): P0 platform -> P1d Docker engine + host settings -> P2d build the images (control, teleop,
# perception-ai, data) -> P4b XRoboToolkit PC Service. See docs/docker.md.
# LEGACY_LXD=1 (previous LXD stack): P0 -> P1 LXD + DDS -> P2c control container -> P4 teleop container -> P4b
# -> P4c RSUSB librealsense in perception-ai. The optional host ROS 2 workspace (P2) is only built with HOST_WS=1.
# Run as the normal user from the repo root (needs sudo):
#   [PROXY=http://host:port NO_PROXY_EXTRA=<subnets>] [LEGACY_LXD=1] [HOST_WS=1] bash system_config/scripts/setup_ptl.sh [--from <step>]
# Steps: p0 p1d p2d p4b (Docker) or p0 p1 p2 p2c p4 p4b p4c (LXD).
# Each step is idempotent; after a failure, fix the cause and re-run with --from <step>.
set -eo pipefail

SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPTS/../.." && pwd)"
FROM=p0
[ "${1:-}" = "--from" ] && FROM="${2:?--from needs a step name}"

run_step() {
  local step="$1"; shift
  [[ "$step" < "$FROM" ]] && { echo "--- skip $step"; return; }
  echo -e "\n######## $step: $* (log: ~/setup_$step.log)"
  "$@" 2>&1 | tee ~/"setup_$step.log"
}

chmod +x "$SCRIPTS"/*.sh
run_step p0 "$SCRIPTS/p0_setup_platform.sh"
# Later steps read the proxy from the environment written by P0.
set -a; . /etc/environment; set +a

if [ "${LEGACY_LXD:-0}" != 1 ]; then
  run_step p1d sudo -E bash "$SCRIPTS/p1d_setup_docker.sh"
  # The docker group is not active in this shell yet.
  run_step p2d sudo docker compose --project-directory "$REPO/docker" -f "$REPO/docker/compose.yaml" build
  run_step p4b "$SCRIPTS/p4b_setup_xrt_service.sh"
  cat <<'EOF'

Host setup done (Docker). Remaining manual steps:
  1. Re-login (groups: render, docker).
  2. RT kernel: bash system_config/scripts/p0b_setup_rt_kernel.sh, then reboot; afterwards
     sudo bash system_config/scripts/p0c_setup_gs_usb.sh (gs_usb driver for the arm adapters) and
     sudo -E bash system_config/scripts/p1d_setup_docker.sh again (CONTROL_CPUS follows the isolated core).
  3. CAN adapters on the host: sudo bash system_config/scripts/can_setup.sh   (--virtual for vcan without hardware)
  4. MANUS gloves: set COMPOSE_FILE and MANUS_SDK_DIR in docker/.env, then docker compose build teleop.
  5. cd docker && docker compose up -d   (containers start idle; see docs/docker.md for the run commands)
EOF
  exit 0
fi

run_step p1 sudo -E "$SCRIPTS/p1_setup_lxd.sh"
if [ "${HOST_WS:-0}" = 1 ]; then
  run_step p2 "$SCRIPTS/p2_setup_ws.sh"
else
  echo "--- skip p2 (host workspace; HOST_WS=1 builds it)"
fi
run_step p2c sudo bash "$SCRIPTS/p2c_setup_control_lxd.sh"
run_step p4 sudo bash "$SCRIPTS/p4_setup_teleop_lxd.sh"
run_step p4b "$SCRIPTS/p4b_setup_xrt_service.sh"
run_step p4c "$SCRIPTS/p4c_setup_rsusb.sh"

cat <<'EOF'

Host setup done. Remaining manual steps:
  1. Re-login (groups: render, lxd).
  2. CAN adapters: sudo ./system_config/scripts/can_setup.sh --lxd   (plug in arm_r, arm_l, hand_r, hand_l when asked;
     --virtual --lxd for vcan without hardware). Real adapters also run p0c_setup_gs_usb.sh (gs_usb DKMS driver for the
     arm adapters; needs internet and the RT kernel running, so do it after the RT kernel step).
  3. Optional: restore LXD containers / data from the old PTL (see docs/setup_steps.md, "Migrating to a new PTL").
  4. Before real hardware: RT kernel, bash system_config/scripts/p0b_setup_rt_kernel.sh, then reboot (the control
     container needs the same core numbers as ISOL_CPUS / cpu_affinity; see CONTROL_CPUS in p2c_setup_control_lxd.sh).
EOF
