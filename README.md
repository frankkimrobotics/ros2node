# ros2node

Turn any machine into a **ROS 2 fleet peer** that shares **topics** and a
**synchronized clock** with the rest of the fleet — with one script.

Targets: **Ubuntu (x86_64)**, **arm64 Linux / NVIDIA DGX Spark**,
**Raspberry Pi**, and **macOS**.

## Why one script for four platforms

macOS has no official binary ROS 2, so the only path that is identical on all
four targets is **RoboStack** (ROS 2 from conda-forge). On Linux machines that
already have apt-installed ROS (`/opt/ros/humble`), `setup.sh` reuses it
instead of installing again. Everything else (clock sync, discovery, env) is
the same everywhere.

## Quick start

On **every** machine:

```bash
git clone <this-repo> ros2node && cd ros2node

# LAN peers (same subnet, e.g. this PC + the Pi on 10.0.0.x):
./setup.sh --domain-id 42

# Time master (run on the always-on PC only):
./setup.sh --domain-id 42 --ntp-master

# A peer reachable only over Tailscale (e.g. the DGX Spark):
./setup.sh --domain-id 42 --discovery-server 100.101.70.90:11811

source config/ros2node.env
python3 nodes/ros2node_demo.py
```

You should see each machine print the clock+network delta to every other
machine. On a synced LAN that's sub-millisecond; over Tailscale a few ms.

## How the two "shared" pieces work

### Shared topics (discovery)
ROS 2's default discovery uses **UDP multicast**, which works on a shared LAN
but **not over Tailscale** (a unicast-only overlay, MTU 1280). So:

| Scenario | Mode | Flag |
|----------|------|------|
| Same subnet (PC ↔ Pi) | multicast | *(default)* |
| Across Tailscale (DGX Spark, remote) | FastDDS Discovery Server (unicast) | `--discovery-server HOST:11811` |

Start the server once on the always-on PC:
```bash
./scripts/run_discovery_server.sh
```

All peers must share the same `ROS_DOMAIN_ID` and `RMW_IMPLEMENTATION`.

### Shared clock (time sync)
`setup.sh` configures **chrony** (Linux) / **sntp** (macOS) so every machine
tracks one **time master** — by default this PC over its Tailscale IP
(`100.101.70.90`), so it works on any network.

* On the master:  `./setup.sh --ntp-master`
* On every other: `./setup.sh --ntp-server 100.101.70.90` (this is the default)

`ros2node_demo.py` continuously reports the stamp-vs-receive delta so you can
*see* whether the clocks are actually in sync. For sub-millisecond sync on a
wired LAN, use PTP (`linuxptp`) instead of NTP.

## Files

| Path | Purpose |
|------|---------|
| `setup.sh` | platform detection, ROS 2 install/reuse, clock sync, env generation |
| `config/ros2node.env` | generated — `source` it before running nodes |
| `config/chrony-client.conf` / `chrony-master.conf` | chrony drop-ins |
| `nodes/ros2node_demo.py` | heartbeat node: shared topic + clock-offset report |
| `scripts/run_discovery_server.sh` | unicast discovery server for Tailscale peers |
| `scripts/run_node.sh` | source env + launch the node |

## The fleet

```mermaid
graph LR
    subgraph LAN["🏠 LAN — 10.0.0.0/24 (multicast discovery)"]
        DESKTOP["🖥️ Linux Desktop<br/>lisc-frank · x86_64<br/>10.0.0.221 · ts 100.101.70.90<br/><b>time master + discovery server</b>"]
        RASPI["🤖 Raspberry Pi 4<br/><b>myCobot Pro 630</b><br/>10.0.0.27 · ts 100.124.53.41<br/>robot controller (LinuxCNC HAL)"]
    end
    SPARK["⚡ DGX Spark<br/>arm64 · ts 100.86.204.46<br/>MPC / trajectory optimization"]

    DESKTOP <==>|"shared topic /ros2node/heartbeat<br/>LAN multicast"| RASPI
    DESKTOP <==>|"shared topics<br/>Tailscale + FastDDS<br/>discovery server :11811"| SPARK
    DESKTOP -. "NTP clock sync" .-> RASPI
    DESKTOP -. "NTP clock sync (Tailscale)" .-> SPARK

    classDef master fill:#1f6feb,stroke:#0b3d91,color:#fff;
    classDef peer fill:#238636,stroke:#0f5323,color:#fff;
    class DESKTOP master;
    class RASPI,SPARK peer;
```

Solid arrows = shared ROS 2 topics (DDS); dotted arrows = clock synchronization.
The desktop is the hub: **time master** (chrony/NTP) and **FastDDS discovery
server** for any peer reachable only over Tailscale.

| Machine | Role | Address |
|---------|------|---------|
| lisc-frank (this PC, x86_64) | time master + discovery server | `100.101.70.90` / LAN `10.0.0.221` |
| raspberrypi (Pi 4) | peer | `100.124.53.41` / LAN `10.0.0.27` |
| dgxspark (arm64) | peer (over Tailscale) | `100.86.204.46` |
| macOS | peer | — |
