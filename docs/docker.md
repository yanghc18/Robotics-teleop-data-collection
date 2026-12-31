# Docker Migration Plan (replaces the LXD containers)

Status (2026-12-30): implemented ([`docker/`](../docker), [`p1d_setup_docker.sh`](../system_config/scripts/p1d_setup_docker.sh),
Docker path in [`setup_ptl.sh`](../system_config/scripts/setup_ptl.sh)); results on the PTL, with mock and with real
arms and hands, are in [section 9](#9-first-run-on-the-ptl-2026-12-30). The LXD setup (P1, P2c, P4, P4c in [setup_steps.md](setup_steps.md)) is the
validated baseline until the Docker stack passes the re-validation in
[section 7](#7-re-validation-before-the-lxd-scripts-become-legacy).

Decisions:

| Topic | Decision |
|---|---|
| Relation to LXD | Docker **replaces** LXD on new PTLs. The LXD scripts stay in the repo, marked legacy, until section 7 passes |
| Containers | All four: `control`, `teleop`, `perception-ai`, `data` |
| Images | Built locally on every PTL from this repo (`docker compose build`). No registry, never `docker push` (the `teleop` image may contain the proprietary MANUS SDK) |
| Where things live | Host-level setup (kernel, drivers, udev, systemd, Docker engine) = `system_config/scripts/` (run on the host). Everything inside a container = `docker/` (Dockerfiles, compose, entrypoint, DDS config). Images and build cache = the local Docker engine. Runtime data = host `/data` |
| Process model | Same as LXD (D3): containers start idle (`sleep infinity`), nothing that moves the robot starts by itself; commands run with `docker compose exec` |

---

## 1. What changes and what does not

The project state on 2026-12-30 (T0-T9 done, T9 step 9 / T10 / T11 open) does not block the move: the open tests change
parameters (`retarget.yaml`, `hand_map.yaml`, `safety.yaml`) and code, not the container layout. They should, however,
be measured once on LXD first, so that a regression after the move can be attributed to Docker or to the hardware
(see section 7).

Unchanged (host-only, same scripts as today):

| Item | Script |
|---|---|
| Proxy, apt, Intel Robotics AI Suite (host part: firmware, NPU udev, `render` group) | `p0_setup_platform.sh` |
| RT kernel, CPU isolation (core 3), `rt-cpuidle.service` | `p0b_setup_rt_kernel.sh` |
| `gs_usb` DKMS driver | `p0c_setup_gs_usb.sh` |
| CAN names (`90-can.rules`) + 1 Mbps (`systemd-networkd`) | `can_setup.sh` **without** `--lxd` |
| XRoboToolkit PC Service | `p4b_setup_xrt_service.sh` |
| Docker engine (no bridge, no iptables), proxy, `docker` group, `/data`, `docker/.env`, Intel apt repos for `perception-ai` | new `p1d_setup_docker.sh` |

No udev rules are needed for the MANUS dongle or the cameras: the containers run as root and get the device nodes
through the device cgroup rule (row 8).

---

## 2. LXD -> Docker mapping

| # | LXD today | Docker / compose | Notes |
|---|---|---|---|
| 1 | `ubuntu:24.04` + `ros-jazzy-ros-base` + Cyclone DDS (P1) | `FROM ros:jazzy-ros-base` (noble) + `ros-jazzy-rmw-cyclonedds-cpp` | Stage `base` of `docker/Dockerfile`, shared by all images |
| 2 | Profile `ros2-base`: `ROS_DOMAIN_ID=42`, `RMW_IMPLEMENTATION`, `CYCLONEDDS_URI` | Image `ENV`; compose `environment: ROS_DOMAIN_ID: ${ROS_DOMAIN_ID:-42}` | Another domain for tests next to a running stack: `ROS_DOMAIN_ID=43 docker compose up -d` |
| 3 | `lxdbr0` bridge, DDS on `lxdbr0` / `eth0` | `network_mode: host` for all services; `docker/dds/cyclonedds.xml` on `lo`, unicast peers `127.0.0.1` | Docker bridge networks do not pass multicast; host networking also removes the Pico proxy and the CAN hand-over (rows 5, 9). The engine runs with `"bridge": "none", "iptables": false` (`p1d`), so it does not change the firewall (its default `FORWARD DROP` would cut `lxdbr0` while LXD still exists); builds use `network: host`. Host shell: same XML (`/etc/cyclonedds/docker/cyclonedds.xml`) |
| 4 | `limits.kernel.rtprio=99`, `memlock=unlimited` | `cap_add: [SYS_NICE, IPC_LOCK]`, `ulimits: {rtprio: 99, memlock: -1}` | `control` only |
| 5 | CAN `nic` devices (`nictype=physical`) + `can-up.service` in the container | Nothing: with host networking `arm_r/arm_l/hand_r/hand_l` stay on the host, `systemd-networkd` sets 1 Mbps and `UP` (also after re-plugging) | `can_up.sh` and `/etc/can-up.virtual` are not needed; vcan for tests is created on the host (`can_setup.sh --virtual`) |
| 6 | `lxd_pin_cpuset.sh control=0-3` (LXD hides isolated cores) | `cpuset: ${CONTROL_CPUS:-0-3}` | Verified: Docker (cgroup v2) gives the isolated core 3 to the container, `sched_getaffinity` = {0..3}, no extra service needed |
| 7 | `/dev/cpu_dma_latency` not visible (tail latency, P2.2) | Optional `devices: [/dev/cpu_dma_latency]` + a holder process | Open item from P2.2; measure with and without |
| 8 | Manus dongle `usb` device by id `3325:0049`; stale after re-plug -> `lxc restart teleop` | `volumes: [/dev/bus/usb:/dev/bus/usb]`, `device_cgroup_rules: ["c 189:* rmw"]`, `/run/udev:/run/udev:ro` | Re-plugged devices appear without a container restart (bind mount of the live `/dev/bus/usb`); to verify. Same for RealSense (row 12) |
| 9 | Proxy device `xrt-grpc` (`127.0.0.1:60061`) | Nothing: host networking reaches the PC Service directly | |
| 10 | `security.nesting=true` (`perception-ai`) | Not needed (no nested Docker) | |
| 11 | `gpu` device + NPU `unix-char /dev/accel/accel0` | `devices: [/dev/dri, /dev/accel/accel0]`, `group_add: ["${RENDER_GID}"]` | `RENDER_GID` = host `getent group render`, written to `docker/.env` by the setup script |
| 12 | RealSense `usb` devices `8086:0b3a`, `8086:0b5b` + RSUSB build (`p4c`) | Same as row 8 + RSUSB build as a Dockerfile stage | RSUSB is still needed (no `/dev/video*` mapping planned) |
| 13 | `data`: disk `/data` with `shift: "true"` | `volumes: [/data:/data]`, `user: "${HOST_UID}:${HOST_GID}"`, `HOME=/tmp` | Files on `/data` owned by the host user, not root |
| 14 | `limits.memory` 4 / 8 / 24 / 8 GiB | `mem_limit` | |
| 15 | Snapshots `p1-baseline`, `p2c-control`, `p4-teleop` | Image tags `rtdc/<svc>:latest`; keep a known-good image with `docker tag rtdc/control:latest rtdc/control:<date>` | |
| 16 | `lxd_backup.sh export/import` | Not needed (rebuild from repo); optional `docker save` / `docker load` for offline PTLs | |
| 17 | Proxy in `/etc/environment` inside each container | Build args `http_proxy/https_proxy/no_proxy` from `docker/.env`; engine proxy in `/etc/systemd/system/docker.service.d/http-proxy.conf` | Predefined build args are not stored in the image |
| 18 | `lxc exec control -- bash -ic '...'` | `docker compose exec control bash -ic '...'` | `.bashrc` sources `/opt/ros/jazzy` and the workspace; the entrypoint does the same for the main command |

---

## 3. Images (`docker/Dockerfile`)

```
docker/
  Dockerfile             # one stage per image: base, control, teleop, teleop-manus, rsusb-build, perception-ai, data
  compose.yaml
  compose.manus.yaml     # teleop target teleop-manus + named build context manus_sdk
  .env.example           # ROS_DOMAIN_ID, CONTROL_CPUS, RENDER_GID, HOST_UID/GID, proxy, COMPOSE_FILE, MANUS_SDK_DIR
  .env                   # written by p1d (not in git)
  dds/cyclonedds.xml     # lo, unicast peers 127.0.0.1
  entrypoint.sh          # source /opt/ros/jazzy + workspace, exec "$@"
  perception-ai/apt/     # Intel repos, keyrings and pins copied from the host by p1d (not in git)
.dockerignore            # .git, MANUS_Core_*/, internal/, ros2_ws/{build,install,log,third_party}, upstream clones
```

Build context = repo root.

| Stage / image | Based on | Build steps (same as the LXD script) | Source |
|---|---|---|---|
| `base` | `ros:jazzy-ros-base` | `ros-jazzy-rmw-cyclonedds-cpp ros-jazzy-demo-nodes-cpp python3-colcon-common-extensions python3-rosdep python3-vcstool python3-pip build-essential git iproute2 can-utils procps`; `rosdep update`; entrypoint; DDS XML | P1.2 |
| `rtdc/control` | `rtdc/base` | `COPY` `src/description`, `src/hardware`, `teleop_msgs`, `teleop_safety`, `*.repos`; `vcs import` (pinned commits); `rosdep install` for `--packages-up-to openarm_o6_bringup teleop_safety`, `--skip-keys "rviz2 rqt_joint_trajectory_controller"`; `colcon build` Release (no `--symlink-install` in an image); `ros-jazzy-ros2controlcli` | `p2c_setup_control_lxd.sh` |
| `rtdc/teleop` (target `teleop`) | `rtdc/base` | `COPY` `teleop_msgs teleop_retargeting pico_bridge manus_bridge`; `rosdep install`; `pip install xrobotoolkit-sdk==1.1.0 --break-system-packages`; `colcon build` | `p4_setup_teleop_lxd.sh` |
| `rtdc/teleop` (target `teleop-manus`) | stage `teleop` | `apt-get install libusb-1.0-0-dev libudev-dev libcurl4-openssl-dev libncurses-dev zlib1g-dev libzmq3-dev`; `COPY --from=manus_sdk "ROS2 package"` into `src/manus_sdk/ros2_package`; `colcon build --packages-select manus_ros2_msgs manus_ros2` | P4.5a; `manus_sdk` is a BuildKit named context (`additional_contexts: manus_sdk: ${MANUS_SDK_DIR}`), so the SDK never enters the repo or the build context |
| `rtdc/perception-ai` | `rtdc/base` | Intel apt repos of the host (P0.5, copied by `p1d`; OpenVINO pinned to `OPENVINO_VERSION`, telemetry opted out): `openvino libze1 libze-intel-gpu1 intel-opencl-icd intel-level-zero-npu intel-driver-compiler-npu ros-jazzy-openvino-node` (debconf `models=false`); RSUSB librealsense v2.58.4 from stage `rsusb-build` into `/opt/librealsense-rsusb` + `ENV LD_LIBRARY_PATH/PYTHONPATH` | P0.5, `p4c_setup_rsusb.sh` |
| `rtdc/data` | `rtdc/base` | `ros-jazzy-rosbag2` + storage plugins (MCAP); data tools later (P5) | `data.yaml` |

`teleop_msgs` is built in both `control` and `teleop` (same as LXD).

---

## 4. Compose services (`docker/compose.yaml`)

| Setting | `control` | `teleop` | `perception-ai` | `data` |
|---|---|---|---|---|
| `network_mode` | host | host | host | host |
| `environment` | `ROS_DOMAIN_ID` | same | same | same + `HOME=/tmp` |
| `init` | true (reaps orphaned launch children) | same | same | same |
| `command` | `sleep infinity` | same | same | same |
| `restart` | `unless-stopped` | same | same | same |
| `cap_add` | `SYS_NICE`, `IPC_LOCK` | - | - | - |
| `ulimits` | `rtprio: 99`, `memlock: -1` | - | - | - |
| `cpuset` | `${CONTROL_CPUS:-0-3}` (must be `0-N` for `cpu_affinity: [N]`; `p1d` derives it from the isolated core) | not set | not set | not set |
| `devices` | - (`/dev/cpu_dma_latency` optional, not added yet) | - | `/dev/dri`, `/dev/accel/accel0` | - |
| `group_add` | - | - | `${RENDER_GID}` | - |
| `device_cgroup_rules` | - | `c 189:* rmw` | `c 189:* rmw` | - |
| `volumes` | `ros-logs-control:/root/.ros/log` | `/dev/bus/usb`, `/run/udev:ro`, logs | `/dev/bus/usb`, `/run/udev:ro`, logs | `/data:/data` |
| `user` | root | root | root | `${HOST_UID}:${HOST_GID}` |
| `mem_limit` | 4g | 8g | 24g | 8g |
| `build.target` | `control` | `teleop`; `teleop-manus` with `compose.manus.yaml` | `perception-ai` | `data` |

Operation (replaces the `lxc exec` lines in P2.4 / P4.3 / P4.5a):

> **Warning: the arms move when the bringup starts.** With `use_mock_hardware:=false` the arm driver enables the motors
> and drives all 14 joints to zero (hanging straight down) within about 2 s, from wherever they are. Before launching:
> hang the arms close to that pose, clear the space around them and keep someone at the motor power switch.
> Stopping the bringup disables the motors; if a CAN adapter drops out, only cutting motor power stops the arms.

```bash
cd docker
docker compose up -d                                                      # idle containers
docker compose exec control bash -ic 'ros2 launch openarm_o6_bringup bringup.launch.py use_mock_hardware:=false'
docker compose exec control bash -ic 'ros2 run openarm_o6_bringup go_ready.py'
docker compose exec teleop  bash -ic 'ros2 run manus_ros2 manus_data_publisher'
docker compose exec teleop  bash -ic 'ros2 run manus_bridge manus_bridge_node'
docker compose exec teleop  bash -ic 'ros2 launch teleop_retargeting teleop.launch.py'
```

Code changes after the first build require `docker compose build <svc>`; for development a compose override may
bind-mount `ros2_ws/src` and build in the container (not the default).

---

## 5. Known issues that affect the Docker files

| Issue | Effect on the plan |
|---|---|
| MANUS SDK is proprietary | Separate target `teleop-manus` + named build context; images stay local; `.dockerignore` excludes `MANUS_Core_*/` |
| MANUS calibration lives in `retarget_node` memory | Unchanged by Docker; persisting it (file on a volume) is a separate improvement |
| Container-only edits on the current PTL (from 2026-12-18 tuning) | Checked 2026-12-30: the sources in LXD `control` match the repo (only comments differ; the old values are kept as `*.bak*` files) |
| `controllers.yaml` `update_rate` | Repo has 200 Hz (validated, T5); no action |
| RT tail latency (`/dev/cpu_dma_latency`) | Optional device row 7; measure |
| T9 step 9, T10, T11 open | No effect on the layout; record LXD numbers first (section 7) |
| Elbow retargeting, thumb yaw range | Code / config only |
| Host RViz | Host ROS uses `docker/dds/cyclonedds.xml` too; otherwise run RViz in a GUI-enabled container (X11 socket) |

---

## 6. Install steps on a new PTL

### 6.1 Host

```bash
sudo apt-get install -y git
git clone https://github.com/yanghc18/Robotics-teleop-data-collection.git ~/Robotics-teleop-data-collection
cd ~/Robotics-teleop-data-collection
# 1-3 in one go: P0 platform, P1d Docker engine + host settings, P2d image build, P4b PC Service
PROXY=<PROXY> NO_PROXY_EXTRA=<LOCAL_SUBNETS> bash system_config/scripts/setup_ptl.sh       # omit PROXY outside the corporate network
# or step by step:
#   bash system_config/scripts/p0_setup_platform.sh             (proxy, apt, firmware, NPU udev, render group)
#   sudo -E bash system_config/scripts/p1d_setup_docker.sh      (engine without bridge/iptables, proxy, docker group, /data,
#                                                                docker/.env, Intel apt repos for perception-ai, DDS XML)
#   cd docker && docker compose build
#   bash system_config/scripts/p4b_setup_xrt_service.sh
# 4. RT kernel + core isolation, then reboot
bash system_config/scripts/p0b_setup_rt_kernel.sh && sudo reboot
# 5. After the reboot: gs_usb driver; re-run p1d so that CONTROL_CPUS follows the isolated core
sudo bash system_config/scripts/p0c_setup_gs_usb.sh
sudo -E bash system_config/scripts/p1d_setup_docker.sh
# 6. CAN names + 1 Mbps on the host: unplug all four adapters first (see below; --virtual without hardware)
sudo bash system_config/scripts/can_setup.sh
```

CAN adapters (step 6): plug them in one by one when the script asks, in the order `arm_r`, `arm_l`, `hand_r`, `hand_l`.

| Adapter | Named by | After the first run |
|---|---|---|
| `arm_r`, `arm_l` (candleLight, `gs_usb`) | USB serial | Any USB port |
| `hand_r`, `hand_l` (PEAK PCAN-USB, serial `FFFFFFFF`) | USB port | Keep each in the same port; swapping them swaps left and right. A hub may move to another PTL socket |

The rules are in `/etc/udev/rules.d/90-can.rules`; delete an adapter's line there to register it again. Label the adapters and hub ports.

`HOST_DDS=docker` (default when LXD is not installed) points the host shell (`# teleop-ros-env` in `~/.bashrc`) to
`/etc/cyclonedds/docker/cyclonedds.xml`; with LXD still installed `p1d` leaves the host shell alone.

### 6.2 Images

```bash
cd docker
# MANUS gloves: uncomment COMPOSE_FILE and MANUS_SDK_DIR in .env first
docker compose build
docker compose up -d
```

The MANUS SDK (`MANUS_Core_<version>_SDK_Linux`) is downloaded from Manus by the user and placed outside the repo
(for example `~/vendor/`); `MANUS_SDK_DIR` points to it.

### 6.3 Not migrated

BIOS settings, SSH keys, hostname / IP, Pico Wi-Fi access point and the PTL wireless interface (site specific),
`/data` contents (`rsync` from the old PTL), per-operator MANUS calibration.

---

## 7. Re-validation before the LXD scripts become legacy

Run on the same PTL (stop LXD `control` first: the CAN interfaces can belong to only one side).

| Check | Baseline (LXD) | Pass | Docker, 2026-12-30 |
|---|---|---|---|
| DDS host <-> each container, container <-> container (P1.3) | OK | OK | Pass |
| `ulimit -r`, `sched_getaffinity` = 4 CPUs, RT thread `FF 50` on core 3 | P2.2 | same | Pass |
| 1 kHz / 200 Hz loop, 600k cycles (`cm_period_check.py`) | P2.2: std 0.011 ms, 0.096 % > 1.1 ms (1 kHz); T5: std 0.016-0.021 ms (200 Hz) | not worse | 200 Hz, 120k cycles with real arms: std 0.021 ms |
| CAN bus load 200 Hz, 10 min, 0 overruns | T5: 75 % | same | Pass for the arm buses: 75 %, no errors, no overrun (left hand simulated) |
| P3 `safety_test.py` | 7 / 7 pass | 7 / 7 | 7 / 7 with mock hardware; not run on the real arms |
| In-PTL latency (`latency_probe`, P4.4) | ~18 ms to `/joint_states` | <= 20 ms | Open: 27.2 ms mean (mock, 200 Hz loop; the baseline was taken at 1 kHz) |
| MANUS `/manus/*_hand` rate; dongle re-plug without container restart | ~120 Hz; LXD needs restart | ~120 Hz; no restart | Not run |
| Pico poses via PC Service | ~90 Hz | ~90 Hz | Not run |
| RealSense 3 cameras (`rs_stream_check.py`) | ~30 fps each | same | Not run |
| OpenVINO devices in `perception-ai` | CPU, GPU, NPU | same | Pass |
| Real arms: `go_ready`, O6 follow test (T9 steps 7-8) | pass | pass | Not run (the arms only moved to zero at bringup) |

When all rows pass: mark `p1_setup_lxd.sh`, `p2c_setup_control_lxd.sh`, `p4_setup_teleop_lxd.sh`, `p4c_setup_rsusb.sh`,
`can_up.sh`, `lxd_pin_cpuset.sh`, `lxd_backup.sh` and `system_config/lxd/` as legacy, and update README, setup_steps
("Migrating to a new PTL") and the architecture diagram.

---

## 8. Work items

| # | Item | Status |
|---|---|---|
| 1 | Diff container-only edits against the repo | Done 2026-12-30: no difference except comments |
| 2 | `docker/` files, `.dockerignore` | Done |
| 3 | `p1d_setup_docker.sh`, `setup_ptl.sh` Docker path (`LEGACY_LXD=1` for LXD), `can_setup.sh` fetches the Anvil script when the host has no `third_party` checkout | Done |
| 4 | Re-validation without hardware (section 9) | Done |
| 5 | Re-validation with hardware: CAN / real arms, MANUS, Pico, RealSense (section 7) | Partly done 2026-12-30: CAN and bringup with real arms and hands. Open: commanded motion, `safety_test.py` and latency on the real arms, MANUS, Pico, RealSense |
| 6 | Mark the LXD scripts legacy, update the architecture diagram | After item 5 |
| 7 | Optional: hold `/dev/cpu_dma_latency` for the control loop | Open |

---

## 9. First run on the PTL (2026-12-30)

Docker 29.10 (`download.docker.com`), Compose v5, installed by `p1d` next to the running LXD stack. Images built from the
repo with the corporate proxy in about 9 minutes (first build): `control` 7.7 GB (Gazebo packages pulled in by
`openarm_description`), `teleop` 2.7 GB (with the MANUS SDK), `perception-ai` 4.1 GB, `data` 1.4 GB.
The checks with mock hardware ran on ROS domain 43, next to the LXD stack on domain 42.

| Check | Result |
|---|---|
| LXD stack after installing Docker | Unchanged: containers keep their `lxdbr0` addresses, `teleop` <-> `control` DDS works, the host (LXD DDS config) still receives `/joint_states` from LXD `control` |
| DDS, loopback config | `teleop` -> `control`, `perception-ai`, `data` and -> host; host -> `control`: all received |
| `control`: RT limits | `ulimit -r` 99, memlock unlimited, `sched_getaffinity` = {0, 1, 2, 3}, `chrt -f 80` on core 3 works |
| `control`: mock bringup, `mode:=manual` | All 8 trajectory / state-broadcaster controllers active, forward controllers inactive; `Successful set up FIFO RT scheduling policy with priority 50`; RT thread `FF 50` on core 3 |
| 200 Hz loop, 120 s (24k cycles, `cm_period_check.py`) | Period mean 5.000 ms, std 0.0167 ms, p99.9 5.104 ms, max 5.131 ms; CM `total_time` mean 53.6 us / max 102.9 us. Not comparable with P2.2 (1 kHz there; here the LXD `ros2_control_node` was still running its RT thread on the same core 3) |
| P3 `safety_test.py`, `mode:=teleop` | 7 / 7 pass (command timeout max 80.2 ms, e-stop 100/100 max 2.6 ms, latch, deadman max 9.7 ms, soft limit, velocity limit 0.996 rad/s, refuse far start) |
| In-PTL latency (`go_ready.py`, retargeting in `teleop`, `latency_probe`, n=30) | `/teleop_action` 18.0 / 21.5 ms (mean / max), safety output 19.4 / 32.1 ms, `/joint_states` 27.2 / 46.8 ms. P4.4 (LXD, 1 kHz mock) was 13.6 / 14.4 / 17.6 ms; the loop now runs at 200 Hz (T5) |
| `teleop` | `xrobotoolkit_sdk`, `pinocchio` import; unit tests 11 passed, 2 skipped; PC Service gRPC `127.0.0.1:60061` reachable from the container (host network); MANUS packages built |
| `perception-ai` | OpenVINO 2026.5.0: CPU (Core Ultra X7 368H), GPU (Arc B390), NPU (AI Boost); `/dev/dri`, `/dev/accel/accel0` with the `render` group |
| `data` | `ros2 bag record -s mcap` to `/data`: 8 messages, files owned by the host user |
| Not tested in this run (hardware not connected) | CAN / real arms and hands (see below), MANUS gloves, Pico headset, RealSense cameras |

### With real arms and hands (same day, domain 42, LXD `control` stopped)

| Check | Result |
|---|---|
| CAN | `arm_r`, `arm_l`, `hand_r`, `hand_l` stay on the host at 1 Mbps and are used from `control` directly (host network). J1-J7 on both arms and both hands answer ID queries; the left hand was silent for part of the day and came back (cause not found) |
| Bringup, both arms and right hand real, left hand simulated, 10 min (120001 cycles) | Period std 0.021 ms, p99.9 5.12 ms, max 5.16 ms, none above 5.5 ms; CM `total_time` mean 366 us / max 556 us (LXD T5: 361 / 455 us); arm bus load 75 % (max 77 %); 0 CAN errors, no overrun; RT thread `FF 50` on core 3 |
| Bringup, all four devices real | 8 / 8 controllers and 4 / 4 hardware components active; no 10 min run |
| Startup and stop | The arms move to zero at bringup (section 4); after stopping, all 14 arm motors report disabled |
| Not tested | Trajectories / `go_ready`, finger motion, `safety_test.py` and latency on the real arms, teleoperation |

### Clean install on a second PTL (2026-12-31)

Core Ultra X7 358H, fresh Ubuntu 24.04.4, Docker only (no LXD), following section 6. No CAN adapters or other devices
connected.

| Check | Result |
|---|---|
| `setup_ptl.sh` (P0, P1d, P2d, P4b), RT kernel, `gs_usb` | Pass (P0 needed re-runs, see the pitfalls below) |
| OpenVINO 2026.5.0, host and `perception-ai` | CPU, GPU, NPU |
| `control`: mock bringup, `mode:=manual` | 8 trajectory / state-broadcaster controllers active; RT thread `FF 50` on core 3; host receives `/joint_states` |
| 200 Hz loop, 120 s (24k cycles) | Period std 0.0098 ms, p99.9 5.099 ms, max 5.118 ms; CM `total_time` mean 56.5 us / max 79.9 us |
| P3 `safety_test.py`, `mode:=teleop` | 7 / 7 pass (command timeout max 78.7 ms, e-stop max 0.4 ms) |
| Not tested | Mock teleoperation and latency |

### Pitfalls found

| Symptom | Cause / fix |
|---|---|
| P0 stops in robotics-installer with `GitHub API rate limit exceeded` | The anonymous quota is per public IP, shared behind a corporate proxy. Wait for the reset time in the message and re-run; finished stages are skipped (`-resume`) |
| `p1d` reports `missing oneapi` | Newer robotics-installer releases ship `amr-package-pins` instead; `p1d` copies whichever exists |
| Host `ros2` sees nothing although `CYCLONEDDS_URI` was exported | Sourcing `/opt/ros/jazzy/setup.bash` on the host runs the environment hooks of the Intel Robotics SDK packages `picknplace` and `rvc`, which **set `CYCLONEDDS_URI`** to their own XML. Export `CYCLONEDDS_URI` after sourcing (the `# teleop-ros-env` block in `~/.bashrc` comes after the source line). The images do not contain these packages |
| `ros2 topic echo` in one container reports "does not appear to be published" while a listener in another container receives | With the host network all containers and the host share one `ros2 daemon` per domain (`127.0.0.1`); a daemon started with another DDS config answers for everyone. `ros2 daemon stop`, or use `--no-daemon` |
| `perception-ai`: `ros-jazzy-openvino-node` 2025.3 not installable | The AMR repo now only has 2026.x; the host's 2025.3 pin is not copied (`p1d`) and the image pins OpenVINO and the node to `OPENVINO_VERSION` (2026.5.0). Mixing `openvino` 2026.5.1 with the node 2026.5.0 fails with a file conflict |
| Python using OpenVINO never exits in `perception-ai` | OpenVINO telemetry connects to Google Analytics when `Core()` is created; without a proxy the connection hangs until the TCP timeout and the interpreter waits for it at exit. The image runs `opt_in_out --opt_out` |
| `docker compose build` fails on network access | The engine has no bridge (`"bridge": "none"`); builds use `network: host` (set in `compose.yaml`) |
