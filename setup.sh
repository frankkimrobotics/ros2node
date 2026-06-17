#!/usr/bin/env bash
# ros2node :: cross-platform ROS 2 node setup
#
# One script that prepares a machine to act as a ROS 2 "node" peer that shares
# topics and a synchronized clock with the other machines in the fleet.
#
# Supported targets:
#   - ubuntu      : x86_64 Ubuntu Linux            (uses apt ROS if present, else RoboStack)
#   - dgxspark    : arm64 Linux (NVIDIA DGX Spark) (RoboStack/conda)
#   - raspi       : Raspberry Pi (arm64 Linux)     (uses apt ROS if present, else RoboStack)
#   - macos       : macOS (Intel or Apple Silicon) (RoboStack/conda)
#
# Usage:
#   ./setup.sh [options]
#
# Options:
#   --domain-id N            ROS_DOMAIN_ID (default: 42)
#   --rmw NAME               RMW implementation (default: rmw_fastrtps_cpp)
#   --ros-distro NAME        ROS 2 distro for RoboStack installs (default: humble)
#   --discovery-server HOST:PORT
#                            Use a FastDDS Discovery Server (unicast) instead of
#                            LAN multicast. Needed when peers are reachable only
#                            over Tailscale. Example: 100.101.70.90:11811
#   --ntp-server HOST        Time master to sync to (default: 100.101.70.90, the
#                            always-on PC over Tailscale). Pass "" to skip the
#                            client config.
#   --ntp-master             Configure THIS machine to *serve* time to the fleet
#                            (run this on the time master only).
#   --no-clock-sync          Skip all NTP/chrony configuration.
#   --no-install             Only write config + env, do not install ROS 2.
#   -h | --help              Show this help.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# defaults
# ---------------------------------------------------------------------------
DOMAIN_ID=42
RMW=rmw_fastrtps_cpp
ROS_DISTRO_REQ=humble
DISCOVERY_SERVER=""
NTP_SERVER="100.101.70.90"   # this PC (lisc-frank) over Tailscale
NTP_MASTER=0
DO_CLOCK_SYNC=1
DO_INSTALL=1
CONDA_ENV=ros2node

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log()  { printf '\033[1;36m[ros2node]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[ros2node][warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[ros2node][error]\033[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# args
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain-id)        DOMAIN_ID="$2"; shift 2;;
    --rmw)              RMW="$2"; shift 2;;
    --ros-distro)       ROS_DISTRO_REQ="$2"; shift 2;;
    --discovery-server) DISCOVERY_SERVER="$2"; shift 2;;
    --ntp-server)       NTP_SERVER="$2"; shift 2;;
    --ntp-master)       NTP_MASTER=1; shift;;
    --no-clock-sync)    DO_CLOCK_SYNC=0; shift;;
    --no-install)       DO_INSTALL=0; shift;;
    -h|--help)          sed -n '2,40p' "${BASH_SOURCE[0]}"; exit 0;;
    *) die "unknown option: $1 (try --help)";;
  esac
done

# ---------------------------------------------------------------------------
# platform detection
# ---------------------------------------------------------------------------
detect_platform() {
  local os arch model
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os" in
    Darwin) echo "macos"; return;;
    Linux)  : ;;
    *) die "unsupported OS: $os";;
  esac
  # Linux: distinguish raspi / dgxspark / generic
  model=""
  [[ -r /proc/device-tree/model ]] && model="$(tr -d '\0' </proc/device-tree/model 2>/dev/null || true)"
  if [[ "$model" == *"Raspberry Pi"* ]]; then echo "raspi"; return; fi
  case "$arch" in
    aarch64|arm64)
      if [[ "$model" == *"NVIDIA"* || "$model" == *"Spark"* ]] || grep -qi nvidia /proc/cpuinfo 2>/dev/null; then
        echo "dgxspark"
      else
        echo "arm64linux"
      fi
      ;;
    x86_64|amd64) echo "ubuntu";;
    *) die "unsupported Linux arch: $arch";;
  esac
}

PLATFORM="$(detect_platform)"
log "detected platform: $PLATFORM ($(uname -s) $(uname -m))"

# ---------------------------------------------------------------------------
# locate or install ROS 2
# ---------------------------------------------------------------------------
ROS_SETUP_CMD=""      # command to source the chosen ROS env, recorded into env file

find_native_ros() {
  local s="/opt/ros/${ROS_DISTRO_REQ}/setup.bash"
  [[ -f "$s" ]] && { echo "$s"; return 0; }
  # fall back to any installed distro
  local d
  for d in /opt/ros/*/setup.bash; do
    [[ -f "$d" ]] && { echo "$d"; return 0; }
  done
  return 1
}

ensure_miniforge() {
  if command -v conda >/dev/null 2>&1; then return 0; fi
  if [[ -d "$HOME/miniconda3" ]]; then
    # mycobot_mpc already uses ~/miniconda3
    # shellcheck disable=SC1091
    source "$HOME/miniconda3/etc/profile.d/conda.sh"; return 0
  fi
  log "installing Miniforge (conda/mamba)..."
  local mf_os mf_arch url tmp
  case "$PLATFORM" in
    macos) mf_os="MacOSX";;
    *)     mf_os="Linux";;
  esac
  mf_arch="$(uname -m)"; [[ "$mf_arch" == "amd64" ]] && mf_arch="x86_64"
  url="https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-${mf_os}-${mf_arch}.sh"
  tmp="$(mktemp)"
  curl -fsSL "$url" -o "$tmp" || die "failed to download Miniforge from $url"
  bash "$tmp" -b -p "$HOME/miniforge3"
  rm -f "$tmp"
  # shellcheck disable=SC1091
  source "$HOME/miniforge3/etc/profile.d/conda.sh"
}

install_robostack() {
  ensure_miniforge
  # shellcheck disable=SC1091
  source "$(conda info --base)/etc/profile.d/conda.sh"
  local mamba="conda"
  command -v mamba >/dev/null 2>&1 && mamba="mamba"
  if ! conda env list | grep -qE "^\s*${CONDA_ENV}\s"; then
    log "creating conda env '${CONDA_ENV}' with RoboStack ros-${ROS_DISTRO_REQ}-desktop ..."
    "$mamba" create -y -n "$CONDA_ENV" \
      -c conda-forge -c robostack-staging \
      "ros-${ROS_DISTRO_REQ}-desktop" \
      "ros-${ROS_DISTRO_REQ}-rmw-fastrtps-cpp" \
      colcon-common-extensions compilers cmake pkg-config make ninja \
      || die "RoboStack env creation failed"
  else
    log "conda env '${CONDA_ENV}' already exists - reusing"
  fi
  ROS_SETUP_CMD="source \"\$(conda info --base)/etc/profile.d/conda.sh\" && conda activate ${CONDA_ENV}"
}

setup_ros() {
  if [[ "$DO_INSTALL" -eq 0 ]]; then
    log "--no-install: skipping ROS 2 installation"
  fi
  case "$PLATFORM" in
    ubuntu|raspi|arm64linux|dgxspark)
      if native="$(find_native_ros)"; then
        log "using native (apt) ROS at: $native"
        ROS_SETUP_CMD="source \"$native\""
        return
      fi
      [[ "$DO_INSTALL" -eq 1 ]] && install_robostack
      ;;
    macos)
      [[ "$DO_INSTALL" -eq 1 ]] && install_robostack
      ;;
  esac
  [[ -z "$ROS_SETUP_CMD" ]] && ROS_SETUP_CMD="# TODO: no ROS 2 found - re-run without --no-install"
}

setup_ros

# ---------------------------------------------------------------------------
# clock synchronization (chrony on Linux, sntp on macOS)
# ---------------------------------------------------------------------------
setup_clock_linux() {
  if ! command -v chronyc >/dev/null 2>&1; then
    log "installing chrony ..."
    if command -v apt-get >/dev/null 2>&1; then
      sudo apt-get update -y && sudo apt-get install -y chrony
    else
      warn "no apt-get; install chrony manually"; return
    fi
  fi
  if [[ "$NTP_MASTER" -eq 1 ]]; then
    log "configuring this machine as the fleet time MASTER (chrony server)"
    sudo cp "$REPO_DIR/config/chrony-master.conf" /etc/chrony/conf.d/ros2node.conf 2>/dev/null \
      || sudo cp "$REPO_DIR/config/chrony-master.conf" /etc/chrony.d/ros2node.conf
  elif [[ -n "$NTP_SERVER" ]]; then
    log "configuring chrony to sync to time master: $NTP_SERVER"
    local conf; conf="$(mktemp)"
    sed "s/__NTP_SERVER__/$NTP_SERVER/" "$REPO_DIR/config/chrony-client.conf" > "$conf"
    sudo cp "$conf" /etc/chrony/conf.d/ros2node.conf 2>/dev/null \
      || sudo cp "$conf" /etc/chrony.d/ros2node.conf
    rm -f "$conf"
  fi
  sudo systemctl restart chrony 2>/dev/null || sudo systemctl restart chronyd 2>/dev/null || true
  log "chrony status:"; chronyc sources 2>/dev/null || true
}

setup_clock_macos() {
  [[ -z "$NTP_SERVER" ]] && return
  log "configuring macOS to sync time to: $NTP_SERVER"
  sudo systemsetup -setnetworktimeserver "$NTP_SERVER" 2>/dev/null || \
    warn "systemsetup failed (needs sudo / Full Disk Access)"
  sudo systemsetup -setusingnetworktime on 2>/dev/null || true
  sudo sntp -sS "$NTP_SERVER" 2>/dev/null || warn "one-shot sntp sync failed"
}

if [[ "$DO_CLOCK_SYNC" -eq 1 ]]; then
  case "$PLATFORM" in
    macos) setup_clock_macos;;
    *)     setup_clock_linux;;
  esac
else
  log "--no-clock-sync: skipping time synchronization"
fi

# ---------------------------------------------------------------------------
# write the environment file (source this in every shell / from .bashrc)
# ---------------------------------------------------------------------------
ENV_FILE="$REPO_DIR/config/ros2node.env"
log "writing environment file: $ENV_FILE"

{
  echo "# ros2node environment - generated by setup.sh for platform: $PLATFORM"
  echo "# source this file before running any node:  source $ENV_FILE"
  echo ""
  echo "# 1) activate ROS 2"
  echo "$ROS_SETUP_CMD"
  echo ""
  echo "# 2) shared-topic configuration (must match on every machine)"
  echo "export ROS_DOMAIN_ID=$DOMAIN_ID"
  echo "export RMW_IMPLEMENTATION=$RMW"
  if [[ -n "$DISCOVERY_SERVER" ]]; then
    echo ""
    echo "# 3) cross-network discovery (unicast) - required over Tailscale"
    echo "export ROS_DISCOVERY_SERVER=$DISCOVERY_SERVER"
    echo "# Tailscale MTU is 1280; large messages will fragment."
  else
    echo ""
    echo "# 3) LAN discovery: default multicast (works on a shared subnet only)"
    echo "export ROS_AUTOMATIC_DISCOVERY_RANGE=SUBNET"
    echo "# To include peers reachable only over Tailscale, re-run setup.sh with"
    echo "#   --discovery-server $NTP_SERVER:11811   and start the server with scripts/run_discovery_server.sh"
  fi
} > "$ENV_FILE"

log "done."
cat <<EOF

==========================================================================
 ros2node is configured for: $PLATFORM
==========================================================================
 Next steps (on THIS machine):

   1) Load the environment:
        source $ENV_FILE

   2) Bring this machine up as a fleet node (shared topic + clock report):
        python3 $REPO_DIR/nodes/ros2node_demo.py

   3) Verify shared topics with another machine:
        ros2 topic list
        ros2 topic echo /ros2node/heartbeat

 Repeat setup.sh on the Pi, the DGX Spark, and the Mac with the SAME
 --domain-id ($DOMAIN_ID). Use --discovery-server for any peer that is only
 reachable over Tailscale, and start the server once with:
        $REPO_DIR/scripts/run_discovery_server.sh
==========================================================================
EOF
