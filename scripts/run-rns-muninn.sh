#!/usr/bin/env bash
set -euo pipefail
root_dir="$(cd "$(dirname "$0")/.." && pwd)"
muninn_dir="${MUNINN_SOURCE:-$root_dir/../muninn}"
state_dir="${RNS_TEST_STATE:-$root_dir/build/rns-muninn}"
port="${RNS_TCP_PORT:-4242}"
interfaces="${RNS_INTERFACES:-auto,tcp}"
case "$interfaces" in
  auto|tcp|auto,tcp) ;;
  *) echo 'RNS_INTERFACES must be auto, tcp, or auto,tcp' >&2; exit 1 ;;
esac
[[ "$port" =~ ^[0-9]+$ ]] && ((port > 0 && port <= 65535)) || { echo 'Invalid RNS_TCP_PORT' >&2; exit 1; }
mkdir -p "$state_dir"
state_dir="$(cd "$state_dir" && pwd)"
if [[ ! -f "$muninn_dir/internal/api/rns.go" ]]; then
  echo "Set MUNINN_SOURCE to the Go RNS Muninn checkout (branch reticulum)." >&2
  exit 1
fi
cat > "$state_dir/config" <<CONFIG
[reticulum]
  share_instance = No
  enable_transport = Yes
[interfaces]
CONFIG
if [[ "$interfaces" == *auto* ]]; then
  cat >> "$state_dir/config" <<'CONFIG'
  [[Test Auto]]
    type = AutoInterface
    enabled = Yes
    group_id = reticulum
    discovery_scope = link
    watch_interfaces = Yes
CONFIG
fi
if [[ "$interfaces" == *tcp* ]]; then
  cat >> "$state_dir/config" <<CONFIG
  [[Test TCP server]]
    type = TCPServerInterface
    enabled = Yes
    listen_ip = 0.0.0.0
    listen_port = $port
CONFIG
fi
(cd "$muninn_dir" && go build -o "$state_dir/muninn" .)
echo "Interfaces: $interfaces. On another device on the same LAN, select AutoInterface."
echo "If this Mac runs the server, keep its Flutter client on TCP to avoid sharing AutoInterface ports."
echo "TCP port (when enabled): $port. macOS host: 127.0.0.1. Android: this Mac's LAN IP (emulator: 10.0.2.2)."
echo "Copy the rns:// destination printed below into both apps. Keep this terminal running."
echo "Persistent test state: $state_dir"
export MUNINN_TRANSPORT=rns MUNINN_RNS_CONFIG="$state_dir/config"
export MUNINN_STORE_DRIVER=sqlite MUNINN_STORE_DSN="$state_dir/muninn.db"
exec "$state_dir/muninn"
