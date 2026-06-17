#!/usr/bin/env python3
"""ros2node_demo :: a fleet heartbeat node.

Every machine runs one of these. Each node:
  * PUBLISHES a stamped heartbeat to the shared topic /ros2node/heartbeat
  * SUBSCRIBES to the same topic and prints, for every *other* machine, the
    delta between the message's stamp and local receive time.

If the fleet clocks are synchronized (chrony/NTP via setup.sh) that delta is
just network latency (sub-ms on LAN, a few ms over Tailscale). A large or
drifting delta means clocks are NOT in sync.

Run:  python3 ros2node_demo.py
(after `source config/ros2node.env`)
"""
import os
import socket

import rclpy
from rclpy.executors import ExternalShutdownException
from rclpy.node import Node
from rclpy.qos import QoSProfile, ReliabilityPolicy, HistoryPolicy
from std_msgs.msg import Header

TOPIC = "/ros2node/heartbeat"
# Identity defaults to the machine hostname; override with ROS2NODE_NAME
# (useful for running several peers on one box during testing).
HOST = os.environ.get("ROS2NODE_NAME") or socket.gethostname()


class Ros2NodePeer(Node):
    def __init__(self) -> None:
        super().__init__(f"ros2node_{HOST.replace('-', '_')}")
        qos = QoSProfile(
            reliability=ReliabilityPolicy.BEST_EFFORT,  # low-latency, drop-old
            history=HistoryPolicy.KEEP_LAST,
            depth=10,
        )
        self.pub = self.create_publisher(Header, TOPIC, qos)
        self.create_subscription(Header, TOPIC, self._on_beat, qos)
        self.create_timer(0.2, self._tick)  # 5 Hz
        self.get_logger().info(
            f"ros2node peer '{HOST}' up. Publishing/subscribing {TOPIC}."
        )

    def _tick(self) -> None:
        msg = Header()
        msg.stamp = self.get_clock().now().to_msg()
        msg.frame_id = HOST  # identify the sender
        self.pub.publish(msg)

    def _on_beat(self, msg: Header) -> None:
        if msg.frame_id == HOST:
            return  # ignore our own heartbeat
        now = self.get_clock().now().to_msg()
        sent = msg.stamp.sec + msg.stamp.nanosec * 1e-9
        recv = now.sec + now.nanosec * 1e-9
        delta_ms = (recv - sent) * 1e3
        self.get_logger().info(
            f"from {msg.frame_id:<16} clock+net delta = {delta_ms:8.2f} ms"
        )


def main() -> None:
    rclpy.init()
    node = Ros2NodePeer()
    try:
        rclpy.spin(node)
    except (KeyboardInterrupt, ExternalShutdownException):
        pass
    finally:
        node.destroy_node()
        if rclpy.ok():
            rclpy.shutdown()


if __name__ == "__main__":
    main()
