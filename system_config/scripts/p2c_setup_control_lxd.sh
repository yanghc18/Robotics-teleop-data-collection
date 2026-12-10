#!/usr/bin/env bash
# P2c: build the control workspace (ros2_control, OpenARM / O6 drivers, safety monitor, bringup) inside the LXD 'control'
# container and let it use the isolated RT core.
# Run on PTL from the repo root after P1: sudo bash system_config/scripts/p2c_setup_control_lxd.sh
# Re-run after changing the sources: our packages are copied fresh, upstream clones in the container are kept.
# CONTROL_CPUS must contain 0..N for the cpu_affinity N set in controllers.yaml (ros2_control rejects a core number
# >= the CPU count it sees); default 0-3 for the RT thread on core 3.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPTS/../.." && pwd)"
C=control
CONTROL_CPUS="${CONTROL_CPUS:-0-3}"
# GUI-only exec dependencies; the container is headless (Gazebo / ros_gz is installed because openarm_description needs it).
SKIP_KEYS="rviz2 rqt_joint_trajectory_controller"
# Only what the bringup needs; the upstream repos also hold Gazebo / MoveIt packages with very large dependencies.
TARGETS="openarm_o6_bringup teleop_safety"
WS=/root/control_ws

log() { echo -e "\n=== $* ==="; }
in_c() { lxc exec "$C" -- bash -c "set -a; . /etc/environment; set +a; $1" < /dev/null; }

lxc info "$C" >/dev/null 2>&1 || { echo "container '$C' missing: run sudo -E ONLY=control bash $SCRIPTS/p1_setup_lxd.sh" >&2; exit 1; }
[ "$(lxc info "$C" | awk '/^Status:/ {print $2}')" = RUNNING ] || lxc start "$C"
lxc exec "$C" -- cloud-init status --wait >/dev/null 2>&1 || true

log "Grant CPUs $CONTROL_CPUS to $C (LXD excludes isolcpus cores by default)"
bash "$SCRIPTS/lxd_pin_cpuset.sh" "$C=$CONTROL_CPUS"

log "Build tools in $C"
in_c "DEBIAN_FRONTEND=noninteractive apt-get install -y -q git build-essential can-utils iproute2 \
  python3-colcon-common-extensions python3-rosdep python3-vcstool ros-jazzy-ros2controlcli >/dev/null
[ -f /etc/ros/rosdep/sources.list.d/20-default.list ] || rosdep init
rosdep update >/dev/null"

log "Copy sources"
in_c "mkdir -p $WS/src/teleop $WS/third_party && rm -rf $WS/src/description $WS/src/hardware $WS/src/teleop/* $WS/*.repos"
lxc file push -r "$REPO/ros2_ws/src/description" "$C$WS/src/" < /dev/null
lxc file push -r "$REPO/ros2_ws/src/hardware" "$C$WS/src/" < /dev/null
for p in teleop_msgs teleop_safety; do
  lxc file push -r "$REPO/ros2_ws/src/teleop/$p" "$C$WS/src/teleop/" < /dev/null
done
lxc file push "$REPO/ros2_ws/upstream.repos" "$REPO/ros2_ws/third_party.repos" "$C$WS/" < /dev/null
# Files from the GitHub API keep no exec bit; ros2 run needs it on the scripts.
in_c "chmod +x $WS/src/hardware/*/scripts/*.py $WS/src/teleop/*/scripts/*.py 2>/dev/null || true"

log "Upstream sources"
in_c "cd $WS && touch third_party/COLCON_IGNORE \
  && vcs import --skip-existing src < upstream.repos && vcs import --skip-existing third_party < third_party.repos"

log "rosdep + colcon build"
in_c "cd $WS && source /opt/ros/jazzy/setup.bash \
  && PKG_PATHS=\$(colcon list --packages-up-to $TARGETS -p | tr '\n' ' ') \
  && rosdep install --from-paths \$PKG_PATHS --ignore-src -y -r --skip-keys '$SKIP_KEYS' \
  && colcon build --packages-up-to $TARGETS --symlink-install --cmake-args -DCMAKE_BUILD_TYPE=Release"
in_c "grep -q control_ws/install /root/.bashrc || echo 'source $WS/install/setup.bash' >> /root/.bashrc"

log "Check"
in_c "source $WS/install/setup.bash && ros2 pkg prefix openarm_o6_bringup && ulimit -r && python3 -c 'import os; print(\"CPUs visible:\", len(os.sched_getaffinity(0)))'"

lxc snapshot "$C" p2c-control --reuse < /dev/null
echo "Control workspace ready in $C (not started automatically):"
echo "  sudo lxc exec $C -- bash -ic 'ros2 launch openarm_o6_bringup bringup.launch.py mode:=teleop'"
