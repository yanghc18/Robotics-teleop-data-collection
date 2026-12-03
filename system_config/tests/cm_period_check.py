#!/usr/bin/env python3
"""Sample controller_manager statistics and report 1 kHz loop jitter. Needs a running bringup (mock or real)."""
import argparse
import re
import statistics

import rclpy
from pal_statistics_msgs.msg import Statistics, StatisticsNames, StatisticsValues  # noqa: F401
from rclpy.node import Node
from rclpy.qos import DurabilityPolicy, QoSProfile, ReliabilityPolicy


class Collector(Node):
    def __init__(self, pattern):
        super().__init__('cm_period_check')
        self.pattern = re.compile(pattern)
        self.names = []
        self.version = None
        self.series = {}
        qos = QoSProfile(depth=10, reliability=ReliabilityPolicy.RELIABLE, durability=DurabilityPolicy.TRANSIENT_LOCAL)
        self.create_subscription(StatisticsNames, '/controller_manager/statistics/names', self.on_names, qos)
        self.create_subscription(StatisticsValues, '/controller_manager/statistics/values', self.on_values,
                                 QoSProfile(depth=100, reliability=ReliabilityPolicy.BEST_EFFORT))
        self.collecting = False

    def on_names(self, msg):
        self.names, self.version = list(msg.names), msg.names_version

    def on_values(self, msg):
        if not self.collecting or msg.names_version != self.version:
            return
        for name, v in zip(self.names, msg.values):
            if self.pattern.search(name):
                self.series.setdefault(name, []).append(v)


def pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(len(xs) * p))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--secs', type=float, default=120)
    ap.add_argument('--warmup', type=float, default=5)
    ap.add_argument('--pattern', default=r'left_arm_trajectory_controller\.stats/(periodicity|execution_time)/current_value'
                    r'|^controller_manager\.(update_time|total_time)$')
    ap.add_argument('--list', action='store_true', help='print all statistic names and exit')
    a = ap.parse_args()

    rclpy.init()
    n = Collector(a.pattern)
    end = n.get_clock().now().nanoseconds + int(a.warmup * 1e9)
    while rclpy.ok() and n.get_clock().now().nanoseconds < end:
        rclpy.spin_once(n, timeout_sec=0.1)
    if a.list:
        print('\n'.join(n.names))
        return
    n.collecting = True
    end = n.get_clock().now().nanoseconds + int(a.secs * 1e9)
    while rclpy.ok() and n.get_clock().now().nanoseconds < end:
        rclpy.spin_once(n, timeout_sec=0.1)
    if not n.series:
        print('no matching statistics; use --list')
        return
    for name, xs in sorted(n.series.items()):
        if 'periodicity' in name:
            ps = [1000.0 / x for x in xs if x > 0]
            if not ps:
                print(f'{name}: no samples (controller inactive? use mode:=manual)')
                continue
            print(f'{name}: n={len(ps)} period ms mean={statistics.fmean(ps):.4f} std={statistics.pstdev(ps):.4f} '
                  f'p99.9={pct(ps, 0.999):.4f} max={max(ps):.4f} >1.1ms={sum(p > 1.1 for p in ps)}')
        else:
            print(f'{name}: n={len(xs)} mean={statistics.fmean(xs):.2f} p99.9={pct(xs, 0.999):.2f} max={max(xs):.2f}')
    rclpy.shutdown()


if __name__ == '__main__':
    main()
