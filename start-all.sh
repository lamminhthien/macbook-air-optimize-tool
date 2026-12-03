#!/usr/bin/env bash
#
# start-all.sh — run both Mac optimization tools from one terminal.
#
#   thermal-lpm.sh                                        -> needs sudo
#   fast-mode-auto-turn-off-unnecessary-apple-service.sh  -> runs as your user
#
# Press Ctrl+C to stop both. Each tool restores what it changed.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
FAST_SCRIPT="$SCRIPT_DIR/fast-mode-auto-turn-off-unnecessary-apple-service.sh"
THERMAL_SCRIPT="$SCRIPT_DIR/thermal-lpm.sh"

usage() {
  cat <<'EOF'
Usage: ./start-all.sh

Starts both tools together:
  - thermal-lpm (sudo): turns Low Power Mode on/off based on thermal pressure
  - fast mode (no sudo): pauses non-essential Apple background services

Press Ctrl+C to stop both and restore their changes.
Run this script as your normal user, not with sudo.
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") ;;
  *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
esac

if [[ $EUID -eq 0 ]]; then
  echo "Run this script as your normal user, not with sudo." >&2
  echo "It will ask for sudo only for thermal-lpm." >&2
  exit 1
fi

for script in "$FAST_SCRIPT" "$THERMAL_SCRIPT"; do
  if [[ ! -f "$script" ]]; then
    echo "Missing required script: $script" >&2
    exit 1
  fi
done

FAST_PID=""

cleanup() {
  if [[ -n "$FAST_PID" ]] && kill -0 "$FAST_PID" 2>/dev/null; then
    echo
    echo "Stopping fast mode..."
    kill -INT "$FAST_PID" 2>/dev/null || true
    wait "$FAST_PID" 2>/dev/null || true
  fi
}

forward_signal() {
  if [[ -n "$FAST_PID" ]]; then
    kill -INT "$FAST_PID" 2>/dev/null || true
  fi
}

trap cleanup EXIT
trap forward_signal INT TERM HUP

echo "Authenticating sudo for thermal-lpm (the only tool that needs it)..."
sudo -v

echo "Starting fast mode without sudo..."
zsh "$FAST_SCRIPT" &
FAST_PID=$!

sleep 1
if ! kill -0 "$FAST_PID" 2>/dev/null; then
  echo "Fast mode exited during startup; aborting." >&2
  exit 1
fi

echo "Starting thermal-lpm with sudo..."
sudo bash "$THERMAL_SCRIPT"
