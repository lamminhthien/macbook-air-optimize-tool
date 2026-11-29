#!/usr/bin/env bash
# thermal-lpm: turn Low Power Mode on when the Mac heats up and off when it cools down.
#
# Usage:
#   sudo ./thermal-lpm.sh                  # run with default thresholds
#   sudo ./thermal-lpm.sh --on 1 --off 0   # custom thresholds
#   sudo ./thermal-lpm.sh --no-notify      # disable notifications
#   ./thermal-lpm.sh --probe               # print current thermal level and LPM state
set -euo pipefail

KEY="com.apple.system.thermalpressurelevel"
ON_LEVEL=2       # enable LPM when level >= this value
OFF_LEVEL=1      # disable LPM when level <= this value
INTERVAL=10      # seconds between checks
MIN_HOLD=90      # minimum seconds between two LPM changes
NOTIFY=1         # show a macOS notification when LPM changes

thermal_name() {
  case "${1:-}" in
    0) echo "Nominal" ;;
    1) echo "Moderate" ;;
    2) echo "Heavy" ;;
    3) echo "Trapping" ;;
    *) echo "Unknown" ;;
  esac
}

PROBE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --on)        ON_LEVEL="$2"; shift 2 ;;
    --off)       OFF_LEVEL="$2"; shift 2 ;;
    --interval)  INTERVAL="$2"; shift 2 ;;
    --hold)      MIN_HOLD="$2"; shift 2 ;;
    --no-notify) NOTIFY=0; shift ;;
    --probe)     PROBE=1; shift ;;
    -h|--help)   sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "Invalid option: $1" >&2; exit 1 ;;
  esac
done

thermal_level() {
  # notifyutil -g prints a line ending with the state number; take that number.
  # "|| true" keeps the script alive if the key is missing.
  notifyutil -g "$KEY" 2>/dev/null | grep -oE '[0-9]+' | tail -1 || true
}

lpm_state() {
  pmset -g | awk '/lowpowermode/ {print $2; exit}'
}

# Best-effort temperature. Apple Silicon exposes no CPU temperature without
# third-party tools, so fall back to the thermal pressure level name.
temperature() {
  local t=""
  if command -v osx-cpu-temp >/dev/null 2>&1; then
    t="$(osx-cpu-temp 2>/dev/null | head -1 || true)"
  fi
  if [[ -z "$t" || "$t" == "0.0"* ]]; then
    t="$(powermetrics -n1 -i1 --samplers smc 2>/dev/null | awk -F': ' '/CPU die temperature/ {print $2; exit}' || true)"
  fi
  if [[ -n "$t" ]]; then
    echo "$t"
  else
    thermal_name "$1"
  fi
}

set_lpm() {
  pmset -a lowpowermode "$1"
}

# Show a macOS notification in the logged-in user's session.
# Root cannot reliably post notifications itself, so we hop into the
# user's GUI session with launchctl asuser.
notify() {
  [[ $NOTIFY -eq 1 ]] || return 0
  local user uid
  user="${SUDO_USER:-$(stat -f%Su /dev/console 2>/dev/null || true)}"
  [[ -n "$user" && "$user" != "root" ]] || return 0
  uid="$(id -u "$user" 2>/dev/null)" || return 0

  # Pass title and message as arguments so quotes cannot break AppleScript.
  launchctl asuser "$uid" sudo -u "$user" osascript \
    -e 'on run argv' \
    -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' \
    -- "$1" "$2" >/dev/null 2>&1 || true
}

if [[ $PROBE -eq 1 ]]; then
  level="$(thermal_level)"
  echo "Thermal pressure level: $level ($(thermal_name "$level"))"
  echo "Current Low Power Mode: $(lpm_state)"
  exit 0
fi

if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo to change Low Power Mode." >&2
  exit 1
fi

ORIGINAL_LPM="$(lpm_state || true)"
if [[ "$ORIGINAL_LPM" != "0" && "$ORIGINAL_LPM" != "1" ]]; then
  echo "Cannot read Low Power Mode state; this Mac may not support it." >&2
  exit 1
fi
LAST_CHANGE=0

restore() {
  trap - EXIT
  echo
  echo "Stopping. Restoring Low Power Mode to: $ORIGINAL_LPM"
  set_lpm "$ORIGINAL_LPM" || true
  notify "thermal-lpm stopped" "Low Power Mode restored to $ORIGINAL_LPM."
}
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

ON_NAME="$(thermal_name "$ON_LEVEL")"
OFF_NAME="$(thermal_name "$OFF_LEVEL")"
echo "Started. Enable LPM at $ON_NAME ($ON_LEVEL) or above, disable at $OFF_NAME ($OFF_LEVEL) or below. Press Ctrl+C to stop."
notify "thermal-lpm started" "Monitoring is active: enable at $ON_NAME ($ON_LEVEL+) or above; disable at $OFF_NAME ($OFF_LEVEL) or below."

while true; do
  level="$(thermal_level)"
  current="$(lpm_state)"
  now="$(date +%s)"

  if [[ -n "$level" ]]; then
    if (( now - LAST_CHANGE >= MIN_HOLD )); then
      if (( level >= ON_LEVEL )) && [[ "$current" != "1" ]]; then
        set_lpm 1
        LAST_CHANGE=$now
        temp="$(temperature "$level")"
        state_name="$(thermal_name "$level")"
        echo "$(date '+%H:%M:%S') level=$level state=$state_name temp=[$temp] -> Low Power Mode ON"
        notify "Low Power Mode enabled" "Mac is hot: $state_name (thermal level $level, $temp). Low Power Mode is now ON."
      elif (( level <= OFF_LEVEL )) && [[ "$current" == "1" ]]; then
        set_lpm 0
        LAST_CHANGE=$now
        temp="$(temperature "$level")"
        state_name="$(thermal_name "$level")"
        echo "$(date '+%H:%M:%S') level=$level state=$state_name temp=[$temp] -> Low Power Mode OFF"
        notify "Low Power Mode disabled" "Mac has cooled: $state_name (thermal level $level, $temp). Normal power mode is restored."
      fi
    fi
  fi

  sleep "$INTERVAL"
done
