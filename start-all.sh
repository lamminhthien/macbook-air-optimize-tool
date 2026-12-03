#!/usr/bin/env bash
#
# start-all.sh — run every Mac optimization tool from one terminal.
#
# To add a tool, add one line to the TOOLS registry below. The launcher takes
# care of existence checks, help output, sudo prompting, startup, and cleanup.
#
# Fields (pipe-separated):
#   name | script | runner | privilege | mode | check | description
#
#   name         Human-readable label shown in the help text
#   script       File in this directory
#   runner       Interpreter to use (bash, zsh, ...)
#   privilege    "sudo" or "user"
#   mode         "daemon" (long-running, stopped on Ctrl+C) or "setup" (one-shot)
#   check        Optional function name; a setup tool is skipped when it succeeds.
#                The function receives the tool's full script path as $1.
#   description  One-line summary for --help
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

TOOLS=(
  "Fast mode|fast-mode-auto-turn-off-unnecessary-apple-service.sh|zsh|user|daemon||Pause non-essential Apple background services"
  "Thermal LPM|thermal-lpm.sh|bash|sudo|daemon||Toggle Low Power Mode based on thermal pressure"
  "Bun over Node|force-use-bun-over-nodejs.sh|bash|user|setup|bun_shim_installed|Make node resolve to bun in new terminals"
)

RUNNING_PIDS=()
RUNNING_NAMES=()
NEEDS_SUDO=0
CLEANED_UP=0

# --- Tool checks -----------------------------------------------------------
# A setup tool's check function returns success when the tool is already set up.

bun_shim_installed() {
  local path="$1" out
  out="$(bash "$path" status 2>/dev/null || true)"
  [[ "$out" == *"Shim file : present"* && "$out" == *"Hooked in"* ]]
}

# --- Generic registry helpers ----------------------------------------------

each_tool() {
  local callback="$1" entry name script runner privilege mode check desc
  for entry in "${TOOLS[@]}"; do
    IFS='|' read -r name script runner privilege mode check desc <<< "$entry"
    "$callback" "$name" "$SCRIPT_DIR/$script" "$runner" "$privilege" "$mode" "$check" "$desc"
  done
}

require_script() {
  local name="$1" path="$2"
  if [[ ! -f "$path" ]]; then
    echo "Missing required script for '$name': $path" >&2
    exit 1
  fi
}

print_tool_help() {
  local name="$1" _path="$2" _runner="$3" privilege="$4" mode="$5" _check="$6" desc="$7"
  local suffix=""
  if [[ "$privilege" == sudo ]]; then
    suffix+=" [sudo]"
  fi
  if [[ "$mode" == setup ]]; then
    suffix+=" [setup]"
  fi
  printf '  %-14s %s%s\n' "$name" "$desc" "$suffix"
}

mark_sudo_need() {
  local _name="$1" _path="$2" _runner="$3" privilege="$4" mode="$5"
  if [[ "$privilege" == sudo && "$mode" == daemon ]]; then
    NEEDS_SUDO=1
  fi
}

run_setup_tool() {
  local name="$1" path="$2" runner="$3" _privilege="$4" mode="$5" check="$6"
  [[ "$mode" == setup ]] || return 0

  if [[ -n "$check" ]] && declare -F "$check" >/dev/null && "$check" "$path"; then
    echo "[skip] $name is already set up."
    return 0
  fi

  echo "Setting up $name..."
  if ! "$runner" "$path"; then
    echo "Setup failed for $name; aborting." >&2
    exit 1
  fi
}

start_daemon_tool() {
  local name="$1" path="$2" runner="$3" privilege="$4" mode="$5"
  [[ "$mode" == daemon ]] || return 0

  echo "Starting $name..."
  if [[ "$privilege" == sudo ]]; then
    sudo "$runner" "$path" &
  else
    "$runner" "$path" &
  fi

  local pid=$!
  sleep 1
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "$name exited during startup; aborting." >&2
    exit 1
  fi

  RUNNING_PIDS+=("$pid")
  RUNNING_NAMES+=("$name")
}

# --- Lifecycle -------------------------------------------------------------

usage() {
  cat <<'EOF'
Usage: ./start-all.sh [--help]

Starts the Mac optimization tools together:
EOF
  each_tool print_tool_help
  cat <<'EOF'

Press Ctrl+C to stop the background tools and restore their changes.
Setup tools run once and are skipped when already installed.
Run this script as your normal user, not with sudo.
EOF
}

cleanup() {
  (( CLEANED_UP )) && return 0
  CLEANED_UP=1
  trap - EXIT INT TERM HUP

  if (( ${#RUNNING_PIDS[@]} > 0 )); then
    echo
    echo "Stopping background tools..."
    local i pid
    for (( i = ${#RUNNING_PIDS[@]} - 1; i >= 0; i-- )); do
      pid="${RUNNING_PIDS[$i]}"
      kill -0 "$pid" 2>/dev/null || continue
      echo "  Stopping ${RUNNING_NAMES[$i]}..."
      kill -INT "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    done
  fi
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") ;;
  *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
esac

if [[ $EUID -eq 0 ]]; then
  echo "Run this script as your normal user, not with sudo." >&2
  echo "It asks for sudo only for the tools that need it." >&2
  exit 1
fi

each_tool require_script
each_tool mark_sudo_need

trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM HUP

each_tool run_setup_tool

if (( NEEDS_SUDO )); then
  echo "Authenticating sudo for tools that need it..."
  sudo -v
else
  echo "No sudo needed for the selected tools."
fi

each_tool start_daemon_tool

if (( ${#RUNNING_PIDS[@]} == 0 )); then
  echo "No background tools to run."
  exit 0
fi

echo
echo "All tools are running. Press Ctrl+C to stop."
wait || true
