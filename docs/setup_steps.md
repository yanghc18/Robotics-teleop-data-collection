# Setup Steps (P0 / P1 / P2 / P3 / P4)

Reproducible record of what was actually executed on the PTL. Each step notes whether it is
**host-only** (kernel / driver / device level) or **containerizable** (can go into a Dockerfile later).

| Item | Value |
|---|---|
| CPU | Intel Core Ultra X7 368H (Panther Lake) |
| OS | Ubuntu 24.04.5 LTS |
| Kernel | 6.17.11-intel-ese-experimental-lts-rt (PREEMPT_RT, since 2026-11-30; see [RT kernel](#rt-kernel)) |
| Intel Robotics AI Suite | 2026.3, `robotics-installer` profile `base`, ROS 2 Jazzy |
| Architecture | `ros2_control`, the safety monitor and the drivers run in the LXD container `control` (since 2026-12-03); the host provides the RT kernel, CPU isolation, CAN adapters, Wi-Fi, USB and the XRoboToolkit PC Service (see [P2.2](#p22-build-lxd-control)) |
| Date | 2026-11-27 |

---

## P0 Platform Setup

Follows Intel Robotics AI Suite [Getting Started](https://developer.robotics.intel.com/2026.3/development-stack/platform_foundation/getting_started/).
Automated by [`p0_setup_platform.sh`](../system_config/scripts/p0_setup_platform.sh); see also [Migrating to a new PTL](#migrating-to-a-new-ptl).

### P0.1 Proxy (corporate network only) - host-only

Proxy discovered from the corporate WPAD/PAC file. Replace `<PROXY>` with `http://host:port`.

```bash
sudo tee /etc/apt/apt.conf.d/95proxy <<'EOF'
Acquire::http::Proxy "<PROXY>";
Acquire::https::Proxy "<PROXY>";
EOF

sudo tee -a /etc/environment <<'EOF'
http_proxy=<PROXY>
https_proxy=<PROXY>
no_proxy=localhost,127.0.0.1,::1,<LOCAL_SUBNETS>
EOF
```

Load into the current shell without re-login: `set -a; . /etc/environment; set +a`.

Dockerfile: `ARG http_proxy https_proxy no_proxy` (build args are honored by apt / pip / curl).

### P0.2 Base update - containerizable

```bash
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get upgrade -y -o Dpkg::Options::=--force-confold
sudo apt-get install -y curl wget git
```

### P0.3 Download and verify the installer

```bash
mkdir -p ~/robotics-setup && cd ~/robotics-setup
wget https://amrdocs.intel.com/downloads/robotics-installer
wget https://amrdocs.intel.com/downloads/robotics-installer.sha256
sha256sum -c robotics-installer.sha256
chmod +x robotics-installer
```

### P0.4 Run the installer (non-interactive)

```bash
# Preview stages
sudo -E ./robotics-installer -auto -profile base -distro jazzy -proxy -dry-run
# Install (~40 min with proxy)
sudo -E ./robotics-installer -auto -profile base -distro jazzy -proxy
```

- `-auto` avoids the TUI (required when running over non-interactive SSH).
- `-proxy` passes `http_proxy`/`https_proxy` to OpenVINO pip downloads.
- Log: `/var/log/robotics-installer/install-<timestamp>.log`; state: `/var/lib/robotics-installer/state.json`.
- If it fails, re-run with `-resume` to skip completed stages.
- Use `-dry-run -debug` to print the exact command of every stage.

### P0.5 What the installer does (Dockerfile reference)

Repositories added (keyrings are fetched by the installer into `/usr/share/keyrings/` and `/etc/apt/keyrings/`):

| Repo | Source line | Keyring |
|---|---|---|
| Intel AMR | `deb https://amrdocs.intel.com/repos/noble amr main` | `eci-archive-keyring.gpg` |
| Intel oneAPI | `deb https://apt.repos.intel.com/oneapi all main` | `oneapi-archive-keyring.gpg` |
| Intel OpenVINO | `deb https://apt.repos.intel.com/openvino ubuntu24 main` | `openvino-archive-keyring.gpg` |
| Intel graphics PPA | `ppa:kobuk-team/intel-graphics` | (PPA) |
| ROS 2 | `ros2-apt-source_1.3.0.noble_all.deb` from `ros-infrastructure/ros-apt-source` | inline in `ros2.sources` |
| Gazebo | `deb https://packages.osrfoundation.org/gazebo/ubuntu-stable noble main` | `pkgs-osrf-archive-keyring.gpg` |
| RealSense | `deb https://librealsense.realsenseai.com/Debian/apt-repo noble main` | `/etc/apt/keyrings/librealsenseai.gpg` |

Apt pins (`/etc/apt/preferences.d/`):

| File | Pin |
|---|---|
| `amr` | `origin amrdocs.intel.com`, priority 1001 |
| `oneapi` | `intel-oneapi-{runtime,compiler,mkl}-*` version `2026.*`, priority 1001 |
| `intel-openvino` | `openvino`, `openvino-libraries-dev` `2025.3.0*` (1001); `ros-jazzy-openvino-{node,wrapper-lib}` `2025.3.0*` (1002) |

Newer robotics-installer releases (seen 2026-12-31) write one file, `amr-package-pins`, instead of `oneapi` and `intel-openvino`, and pin OpenVINO `2026.5.0*`.

Packages by stage:

| Stage | Packages / action | Host-only / Container |
|---|---|---|
| Prerequisites | `software-properties-common curl`, `add-apt-repository universe` | Container |
| ROS 2 | `ros-jazzy-desktop` | Container |
| Shell env | `source /opt/ros/jazzy/setup.bash`, `ROS_DOMAIN_ID=39` in `.bashrc` (overridden to 42 in P1) | Container (ENV) |
| Gazebo | `gz-harmonic` | Container (optional) |
| GPU user space | `libze1 libze-intel-gpu1` | Container (+ `--device /dev/dri`) |
| OpenVINO | `openvino` | Container |
| ROS OpenVINO node | debconf `openvino-node/pip-proxy=true`, `openvino-node/models=true`; `ros-jazzy-openvino-node` (downloads ~1 GB demo models to `/opt/openvino_toolkit/models`) | Container (set `models=false` to shrink image) |
| Robotics SDK | `ros-jazzy-robotics-sdk` | Container |
| Firmware | `linux-firmware` | **Host-only** |
| RealSense | `ros-jazzy-librealsense2 librealsense2 librealsense2-dkms` | `librealsense2-dkms` **host-only** (purged later, see [RT kernel](#rt-kernel)); others container |
| Collaborative SLAM | `ros-jazzy-collab-slam-lze` | Container (not used in this project) |
| NPU | `intel-level-zero-npu intel-driver-compiler-npu` | Container user space (+ `--device /dev/accel/accel0`); kernel driver is in-tree |
| NPU udev | `/etc/udev/rules.d/10-intel-vpu.rules`: `SUBSYSTEM=="accel", KERNEL=="accel*", GROUP="render", MODE="0660"` | **Host-only** |
| Groups | `usermod -aG render $USER` | Host (container: `--group-add render`) |

### P0.6 Verification

```bash
source /opt/ros/jazzy/setup.bash
ros2 pkg list | wc -l                                   # 526
ros2 pkg list | grep -E "openvino|realsense"            # openvino_node, realsense2_camera, ...
python3 -c "import openvino as ov; print(ov.__version__, ov.Core().available_devices)"
# 2025.3.0 ['CPU', 'GPU', 'NPU']
ls -l /dev/accel/accel0                                 # crw-rw---- root render
id                                                      # includes render
```

Known harmless warnings: `ldconfig: /opt/intel/oneapi/redist/lib/*.so is not a symbolic link`.

### RT kernel

The ECI repo added by P0 provides `linux-intel-rt-experimental` (6.17.11-intel-ese-experimental-lts-rt).
Installed on 2026-11-30.

```bash
[ISOL_CPUS=3] bash system_config/scripts/p0b_setup_rt_kernel.sh   # then reboot
```

The script refuses to run with Secure Boot enabled, installs the kernel and `rt-tests`, and writes
`/etc/default/grub.d/90-rt-kernel.cfg`: RT kernel as default, GRUB menu shown for 5 s, and CPU isolation
(`isolcpus=nohz,domain,managed_irq`, `nohz_full`, `rcu_nocbs`) on P-core 3 (P-cores are 0-3 on the 368H;
`ISOL_CPUS=` disables isolation). It also enables `rt-cpuidle.service`, which allows only the POLL idle state on
the isolated cores at boot. The generic kernel stays installed; roll back by choosing it under
"Advanced options for Ubuntu" or by deleting the drop-in and running `sudo update-grub`. After the reboot, check
`uname -v` (PREEMPT_RT), `/sys/devices/system/cpu/isolated` and the OpenVINO devices (CPU, GPU, NPU).

`controllers.yaml` sets `cpu_affinity: [3]`: `ros2_control_node` pins only its RT update thread to core 3; its
other threads (DDS, executors) stay on the non-isolated cores. The measurements below were taken with
`ros2_control_node` on the bare host; since 2026-12-03 it runs in the LXD `control` container (RT results in P2.2).

Notes from the installation:

- `librealsense2-dkms` (installed by P0) does not build for 6.17 (it never built for the 7.0 generic kernel either).
  Its DKMS failure aborts the kernel hooks before the initrd is created, so the script now runs
  `update-initramfs` if the initrd is missing. The package was purged (`sudo apt-get purge librealsense2-dkms`):
  nothing depends on it, the in-tree `uvcvideo` handles the D400 formats, and the cameras run in LXD with the
  librealsense user-space (RSUSB) backend. Metadata / hardware timestamps are to be checked with the cameras.
- `/dev/dri/card1` became `card0`; OpenVINO still reports `['CPU', 'GPU', 'NPU']`.

Verification (2026-11-30):

| Check | Result |
|---|---|
| `cyclictest -m -Sp90 -i1000 -D 10m` (14 non-isolated cores, idle) | max 43 us, avg 0-2 us |
| `cyclictest -m -p90 -i1000 -t2 -a2-3 -D 5m` on the isolated cores, `stress-ng` (cpu/io/vm) on all other cores | max 21 us |

1 kHz `controller_manager` loop, mock hardware, `left_arm_trajectory_controller` periodicity sampled every cycle
from `/controller_manager/statistics/values` (600k cycles per 10 min run):

| Configuration | Period std | p99.9 | Max period | Periods > 1.1 ms | CM cycle time mean / max |
|---|---|---|---|---|---|
| Generic kernel (P2.5, 2 min) | ~0.065 ms | - | ~1.27 ms | - | 70-190 us |
| RT kernel, not pinned | 0.029 ms | 1.061 ms | 1.224 ms | 14 | 136 / 293 us |
| Whole process pinned to cores 2-3 (`taskset -a`) | 0.077 ms | 1.109 ms | 1.281 ms | 2018 | 190 / 358 us |
| RT thread on core 3, C2/C3 disabled there | 0.075 ms | 1.109 ms | 1.218 ms | 2823 | 209 / 374 us |
| + core 3 locked at max frequency (3 min) | 0.088 ms | 1.131 ms | 1.207 ms | 5938 | 174 / 302 us |
| **RT thread on core 3, poll-only idle on cores 2-3 (final)** | **0.013 ms** | **1.031 ms** | **1.092 ms** | **0** | **52 / 94 us** |
| Final, after a reboot (settings applied by the service / `controllers.yaml` only, uptime 8 min) | 0.014 ms | 1.027 ms | 1.067 ms | 0 | 52 / 99 us |

In the first minutes after boot (snapd, LXD and container start-up) 3-minute runs showed 18-22 periods of up to
1.13 ms; start teleoperation a few minutes after boot. No device interrupts hit core 3 while the loop runs (only
the local timer); NVMe queue IRQ 149 has effective affinity 3 but fires only for I/O issued from cores 2-3.

Findings: pinning the whole process makes it worse (DDS and executor threads compete with the RT thread on two
cores without load balancing). With only the RT thread on an isolated core, any C-state on that core (even C1;
C2 exits in 127 us and C3 in 1048 us on the 368H) causes late cycles and ~4x longer cycle times. CPU frequency is not
the cause (locking 5 GHz did not help; the final setup uses the default `powersave` governor). The measurements
above were taken with cores 2-3 isolated; only core 3 is used, so isolation was reduced to core 3 afterwards
(`isolated` = `3` after reboot, core 2 back to normal C-states; not re-measured). The cost is one P-core
that never sleeps.

---

## P1 Containers and DDS Networking

All files are in [`system_config/`](../system_config):

| File | Purpose |
|---|---|
| `dds/cyclonedds_host.xml` | Cyclone DDS on host, interface `lxdbr0` |
| `dds/cyclonedds_lxd.xml` | Cyclone DDS inside containers, interface `eth0` |
| `lxd/preseed.yaml` | `lxdbr0` 10.100.0.1/24 (NAT, no IPv6), 100 GiB btrfs pool `default` |
| `lxd/profiles/ros2-base.yaml` | `ROS_DOMAIN_ID=42`, `RMW_IMPLEMENTATION=rmw_cyclonedds_cpp`, `CYCLONEDDS_URI`, read-only mount of `/etc/cyclonedds/lxd` |
| `lxd/profiles/control.yaml` | 4 GiB, `limits.kernel.rtprio=99`, `limits.kernel.memlock=unlimited` (RT control container; CAN interfaces are added per instance, see P2.3) |
| `lxd/profiles/teleop.yaml` | 8 GiB; Manus dongle USB passthrough (`3325:0049`, matched by id) |
| `lxd/profiles/perception-ai.yaml` | 24 GiB, `security.nesting=true`, `gpu` device, NPU `unix-char /dev/accel/accel0`, USB D435i `8086:0b3a`, D405 `8086:0b5b` |
| `lxd/profiles/data.yaml` | 8 GiB, host `/data` mounted at `/data` with `shift: "true"` |
| `scripts/p1_setup_lxd.sh` | Idempotent setup script (below) |

### P1.1 Run

```bash
cd ~/Robotics-teleop-data-collection
set -a; . /etc/environment; set +a
sudo -E ./system_config/scripts/p1_setup_lxd.sh 2>&1 | tee ~/p1_setup.log
newgrp lxd   # or re-login, to use lxc without sudo
```

`ONLY="control"` provisions just the listed containers (host DDS, LXD and the profiles are always applied).

### P1.2 What the script does

1. **Host**: install `ros-jazzy-rmw-cyclonedds-cpp`; install DDS XMLs to `/etc/cyclonedds/{host,lxd}/cyclonedds.xml`;
   replace `ROS_DOMAIN_ID` in `~/.bashrc` with a `# teleop-ros-env` block (domain 42, Cyclone DDS, host XML); create `/data`.
2. **LXD**: set snap proxy, `snap install lxd`, add user to `lxd` group, `lxd init --preseed`, set `core.proxy_*`.
3. **Profiles**: create/update `ros2-base`, `control`, `teleop`, `perception-ai`, `data`.
4. **Containers** `control`, `teleop`, `perception-ai`, `data` (`ubuntu:24.04`, profiles `default` + `ros2-base` + own):
   - apt proxy + `/etc/environment` proxy
   - push host `/etc/apt/sources.list.d/ros2.sources` (key is inline)
   - `apt-get upgrade`, install `ros-jazzy-ros-base ros-jazzy-rmw-cyclonedds-cpp ros-jazzy-demo-nodes-cpp`
   - `source /opt/ros/jazzy/setup.bash` in `/root/.bashrc`
   - snapshot `p1-baseline`

Dockerfile equivalent per container: `FROM ros:jazzy-ros-base` + `ros-jazzy-rmw-cyclonedds-cpp`;
`ENV ROS_DOMAIN_ID=42 RMW_IMPLEMENTATION=rmw_cyclonedds_cpp CYCLONEDDS_URI=file:///etc/cyclonedds/cyclonedds.xml`;
mount the DDS XML; devices via `--device` (`/dev/dri`, `/dev/accel/accel0`, `/dev/bus/usb`).
Note: Docker bridge networks do not pass multicast well; use `--network host` or adjust the DDS XML (peers / interface).

### P1.3 Verification

DDS (host shell has the `# teleop-ros-env` block; containers get env from the `ros2-base` profile):

```bash
# Host talker -> container listener
ros2 run demo_nodes_cpp talker &
lxc exec teleop -- bash -lc 'source /opt/ros/jazzy/setup.bash; ros2 topic echo /chatter --once'
# Container talker -> host listener
lxc exec teleop -- bash -lc 'source /opt/ros/jazzy/setup.bash; ros2 run demo_nodes_cpp talker' < /dev/null &
ros2 topic echo /chatter --once
```

| Direction | Result |
|---|---|
| host <-> teleop | OK both ways |
| host <-> perception-ai | OK both ways |
| host <-> data | OK both ways |
| teleop -> data (container to container) | OK |

Devices:

| Check | Result |
|---|---|
| `perception-ai`: `ls -l /dev/dri /dev/accel` | `card1`, `renderD128`, `accel0` present (device level only; OpenVINO runtime inside the container is verified in P5/P7) |
| `data`: `df -h /data`, write test | Host NVMe mounted; writable after adding `shift: "true"` |
| RealSense / Manus USB | RealSense: see P4.7 (attached when the container starts, no hot-plug); Manus dongle: passes through by id (P4.5a); after it is moved to another USB port the device node is stale, run `lxc restart teleop` |

All containers have snapshot `p1-baseline` (`control` since 2026-12-03).

---

## P2 Hardware Drivers (mock hardware)

P2 was developed with `ros2_control` and `mock_components/GenericSystem`; the results on the real arms and O6 hands (2026-12-18) are in P2.8.
The same URDF/launch switches to the real CAN drivers with `use_mock_hardware:=false`.

Hardware:

| Item | Detail |
|---|---|
| Arms | Anvil Robotics OpenArm 2.0 ([anvil-robotics/openarm](https://github.com/anvil-robotics/openarm)) = Enactic OpenArm v2.0 design; Damiao motors J1-J7 (DM8009 x2, DM4340 x2, DM4310 x3), same CAN IDs as Enactic (slave 0x01-0x07, master 0x11-0x17) |
| Arm CAN | candleLight USB-CAN (gs_usb), **classic CAN 1 Mbps** per the public Anvil repo (no CAN-FD) -> `can_fd=false`; confirmed classic CAN 1 Mbps on the delivered hardware (the `gs_usb` adapters report no CAN-FD capability); CAN-FD with the Damiao motors is untested (config-only change: `can_fd`, `DataBitRate`/`FDMode`, needs FD-capable adapters) |
| Hands | Linker Bot O6 x2, 6 actuated joints each (+5 mimic joints), CAN 1 Mbps ([linkerhand-ros2-sdk](https://github.com/linker-bot/linkerhand-ros2-sdk)) |
| CAN names | `arm_r`, `arm_l`, `hand_r`, `hand_l` (udev rule by USB serial; PEAK adapters have no real serial, so `hand_r` / `hand_l` match the USB port, see P2.9) |

### P2.1 Workspace layout

The ROS 2 workspace is `ros2_ws/` in this repo:

| Path | Content |
|---|---|
| `ros2_ws/upstream.repos` | `openarm_description`, `openarm_ros2` (`openarm_hardware`, `openarm_bringup`, ...), `openarm_can` - pinned commits, imported into `src/` |
| `ros2_ws/third_party.repos` | `linkerhand-urdf` (O6 URDF/meshes), `anvil-openarm` (vendor CAN/motor tools), `linkerhand-ros2-sdk` (O6 protocol reference) - imported into `third_party/` (outside `src/`: `linkerhand-urdf` has invalid catkin `package.xml` files that break `rosdep` and `colcon`) |
| `src/description/openarm_o6_description` | Combined URDF: bimanual OpenArm v2.0 (own preset, no grippers) + O6 left/right at the arm `ee_mount_point` (mount orientation measured on the real robot 2026-12-18: rpy (pi, 0, +-pi/2), so that at the zero pose the fingers point down, the palm faces the body midline and the thumb points forward; xyz = (0.0005, 0, -0.05) m is a visual estimate, not a measurement). Generates O6 URDFs at build time with `package://` mesh paths and prefixed material names |
| `src/hardware/openarm_o6_bringup` | `controllers.yaml` + `bringup.launch.py` |
| `src/hardware/linker_o6_hardware` | ros2_control `SystemInterface` for the O6 over SocketCAN (see P2.6) + `fake_o6.py` simulator |

### P2.2 Build (LXD `control`)

Since 2026-12-03 the workspace is built and run inside the LXD container `control` (profile `control.yaml`), not on the host.

```bash
cd ~/Robotics-teleop-data-collection
sudo -E ONLY=control ./system_config/scripts/p1_setup_lxd.sh            # creates the container (part of setup_ptl.sh)
sudo ./system_config/scripts/p2c_setup_control_lxd.sh 2>&1 | tee ~/p2c_setup.log
```

`p2c_setup_control_lxd.sh`:

1. `lxd_pin_cpuset.sh control=0-3`: installs a small systemd service (`lxd-pin-cpuset`) that writes the CPU set of the container's cgroup. LXD gives a container only the non-isolated CPUs (`limits.cpu` and `raw.lxc` do not change that), so without it core 3 is unusable inside. The set must be `0-N` for `cpu_affinity: [N]`: `ros2_control` rejects a core number that is not below the CPU count the container sees (`Invalid core numbers ['3'] ... The system has 2 cores` with `2-3`).
2. Installs `git build-essential can-utils iproute2 python3-colcon-common-extensions python3-rosdep python3-vcstool ros-jazzy-ros2controlcli`; `rosdep init/update`.
3. Copies `openarm_o6_description`, `openarm_o6_bringup`, `linker_o6_hardware`, `teleop_msgs`, `teleop_safety` and both `.repos` files into `/root/control_ws`; `vcs import --skip-existing` into `src/` and `third_party/` (`touch third_party/COLCON_IGNORE`). Upstream clones are kept on re-runs.
4. `rosdep install` for `openarm_o6_bringup` and `teleop_safety` and their dependencies only (`colcon list --packages-up-to`; the upstream repos also hold Gazebo / MoveIt packages with very large dependencies), skipping the GUI-only keys `rviz2 rqt_joint_trajectory_controller`. `openarm_description` still pulls in `ros_gz` (Gazebo), which makes this step take about 10 minutes.
5. `colcon build --packages-up-to openarm_o6_bringup teleop_safety --symlink-install --cmake-args -DCMAKE_BUILD_TYPE=Release` (8 packages), `source` line in `/root/.bashrc`, snapshot `p2c-control`.

Nothing starts automatically; launch from the host with `sudo lxc exec control -- bash -ic '...'` (P2.4).

The optional host workspace (`p2_setup_ws.sh`, `HOST_WS=1` in `setup_ptl.sh`) is kept as a fallback until the real arms are validated: it installs `python3-colcon-common-extensions python3-rosdep python3-vcstool can-utils ros-jazzy-joint-state-publisher-gui ros-jazzy-rqt-joint-trajectory-controller ros-jazzy-rqt-controller-manager`, creates the group `realtime` (`/etc/security/limits.d/90-realtime.conf`, re-login needed), imports the `.repos` files, runs `rosdep install` and `colcon build`. Do not run both stacks at the same time (same DDS domain, same CAN interfaces).

Docker equivalent of `control`: `FROM ros:jazzy-ros-base`, same apt packages, `COPY ros2_ws`, `vcs import`, `rosdep install`, `colcon build`; run with `--cap-add SYS_NICE --ulimit rtprio=99 --ulimit memlock=-1 --cpuset-cpus 0-3` and move the CAN interfaces into the container network namespace (or use `--network host`).

#### RT behavior in LXD (measured 2026-12-03)

| Check | Result |
|---|---|
| `SCHED_FIFO` | `limits.kernel.rtprio=99` + `memlock=unlimited` in the profile; `chrt -f 80` works in the unprivileged container and `ros2_control_node` logs `Successful set up FIFO RT scheduling policy with priority 50` |
| RT thread | `ps -eLo psr,cls,rtprio,comm`: `ros2_control_node` RT thread `FF 50` on core 3; with cpuset `0-3` only that thread (plus kernel threads) runs on core 3, the other container threads stay on cores 0-2 |
| `cyclictest -m -p90 -i1000 -a 3 -t 1 -D 60`, core 3 | host: max 6-8 us (it writes `/dev/cpu_dma_latency=0`). Container: max 109-153 us, ~1-4 % of the samples above 50 us. Cause: the container does not see `/dev/cpu_dma_latency`, so the other cores may enter deep C-states; on the host with the PM QoS value relaxed (`--latency=1000000`) the same spikes appear (max 140 us, 2453 samples above 10 us). Container and host are equivalent under the same PM QoS |
| 1 kHz loop, `mode:=manual`, mock, 600k cycles (`system_config/tests/cm_period_check.py`) | container: std 0.0108 ms, p99.9 1.0995 ms, max 1.152 ms, 576 periods > 1.1 ms (0.096 %), CM `total_time` mean 39.6 us / max 80.8 us. Host baseline (RT section above): std 0.013 ms, p99.9 1.031 ms, max 1.092 ms, 0 periods > 1.1 ms, 52 / 94 us. The runs were not under the same conditions (the host baseline was taken on an idle machine right after setup; the container run after 23 h uptime with the other containers running) |
| Not done | Holding `/dev/cpu_dma_latency` (passing the device into the container) to remove the tail |

`mode:=teleop` leaves the trajectory controllers inactive, so they report no periodicity; measure with `mode:=manual`.

### P2.3 CAN interfaces

```bash
sudo ./system_config/scripts/can_setup.sh --virtual --lxd   # vcan arm_r/arm_l/hand_r/hand_l inside the control container (no hardware)
sudo ./system_config/scripts/can_setup.sh --lxd             # real adapters: unplug all four first, plug in one by one when asked;
                                                            # arms are named by USB serial (Anvil setup_can.sh), PEAK hands by USB port,
                                                            # writes /etc/udev/rules.d/90-can.rules + systemd-networkd 1 Mbps on the host,
                                                            # then passes them to the control container
sudo ./system_config/scripts/can_setup.sh [--virtual]       # without --lxd: the interfaces stay on the host (host workspace)
```

The adapters (`gs_usb` for the candleLight arm adapters, `peak_usb` for the one seen with the left O6 hand) are kernel network devices, so they cannot be passed as USB devices: the host keeps the udev names (`90-can.rules`, by USB serial) and the modules (`can`, `can_raw`, `vcan`), and LXD moves each interface into the container with a `nic` device of type `physical` (`lxc config device add control arm_r nic nictype=physical parent=arm_r name=arm_r`). `can-up.service` in the container (`/usr/local/sbin/can-up`, from `can_up.sh`) sets 1 Mbps and brings the interfaces up at every container start. Plug order on first run: right arm, left arm, right hand, left hand.

Checked 2026-12-03 with vcan: creating vcan inside the container works (`cansend` / `candump`); a host vcan passed with `nic physical` leaves the host, appears renamed in the container and returns to the host when the container stops; the container does not start while the parent interface is missing (`Parent device ... does not exist`), so work without hardware with `--virtual --lxd`. The arm adapters were set up on the host on 2026-12-15 (P2.3a: names by USB serial, 1 Mbps); their hand-over to the container works (both arms ran through it on 2026-12-18, see P2.8). Verified 2026-12-10 with the left O6 hand adapter (it is handled by the `peak_usb` driver, classic CAN only, bitrate 1 Mbps, no FD timing): the bitrate is correct after the move into the container and `can-up.service` brings it up; after re-plugging an adapter the container needs `sudo lxc restart control` (same as the cameras).

#### P2.3a `gs_usb` driver for the arm adapters (out-of-tree DKMS, 2026-12-15)

The arm adapters are candleLight-type USB-CAN devices (`lsusb`: `1d50:606f`, product `canable2 gs_usb`) and need the `gs_usb` kernel module. The Intel RT kernel (`6.17.11-intel-ese-experimental-lts-rt`) is built without `CONFIG_CAN_GS_USB`, so the adapter shows in `lsusb` but no CAN interface appears. The module is built from the matching upstream kernel source with DKMS (rebuilt automatically on kernel updates).

Automated: `sudo bash system_config/scripts/p0c_setup_gs_usb.sh` does steps 1-6 below (no-op if the module already exists; `can_setup.sh` runs it for real adapters). Steps 7-8 (naming) are done by `can_setup.sh` (arm adapters through Anvil's `setup_can.sh`, the PEAK hand adapters by USB port, see P2.9), or by hand as described. The manual procedure:

1. Confirm the problem: `lsusb | grep 1d50:606f` shows the adapter, `modinfo gs_usb` fails (`Module gs_usb not found`), and `grep CONFIG_CAN_GS_USB /boot/config-$(uname -r)` shows `# CONFIG_CAN_GS_USB is not set`. Needs `dkms` and the kernel headers (`/lib/modules/$(uname -r)/build` must exist).
2. Download the one source file for the running kernel version (here `6.17.11`; behind a corporate proxy use the proxy from P0.1):
   ```bash
   VER=6.17.11
   D=/usr/src/gs_usb-$VER
   sudo mkdir -p $D
   curl -sSf -o /tmp/gs_usb.c "https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain/drivers/net/can/usb/gs_usb.c?h=v$VER"
   grep -q MODULE_LICENSE /tmp/gs_usb.c && sudo cp /tmp/gs_usb.c $D/gs_usb.c
   ```
3. Add the build files:
   ```bash
   echo 'obj-m := gs_usb.o' | sudo tee $D/Kbuild
   sudo tee $D/dkms.conf <<EOF
   PACKAGE_NAME="gs_usb"
   PACKAGE_VERSION="$VER"
   BUILT_MODULE_NAME[0]="gs_usb"
   DEST_MODULE_LOCATION[0]="/updates/dkms"
   AUTOINSTALL="yes"
   EOF
   ```
4. Build and install: `sudo dkms add -m gs_usb -v $VER && sudo dkms build -m gs_usb -v $VER && sudo dkms install -m gs_usb -v $VER`.
5. Load it: `sudo modprobe gs_usb` (it also loads automatically when the adapter is plugged in). The kernel logs `loading out-of-tree module taints kernel`; this is expected and harmless.
6. Verify: `dkms status | grep gs_usb` shows `installed`; `ip -br link | grep -i can` lists one `canN` per adapter (the interfaces are `DOWN` until configured).
7. Give the interfaces persistent names by USB serial, not by the USB controller. Read each adapter's serial from `/sys/bus/usb/devices/<port>/serial` (find out which adapter is which by unplugging one and checking which serial disappears), then:
   ```bash
   # /etc/udev/rules.d/90-can.rules  (one line per adapter)
   ACTION=="add", SUBSYSTEM=="net", KERNEL=="can*", ATTRS{idVendor}=="1d50", ATTRS{serial}=="<right arm serial>", NAME="arm_r"
   ACTION=="add", SUBSYSTEM=="net", KERNEL=="can*", ATTRS{idVendor}=="1d50", ATTRS{serial}=="<left arm serial>", NAME="arm_l"
   ```
   ```ini
   # /etc/systemd/network/10-arm-r.network  (same for 10-arm-l.network with Name=arm_l)
   [Match]
   Name=arm_r

   [CAN]
   BitRate=1000000
   ```
   Then `sudo udevadm control --reload && sudo udevadm trigger --action=add --subsystem-match=net && sudo systemctl restart systemd-networkd`. An interface that is already `UP` cannot be renamed by udev; take it down and rename it once: `sudo ip link set canN down && sudo ip link set canN name arm_r`.
8. Check: `ip -details link show arm_r` shows `state UP`, `can state ERROR-ACTIVE`, `bitrate 1000000`. Verified 2026-12-22: the names stay correct after a reboot, after moving the USB hub to another root port and after swapping the two arm adapters between hub ports (serial rule). Adapters without a real serial (the PEAK PCAN-USB reports `FFFFFFFF`) cannot be told apart by serial: match their port on the hub instead (`DRIVERS=="peak_usb", KERNELS=="3-?.3:1.0"`, see P2.9); the hub itself may sit on any root port, but each PEAK adapter must stay in its hub port. For the container hand-over use `can_setup.sh --lxd` (see above).

The Anvil tools (`python -m openarm.damiao.monitor` / `arm_motor_check`, in `ros2_ws/third_party/anvil-openarm`, the venv needs `apt install python3.12-venv`) require J8 (gripper) on the bus; without a gripper they exit before doing anything.

### P2.4 Run

All `ros2` commands of the control stack run inside the container (`sudo lxc exec control -- bash -ic '<command>'`; `-i` loads the workspace from `.bashrc`). The examples below omit the prefix.

**Warning:** with `use_mock_hardware:=false` the arm driver enables the motors and drives all joints to zero within about 2 s. Hang the arms close to that pose, clear the space and keep someone at the motor power switch.

```bash
ros2 launch openarm_o6_bringup bringup.launch.py                       # mock (default); rviz:=true needs a GUI, not available in the headless container
ros2 launch openarm_o6_bringup bringup.launch.py use_mock_hardware:=false   # real arms + real O6
ros2 launch openarm_o6_bringup bringup.launch.py use_mock_hands:=false      # mock arms + real (or fake) O6
ros2 launch openarm_o6_description display.launch.py                  # URDF preview with joint sliders (needs a GUI)
```

Controllers (`controller_manager` `update_rate: 200`, RT thread pinned to core 3 with `cpu_affinity`), `mode:=manual` (default):

| Controller | Type | State at start | Use |
|---|---|---|---|
| `{left,right}_{arm,hand}_state_broadcaster` | JointStateBroadcaster (500 Hz), one per hardware component | active | `/joint_states` |
| `{left,right}_arm_trajectory_controller` | JointTrajectoryController | active | P2 manual jog (rqt), MoveIt, replay |
| `{left,right}_hand_trajectory_controller` | JointTrajectoryController | active | P2 manual jog of O6 |
| `{left,right}_arm_controller` | JointGroupPositionController | inactive | streaming commands from `teleop_safety` (`mode:=teleop`) |
| `{left,right}_gripper_controller` | JointGroupPositionController | inactive | O6 commands from `teleop_safety` (`mode:=teleop`) |

Manual jog: `ros2 run rqt_joint_trajectory_controller rqt_joint_trajectory_controller` (desktop), or

```bash
ros2 action send_goal /left_arm_trajectory_controller/follow_joint_trajectory control_msgs/action/FollowJointTrajectory \
  "{trajectory: {joint_names: [openarm_left_joint1, openarm_left_joint4], points: [{positions: [0.5, 1.0], time_from_start: {sec: 2}}]}}"
```

Teleop mode (P3): `ros2 launch openarm_o6_bringup bringup.launch.py mode:=teleop` activates the forward controllers instead and starts `safety_monitor_node`.

O6 demo: `ros2 run openarm_o6_bringup o6_count.py --side left` (or `right` / `both`) shows the finger-counting gestures 1 to 5 with the hand trajectory controllers (`--sequence 5,4,3,2,1`, `--stroke`, `--hold`, `--curl`). A full finger stroke takes the real O6 about 1 s at its maximum speed (measured 2026-12-10, about 220 raw steps/s), so `--stroke` below roughly 0.8 s is not reached.

### P2.5 Verification (mock, 2026-11-27, on the host before the stack moved to LXD)

| Check | Result |
|---|---|
| `check_urdf` | OK, root `world`; 4 `ros2_control` systems |
| Real-mode URDF params | arms: `openarm_hardware/OpenArmHW`, `can_interface=arm_r/arm_l`, `can_fd=False`, `hand=False`, kp/kd from upstream |
| `ros2 control list_hardware_components` | 4 mock systems active |
| `ros2 control list_controllers` | 5 active, 4 inactive as above (single broadcaster at that time; 8 active since P3) |
| `/joint_states` | 500 Hz, 26 joints (14 arm + 12 hand) |
| Trajectory goals (arm, hand) | SUCCEEDED, positions reached |
| O6 mimic joints | `rh_index_dip` = 0.89 x `rh_index_mcp_pitch` via `robot_state_publisher` |
| vcan | `cansend`/`candump` on `arm_r` OK |
| `SCHED_FIFO` | `Successful set up FIFO RT scheduling policy with priority 50` |
| 1 kHz loop (generic kernel, 2 min) | controller periodicity avg 1004 Hz, std 65 Hz, min 788 Hz (period max ~1.27 ms); CM cycle total ~70-190 us. Jitter is expected without PREEMPT_RT/isolcpus; see [RT kernel](#rt-kernel) for the RT results |

Loop statistics are read from `/controller_manager/statistics/{names,values}` (`pal_statistics_msgs`, values topic is best-effort QoS, names topic is transient local).

### P2.6 O6 driver `linker_o6_hardware`

C++ ros2_control plugin `linker_o6_hardware/LinkerO6System`, protocol ported from the official Python SDK
([linkerhand-ros2-sdk](https://github.com/linker-bot/linkerhand-ros2-sdk) `core/can/linker_hand_o6_can.py`, `utils/mapping.py`):

| Item | Value |
|---|---|
| CAN ID (11-bit) | right `0x27`, left `0x28` (override with param `can_id`) |
| Frame | `data[0]` = command, `data[1..6]` = one byte per joint |
| Byte order | thumb_cmc_pitch, thumb_cmc_yaw, index, middle, ring, pinky |
| `0x01` | 6 bytes = set target; no payload = request; reply `0x01` + 6 bytes = current position |
| `0x02` / `0x05` | torque limit / speed (0-255), sent on activate |
| Units | `rad = (255 - raw) / 255 * max`, `max` = URDF upper limit (0.58 / 1.36 / 1.6 rad, same as SDK); 255 = open |

Behavior:

- On activate: set speed/torque, read the current pose and use it as the initial command (no jump at start). Fails if no reply within ~500 ms.
- `write()`: sends a position frame at most `command_rate_hz` and only when the target changed; polls the position at `state_rate_hz`.
  Both default to 60 Hz like the SDK node; the real limit is to be measured on hardware.
- `read()`: non-blocking; returns ERROR if no position report for `state_timeout_ms` (200). The timeout starts at the first `read()` (not at `on_activate`), because the arms take several seconds to activate. ros2_control then deactivates the component and its controllers.
- Parameters are in [`linker_o6.ros2_control.xacro`](../ros2_ws/src/description/openarm_o6_description/urdf/linker_o6.ros2_control.xacro).

Test without the hand (vcan + simulator):

```bash
sudo ./system_config/scripts/can_setup.sh --virtual
ros2 run linker_o6_hardware fake_o6.py --channel hand_r --side right &
ros2 run linker_o6_hardware fake_o6.py --channel hand_l --side left &
ros2 launch openarm_o6_bringup bringup.launch.py use_mock_hands:=false
colcon test --packages-select linker_o6_hardware   # protocol unit tests
```

| Check (fake O6 on vcan) | Result |
|---|---|
| Unit tests (mapping vs SDK, frame layout, parsing) | 4/4 pass |
| Activation | both hands active; initial state = fake power-on pose (`thumb_cmc_pitch` 0.125, `pinky` 0.471 rad), no motion |
| Trajectory goal | SUCCEEDED; `rh_index_mcp_pitch` 1.198 (target 1.2, 1 raw step = 0.006 rad) |
| Bus traffic idle | 59 polls/s + 59 replies/s; no position frames while the target is unchanged |
| Fake hand stopped | after 200 ms: `no position report`, component -> unconfigured, `right_hand_trajectory_controller` and `joint_state_broadcaster` deactivated |
| Recovery | restart fake, `ros2 control set_hardware_component_state linker_o6_right_hardware_interface active`, `switch_controllers --activate ...` OK |

Note: with the single `joint_state_broadcaster` used at that time, one hand failing also stopped `/joint_states` for the arms.
Fixed in P3 with one broadcaster per hardware component.

To do with the real hand: `candump hand_r` while the official SDK runs to confirm IDs/frames/reply behavior;
verify direction and linearity of the mapping per finger; measure the max poll/command rate; check fault codes (`0x35`).

### P2.7 Still pending

- Hand CAN: the O6 hands need their own USB-CAN adapters (`hand_r`, `hand_l`); arms and hands on four separate buses were run together on 2026-12-21 (see P2.9).
- O6 finger angles against the raw 0-255 values were not measured with an angle gauge (only the raw values match the formula).
- Unplugging a USB-CAN adapter physically (only `ip link set ... down` was tested); the Damiao communication-timeout register is not set (motors do not unload when the bus is lost).
- Arm mounting on the actual stand (URDF uses the Enactic v2 body) was not measured; the O6 flange offset is a visual estimate.
- CAN-FD (needs FD-capable adapters and Damiao FD support, both unverified).

### P2.8 Real hardware results (2026-12-18)

Run in the `control` container with the real arms (`gs_usb` adapters, classic CAN 1 Mbps) and O6 hands as noted. `controller_manager` ran at 200 Hz.

CAN adapters and buses:

| Finding | Detail |
|---|---|
| `arm_r` / `arm_l` names were swapped | The adapter named `arm_r` was connected to the left arm. Fixed by swapping `NAME=` in `90-can.rules`; label the adapters physically. Joint-direction notes recorded before the fix may have left/right swapped |
| O6 hands share the arm buses | The hands are wired to the arm buses (right hand ID `0x27` on the right arm bus, left hand `0x28` on the left arm bus). Idle bus: 150/150 position replies per hand. With the arms running at 200 Hz (bus load 76 %): right hand 57/150, left hand 125/150. At 250 Hz (94 %) both hands miss the 200 ms state timeout and are deactivated. This is bus load, not a driver bug: **the O6 hands need their own adapters** |
| O6 reply limit (read-only position queries, idle bus) | 100 % up to 200 Hz (mean latency about 2 ms), 99.9 % at 500 Hz, about 50 % at 1 kHz (the hand answers about 500 times per second) |
| Driver fix | The 200 ms `state_timeout_ms` now starts at the first `read()`: the arms take seconds to activate and the hand was deactivated before the first read |

Arm bus budget (classic CAN 1 Mbps, 7 motors per bus): each cycle sends 28 frames (per motor one status query, one MIT command and two replies), about 135 bit per frame:

| Update rate | Bus load | Status |
|---|---|---|
| 100 Hz | about 38 % | computed |
| **200 Hz** | **75 %** | measured with `canbusload`; used |
| 250 Hz | about 94 % | computed (about 94 % measured earlier), almost no margin |
| about 260 Hz | 100 % | limit |
| 500 Hz / 1 kHz | about 190 % / 380 % | not possible (1 kHz was seen saturated at about 110 %) |

The limit is the 1 Mbps bit rate of the bus, not the USB adapter (about 0.1 MB/s over USB, no CAN errors or drops) and not the CPU. Dropping the per-motor status query would halve the frame count (about 530 Hz); CAN-FD would give more but needs FD-capable adapters and motors (untested).

Loop timing at 200 Hz (10 minutes, 120001 cycles, arms real, hands mock, including one `go_ready` and `home` move): period mean 5.0000 ms, std 0.016-0.021 ms, p99.9 5.10-5.11 ms, max 5.17 ms, **0 periods above 5.5 ms**; `controller_manager` cycle mean 361 us (max 455 us); `openarm_hardware` read 31-49 us and write about 116 us (max 204 us); trajectory controllers about 3 us.

Arms:

| Check | Result |
|---|---|
| Joint directions (+0.1 to +0.4 rad per joint, both arms, visual) | All match the URDF axes: J1 right forward / left backward; J2 both outward (right +, left -); J3 both forearm tips swing to the robot's right (upper arm turns clockwise seen from above); J4 both elbows bend forward; J5 both clockwise seen from the elbow towards the hand; J6 right palm backward / left palm forward (URDF axes are opposite); J7 both hands swing to the robot's left. Angles around 5 deg are not visible for J2-J4; use at least 20 deg with the elbow bent |
| `/joint_states` against the raw motor frames | A read-only raw-socket listener decoded the Damiao state frames (IDs `0x11`-`0x17`, position range 12.5 rad) and compared them with `/joint_states`: all 14 joints agree within 0.02 deg at the hanging pose and in a test pose, signs and zero points included (with the O6 hands mounted) |
| Gains | Upstream defaults: kp 70 / 70 / 70 / 60 / 10 / 10 / 10, kd 2.75 / 2.5 / 2.0 / 2.0 / 0.7 / 0.6 / 0.5. No oscillation; steady-state error from gravity about 3-4 deg (J4 at 1.2 rad stops at 64.4-65.0 deg), not tuned |
| `go_ready.py`, `arm_pose.py loop23` (twice, hands mounted) | Reached, error code 0; peaks within 4 deg of the targets (J2 80 deg target reaches 76-77 deg), repeat runs differ by less than 0.3 deg, return to hanging within 0.7 deg, no ERROR in the log |

O6 hands (arms mock, official SDK not running; `speed` 60, `torque` 100 set in the container copy of the xacro, repository defaults stay 255 / 255):

| Check | Result |
|---|---|
| Small moves per joint, both hands | All trajectories SUCCEEDED; raw values match the formula within 1 step; visual check normal |
| Fault isolation (`ip link set <if> down`, simulated unplug) | The first CAN write error appears within 40-113 ms; only that hand's hardware component and its two controllers are deactivated, the other hand and the arms stay active. After `ip link set <if> up`, `set_hardware_component_state ... active` and re-activating the two controllers, the hand works again |
| Speed / torque (`0x05` / `0x02` registers) | The speed readback follows the setting (about raw steps per second: 60 gives about 60). Torque 30 does not move the fingers (goal still reports SUCCEEDED), torque 60 moves them, torque 100 works and holds a soft object without a fault code. Position queries return the pre-move pose for the frame that carries a set-position command |
| Open issue | Once, after holding an object (fingers blocked) and sending an open command, the hand did not open for about 25 s while a separate raw-socket script was also polling the same bus; it opened after a second open command. A clean repeat (ROS only, torque 60, fingers blocked for 6 s) opened normally. Cause unknown; a driver-side load/temperature guard is recommended before real grasping |
| Not supported / not done | Current query `0x36` gets no reply from either hand; no angle gauge measurement; no physical unplug test |

O6 mounting: the repository URDF used the pinch-gripper mount; on the real robot (arms hanging, joints at zero) the fingers point down, the palm faces the body midline and the thumb points forward. The mount joints are now rpy (pi, 0, +pi/2) for the right hand and (pi, 0, -pi/2) for the left hand with xyz (0.0005, 0, -0.05) m (the offset was adjusted by eye in RViz). A pose comparison of the model against the real arms (elbows bent 40 deg, other joints 10-15 deg) matched.

RViz on the PTL desktop (the control container has no display): run `rviz2` on the host with the same DDS settings as the container (`ROS_DOMAIN_ID=42`, `rmw_cyclonedds_cpp`), `DISPLAY=:0` and `XAUTHORITY` set to the Xwayland auth file of the logged-in session, config `openarm_o6_description/rviz/openarm_o6.rviz`; the host needs the workspace that provides the description packages for the meshes.

Notes:

- Stopping `ros2 launch` after `ros2_control_node` has exited may need SIGTERM; check for leftover `robot_state_publisher` processes (a stale one keeps publishing an old `/robot_description`).
- The state broadcasters are configured for 500 Hz; with a 200 Hz `controller_manager` they are limited to 200 Hz and log a warning at start.
- Motors are enabled (green LED) while the bringup runs and hang freely (no brakes) when it stops; stop it only with the arms hanging or supported.

### P2.9 Arms and hands on separate buses (2026-12-21)

Each O6 hand now has its own PEAK PCAN-USB adapter (`peak_usb`, classic CAN 1 Mbps), so four buses are used: `arm_r`, `arm_l` (gs_usb, matched by USB serial) and `hand_r`, `hand_l`.

| Topic | Result |
|---|---|
| Naming | The PEAK adapters report serial `FFFFFFFF`, so the rules match the adapter's port on the USB hub, not its serial: `ACTION=="add", SUBSYSTEM=="net", KERNEL=="can*", DRIVERS=="peak_usb", KERNELS=="3-?.3:1.0", NAME="hand_r"` (and `3-?.4` for `hand_l`; `3` is the USB bus of the hub, `?` any root port, the last digit the hub port), plus `/etc/systemd/network/10-hand-r.network` and `10-hand-l.network` with `BitRate=1000000`. A first version with the root port written in (`3-4.3`) stopped matching when the hub was moved to another root port. An interface that is already up has to be taken down and renamed once. Swapping the two PEAK adapters between hub ports swaps the names. Since 2026-12-30 `can_setup.sh` writes these rules itself (tested against a fake device tree only; check left / right with the ID queries after the first run) |
| Container hand-over | Four `nic` devices (`nictype=physical`) in the `control` container. If the container had created `vcan` interfaces (see Pitfalls), restart it once after the real adapters are present. The containers do not start at boot (`boot.autostart` unset): run `lxc start control` after a reboot; the four interfaces come up at 1 Mbps by `can-up`. When an adapter is re-plugged or the hub is moved, the interfaces disappear from the container, so `lxc restart control` is needed again |
| After reboot and port changes (2026-12-22) | Reboot, moving the hub to another root port and back, and swapping the two arm adapters between hub ports: `arm_r` / `arm_l` followed their serials, `hand_r` / `hand_l` their hub ports, and all four buses answered (right hand `0x27`, left hand `0x28`, both arms `0x11`-`0x17`). One more finding: both O6 hands were silent after one of the moves even though USB and the interfaces looked fine (no reply at any ID or bitrate, `bus-errors` stayed 0 when sending at a wrong bitrate, meaning no node on the bus); re-seating the CAN cables / hand power fixed it |
| IDs (read-only requests) | Right hand `0x27` on `hand_r`, left hand `0x28` on `hand_l` (3/3 replies each, no reply for the other ID). Both arms: J1-J7 with send IDs `0x01`-`0x07` and receive IDs `0x11`-`0x17`, confirmed with Damiao register reads of ESC_ID / MST_ID (`0x7FF` frames), without any control or disable command |
| Bringup | `use_mock_hardware:=false use_mock_hands:=false`: all four hardware components `active` with `state_timeout_ms` 200, still active after 2 minutes idle |
| Bus load (200 Hz) | `arm_r` / `arm_l` 75 % (5600 frames/s each), `hand_r` / `hand_l` 0 % (about 100 frames/s); CAN errors 0 on all four buses |
| Arms and hands together | Arm `loop23` and both hands counting 1-5-1 run at the same time; the components stay `active`, no ERROR in the log |
| Fault isolation | `ip link set hand_r down` deactivates only `linker_o6_right_hardware_interface`; both arms and the left hand stay `active` |
| Hand speed | `speed` / `torque` 255 / 255 (the defaults); the hands finish a 0.9 s stroke per gesture |
| Arm motion | Arm speed 1.5 rad/s showed no larger position jitter than 0.15 rad/s in `/joint_states` (about 0.1 mrad residual both); visually no tremor at 1.0 rad/s |

Why the arm bus is still limited to about 260 Hz: each arm bus carries 28 frames per cycle (see P2.8), so moving the hands to their own buses removes the hand traffic but does not raise the arm limit. The O6 answers about 500 queries per second, and a model-driven controller (about 10-50 Hz actions) does not need more than 200 Hz arms / 60-100 Hz hands.

Demo: `ros2 run openarm_o6_bringup demo_arms_hands.py` (bringup in `mode:=manual`, arms free to move) runs the arm `loop23` (8 cycles, 1.0 rad/s, about 34 s) and the hand counting (2 rounds, about 22 s) together; options: `--repeat`, `--arm-speed` (max 1.5), `--rounds`, `--stroke`, `--hold`, `--dry-run`.

---

## P3 Safety Layer

Packages:

| Package | Content |
|---|---|
| `src/teleop/teleop_msgs` | `TeleopAction` (deadman + joint targets for left/right arm and hand), `SafetyState` |
| `src/teleop/teleop_safety` | `safety_monitor_node` (C++, LXD `control`, 500 Hz), `config/safety.yaml`, `scripts/safety_test.py` (acceptance test), unit tests |

Data flow (`mode:=teleop`):

```
/teleop_action (TeleopAction, from retargeting / VLA)  --+
/emergency_stop (std_msgs/Bool, transient local)       --+--> safety_monitor_node --> /{left,right}_arm_controller/commands
/joint_states                                          --+          500 Hz            /{left,right}_gripper_controller/commands
                                                                                      /teleop/safety_state (50 Hz + on change)
```

### P3.1 Behavior

| Function | Implementation |
|---|---|
| States | `ACTIVE` (forward limited targets), `HOLD` (freeze outputs), `ESTOP` (freeze, latched) |
| Command timeout | no `/teleop_action` for `command_timeout` = 80 ms -> `HOLD` (80 ms + one 2 ms cycle < 100 ms requirement) |
| Deadman | `TeleopAction.deadman == false` -> `HOLD` |
| E-stop | `/emergency_stop` true -> `ESTOP`, latched; clear with `/emergency_stop` false **and** `ros2 service call /safety_monitor/reset std_srvs/srv/Trigger` (refused while still pressed) |
| Soft joint limits | URDF limits minus `soft_limit_margin` (0.02 rad) |
| Velocity limit | per joint `min(URDF velocity, group max_velocity)` (arms 1.0, hands 2.0 rad/s); also interpolates 100 Hz targets to 500 Hz |
| Workspace | KDL FK of `world -> openarm_{left,right}_link7`, axis-aligned box per arm; a step is rejected if it moves the tip farther outside the box (motion back toward the box is allowed). **Box values in `safety.yaml` are placeholders** |
| Engage check | after any `HOLD`/`ESTOP`, the first target must be within `max_start_error` (0.2 rad, hands 2.0) of the current output, otherwise the group stays still |
| Re-sync while held | if the measured position differs from the held output by more than `resync_threshold` (0.05 rad), the output follows it (robot moved by another controller or sagged) |
| Start-up | outputs start from the measured `/joint_states`, so activation never moves the robot |
| Hardware fault | stale `/joint_states` (> 100 ms) for a group -> that group is frozen and reported in `faulted_groups`; other groups continue |

Controller-level changes for P3: one `JointStateBroadcaster` per hardware component (a failing hand no longer stops the arm states);
`bringup.launch.py mode:=teleop` activates the forward controllers and starts the safety monitor.

The software e-stop is a controlled stop (hold position). It does not replace the hardware e-stop that cuts motor power.

### P3.2 Run

Inside the `control` container (`sudo lxc exec control -- bash -ic '<command>'`):

```bash
ros2 launch openarm_o6_bringup bringup.launch.py mode:=teleop          # + use_mock_hardware:=false on the real robot
ros2 topic echo /teleop/safety_state
ros2 topic pub --once /emergency_stop std_msgs/msg/Bool "{data: true}"   # e-stop
ros2 topic pub --once /emergency_stop std_msgs/msg/Bool "{data: false}"
ros2 service call /safety_monitor/reset std_srvs/srv/Trigger
```

### P3.3 Test report (mock hardware, 2026-11-27)

Acceptance test `ros2 run teleop_safety safety_test.py` (left arm, actions streamed at 100 Hz like retargeting;
timing events are triggered while the output is still moving):

| Test | Result | Detail |
|---|---|---|
| Command timeout -> hold | PASS | n=20, stop after last command: max 80.3 ms, mean 80.1 ms (requirement 100 ms), stopped short of target 20/20 |
| E-stop | PASS | n=100, effective 100/100 (no output change while commands keep streaming), latency max 0.4 ms, mean 0.1 ms |
| E-stop latch | PASS | reset refused while pressed; reset after release OK |
| Deadman release -> hold | PASS | n=10, max 10.0 ms (one 100 Hz action period) |
| Soft position limit | PASS | joint7 target 2.5 -> output 1.5508 rad (1.5708 - 0.02) |
| Velocity limit | PASS | 2.5 rad step -> 0.980 rad/s (limit 1.0) |
| Refuse far start target | PASS | 0.5 rad jump after hold: no motion, reason "target too far from current position" |

Additional checks:

| Check | Result |
|---|---|
| Unit tests (`colcon test --packages-select teleop_safety`) | pass |
| Workspace box (left box z max set to 0.30 m, tip starts at z 0.261) | joint4 sweep stops with the tip at z 0.300, `limited_groups=[left_arm]` |
| Fault isolation (fake O6, right hand killed) | arms and left hand `/joint_states` continue at ~500 Hz; `faulted_groups=[right_hand]`; right hand broadcaster/controllers deactivated by ros2_control |
| Outputs | 500 Hz on each command topic |

Latencies are measured at the safety monitor output (ROS topic). Robot-side stopping distance depends on the
motor controllers and must be measured on the real arms (P3 on hardware).

### P3.4 Pending (needs hardware)

- Measure the workspace box on the real cell and update `safety.yaml`.
- Manual motor power switch within reach of the assistant (required); software e-stop via `/emergency_stop`.
- Hardware e-stop button (optional, not purchased yet): wiring (motor power cut) and a ROS input (e.g. USB/GPIO -> `/emergency_stop`).
- Repeat the acceptance test on the real arms and measure stopping distance/time.
- Decide whether a hand fault should hold the whole system (currently only the faulted group is held).

---

## P4 Teleoperation (simulated operator inputs)

Input devices are not available yet. The chain is built and tested with a simulated operator; the device
bridges are written against the vendor SDKs and still have to be verified.

Operator setup (decided): **Pico Motion Trackers strapped to the wrists / glove backs** give the wrist poses,
Manus gloves give the fingers (hands stay free), the headset gives the head pose. The deadman / clutch (`/teleop/deadman`)
is published by an assistant from the keyboard (below); a foot pedal is optional (not purchased yet).

```bash
ros2 topic pub -r 50 /teleop/deadman std_msgs/msg/Bool "{data: true}"   # running = pressed, Ctrl-C = released (0.2 s timeout)
```

### P4.1 Packages

| Package | Runs in | Content |
|---|---|---|
| `teleop_msgs` | both | + `HandSkeleton` (glove joint names and angles) |
| `teleop_retargeting` | LXD `teleop` | `retarget_node` (arm IK + clutch, O6 finger map), `fake_operator`, `latency_probe`, `config/retarget.yaml`, `config/hand_map.yaml` |
| `pico_bridge` | LXD `teleop` | `pico_bridge_node` (XRoboToolkit Python SDK -> poses), `xr_frames.py` (OpenXR / Unity -> ROS frame conversion) |
| `openarm_o6_bringup` | LXD `control` | + `go_ready.py`: move both arms to a ready pose with the trajectory controllers, then restore the forward controllers |
| `teleop_safety` | LXD `control` | + `resync_threshold`: while a group is held, its output follows the measured position if the robot was moved by something else (controller switch, sag), so switching back never jumps; + per-group `max_start_error` (hands 2.0 rad) |

Topics:

| Topic | Type | From |
|---|---|---|
| `/pico/head_pose`, `/pico/{left,right}_hand_pose` | `geometry_msgs/PoseStamped` (frame `pico_world`, ROS axes) | `pico_bridge` (wrist = motion tracker) |
| `/manus/{left,right}_hand` | `teleop_msgs/HandSkeleton` (Manus ergonomics, rad) | `manus_bridge` |
| `/teleop/deadman` | `std_msgs/Bool`, published continuously (>= 50 Hz) | keyboard `ros2 topic pub`; optional foot pedal node |
| `/teleop_action` | `teleop_msgs/TeleopAction`, 100 Hz | `retarget_node` |

### P4.2 Retargeting

- **Arms (clutch-relative)**: when the deadman is pressed, the current operator wrist pose and the robot hand pose
  (`{l,r}h_hand_base_link`, FK of the measured joints) are anchored. While pressed, the operator's motion since
  the anchor (rotated by the operator-to-robot yaw, translation scaled by `translation_scale`) is applied to the
  robot anchor. Releasing and re-pressing re-anchors, so the tracker mounting offset does not need calibration.
- **IK**: Pinocchio damped least squares on a reduced 7-joint model per arm, 20 iterations max, position + 0.3 x
  orientation weight, null-space pull to mid-range, limits shrunk by 0.03 rad (inside the safety soft limits).
- **Yaw calibration**: `ros2 service call /retarget_node/calibrate std_srvs/srv/Trigger` with the operator facing
  the robot's forward direction (uses the head yaw).
- **Hands**: each O6 joint = linear map of the mean of its glove inputs ([`hand_map.yaml`](../ros2_ws/src/teleop/teleop_retargeting/config/hand_map.yaml)).
  Per-operator calibration: hold the hand open -> `~/calibrate_hands_open`, make a fist -> `~/calibrate_hands_closed`.
  The thumb has its own two services that touch only the thumb joints: thumb spread away from the index (wide L) ->
  `~/calibrate_thumb_open`, thumb bent across the palm -> `~/calibrate_thumb_closed`.
- **Frame conversion** (`pico_bridge`): `input_convention:=openxr` (right-handed, y up, -z forward) or `unity`
  (left-handed); unit-tested against the basis change. Which one XRoboToolkit delivers must be checked on the headset.

### P4.3 Build and run

```bash
# LXD control container: builds the control workspace (includes teleop_msgs / teleop_safety), see P2.2
sudo bash system_config/scripts/p2c_setup_control_lxd.sh
# LXD teleop container: copies teleop_msgs / teleop_retargeting / pico_bridge, rosdep (pinocchio), colcon, snapshot p4-teleop
sudo bash system_config/scripts/p4_setup_teleop_lxd.sh

# Run (mock hardware; nothing starts automatically)
sudo lxc exec control -- bash -ic 'ros2 launch openarm_o6_bringup bringup.launch.py mode:=teleop'
sudo lxc exec control -- bash -ic 'ros2 run openarm_o6_bringup go_ready.py'            # deadman released
sudo lxc exec teleop -- bash -c 'source /root/teleop_ws/install/setup.bash; ros2 launch teleop_retargeting teleop.launch.py fake_operator:=true'
```

The fake operator moves both wrists on 5 cm circles (y-z plane, 4 s period) with +-0.3 rad roll, opens/closes the
fingers and keeps the deadman pressed.

### P4.4 Verification (mock hardware, simulated operator, 2026-11-27)

| Check | Result |
|---|---|
| Unit tests | `teleop_retargeting` 5 (hand map, calibration, relative mapping, IK reaches 50 random targets < 1 mm, IK limits), `pico_bridge` 3 (OpenXR/Unity conversion) - pass |
| Tracking, retargeting on host | both hand frames trace the 5 cm circle: range x/y/z = 0.001 / 0.100 / 0.100 m; safety `ACTIVE`, arms not limited |
| Tracking, retargeting in LXD `teleop` | same result (0.001 / 0.100 / 0.100 m) across the container boundary |
| Fingers | O6 joints follow the simulated glove (e.g. `rh_index_mcp_pitch` 0.5 -> 1.2 rad) |
| Latency, probe on host -> retargeting in LXD -> safety + mock hardware on host (n=30) | `/teleop_action` 13.6 ms mean / 16.1 max; safety output 14.4 / 16.9; `/joint_states` 17.6 / 20.2 |
| Latency, all on host (n=30) | 16.2 / 20.1 / 20.1 ms (action / safety / joint_states) |
| Input jitter across lxdbr0 | `/pico/left_hand_pose` and `/teleop/deadman` 90 Hz, max gap 12 ms |
| P3 acceptance test after the safety changes | all 7 tests pass |

The in-PTL part uses ~20 ms of the 100 ms end-to-end budget (mostly the 100 Hz retargeting tick and the
500 Hz safety cycle). The rest is Pico tracking + Wi-Fi + PC Service and the real motors.

### P4.5 To do with hardware

| Device | Check |
|---|---|
| Pico 4 Ultra + 2 Motion Trackers | Verified live (P4.6): serial mapping, `input_convention:=openxr`, ~90 Hz, rotations, tracking-loss handling, facing calibration. Still open: edge-of-area behavior |
| Foot pedal (optional) | Pick a USB pedal; node publishing `/teleop/deadman` at >= 50 Hz; USB passthrough into LXD `teleop` |
| Manus | Verified 2026-12-24 (P4.5a): two Metagloves Pro, ~120 Hz, both O6 hands follow the gloves with the safety layer active. Still open: Manus gloves and Motion Trackers worn together |
| Robot | `translation_scale`, ready pose, workspace box, IK tracking on the real arms |
| End to end | latency < 100 ms (slow-motion video of operator and robot), pick-and-place |

### P4.5a Manus gloves in the `teleop` container (verified 2026-12-24)

The MANUS SDK is proprietary (Manus Software License Agreement) and is not part of this repository. Download
`MANUS_Core_<version>_SDK_Linux` from Manus and build its ROS2 package in `/root/teleop_ws/src`:

| Step | Command / note |
|---|---|
| Dependencies | `apt-get install -y libusb-1.0-0-dev libudev-dev libcurl4-openssl-dev libncurses-dev zlib1g-dev libzmq3-dev` (`libManusSDK-amd64.so` links `libzmq` even in integrated mode) |
| Build | copy the SDK's `ROS2 package` folder (x86_64 only) to `/root/teleop_ws/src/manus_sdk/ros2_package`, then `colcon build --symlink-install --packages-select manus_ros2_msgs manus_ros2 manus_bridge` |
| Run | `ros2 run manus_ros2 manus_data_publisher` (integrated mode, ~120 Hz, topics `manus_glove_<n>`), then `ros2 run manus_bridge manus_bridge_node` |
| Bridge | `manus_bridge` finds every `manus_ros2_msgs/msg/ManusGlove` topic, sorts by `side` and publishes `/manus/{left,right}_hand` (`HandSkeleton`, degrees converted to radians; parameter `angle_unit`) |
| Dongle and license | The Metagloves Pro wireless dongle (`3325:0049`) also holds the SDK license (all features enabled), so the integrated mode needs nothing else. The LXD `usb` device `manus-dongle` in the `teleop` profile matches it by id and no udev rule was needed. After the dongle moves to another USB port the device number changes and the container keeps the stale node: `lxc restart teleop`. |
| Calibration (per operator) | Hand flat open -> `calibrate_hands_open`; fist -> `calibrate_hands_closed`; then the thumb only: spread away from the index (wide L) -> `calibrate_thumb_open`, bent across the palm toward the little finger -> `calibrate_thumb_closed`. The values live in the `retarget_node` memory and are lost when it restarts |
| Verified | Two gloves, 20 ergonomics values each (degrees; thumb `ThumbSpread`, `ThumbCMCStretch`, `ThumbMCPStretch`, `ThumbIPStretch`, other fingers `...Spread`, `...MCPStretch`, `...PIPStretch`, `...DIPStretch`), `/manus/{left,right}_hand` ~120 Hz, `/teleop_action` ~100 Hz. Real O6 hands with forward controllers and the safety layer (arms holding): open, fist, single finger, pinch and thumb follow the gloves, no safety fault |
| Known limits | `ThumbSpread` has a narrow range between the thumb extremes, so the thumb yaw reaches its limit easily; fast thumb moves lag the command (safety rate limit); at a full fist the middle finger and one index finger stop about 0.4 rad short without an object |
| Still to do | Gloves and Pico Motion Trackers worn together (T9 step 9) |

### P4.6 XRoboToolkit PC Service (host)

The headset app (XRoboToolkit-Unity-Client, an Android APK) runs on the Pico and sends head / controller / tracker
poses over Wi-Fi to the **PC Service** on the PTL. `xrobotoolkit-sdk` (in LXD `teleop`, used by `pico_bridge`) reads
them from the PC Service over gRPC.

```bash
bash system_config/scripts/p4b_setup_xrt_service.sh                 # host: .deb + systemd unit xrt-pc-service
sudo bash system_config/scripts/p4_setup_teleop_lxd.sh              # adds the LXD proxy device xrt-grpc
```

| Item | Detail |
|---|---|
| Package | `XRoboToolkit_PC_Service_1.0.0_ubuntu_24.04_amd64.deb` (SHA-256 checked), installs to `/opt/apps/roboticsservice/` |
| Run | `xrt-pc-service.service` (enabled), `RoboticsServiceProcess` with `QT_QPA_PLATFORM=offscreen` (no desktop needed). Only one instance can run, so do not start the desktop launchers (`run*.sh`) at the same time |
| Ports | TCP `63901` on all interfaces (headset), `127.0.0.1:60061` gRPC (SDK); a UDP port on all interfaces that changes at every start (discovery) |
| Why on the host | The headset reaches the PTL on its Wi-Fi interface; containers sit behind `lxdbr0` NAT, which blocks the headset and the UDP discovery |
| SDK link | `xrobotoolkit-sdk` connects to the fixed address `127.0.0.1:60061`, so `p4_setup_teleop_lxd.sh` adds `lxc config device add teleop xrt-grpc proxy listen=tcp:127.0.0.1:60061 connect=tcp:127.0.0.1:60061 bind=container` |

Verification without a headset (2026-12-01): from the container `xrt.init()` prints `server connect`; headset pose and
tracker count are zero as expected; `pico_bridge_node` starts and publishes `/pico/head_pose` at ~90-100 Hz
(all-zero poses). Note: the headset app checks its license online on first start, so open it once with Internet
access before using the isolated Wi-Fi.

Verification with the headset (2026-12-01):

- The app must be in Motion Tracker mode **Object** with TrackerNum 2 and Send on; the tracker count is only reported in that mode.
- Headset and both trackers update at ~90 Hz; `/pico/*_pose` publish at 90 Hz (max gap 12 ms, std 0.3 ms).
- Axes with `input_convention:=openxr`: forward +x, left +y, up +z; 90 degree rotations about each axis read back within 10 degrees.
- Left/right is set by tracker serial number (`left_tracker_serial`, `right_tracker_serial`); confirm by moving one wrist.
- A tracker that loses tracking (for example behind the back) keeps returning its last position, and the SDK has no validity flag. `pico_bridge_node` therefore stops publishing a wrist whose position has not changed for `freeze_timeout` (0.1 s); publishing resumes about 1 s after the tracker is seen again.
- `/retarget_node/calibrate` returns the operator yaw; turning 90 degrees left changed it by +88.6 degrees.

### P4.7 RealSense cameras in LXD (RSUSB librealsense)

The cameras reach `perception-ai` through LXD `usb` devices (`/dev/bus/usb` only, no `/dev/video*`). The apt
(`librealsense2`) and ROS (`ros-jazzy-librealsense2`) packages use the V4L2 backend, so inside the container they report
"No device detected". `p4c_setup_rsusb.sh` builds librealsense v2.58.4 with `-DFORCE_RSUSB_BACKEND=ON` (libusb only) into
`/opt/librealsense-rsusb` in the container (same minor version as `ros-jazzy-realsense2-camera` 4.58.x).

```bash
bash system_config/scripts/p4c_setup_rsusb.sh      # part of setup_ptl.sh; skipped if already built
sudo lxc exec perception-ai --env LD_LIBRARY_PATH=/opt/librealsense-rsusb/lib --env PYTHONPATH=/opt/librealsense-rsusb/py \
  -- python3 /path/to/system_config/tests/rs_stream_check.py --secs 20
```

Results (2026-12-02, D435if + 2x D405, firmware 5.17.x, USB 3.2):

- All three cameras enumerate; each alone and all three together stream depth + color 848x480 at about 30 fps.
- Frame metadata (`frame_timestamp`, `sensor_timestamp`, `time_of_arrival`, `actual_fps`) is available and the timestamp domain is `global_time`, even without `librealsense2-dkms`.
- D435if IMU (accel and gyro) delivers about 250 Hz.
- The PTL has only two USB 3 controllers, so three cameras cannot each have their own; two of them share one.
- LXD attaches a `usb` device only when the container starts. A camera plugged in later does not appear (and an unplugged one leaves a stale node) until `sudo lxc restart perception-ai`.
- The USB serial in sysfs (`/sys/bus/usb/devices/*/serial`, used by the LXD `serial` filter) differs from the RealSense serial printed by `rs-enumerate-devices`; match them by the USB port (`physical_port`).

---

## Migrating to a new PTL

New PTLs use the Docker stack: see [docker.md](docker.md) (section 6 has the install steps; `setup_ptl.sh` runs the
Docker path by default). This section describes the LXD path (`LEGACY_LXD=1`), which stays the validated baseline
until the Docker stack has been re-validated with the hardware.

Everything on the host is reproducible from this repo; LXD containers and `/data` can be copied over instead of rebuilt.

### What moves how

| Item | Method |
|---|---|
| P0 platform (proxy, apt, Intel Robotics AI Suite) | `p0_setup_platform.sh` (re-run safe; uses `-resume` if a previous installer state exists) |
| P1 DDS config, LXD, profiles, containers | `p1_setup_lxd.sh` (re-run safe; `ONLY="control"` for one container) |
| P2c control workspace and RT CPU grant in LXD `control` | `p2c_setup_control_lxd.sh` (re-run safe; builds in the container, installs the `lxd-pin-cpuset` service; `CONTROL_CPUS` must match the isolated core of the new machine, see P2.2). The optional host workspace is `p2_setup_ws.sh` (`HOST_WS=1`) |
| P4 teleop packages in LXD `teleop` | `p4_setup_teleop_lxd.sh` (re-run safe; rebuilds from a fresh copy) |
| XRoboToolkit PC Service (host) | `p4b_setup_xrt_service.sh` (part of `setup_ptl.sh`, re-run safe) |
| RealSense in LXD `perception-ai` | `p4c_setup_rsusb.sh` (part of `setup_ptl.sh`, re-run safe; builds librealsense with the RSUSB backend, takes several minutes). Plug the cameras in before the container starts, or `lxc restart perception-ai` |
| LXD containers with their state | `lxd_backup.sh export` on the old PTL, `lxd_backup.sh import` on the new one (optional; otherwise P1 rebuilds them) |
| `/data` (recordings) | `rsync -aP old-ptl:/data/ /data/` or via NAS |
| CAN names | Same adapters: copy `/etc/udev/rules.d/90-can.rules` and `/etc/systemd/network/10-*.network`; new adapters: run `can_setup.sh --lxd` (hands the interfaces to `control`) |
| RT kernel + CPU isolation + poll-only idle on RT cores | `p0b_setup_rt_kernel.sh`, then reboot (not part of `setup_ptl.sh`) |
| BIOS settings | Not scripted |
| Not migrated | SSH keys, passwordless sudo, hostname/IP |

### Steps

```bash
# Old PTL (optional)
sudo bash ~/Robotics-teleop-data-collection/system_config/scripts/lxd_backup.sh export /data/backup/lxd

# New PTL (Ubuntu 24.04 installed, user with sudo)
sudo apt-get install -y git
git clone https://github.com/yanghc18/Robotics-teleop-data-collection.git ~/Robotics-teleop-data-collection
cd ~/Robotics-teleop-data-collection
LEGACY_LXD=1 PROXY=<PROXY> NO_PROXY_EXTRA=<LOCAL_SUBNETS> bash system_config/scripts/setup_ptl.sh   # omit PROXY outside the corporate network
# after a failure: fix, then  bash system_config/scripts/setup_ptl.sh --from p1   (or p2, p2c, p4, p4b, p4c)
# re-login (render, lxd groups)
sudo bash system_config/scripts/can_setup.sh --lxd                                    # plug in arm_r, arm_l, hand_r, hand_l (--virtual --lxd without hardware)
sudo bash system_config/scripts/lxd_backup.sh import <dir with the exported tar.gz>   # optional
bash system_config/scripts/p0b_setup_rt_kernel.sh                                     # RT kernel, then reboot
sudo bash system_config/scripts/p0c_setup_gs_usb.sh                                   # after the reboot into the RT kernel: gs_usb driver for the arm adapters (no-op if present)
```

`setup_ptl.sh` writes one log per step (`~/setup_p0.log`, `~/setup_p1.log`, `~/setup_p2c.log`, `~/setup_p4.log`, `~/setup_p4b.log`, `~/setup_p4c.log`; `~/setup_p2.log` with `HOST_WS=1`).
Validated on the current PTL with `--from p2` before the control container existed; `p1` (`ONLY=control`) followed by `p2c` was re-run from a freshly deleted `control` container on 2026-12-03 (about 6.5 min for `p1` and 12 min for `p2c`, including Gazebo packages pulled in by `openarm_description`; 8 packages built, mock bringup activated all 8 trajectory and state-broadcaster controllers, RT thread SCHED_FIFO 50 on core 3). A full LXD `setup_ptl.sh` run on a clean machine is still to be done (the Docker path has passed one, see [docker.md](docker.md), section 9).

---

## Pitfalls

| Symptom | Cause / Fix |
|---|---|
| No internet on PTL | Corporate proxy required; see P0.1 |
| Installer TUI hangs over SSH | Use `-auto -profile base -distro jazzy`; `robotics-installer -h` also opens the TUI |
| `pkill -f robotics-installer` kills your own SSH session | The pattern matches the SSH command line; use `pgrep -a` first and kill by PID |
| `pgrep -f <name>` wait loop over SSH never ends | It matches its own command line; use `pgrep -f '[n]ame'` |
| `lxc exec <c> -- bash -c '... pkill -f name ...'` kills its own shell | The pattern also appears in the `bash -c` command line; run `pkill -f '[n]ame'` as a separate `lxc exec` command |
| Scripts fail with `$'\r': command not found` | Files edited on Windows; run `sed -i 's/\r$//'` on them |
| `Permission denied` running `./system_config/scripts/*.sh` | Exec bit lost when files are copied/uploaded; `chmod +x system_config/scripts/*.sh` or run with `bash` |
| Long jobs die when SSH drops | Run with `nohup ... &` and log to a file |
| Host `/data` shows `nobody:nogroup` in container and is read-only | Unprivileged container UID mapping; add `shift: "true"` to the disk device (idmapped mount) |
| `lxc restart` hangs | Use `lxc restart <c> --force` |
| Script piped via `bash -s` stops after an `lxc exec` line, or `lxc snapshot` fails with a YAML unmarshal error | `lxc exec` / `lxc snapshot` / `lxc file push` read stdin; add `< /dev/null` |
| First DDS echo after starting a talker gets nothing | Discovery takes a few seconds; wait ~4 s before echo |
| `colcon build` fails on `linkerhand_O30i_right.urdf` (catkin not found) | colcon scans `third_party/`; add `third_party/COLCON_IGNORE` |
| `rosdep install` fails with "does not follow naming conventions" | Keep `linkerhand-urdf` outside `src/` |
| URDF parse error: material not unique | Both O6 URDFs define `silver`/`BlackAccent`; prefixed with `lh_`/`rh_` at build time |
| `Could not enable FIFO RT scheduling policy` | No rtprio limit. In `control` check the profile (`limits.kernel.rtprio`, `ulimit -r` inside); with the optional host workspace the user must be in the `realtime` group (re-login after `p2_setup_ws.sh`); restart all ROS processes |
| `Unable to set the CPU affinity: Invalid core numbers ['3'] ... The system has 2 cores` | The container sees fewer CPUs than `cpu_affinity` needs; the cpuset must be `0-N` (`lxd_pin_cpuset.sh control=0-3`) |
| `taskset -c 3` fails in a container (`Invalid argument`) | LXD excludes isolated cores from the container's cpuset; check `systemctl is-active lxd-pin-cpuset` and `cat /sys/fs/cgroup/lxc.payload.control/cpuset.cpus` |
| `control` does not start: `Parent device "arm_r" does not exist` | A CAN `nic` device is configured but the adapter is not plugged in; plug it in, or `lxc config device remove control <iface>` / use `can_setup.sh --virtual --lxd` |
| USB-CAN adapter (`1d50:606f`) shows in `lsusb` but there is no `canN` interface | The kernel has no `gs_usb` module (`CONFIG_CAN_GS_USB` is not set in the RT kernel); install it with DKMS, see P2.3a |
| `arm_r` moves the left arm (or the reverse) | The udev names were assigned to the wrong adapters; swap `NAME=` in `90-can.rules`, reload udev and label the adapters physically (P2.8) |
| O6 hand is deactivated (`no position report`) while the arms run | The hand shares the arm CAN bus and the 200 ms state timeout is missed under load; give the hands their own adapters (P2.8) |
| The container has `arm_r` / `hand_r` etc. but they are `vcan`, and `lxc config device remove` fails with `did not provide a link property` | `can-up` creates a `vcan` for every missing interface when `/etc/can-up.virtual` exists (`ip -br link show type can` does not list `vcan`; check `ip -d link show <iface>`). Make sure the real adapters exist on the host with the right names, then `lxc restart control` so LXD attaches the `nic` devices |
| Two PEAK adapters swap `hand_r` / `hand_l` after being moved to another hub port | PEAK adapters have no real serial (`FFFFFFFF`), so the udev rule matches the hub port (`3-?.3` / `3-?.4`); keep each adapter in its hub port and label the ports (P2.9) |
| The first CAN interface is always renamed to the same name, the second stays `canN` | The udev rule matches `ATTRS{serial}` of the USB controller (a parent device) instead of the adapter; match `ATTRS{idVendor}` + the adapter's own serial |
| cyclictest in a container shows 60-150 us spikes the host does not | `/dev/cpu_dma_latency` is not visible in the container, so the other cores may enter deep C-states; the host shows the same with a relaxed PM QoS value |
| ROS env missing in `ssh host "..."` commands | `.bashrc` returns early for non-interactive shells; export `ROS_DOMAIN_ID`, `RMW_IMPLEMENTATION`, `CYCLONEDDS_URI` explicitly |
| ros2_control loads the wrong plugins / "nodes share an exact name" | An orphaned `robot_state_publisher` from a killed launch still publishes the old `/robot_description`; kill leftover `robot_state_publisher`, `ros2_control_node`, `spawner` before relaunching |
| Latency probe shows missing samples / 400 ms outliers | A second operator source is still publishing (orphaned `fake_operator` in the container); check `pgrep -fa fake_operator` on host and in LXD |
| `ros2 run <pkg> <script>.py`: "No executable found" | The script lost its exec bit (copied from Windows) and `--symlink-install` links to the source; `chmod +x` the script |
| Robot jumps when switching from trajectory back to forward controllers | Fixed by `resync_threshold` in the safety monitor; still release the deadman before running `go_ready.py` |
| RT kernel install: `run-parts: /etc/kernel/postinst.d/dkms exited with return code 11`, no initrd for the new kernel | A DKMS module (`librealsense2-dkms`) failed to build; `p0b_setup_rt_kernel.sh` now creates the initrd; purge the module if it is not needed |
| `rs-enumerate-devices` or a ROS node in a container says "No device detected" although `lsusb` shows the camera | The apt / ROS librealsense uses the V4L2 backend and needs `/dev/video*`; use the RSUSB build from `p4c_setup_rsusb.sh` |
| Camera plugged in after the container started is missing in the container | LXD attaches `usb` devices at container start only; `sudo lxc restart perception-ai` |
| 1 kHz loop has late cycles on the isolated core | The core enters C-states between cycles; `rt-cpuidle.service` must be active (`systemctl is-active rt-cpuidle.service`); pin only the RT thread (`cpu_affinity`), not the whole process |
