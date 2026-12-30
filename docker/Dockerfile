# syntax=docker/dockerfile:1
# All images of the teleop stack, one stage per container. Build context = repo root (see compose.yaml).
# Proxy: pass http_proxy / https_proxy / no_proxy as build args (predefined, not stored in the image).

ARG ROS_DISTRO=jazzy

############################ base ############################
FROM ros:${ROS_DISTRO}-ros-base AS base
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ros-${ROS_DISTRO}-rmw-cyclonedds-cpp ros-${ROS_DISTRO}-demo-nodes-cpp \
      python3-colcon-common-extensions python3-rosdep python3-vcstool python3-pip \
      build-essential git iproute2 can-utils procps \
    && rm -rf /var/lib/apt/lists/* \
    && rosdep update --rosdistro ${ROS_DISTRO}
COPY docker/dds/cyclonedds.xml /etc/cyclonedds/cyclonedds.xml
COPY --chmod=755 docker/entrypoint.sh /usr/local/bin/rtdc-entrypoint
ENV ROS_DOMAIN_ID=42 \
    RMW_IMPLEMENTATION=rmw_cyclonedds_cpp \
    CYCLONEDDS_URI=file:///etc/cyclonedds/cyclonedds.xml
# /etc/bash.bashrc: also for the non-root user of the data service (bash -ic in docker compose exec).
RUN echo "source /opt/ros/${ROS_DISTRO}/setup.bash" >> /etc/bash.bashrc
ENTRYPOINT ["/usr/local/bin/rtdc-entrypoint"]
CMD ["sleep", "infinity"]

############################ control ############################
# ros2_control, OpenArm + O6 drivers, safety monitor, bringup (p2c_setup_control_lxd.sh).
FROM base AS control
ARG DEBIAN_FRONTEND=noninteractive
ENV WS=/root/control_ws
WORKDIR ${WS}
COPY ros2_ws/upstream.repos ros2_ws/third_party.repos ./
RUN mkdir -p src third_party && touch third_party/COLCON_IGNORE \
    && vcs import src < upstream.repos && vcs import third_party < third_party.repos
COPY ros2_ws/src/description src/description
COPY ros2_ws/src/hardware src/hardware
COPY ros2_ws/src/teleop/teleop_msgs src/teleop/teleop_msgs
COPY ros2_ws/src/teleop/teleop_safety src/teleop/teleop_safety
RUN chmod +x src/hardware/*/scripts/*.py src/hardware/*/scripts/*.sh src/teleop/*/scripts/*.py 2>/dev/null || true
# Only what the bringup needs; the upstream repos also hold Gazebo / MoveIt packages with large dependencies.
ARG TARGETS="openarm_o6_bringup teleop_safety"
RUN . /opt/ros/${ROS_DISTRO}/setup.sh \
    && apt-get update \
    && apt-get install -y --no-install-recommends ros-${ROS_DISTRO}-ros2controlcli \
    && rosdep install -y -r --ignore-src --from-paths $(colcon list --packages-up-to ${TARGETS} -p) \
         --skip-keys "rviz2 rqt_joint_trajectory_controller" \
    && rm -rf /var/lib/apt/lists/* \
    && colcon build --packages-up-to ${TARGETS} --cmake-args -DCMAKE_BUILD_TYPE=Release \
    && rm -rf build log \
    && echo "source ${WS}/install/setup.bash" >> /etc/bash.bashrc

############################ teleop ############################
# Retargeting, Pico bridge (XRoboToolkit SDK), manus_bridge (p4_setup_teleop_lxd.sh). Without the MANUS SDK.
FROM base AS teleop
ARG DEBIAN_FRONTEND=noninteractive
ARG XRT_SDK_VERSION=1.1.0
ENV WS=/root/teleop_ws
WORKDIR ${WS}
RUN pip3 install --no-cache-dir --break-system-packages xrobotoolkit-sdk==${XRT_SDK_VERSION} \
    && python3 -c 'import xrobotoolkit_sdk'
COPY ros2_ws/src/teleop/teleop_msgs src/teleop_msgs
COPY ros2_ws/src/teleop/teleop_retargeting src/teleop_retargeting
COPY ros2_ws/src/teleop/pico_bridge src/pico_bridge
COPY ros2_ws/src/teleop/manus_bridge src/manus_bridge
# manus_ros2_msgs comes from the MANUS SDK (stage teleop-manus).
RUN . /opt/ros/${ROS_DISTRO}/setup.sh \
    && apt-get update \
    && rosdep install -y -r --ignore-src --from-paths src --skip-keys "manus_ros2_msgs" \
    && rm -rf /var/lib/apt/lists/* \
    && colcon build --cmake-args -DCMAKE_BUILD_TYPE=Release \
    && rm -rf build log \
    && echo "source ${WS}/install/setup.bash" >> /etc/bash.bashrc

############################ teleop-manus ############################
# Adds the proprietary MANUS SDK ROS2 package from the named build context "manus_sdk" (compose.manus.yaml).
# Never push an image built from this stage.
FROM teleop AS teleop-manus
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      libusb-1.0-0-dev libudev-dev libcurl4-openssl-dev libncurses-dev zlib1g-dev libzmq3-dev \
    && rm -rf /var/lib/apt/lists/*
COPY --from=manus_sdk ["ROS2 package", "src/manus_sdk/ros2_package"]
RUN . /opt/ros/${ROS_DISTRO}/setup.sh \
    && apt-get update \
    && rosdep install -y -r --ignore-src --from-paths src/manus_sdk \
    && rm -rf /var/lib/apt/lists/* \
    && colcon build --packages-select manus_ros2_msgs manus_ros2 --cmake-args -DCMAKE_BUILD_TYPE=Release \
    && rm -rf build log

############################ librealsense RSUSB (build only) ############################
# The apt / ROS librealsense uses V4L2; the containers get /dev/bus/usb only (p4c_setup_rsusb.sh).
FROM base AS rsusb-build
ARG DEBIAN_FRONTEND=noninteractive
ARG RS_VERSION=2.58.4
ARG RS_PREFIX=/opt/librealsense-rsusb
RUN apt-get update && apt-get install -y --no-install-recommends \
      cmake make g++ pkg-config python3-dev libusb-1.0-0-dev libudev-dev libssl-dev ca-certificates \
    && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch "v${RS_VERSION}" https://github.com/IntelRealSense/librealsense.git /tmp/rs-src \
    && cmake -S /tmp/rs-src -B /tmp/rs-src/build -DCMAKE_BUILD_TYPE=Release -DFORCE_RSUSB_BACKEND=ON \
         -DBUILD_EXAMPLES=OFF -DBUILD_GRAPHICAL_EXAMPLES=OFF -DBUILD_TOOLS=ON \
         -DBUILD_PYTHON_BINDINGS=ON -DPYTHON_EXECUTABLE=/usr/bin/python3 \
         -DCHECK_FOR_UPDATES=OFF -DBUILD_WITH_DDS=OFF -DCMAKE_INSTALL_PREFIX=${RS_PREFIX} \
    && cmake --build /tmp/rs-src/build -j"$(nproc)" \
    && cmake --install /tmp/rs-src/build \
    && mkdir -p ${RS_PREFIX}/py \
    && cp -a /tmp/rs-src/build/Release/pyrealsense2.cpython-*.so* /tmp/rs-src/build/Release/pyrsutils.cpython-*.so* ${RS_PREFIX}/py/

############################ perception-ai ############################
# OpenVINO (CPU / GPU / NPU) with the Intel apt repos of the host (P0), copied by p1d_setup_docker.sh into
# docker/perception-ai/apt (not in git; without the host's OpenVINO 2025.3 pin), plus RSUSB librealsense.
FROM base AS perception-ai
ARG DEBIAN_FRONTEND=noninteractive
# Must match the ros-jazzy-openvino-node release in the AMR repo (mixed releases conflict on files).
ARG OPENVINO_VERSION=2026.5.0
COPY docker/perception-ai/apt/sources/ /etc/apt/sources.list.d/
COPY docker/perception-ai/apt/keyrings/ /usr/share/keyrings/
COPY docker/perception-ai/apt/preferences/ /etc/apt/preferences.d/
RUN printf 'Package: openvino openvino-libraries-dev ros-%s-openvino-node ros-%s-openvino-wrapper-lib\nPin: version %s*\nPin-Priority: 1002\n' \
      "${ROS_DISTRO}" "${ROS_DISTRO}" "${OPENVINO_VERSION}" > /etc/apt/preferences.d/openvino-container \
    && echo "openvino-node openvino-node/models boolean false" | debconf-set-selections \
    && echo "openvino-node openvino-node/pip-proxy boolean true" | debconf-set-selections \
    && apt-get update && apt-get install -y --no-install-recommends \
      openvino libze1 libze-intel-gpu1 intel-opencl-icd intel-level-zero-npu intel-driver-compiler-npu \
      ros-${ROS_DISTRO}-openvino-node libusb-1.0-0 \
    && rm -rf /var/lib/apt/lists/*
# Telemetry otherwise connects to Google Analytics at Core() creation; without a proxy the process hangs at exit.
RUN opt_in_out --opt_out
COPY --from=rsusb-build /opt/librealsense-rsusb /opt/librealsense-rsusb
ENV LD_LIBRARY_PATH=/opt/librealsense-rsusb/lib \
    PYTHONPATH=/opt/librealsense-rsusb/py

############################ data ############################
FROM base AS data
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ros-${ROS_DISTRO}-rosbag2 ros-${ROS_DISTRO}-rosbag2-storage-mcap \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /data
