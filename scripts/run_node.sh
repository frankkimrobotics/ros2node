#!/usr/bin/env bash
# ros2node :: convenience launcher - load env then start the heartbeat node.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$REPO_DIR/config/ros2node.env"
exec python3 "$REPO_DIR/nodes/ros2node_demo.py"
