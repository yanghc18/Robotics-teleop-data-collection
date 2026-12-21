#!/usr/bin/env python3
"""Demo: both arms swing (arm_pose.py loop23) while both hands count 1..5..1 (o6_count.py), started together.

Needs bringup in mode:=manual with real or mock hardware. Defaults give about 34 s of arm motion; use --dry-run first.
"""

import argparse
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.realpath(__file__))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--repeat', type=int, default=8, help='arm loop23 cycles (1..10)')
    parser.add_argument('--arm-speed', type=float, default=1.0, help='fastest arm joint, rad/s (max 1.5)')
    parser.add_argument('--arm-min-time', type=float, default=1.0, help='minimum seconds per arm segment')
    parser.add_argument('--rounds', type=int, default=2, help='hand counting rounds (1-5-1 each, about 11 s)')
    parser.add_argument('--stroke', type=float, default=0.9, help='hand: seconds to reach each gesture')
    parser.add_argument('--hold', type=float, default=0.3, help='hand: seconds to hold each gesture')
    parser.add_argument('--dry-run', action='store_true', help='print the arm trajectory only, do not move')
    args = parser.parse_args()

    arm = [sys.executable, os.path.join(HERE, 'arm_pose.py'), 'loop23', '--repeat', str(args.repeat),
           '--speed', str(args.arm_speed), '--min-time', str(args.arm_min_time)]
    sequence = ','.join(['1,2,3,4,5,4,3,2,1'] * args.rounds)
    hand = [sys.executable, os.path.join(HERE, 'o6_count.py'), '--side', 'both', '--sequence', sequence,
            '--stroke', str(args.stroke), '--hold', str(args.hold)]
    if args.dry_run:
        arm.append('--dry-run')
        return subprocess.call(arm)

    procs = [subprocess.Popen(arm), subprocess.Popen(hand)]
    codes = [p.wait() for p in procs]
    print(f'arm rc={codes[0]}, hand rc={codes[1]}')
    return max(codes)


if __name__ == '__main__':
    sys.exit(main())
