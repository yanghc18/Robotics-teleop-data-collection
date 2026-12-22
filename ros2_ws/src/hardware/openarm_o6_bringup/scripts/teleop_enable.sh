#!/usr/bin/env bash
# Hand the arms and hands over to teleop_safety (forward controllers) or take them back (trajectory controllers).
# Run inside the `control` container, with bringup.launch.py running in mode:=manual (real or mock hardware).
#
#   teleop_enable.sh enable [--no-ready]   go_ready.py, switch to the forward controllers, start safety_monitor_node
#   teleop_enable.sh disable               stop safety_monitor_node, switch back to the trajectory controllers
#
# --dry-run prints the commands without running them. An external retargeter then drives the robot by publishing
# teleop_msgs/TeleopAction on /teleop_action; teleop_safety limits it and writes the forward controllers.
set -euo pipefail

TRAJECTORY=(left_arm_trajectory_controller right_arm_trajectory_controller
            left_hand_trajectory_controller right_hand_trajectory_controller)
FORWARD=(left_arm_controller right_arm_controller left_gripper_controller right_gripper_controller)

action=${1:-}
shift || true
ready=1
dry=0
for arg in "$@"; do
  case $arg in
    --no-ready) ready=0 ;;
    --dry-run) dry=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

run() {
  echo "+ $*"
  [ "$dry" = 1 ] || "$@"
}

is_active() {
  ros2 control list_controllers | awk -v n="$1" '$1 == n && $NF == "active" { found = 1 } END { exit !found }'
}

# $1 = controllers to stop, $2 = controllers to start (space separated). Only the ones that are not yet in place are
# switched, and a controller that cannot be switched (e.g. its hardware component is down) does not stop the others.
switch_controllers() {
  local stop=() start=() c
  for c in $1; do if is_active "$c"; then stop+=("$c"); fi; done
  for c in $2; do if ! is_active "$c"; then start+=("$c"); fi; done
  local args=()
  [ ${#stop[@]} -eq 0 ] || args+=(--deactivate "${stop[@]}")
  [ ${#start[@]} -eq 0 ] || args+=(--activate "${start[@]}")
  if [ ${#args[@]} -eq 0 ]; then
    echo "controllers already in place"
  else
    run ros2 control switch_controllers "${args[@]}"
  fi
}

safety_running() { pgrep -f '[s]afety_monitor_node' > /dev/null; }

case $action in
  enable)
    # The arms must be at the ready pose before the forward controllers take over, and go_ready needs the
    # trajectory controllers.
    [ "$ready" = 0 ] || run ros2 run openarm_o6_bringup go_ready.py
    switch_controllers "${TRAJECTORY[*]}" "${FORWARD[*]}"
    if safety_running; then
      echo "safety_monitor_node is already running"
    else
      config="$(ros2 pkg prefix teleop_safety)/share/teleop_safety/config/safety.yaml"
      echo "+ ros2 run teleop_safety safety_monitor_node --ros-args --params-file $config (log: /tmp/safety_monitor.log)"
      [ "$dry" = 1 ] || setsid nohup ros2 run teleop_safety safety_monitor_node \
        --ros-args --params-file "$config" > /tmp/safety_monitor.log 2>&1 < /dev/null &
    fi
    ;;
  disable)
    run pkill -f '[s]afety_monitor_node' || true
    switch_controllers "${FORWARD[*]}" "${TRAJECTORY[*]}"
    ;;
  *)
    echo "usage: $0 enable [--no-ready] | disable  [--dry-run]" >&2
    exit 2
    ;;
esac

[ "$dry" = 1 ] || ros2 control list_controllers | grep -E 'arm_controller|gripper_controller|trajectory'
