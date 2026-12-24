"""manus_ros2 ManusGlove topics -> /manus/{left,right}_hand (teleop_msgs/HandSkeleton)."""

import rclpy
from manus_ros2_msgs.msg import ManusGlove
from rclpy._rclpy_pybind11 import RCLError
from rclpy.executors import ExternalShutdownException
from rclpy.node import Node
from rclpy.qos import qos_profile_sensor_data
from teleop_msgs.msg import HandSkeleton

from manus_bridge.glove_convert import SIDES, ergonomics_to_angles, normalize_side

GLOVE_TYPE = 'manus_ros2_msgs/msg/ManusGlove'


class ManusBridge(Node):
    def __init__(self):
        super().__init__('manus_bridge')
        self.unit = self.declare_parameter('angle_unit', 'deg').value
        self.pubs = {s: self.create_publisher(HandSkeleton, f'/manus/{s}_hand', qos_profile_sensor_data)
                     for s in SIDES}
        self.subs = {}
        self.create_timer(1.0, self.discover)

    def discover(self):
        for topic, types in self.get_topic_names_and_types():
            if GLOVE_TYPE in types and topic not in self.subs:
                self.subs[topic] = self.create_subscription(
                    ManusGlove, topic, self.on_glove, qos_profile_sensor_data)
                self.get_logger().info(f'listening to {topic}')

    def on_glove(self, msg):
        side = normalize_side(msg.side)
        if side is None:
            return
        out = HandSkeleton(side=side)
        out.header.stamp = self.get_clock().now().to_msg()
        out.joint_names, out.joint_angles = ergonomics_to_angles(
            [e.type for e in msg.ergonomics], [e.value for e in msg.ergonomics], self.unit)
        self.pubs[side].publish(out)


def main():
    rclpy.init()
    node = ManusBridge()
    try:
        rclpy.spin(node)
    except (KeyboardInterrupt, ExternalShutdownException):
        pass
    except RCLError:
        if rclpy.ok():  # a shutdown signal can invalidate the context while spin() is waiting
            raise
    node.destroy_node()
    rclpy.try_shutdown()
