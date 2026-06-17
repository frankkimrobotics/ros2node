#!/usr/bin/env bash
# ros2node :: start a FastDDS Discovery Server (unicast rendezvous point).
#
# Run this ONCE on the always-on PC. Every node that sets
#   export ROS_DISCOVERY_SERVER=<this-host>:11811
# will then find each other without multicast - the only reliable way to
# share topics across Tailscale (which does not route multicast).
#
# Usage: ./run_discovery_server.sh [bind_ip] [port]
set -euo pipefail
BIND_IP="${1:-0.0.0.0}"
PORT="${2:-11811}"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
[[ -f "$REPO_DIR/config/ros2node.env" ]] && source "$REPO_DIR/config/ros2node.env"

if ! command -v fastdds >/dev/null 2>&1; then
  echo "[ros2node] 'fastdds' CLI not found. Activate the ROS env first:" >&2
  echo "             source $REPO_DIR/config/ros2node.env" >&2
  exit 1
fi

echo "[ros2node] starting FastDDS Discovery Server id=0 on ${BIND_IP}:${PORT}"
echo "[ros2node] point peers at: export ROS_DISCOVERY_SERVER=<this-host>:${PORT}"
exec fastdds discovery -i 0 -l "$BIND_IP" -p "$PORT"
