#!/usr/bin/env python3
"""Show the finger-counting gestures 1..5 on the O6 hand(s) with the hand trajectory controllers.

One multi-point trajectory per hand: each gesture is reached in --stroke seconds and held for --hold seconds.
A full finger stroke takes the O6 about 1 s at its maximum speed, so --stroke below ~0.8 s is not reached.
The speed itself is set by the driver (`speed` / `torque` in linker_o6.ros2_control.xacro).
"""

import argparse
import sys

import rclpy
from builtin_interfaces.msg import Duration
from control_msgs.action import FollowJointTrajectory
from rclpy.action import ActionClient
from rclpy.node import Node
from trajectory_msgs.msg import JointTrajectoryPoint

JOINTS = ['thumb_cmc_yaw', 'thumb_cmc_pitch', 'index_mcp_pitch', 'middle_mcp_pitch', 'ring_mcp_pitch',
          'pinky_mcp_pitch']
THUMB_FOLDED = [0.9, 0.4]  # thumb_cmc_yaw, thumb_cmc_pitch [rad]
EXTENDED = {1: 'index', 2: 'index middle', 3: 'index middle ring', 4: 'index middle ring pinky',
            5: 'index middle ring pinky'}


def pose(number, curl):
    thumb = [0.0, 0.0] if number == 5 else THUMB_FOLDED
    fingers = [0.0 if name in EXTENDED[number].split() else curl for name in ('index', 'middle', 'ring', 'pinky')]
    return thumb + fingers


def dur(t):
    return Duration(sec=int(t), nanosec=int(round((t - int(t)) * 1e9)))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--side', choices=['left', 'right', 'both'], default='left')
    parser.add_argument('--sequence', default='1,2,3,4,5', help='gestures to show, e.g. 1,2,3,4,5 or 5,4,3,2,1')
    parser.add_argument('--stroke', type=float, default=0.9, help='seconds to reach each gesture')
    parser.add_argument('--hold', type=float, default=0.4, help='seconds to hold each gesture')
    parser.add_argument('--curl', type=float, default=1.2, help='bent finger angle [rad], 1.6 = fully closed')
    args = parser.parse_args()
    numbers = [int(n) for n in args.sequence.split(',')]
    if any(n not in EXTENDED for n in numbers):
        parser.error('gestures must be 1..5')

    rclpy.init()
    node = Node('o6_count')
    sides = ['left', 'right'] if args.side == 'both' else [args.side]
    pending = []
    for side in sides:
        prefix = 'lh_' if side == 'left' else 'rh_'
        client = ActionClient(node, FollowJointTrajectory, f'/{side}_hand_trajectory_controller/follow_joint_trajectory')
        if not client.wait_for_server(timeout_sec=5.0):
            print(f'{side}_hand_trajectory_controller not available (is it active?)')
            return 1
        goal = FollowJointTrajectory.Goal()
        goal.trajectory.joint_names = [prefix + j for j in JOINTS]
        t = 0.0
        for n in numbers:
            for step in (args.stroke, args.hold):
                t += step
                goal.trajectory.points.append(JointTrajectoryPoint(positions=pose(n, args.curl), time_from_start=dur(t)))
        pending.append(client.send_goal_async(goal))

    for fut in pending:
        rclpy.spin_until_future_complete(node, fut)
        handle = fut.result()
        if not handle.accepted:
            print('goal rejected')
            return 1
        res = handle.get_result_async()
        rclpy.spin_until_future_complete(node, res)
        if res.result().result.error_code != 0:
            print(f'trajectory failed: {res.result().result.error_string}')
            return 1
    print('done: ' + ' '.join(str(n) for n in numbers))
    rclpy.shutdown()
    return 0


if __name__ == '__main__':
    sys.exit(main())
