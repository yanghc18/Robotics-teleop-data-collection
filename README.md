# Robotics-teleop-data-collection

Teleoperation and multi-modal data collection platform built on Intel PTL + Intel Robotics AI Suite.

**Workflow:** Pico 4 Ultra + Manus Gloves → Teleoperation → OpenARM 2.0 + Linker Bot O6 → Multi-modal Data Collection → Demonstration Dataset (LeRobot) for Imitation Learning / VLA.

## Platform

| Item | Spec |
|---|---|
| Compute | Intel PTL 368H, Ubuntu 24.04 LTS, PREEMPT_RT, iGPU/NPU, NVMe, I226 |
| Software | ROS2 Jazzy, ros2_control, MoveIt2, OpenVINO, Intel Robotics AI Suite |
| Arms | OpenARM 2.0 x2, Anvil Robotics edition ([anvil-robotics/openarm](https://github.com/anvil-robotics/openarm)), classic CAN 1 Mbps (CAN-FD to be confirmed on delivery) |
| Hands | Linker Bot O6 x2 (CAN) |
| XR | Pico 4 Ultra (head) + 2 Pico Motion Trackers (wrists); deadman / clutch from the keyboard (foot pedal optional) |
| Hand mocap | Manus Gloves (Linux SDK) |
| Cameras | RealSense D435i (head), RealSense D405 x2 (wrists) |
| Containers | LXD Hybrid (Host + LXD) |

## Architecture

```mermaid
flowchart LR
  XR[Pico headset + trackers] -->|Wi-Fi| PCS[XRoboToolkit PC Service<br/>host]
  PCS -->|gRPC proxy| TEL[LXD teleop<br/>pico_bridge, retargeting]
  TEL -->|/teleop_action| SAF[host: teleop_safety<br/>+ ros2_control 1 kHz]
  SAF -->|SocketCAN| HW[OpenArm x2 + O6 x2]
  CAM[RealSense x3] -->|USB passthrough| PER[LXD perception-ai]
  PER -.->|images, IMU| DAT[LXD data<br/>recorder: MCAP on /data<br/>dataset tools]
  SAF -.->|joint states, motor current / temp| DAT
  TEL -.->|teleop action, Pico / Manus poses| DAT
```

Solid arrows are the control path; dashed arrows are the recording path (`data_recorder` and `episode_manager`, planned in P5). The host runs the real-time part (ros2_control, safety monitor, CAN, PC Service); containers run teleoperation, perception and data tools. DDS (Cyclone) connects host and containers over `lxdbr0`.

## Requirements

- Intel PTL (Core Ultra X7 368H) with Ubuntu 24.04, user with sudo.
- BIOS: Secure Boot must be disabled for the RT kernel script; BIOS settings are not scripted.
- Internet access to GitHub, Ubuntu / ROS / Intel package repositories; an optional HTTP proxy is passed with `PROXY=`.
- Hardware per phase: see [docs/setup_steps.md](docs/setup_steps.md). Everything up to P3 runs with mock hardware.

## Repository Layout

| Path | Content |
|---|---|
| [docs/](docs) | Plan, setup steps and test reports |
| [system_config/](system_config) | Cyclone DDS, LXD preseed/profiles, setup scripts (new-PTL provisioning, RT kernel, LXD, CAN, ROS 2 workspaces, XRoboToolkit PC Service, RealSense), `tests/` (device checks) |
| [ros2_ws/](ros2_ws) | ROS 2 workspace: own packages in `src/`, upstream sources pinned in `upstream.repos` / `third_party.repos` |

ROS 2 packages:

| Package | Runs in | Purpose |
|---|---|---|
| `openarm_o6_description` | host | URDF: bimanual OpenARM 2.0 + Linker O6 hands |
| `openarm_o6_bringup` | host | ros2_control bringup (mock or real hardware; `mode:=manual` / `mode:=teleop`), `go_ready.py` |
| `linker_o6_hardware` | host | ros2_control plugin for the O6 over SocketCAN, plus a CAN simulator |
| `teleop_safety` | host | 500 Hz safety monitor: e-stop, deadman, command timeout, joint/velocity/workspace limits |
| `teleop_msgs` | host + LXD | `TeleopAction`, `SafetyState`, `HandSkeleton` |
| `teleop_retargeting` | LXD `teleop` | Wrist poses -> arm IK (clutch-relative), glove -> O6 fingers; simulated operator and latency probe |
| `pico_bridge` | LXD `teleop` | Pico 4 Ultra / Motion Trackers via XRoboToolkit -> ROS poses |

## Documents

- [docs/plan.md](docs/plan.md) - Implementation plan (architecture, deployment, ROS2 packages, topics, phases)
- [docs/setup_steps.md](docs/setup_steps.md) - Executed setup steps and test reports for P0-P4 (incl. RT kernel latency, RealSense in LXD), new-PTL migration (with Dockerfile mapping), pitfalls
- [docs/architecture_request.md](docs/architecture_request.md) - Original architecture design request

## Quick Start

New PTL (Ubuntu 24.04):

```bash
git clone https://github.com/yanghc18/Robotics-teleop-data-collection.git ~/Robotics-teleop-data-collection
cd ~/Robotics-teleop-data-collection
[PROXY=http://host:port] bash system_config/scripts/setup_ptl.sh   # P0 platform, P1 LXD, P2 workspace, P4 teleop container, P4b PC Service, P4c RealSense (RSUSB)
bash system_config/scripts/p0b_setup_rt_kernel.sh                  # PREEMPT_RT kernel, core 3 isolated for the 1 kHz loop, then reboot
```

After a failed step, fix the cause and re-run with `setup_ptl.sh --from <p0|p1|p2|p4|p4b|p4c>`. Re-login afterwards (groups) and run `system_config/scripts/can_setup.sh` when the CAN adapters are connected.

Run with mock hardware and a simulated operator:

```bash
source ros2_ws/install/setup.bash
ros2 launch openarm_o6_bringup bringup.launch.py mode:=teleop   # host: ros2_control + safety monitor
ros2 run openarm_o6_bringup go_ready.py                          # host: ready pose
sudo lxc exec teleop -- bash -c 'source /root/teleop_ws/install/setup.bash; ros2 launch teleop_retargeting teleop.launch.py fake_operator:=true'
```

## Verification

| Check | How | Expected |
|---|---|---|
| Safety layer | `ros2 run teleop_safety safety_test.py` (mock hardware) | all 7 tests pass |
| 1 kHz loop | see the RT kernel section in [docs/setup_steps.md](docs/setup_steps.md) | std ~0.013 ms, no period > 1.1 ms in 10 min |
| RealSense in LXD | `system_config/tests/rs_stream_check.py` inside `perception-ai` (usage in [docs/setup_steps.md](docs/setup_steps.md), P4.7) | all cameras listed, ~30 fps each, metadata present |
| Pico + trackers | `pico_bridge_node` with the headset (P4.6) | poses at ~90 Hz |

## Known Limitations

- RealSense cameras are attached to `perception-ai` only when the container starts; after plugging a camera run `sudo lxc restart perception-ai`.
- The apt / ROS librealsense packages cannot see the cameras in LXD (V4L2 backend); `p4c_setup_rsusb.sh` builds the RSUSB backend instead.
- The PTL has two USB 3 controllers, so three cameras cannot each have their own.
- Arms and hands are not connected yet: CAN (classic vs FD) and the real-hardware tests are pending.
- A full `setup_ptl.sh` run on a clean machine has not been validated yet (validated from P2 and per step).

## Status

| Phase | Description | Status |
|---|---|---|
| P0 | Platform setup (Intel Robotics AI Suite Getting Started) | Done; PREEMPT_RT kernel installed, 1 kHz loop (mock) std 0.013 ms, no period > 1.1 ms in 10 min |
| P1 | LXD containers and DDS networking | Done; RealSense USB passthrough verified (Manus dongle passthrough pending hardware) |
| P2 | Hardware drivers | Done with mock hardware and simulated O6 on vcan; real-hardware validation pending |
| P3 | Safety layer | Done with mock hardware (acceptance test passed); real-arm tests pending (hardware e-stop button optional) |
| P4 | Teleoperation (Pico + Manus) | Retargeting chain done with a simulated operator (in-PTL latency ~18 ms); Pico headset + 2 trackers verified live (~90 Hz); `manus_bridge` and the Manus dongle passthrough pending hardware |
| P5 | Perception and recording (+ MuJoCo digital twin after hardware validation) | Not started; RealSense cameras verified (3 cameras ~30 fps in LXD) |
| P6 | Dataset tools (MCAP to LeRobot) | Not started |
| P7 | AI closed loop (optional) | Not started |
| P8 | Documentation and delivery | Not started |

Available hardware: the PTL, Pico 4 Ultra with 2 Motion Trackers, RealSense D435i + D405 x2. Pending: OpenArm, Linker O6, Manus Gloves. Software integration proceeds with mock hardware first.

## Acknowledgements

Built on [anvil-robotics/openarm](https://github.com/anvil-robotics/openarm) (OpenArm 2.0), [linkerhand-ros2-sdk](https://github.com/linker-bot/linkerhand-ros2-sdk), [XRoboToolkit](https://github.com/XR-Robotics) and [librealsense](https://github.com/IntelRealSense/librealsense).

Formerly named `intel-teleop-data-collection`.
