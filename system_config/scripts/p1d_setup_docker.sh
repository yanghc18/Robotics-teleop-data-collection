#!/usr/bin/env bash
# P1d: Docker engine and host-side settings for the Docker stack (replaces p1_setup_lxd.sh on new PTLs).
# Run on PTL from the repo root after P0: sudo -E bash system_config/scripts/p1d_setup_docker.sh
# Then: cd docker && docker compose build && docker compose up -d   (setup_ptl.sh step p2d)
# HOST_DDS=docker|keep: switch the host shell to the loopback DDS config used by the containers. Default: docker,
# or keep when LXD is installed (the LXD containers talk to the host over lxdbr0).
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6)"
PROXY="${https_proxy:-}"
NO_PROXY_LIST="${no_proxy:-localhost,127.0.0.1,::1}"
if [ -z "${HOST_DDS:-}" ]; then
  if snap list lxd >/dev/null 2>&1; then HOST_DDS=keep; else HOST_DDS=docker; fi
fi

log() { echo -e "\n=== $* ==="; }
[ "$(id -u)" = 0 ] || { echo "run with sudo -E" >&2; exit 1; }

log "Docker engine (download.docker.com)"
if ! command -v docker >/dev/null; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi

# All services use the host network, so Docker needs no bridge and must not touch iptables
# (its default FORWARD DROP policy would cut LXD's lxdbr0 while both exist).
log "Docker daemon: no bridge, no iptables"
DAEMON_JSON='{
  "bridge": "none",
  "iptables": false,
  "ip6tables": false,
  "log-driver": "local"
}'
if [ ! -f /etc/docker/daemon.json ] || [ "$(cat /etc/docker/daemon.json)" != "$DAEMON_JSON" ]; then
  [ -f /etc/docker/daemon.json ] && cp /etc/docker/daemon.json "/etc/docker/daemon.json.bak.$(date +%s)"
  mkdir -p /etc/docker
  echo "$DAEMON_JSON" > /etc/docker/daemon.json
  RESTART=1
fi
if [ -n "$PROXY" ]; then
  mkdir -p /etc/systemd/system/docker.service.d
  printf '[Service]\nEnvironment="HTTP_PROXY=%s" "HTTPS_PROXY=%s" "NO_PROXY=%s"\n' "$PROXY" "$PROXY" "$NO_PROXY_LIST" \
    > /etc/systemd/system/docker.service.d/http-proxy.conf
  RESTART=1
fi
if [ "${RESTART:-0}" = 1 ]; then
  systemctl daemon-reload
  systemctl restart docker
fi
usermod -aG docker "$REAL_USER"

log "Host: dataset directory"
mkdir -p /data && chown "$REAL_USER:$REAL_USER" /data

log "docker/.env"
ENV_FILE="$REPO/docker/.env"
set_env() {
  if grep -q "^$1=" "$ENV_FILE"; then sed -i "s|^$1=.*|$1=$2|" "$ENV_FILE"; else echo "$1=$2" >> "$ENV_FILE"; fi
}
[ -f "$ENV_FILE" ] || cp "$REPO/docker/.env.example" "$ENV_FILE"
set_env RENDER_GID "$(getent group render | cut -d: -f3)"
set_env HOST_UID "$(id -u "$REAL_USER")"
set_env HOST_GID "$(id -g "$REAL_USER")"
set_env http_proxy "${http_proxy:-}"
set_env https_proxy "$PROXY"
set_env no_proxy "$NO_PROXY_LIST"
ISOL="$(cat /sys/devices/system/cpu/isolated)"
if [ -n "$ISOL" ]; then set_env CONTROL_CPUS "0-${ISOL##*[-,]}"; fi
chown "$REAL_USER:$REAL_USER" "$ENV_FILE"
grep -v -e proxy -e '^#' "$ENV_FILE" || true

# perception-ai uses the same Intel repos and pins as the host (installed by P0).
log "Intel apt repos for perception-ai (from the host)"
APT_DIR="$REPO/docker/perception-ai/apt"
rm -rf "$APT_DIR" && mkdir -p "$APT_DIR"/{sources,keyrings,preferences}
for f in amr.list intel-openvino.list oneAPI.list kobuk-team-ubuntu-intel-graphics-noble.sources; do
  [ -f "/etc/apt/sources.list.d/$f" ] && cp "/etc/apt/sources.list.d/$f" "$APT_DIR/sources/" || echo "missing $f (run P0 first)"
done
for f in eci-archive-keyring.gpg oneapi-archive-keyring.gpg openvino-archive-keyring.gpg; do
  [ -f "/usr/share/keyrings/$f" ] && cp "/usr/share/keyrings/$f" "$APT_DIR/keyrings/" || echo "missing $f (run P0 first)"
done
# The host's OpenVINO 2025.3 pin is not copied: the AMR repo no longer has ros-jazzy-openvino-node 2025.3, and a
# mixed install (openvino 2025.3 + node 2026.x) hangs at process exit in the container.
pins=(amr oneapi)
# Newer robotics-installer releases ship amr-package-pins (oneAPI + the current OpenVINO) instead of oneapi.
[ -f /etc/apt/preferences.d/amr-package-pins ] && pins=(amr amr-package-pins)
for f in "${pins[@]}"; do
  [ -f "/etc/apt/preferences.d/$f" ] && cp "/etc/apt/preferences.d/$f" "$APT_DIR/preferences/" || echo "missing $f (run P0 first)"
done
chown -R "$REAL_USER:$REAL_USER" "$APT_DIR"

log "Host DDS ($HOST_DDS)"
install -D -m 644 "$REPO/docker/dds/cyclonedds.xml" /etc/cyclonedds/docker/cyclonedds.xml
if [ "$HOST_DDS" = docker ]; then
  apt-get install -y -q ros-jazzy-rmw-cyclonedds-cpp >/dev/null
  BASHRC="$REAL_HOME/.bashrc"
  sed -i '/^export ROS_DOMAIN_ID=/d' "$BASHRC"
  sed -i '/^# teleop-ros-env$/,/^export CYCLONEDDS_URI=/d' "$BASHRC"
  cat >> "$BASHRC" <<'EOF'
# teleop-ros-env
export ROS_DOMAIN_ID=42
export RMW_IMPLEMENTATION=rmw_cyclonedds_cpp
export CYCLONEDDS_URI=file:///etc/cyclonedds/docker/cyclonedds.xml
EOF
else
  echo "host shell keeps its DDS config; for the Docker stack use CYCLONEDDS_URI=file:///etc/cyclonedds/docker/cyclonedds.xml"
fi

log "Check"
docker version --format 'docker {{.Server.Version}}'
docker compose version
echo "P1d done. Re-login (docker group), then: cd $REPO/docker && docker compose build && docker compose up -d"
