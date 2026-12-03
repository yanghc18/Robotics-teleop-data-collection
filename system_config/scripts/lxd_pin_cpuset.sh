#!/usr/bin/env bash
# LXD gives a container only the non-isolated CPUs, so an isolcpus core (the 1 kHz RT core) can never be used inside it.
# This service grants the configured CPUs to the container's cgroup after every (re)start.
# ros2_control rejects cpu_affinity N unless the container sees more than N CPUs, so give 0-N (e.g. control=0-3 for core 3).
# Usage: sudo bash system_config/scripts/lxd_pin_cpuset.sh <container>=<cpus> [<container>=<cpus> ...]   e.g. control=0-3
# Remove: sudo systemctl disable --now lxd-pin-cpuset; sudo rm /etc/systemd/system/lxd-pin-cpuset.service /etc/lxd-cpuset-pin.conf /usr/local/sbin/lxd-pin-cpuset
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }
[ $# -ge 1 ] || { sed -n '4,6p' "$0" >&2; exit 1; }

: > /etc/lxd-cpuset-pin.conf
for kv in "$@"; do
  [[ "$kv" =~ ^[A-Za-z0-9-]+=[0-9,-]+$ ]] || { echo "bad argument: $kv" >&2; exit 1; }
  echo "${kv%%=*} ${kv#*=}" >> /etc/lxd-cpuset-pin.conf
done

cat > /usr/local/sbin/lxd-pin-cpuset <<'EOF'
#!/usr/bin/env bash
while true; do
  while read -r name cpus; do
    [ -n "${name:-}" ] || continue
    f=/sys/fs/cgroup/lxc.payload.$name/cpuset.cpus
    [ -w "$f" ] || continue
    [ "$(cat "$f")" = "$cpus" ] || echo "$cpus" > "$f"
  done < /etc/lxd-cpuset-pin.conf
  sleep 1
done
EOF
chmod 755 /usr/local/sbin/lxd-pin-cpuset

# CPUAffinity keeps the poller off the isolated RT core.
cat > /etc/systemd/system/lxd-pin-cpuset.service <<'EOF'
[Unit]
Description=Grant isolated CPUs to LXD containers
After=snap.lxd.daemon.service

[Service]
ExecStart=/usr/local/sbin/lxd-pin-cpuset
CPUAffinity=0-2
Restart=always

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now lxd-pin-cpuset.service
echo "lxd-pin-cpuset: $(systemctl is-active lxd-pin-cpuset)"; cat /etc/lxd-cpuset-pin.conf
