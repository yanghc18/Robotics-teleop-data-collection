# Robotics-teleop-data-collection

Teleoperation and multi-modal data collection platform built on Intel PTL + Intel Robotics AI Suite.

**Workflow:** Pico 4 Ultra + Manus Gloves → Teleoperation → OpenARM 2.0 + Linker Bot O6 → Multi-modal Data Collection → Demonstration Dataset (LeRobot) for Imitation Learning / VLA.

## Platform

| Item | Spec |
|---|---|
| Compute | Intel PTL 368H, Ubuntu 24.04 LTS, PREEMPT_RT, iGPU/NPU, NVMe, I226 |
| Software | ROS2 Jazzy, ros2_control, MoveIt2, OpenVINO, Intel Robotics AI Suite |
| Arms | OpenARM 2.0 x2, Anvil Robotics edition ([anvil-robotics/openarm](https://github.com/anvil-robotics/openarm)), classic CAN 1 Mbps (CAN-FD untested) |
| Hands | Linker Bot O6 x2 (CAN) |
| XR | Pico 4 Ultra (head) + 2 Pico Motion Trackers (wrists); deadman / clutch from the keyboard (foot pedal optional) |
| Hand mocap | Manus Gloves (Linux SDK) |
| Cameras | RealSense D435i (head), RealSense D405 x2 (wrists) |
| Containers | Hybrid: the host keeps the RT kernel, CPU isolation, CAN adapters, Wi-Fi, USB and the XRoboToolkit PC Service; ros2_control, teleoperation, perception and data tools run in four containers. Validated on LXD; the Docker stack ([docs/docker.md](docs/docker.md)) replaces it on new PTLs (re-validation with hardware partly done) |

## Architecture

```mermaid
flowchart LR
  XR[Pico headset + trackers] -->|Wi-Fi| PCS[XRoboToolkit PC Service]
  MAN[Manus gloves + dongle] -->|USB| USB[USB ports]
  CAM[RealSense x3] -->|USB| USB
  PCS -->|gRPC proxy| TEL[LXD teleop<br/>pico_bridge, manus_bridge, retargeting]
  USB -->|dongle passthrough| TEL
  USB -->|camera passthrough| PER[LXD perception-ai]
  TEL -->|/teleop_action| CTL[LXD control<br/>teleop_safety + ros2_control 200 Hz<br/>RT thread on the isolated core]
  CTL -->|SocketCAN arm_r / arm_l, nic passthrough| ARM[OpenArm 2.0 x2]
  CTL -->|SocketCAN hand_r / hand_l, nic passthrough| HAND[Linker O6 hands x2]
  PER -.->|images, IMU| DAT[LXD data<br/>recorder: MCAP on /data<br/>dataset tools]
  CTL -.->|joint states, motor current / temp| DAT
  TEL -.->|teleop action, Pico / Manus poses| DAT
  DAT ~~~ ARM
  DAT ~~~ HAND
  subgraph DEV[Teleop device]
    XR
    MAN
    CAM
  end
  subgraph HOST[Host: PREEMPT_RT kernel, isolcpus, CAN adapters, Wi-Fi, USB, LXD]
    PCS
    USB
  end
  subgraph LXD[4 LXD containers, Cyclone DDS on lxdbr0]
    CTL
    TEL
    PER
    DAT
  end
```

Solid arrows are the control path; dashed arrows are the recording path (`data_recorder` and `episode_manager`, planned in P5). The frame groups the four LXD containers: `control`, `teleop`, `perception-ai` and `data`. `manus_bridge` converts the Manus glove data for the retargeting node. The host provides only the real-time kernel, the isolated core, the CAN adapters, Wi-Fi, USB and the PC Service (the headset reaches the PTL on its Wi-Fi interface). `ros2_control`, the safety monitor and the drivers run in the LXD `control` container: its RT thread (`SCHED_FIFO`) is pinned to the isolated core, and the CAN interfaces are passed in as LXD `nic` devices. Containers talk over Cyclone DDS on `lxdbr0`.

## Requirements

- Intel PTL (Core Ultra X7 368H) with Ubuntu 24.04, user with sudo.
- BIOS: Secure Boot must be disabled for the RT kernel script; BIOS settings are not scripted.
- Internet access to GitHub, Ubuntu / ROS / Intel package repositories; an optional HTTP proxy is passed with `PROXY=`.
- Hardware per phase: see [docs/setup_steps.md](docs/setup_steps.md). Everything up to P3 runs with mock hardware.

## Repository Layout

| Path | Content |
|---|---|
| [docs/](docs) | Plan, setup steps and test reports |
| [docker/](docker) | Dockerfile (one stage per container), `compose.yaml`, `compose.manus.yaml` (local MANUS SDK build), DDS config for the host network |
| [system_config/](system_config) | Cyclone DDS, LXD preseed/profiles (legacy), setup scripts (new-PTL provisioning, RT kernel, LXD, control container, CAN, XRoboToolkit PC Service, RealSense), `tests/` (device and RT checks) |
| [ros2_ws/](ros2_ws) | ROS 2 workspace: own packages in `src/`, upstream sources pinned in `upstream.repos` / `third_party.repos` (built inside the `control` container) |

ROS 2 packages:

| Package | Runs in | Purpose |
|---|---|---|
| `openarm_o6_description` | LXD `control` | URDF: bimanual OpenARM 2.0 + Linker O6 hands |
| `openarm_o6_bringup` | LXD `control` | ros2_control bringup (mock or real hardware; `mode:=manual` / `mode:=teleop`), `go_ready.py`, `arm_pose.py`, `o6_count.py`, `demo_arms_hands.py`, `teleop_enable.sh` (switch between the trajectory controllers and `teleop_safety` + forward controllers for an external retargeter) |
| `linker_o6_hardware` | LXD `control` | ros2_control plugin for the O6 over SocketCAN, plus a CAN simulator |
| `teleop_safety` | LXD `control` | 500 Hz safety monitor: e-stop, deadman, command timeout, joint/velocity/workspace limits |
| `teleop_msgs` | LXD `control` + `teleop` | `TeleopAction`, `SafetyState`, `HandSkeleton` |
| `teleop_retargeting` | LXD `teleop` | Wrist poses -> arm IK (clutch-relative), glove -> O6 fingers; simulated operator and latency probe |
| `pico_bridge` | LXD `teleop` | Pico 4 Ultra / Motion Trackers via XRoboToolkit -> ROS poses |

## Documents

- [docs/plan.md](docs/plan.md) - Implementation plan (architecture, deployment, ROS2 packages, topics, phases)
- [docs/setup_steps.md](docs/setup_steps.md) - Executed setup steps and test reports for P0-P4 (incl. RT kernel latency, RealSense in LXD), new-PTL migration (with Dockerfile mapping), pitfalls
- [docs/docker.md](docs/docker.md) - Docker stack: LXD -> Docker mapping, images, compose settings, new-PTL install, re-validation
- [docs/architecture_request.md](docs/architecture_request.md) - Original architecture design request

## Quick Start

New PTL (Ubuntu 24.04):

```bash
git clone https://github.com/yanghc18/Robotics-teleop-data-collection.git ~/Robotics-teleop-data-collection
cd ~/Robotics-teleop-data-collection
[PROXY=http://host:port] bash system_config/scripts/setup_ptl.sh   # P0 platform, P1d Docker engine, P2d image build, P4b PC Service
bash system_config/scripts/p0b_setup_rt_kernel.sh                  # PREEMPT_RT kernel, core 3 isolated for the ros2_control loop, then reboot
cd docker && docker compose up -d                                   # idle containers; run commands with docker compose exec (docs/docker.md)
```

`LEGACY_LXD=1` runs the previous LXD path (P1 LXD + DDS, P2c control container, P4 teleop container, P4c RealSense).

After a failed step, fix the cause and re-run with `setup_ptl.sh --from <step>` (Docker: `p0 p1d p2d p4b`; LXD: `p0 p1 p2 p2c p4 p4b p4c`). Re-login afterwards (groups) and run `sudo system_config/scripts/can_setup.sh` (Docker; LXD: `--lxd`) when the CAN adapters are connected. `HOST_WS=1` additionally builds the optional ROS 2 workspace on the host (P2).

Run with mock hardware and a simulated operator (nothing starts automatically):

```bash
cd docker
docker compose exec control bash -ic 'ros2 launch openarm_o6_bringup bringup.launch.py mode:=teleop'   # control: ros2_control + safety monitor
docker compose exec control bash -ic 'ros2 run openarm_o6_bringup go_ready.py'                          # control: ready pose
docker compose exec teleop  bash -ic 'ros2 launch teleop_retargeting teleop.launch.py fake_operator:=true'
```

LXD (legacy):

```bash
sudo lxc exec control -- bash -ic 'ros2 launch openarm_o6_bringup bringup.launch.py mode:=teleop'   # control: ros2_control + safety monitor
sudo lxc exec control -- bash -ic 'ros2 run openarm_o6_bringup go_ready.py'                          # control: ready pose
sudo lxc exec teleop -- bash -c 'source /root/teleop_ws/install/setup.bash; ros2 launch teleop_retargeting teleop.launch.py fake_operator:=true'
```

## Verification

| Check | How | Expected |
|---|---|---|
| Safety layer | `ros2 run teleop_safety safety_test.py` in `control` (`mode:=teleop`) | all 7 tests pass (real arms in LXD, 2026-12-22; mock hardware in Docker, 2026-12-30) |
| 200 Hz loop | `system_config/tests/cm_period_check.py` inside `control` with `mode:=manual` | period std ~0.02 ms, max ~5.2 ms in 10 min with real arms (LXD and Docker) |
| RealSense in LXD | `system_config/tests/rs_stream_check.py` inside `perception-ai` (usage in [docs/setup_steps.md](docs/setup_steps.md), P4.7) | all cameras listed, ~30 fps each, metadata present |
| Pico + trackers | `pico_bridge_node` with the headset (P4.6) | poses at ~90 Hz |

## Known Limitations

- With real arms, starting the bringup moves all arm joints to zero within about 2 s (see the warning in [docs/docker.md](docs/docker.md), section 4).
- Docker stack: commanded motion on the real arms, teleoperation, MANUS, Pico and RealSense are not re-validated yet.

LXD (legacy) path:

- RealSense cameras are attached to `perception-ai` only when the container starts; after plugging a camera run `sudo lxc restart perception-ai`.
- The CAN interfaces are handed to `control` as LXD `nic` devices: the container does not start while an adapter is missing, and after re-plugging one it needs `sudo lxc restart control`. bitrate / up inside the container (`can-up.service`) was verified with real adapters (arm adapters via the `gs_usb` DKMS module and both O6 hand adapters, PEAK PCAN-USB named by USB port, see P2.9 in the setup steps).
- LXD does not give isolated cores to a container; `lxd_pin_cpuset.sh` (a systemd service) grants them. `cpu_affinity: [N]` in `controllers.yaml` needs the container to see more than N CPUs, so the cpuset is `0-N`.
- At 1 kHz with mock hardware (the loop now runs at 200 Hz) `control` had a slightly heavier tail than the bare host (max ~1.15 ms vs ~1.09 ms; 0.1% of periods above 1.1 ms in a not directly comparable run). A process holding `/dev/cpu_dma_latency` is not set up yet.
- The apt / ROS librealsense packages cannot see the cameras in LXD (V4L2 backend); `p4c_setup_rsusb.sh` builds the RSUSB backend instead.
- The PTL has two USB 3 controllers, so three cameras cannot each have their own.
- Both arms and both O6 hands were tested on real hardware ([docs/setup_steps.md](docs/setup_steps.md) P2.8, P2.9). On the shared arm buses the O6 hands are not reliable once the arms run; with the hands on their own USB-CAN adapters (2026-12-21) all four hardware components stay active while arms and hands move together. The arm loop runs at 200 Hz (classic CAN limit about 260 Hz).
- `demo_arms_hands.py` (bringup in `mode:=manual`, real or mock hardware) moves both arms (`loop23`, 1.0 rad/s) and both hands (counting 1-5-1) at the same time, about 34 s; `--dry-run` prints the arm trajectory only.
- A full LXD `setup_ptl.sh` run on a clean machine has not been validated (validated from P2 and per step); the Docker path passed one on 2026-12-31 ([docs/docker.md](docs/docker.md), section 9).

## Status

| Phase | Description | Status |
|---|---|---|
| P0 | Platform setup (Intel Robotics AI Suite Getting Started) | Done; PREEMPT_RT kernel installed, 1 kHz loop (mock) std 0.013 ms, no period > 1.1 ms in 10 min |
| P1 | LXD containers and DDS networking | Done (`control`, `teleop`, `perception-ai`, `data`); RealSense and Manus dongle USB passthrough verified |
| P2 | Hardware drivers | Done with mock hardware and simulated O6 on vcan, running in LXD `control`; real arms and O6 hands validated on 2026-12-18; on 2026-12-21 arms and hands ran together on four separate CAN buses (arms at 200 Hz, see P2.8 and P2.9) |
| P3 | Safety layer | Done with mock hardware (acceptance test passed on the host; not re-run in `control`); real-arm tests pending (hardware e-stop button optional) |
| P4 | Teleoperation (Pico + Manus) | Retargeting chain done with a simulated operator (in-PTL latency ~18 ms); Pico headset + 2 trackers verified live (~90 Hz); Manus gloves verified live (`manus_bridge`, ~120 Hz, both O6 hands follow the gloves); gloves and trackers worn together still to test |
| P5 | Perception and recording (+ MuJoCo digital twin after hardware validation) | Not started; RealSense cameras verified (3 cameras ~30 fps in LXD) |
| P6 | Dataset tools (MCAP to LeRobot) | Not started |
| P7 | AI closed loop (optional) | Not started |
| P8 | Documentation and delivery | Not started |

Available hardware: the PTL, OpenArm 2.0 x2, Linker O6 x2, Pico 4 Ultra with 2 Motion Trackers, Manus Metagloves Pro x2, RealSense D435i + D405 x2.

## Acknowledgements

Built on [anvil-robotics/openarm](https://github.com/anvil-robotics/openarm) (OpenArm 2.0), [linkerhand-ros2-sdk](https://github.com/linker-bot/linkerhand-ros2-sdk), [XRoboToolkit](https://github.com/XR-Robotics) and [librealsense](https://github.com/IntelRealSense/librealsense).
