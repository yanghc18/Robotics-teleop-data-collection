#!/usr/bin/env python3
"""Move both arms symmetrically to a named pose with the trajectory controllers (slow by default).

Poses (right arm values; the left arm is mirrored so both arms do the same physical motion):
  action1  arms raised to the sides, upper arms rolled 88 deg, elbows bent 50 deg
  action2  upper arms rolled 80 deg; left J1 swings forward by --left-j1 (60), right J1 joint value --right-j1 (-60: backward)
  action3  upper arms rolled 80 deg; J1 joint values --j1-left (+60) and --j1-right (+60): left backward, right forward
  home     all joints 0 (arms hanging)
  loop23   action2, action3, action2, ... (--repeat cycles, default 3), then home, as one continuous trajectory

The motion time is set by --speed (rad/s of the fastest joint), not by a fixed duration. Run with --dry-run first.
Needs bringup in mode:=manual (trajectory controllers active).
"""

import argparse
import math
import sys

import rclpy
from builtin_interfaces.msg import Duration
from control_msgs.action import FollowJointTrajectory
from rclpy.action import ActionClient
from rclpy.node import Node
from rclpy.qos import qos_profile_sensor_data
from sensor_msgs.msg import JointState
from trajectory_msgs.msg import JointTrajectoryPoint

SIDES = ('left', 'right')
JOINTS = {side: [f'openarm_{side}_joint{i}' for i in range(1, 8)] for side in SIDES}
# Sign of each joint for the left arm so that left and right move the same way (J4 flexes the same way on both).
LEFT_SIGN = [-1, -1, -1, 1, -1, -1, -1]


def pose_action(args):
    right = [0.0, math.radians(args.spread), math.radians(args.j3), math.radians(args.elbow), 0.0, 0.0,
             math.radians(args.j7)]
    return right


def pose_home(args):
    return [0.0] * 7


POSES = ('action1', 'action2', 'action3', 'loop23', 'home')


def build_target(name, args):
    right = pose_home(args) if name == 'home' else pose_action(args)
    target = {'right': right, 'left': [s * v for s, v in zip(LEFT_SIGN, right)]}
    if name == 'action2':
        target['left'][0] = -math.radians(args.left_j1)  # left J1 axis is +Y, so forward is negative
        target['right'][0] = math.radians(args.right_j1)
    elif name == 'action3':
        target['left'][0] = math.radians(args.j1_left)
        target['right'][0] = math.radians(args.j1_right)
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('pose', choices=POSES)
    parser.add_argument('--spread', type=float, default=80.0, help='action1/2: arm raise to the side, deg (J2)')
    parser.add_argument('--elbow', type=float, default=50.0, help='action1/2: elbow bend, deg (J4)')
    parser.add_argument('--j3', type=float, default=None,
                        help='action1/2: upper-arm roll, deg (right arm sign; left is mirrored); default 88 / 80')
    parser.add_argument('--j1-left', type=float, default=60.0, help='action3: left J1 joint value, deg (axis +Y: + is backward)')
    parser.add_argument('--j1-right', type=float, default=60.0, help='action3: right J1 joint value, deg (axis -Y: + is forward)')
    parser.add_argument('--j7', type=float, default=0.0, help='action1/2: wrist roll, deg (right arm sign; left is mirrored)')
    parser.add_argument('--left-j1', type=float, default=60.0, help='action2: left shoulder swing forward, deg')
    parser.add_argument('--right-j1', type=float, default=-60.0, help='action2: right J1 joint value, deg (axis -Y: - is backward)')
    parser.add_argument('--repeat', type=int, default=3, help='loop23: number of action2+action3 cycles')
    parser.add_argument('--speed', type=float, default=0.15, help='speed of the fastest joint, rad/s')
    parser.add_argument('--min-time', type=float, default=4.0)
    parser.add_argument('--dry-run', action='store_true')
    args = parser.parse_args()
    if args.j3 is None:
        args.j3 = 80.0 if args.pose in ('action2', 'action3', 'loop23') else 88.0

    if not 0.0 <= args.spread <= 90.0 or not 0.0 <= args.elbow <= 60.0:
        parser.error('--spread must be 0..90 and --elbow 0..60 degrees')
    if abs(args.j3) > 88.0 or abs(args.j7) > 88.0:
        parser.error('--j3 and --j7 must be within +-88 degrees (mechanical stop at +-90)')
    if not 0.0 < args.speed <= 1.5:
        parser.error('--speed must be in (0, 1.5] rad/s')
    if not 0.0 <= args.left_j1 <= 60.0:
        parser.error('--left-j1 must be 0..60 degrees')
    if not -60.0 <= args.right_j1 <= 60.0:
        parser.error('--right-j1 must be -60..60 degrees')
    if not -60.0 <= args.j1_left <= 60.0 or not -60.0 <= args.j1_right <= 60.0:
        parser.error('--j1-left and --j1-right must be -60..60 degrees')
    if not 1 <= args.repeat <= 10:
        parser.error('--repeat must be 1..10')

    names = ['action2', 'action3'] * args.repeat + ['home'] if args.pose == 'loop23' else [args.pose]
    waypoints = [build_target(n, args) for n in names]

    rclpy.init()
    node = Node('arm_pose')
    current = {}
    node.create_subscription(JointState, '/joint_states', lambda m: current.update(zip(m.name, m.position)),
                             qos_profile_sensor_data)
    while not all(j in current for s in SIDES for j in JOINTS[s]):
        rclpy.spin_once(node, timeout_sec=0.1)

    prev = {s: [current[j] for j in JOINTS[s]] for s in SIDES}
    points = {s: [] for s in SIDES}
    t = 0.0
    for name, wp in zip(names, waypoints):
        delta = {s: [a - b for a, b in zip(wp[s], prev[s])] for s in SIDES}
        peak = max(abs(d) for s in SIDES for d in delta[s])
        seg = max(args.min_time, peak / args.speed)
        t += seg
        for s in SIDES:
            points[s].append((wp[s], t))
            print(f'{name} {s:5s} target deg: ' + ' '.join(f'{math.degrees(v):7.1f}' for v in wp[s]))
        print(f'{name}: segment {seg:.1f} s (fastest joint {peak / seg:.3f} rad/s), t = {t:.1f} s')
        prev = wp
    if args.dry_run:
        return 0

    futures = []
    for s in SIDES:
        ac = ActionClient(node, FollowJointTrajectory, f'/{s}_arm_trajectory_controller/follow_joint_trajectory')
        if not ac.wait_for_server(timeout_sec=5.0):
            print(f'{s}_arm_trajectory_controller not available (bringup mode:=manual?)')
            return 1
        goal = FollowJointTrajectory.Goal()
        goal.trajectory.joint_names = JOINTS[s]
        # Zero velocity at every waypoint (J1 reverses there); a single target needs no velocities.
        vel = [0.0] * 7 if len(points[s]) > 1 else []
        goal.trajectory.points = [JointTrajectoryPoint(
            positions=pos, velocities=vel, time_from_start=Duration(sec=int(tt), nanosec=int((tt - int(tt)) * 1e9)))
            for pos, tt in points[s]]
        futures.append(ac.send_goal_async(goal))
    for f in futures:
        rclpy.spin_until_future_complete(node, f)
        if not f.result().accepted:
            print('goal rejected')
            return 1
    for f in futures:
        res = f.result().get_result_async()
        rclpy.spin_until_future_complete(node, res)
        if res.result().result.error_code != 0:
            print(f'trajectory failed: {res.result().result.error_string}')
            return 1
    print(f'{args.pose} pose reached')
    rclpy.shutdown()
    return 0


if __name__ == '__main__':
    sys.exit(main())
