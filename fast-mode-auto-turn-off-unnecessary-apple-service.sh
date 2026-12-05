
#!/bin/zsh

# Temporarily pauses non-essential Apple user-space LaunchAgents at 0% CPU,
# with optional flags to pause Spotlight indexing and Time Machine backups.
# Press Ctrl+C or close the terminal to restore everything automatically.

emulate -L zsh
setopt no_unset pipe_fail

STATE_FILE="/tmp/apple_quiet_mode_${UID}.pids"
SYS_STATE_FILE="/tmp/apple_quiet_mode_${UID}.sys"
POLL_INTERVAL=5

PAUSE_SPOTLIGHT=0
PAUSE_TIMEMACHINE=0
RESTORE_ONLY=0

SPOTLIGHT_CHANGED=0
TM_CHANGED=0
SUDO_KEEPALIVE_PID=""
CLEANED_UP=0

usage() {
  cat <<'EOF'
Usage: ./apple_quiet.sh [options]

Options:
  -s, --spotlight     Pause Spotlight indexing on / (requires sudo)
  -t, --timemachine   Pause Time Machine auto-backups & stop active backup (requires sudo)
  -a, --all           Enable both --spotlight and --timemachine
  -r, --restore       Restore any paused services/settings left from an abrupt exit
  -h, --help          Show this help message
EOF
}

while (( $# > 0 )); do
  case "$1" in
    -s|--spotlight)   PAUSE_SPOTLIGHT=1 ;;
    -t|--timemachine) PAUSE_TIMEMACHINE=1 ;;
    -a|--all)         PAUSE_SPOTLIGHT=1; PAUSE_TIMEMACHINE=1 ;;
    -r|--restore)     RESTORE_ONLY=1 ;;
    -h|--help)        usage; exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

# Safe user-space targets matched from your running LaunchAgents.
# Comment out any line you actively want running during your session.
TARGET_SERVICES=(
 # Photos & media ML analysis
  "com.apple.photoanalysisd"
  # "com.apple.mediaanalysisd"        # Disables Live Text & Visual Look Up in screenshots
  "com.apple.cloudphotod"

  # Telemetry, diagnostics, ads & engagement
  "com.apple.analyticsagent"
  "com.apple.inputanalyticsd"
  "com.apple.ap.adprivacyd"
  "com.apple.ap.promotedcontentd"
  "com.apple.diagnostics_agent"
  "com.apple.diagnosticextensionsd"
  "com.apple.UsageTrackingAgent"
  "com.apple.triald"
  "com.apple.tipsd"
  "com.apple.amsengagementd"
  "com.apple.followupd"

  # Siri, proactive suggestions & Apple Intelligence
  "com.apple.assistantd"
  "com.apple.assistant_cdmd"
  "com.apple.siriknowledged"
  "com.apple.siriinferenced"
  "com.apple.siriactionsd"
  "com.apple.sirittsd"
  "com.apple.corespeechd"
  "com.apple.suggestd"
  "com.apple.parsecd"
  "com.apple.duetexpertd"
  "com.apple.knowledge-agent"
  "com.apple.knowledgeconstructiond"
  "com.apple.proactived"
  "com.apple.proactiveeventtrackerd"
  "com.apple.intelligenceplatformd"
  "com.apple.intelligencetasksd"
  "com.apple.intelligencecontextd"
  "com.apple.intelligenceflowd"
  "com.apple.visualintelligenced"
  # "com.apple.generativeexperiencesd" # Uncomment only if Siri/Apple Intelligence is OFF in Settings

  # Misc non-essential macOS agents
  "com.apple.routined"
  "com.apple.weatherd"
  "com.apple.studentd"
  "com.apple.gamed"
  "com.apple.newsd"
  "com.apple.ScreenTimeAgent"
  "com.apple.ReportCrash"
  "com.apple.CallHistoryPluginHelper"

  # Microsoft Office & Teams
  "com.microsoft.update.agent"
  "com.microsoft.teams2.agent"      # Comment out if you want Teams alerts while closed

  # AI desktop tools
  "com.openai.chat-helper"
  "homebrew.mxcl.ollama"
)

typeset -A PAUSED_PIDS
typeset -A SKIPPED_SERVICES

run_sudo() {
  if sudo -n "$@" 2>/dev/null; then
    return 0
  fi
  sudo "$@"
}

start_sudo_keepalive() {
  echo "Authenticating sudo for Spotlight / Time Machine controls..."
  sudo -v || { echo "sudo authentication failed." >&2; exit 1; }

  # Keep sudo timestamp warm so Ctrl+C or terminal close restores cleanly without prompting
  (
    while true; do
      sleep 50 &
      sleep_pid=$!
      trap 'kill "$sleep_pid" 2>/dev/null; exit 0' TERM INT HUP
      wait "$sleep_pid" 2>/dev/null || exit 0
      sudo -n true 2>/dev/null || exit 0
    done
  ) &
  SUDO_KEEPALIVE_PID=$!
}

stop_sudo_keepalive() {
  if [[ -n "$SUDO_KEEPALIVE_PID" ]]; then
    kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    SUDO_KEEPALIVE_PID=""
  fi
}

save_state() {
  : > "$STATE_FILE"
  local pid
  for pid in "${(@k)PAUSED_PIDS}"; do
    [[ -z "$pid" ]] && continue
    print -r -- "$pid ${PAUSED_PIDS[$pid]}" >> "$STATE_FILE"
  done
}

save_sys_state() {
  if (( SPOTLIGHT_CHANGED || TM_CHANGED )); then
    {
      print -r -- "SPOTLIGHT=${SPOTLIGHT_CHANGED}"
      print -r -- "TIMEMACHINE=${TM_CHANGED}"
    } > "$SYS_STATE_FILE"
  else
    rm -f "$SYS_STATE_FILE"
  fi
}

pause_spotlight() {
  local spotlight_status
  spotlight_status="$(mdutil -s / 2>/dev/null || true)"

  if [[ "$spotlight_status" == *"Indexing enabled"* ]]; then
    if run_sudo mdutil -i off / >/dev/null 2>&1; then
      SPOTLIGHT_CHANGED=1
      save_sys_state
      echo "[PAUSED]   Spotlight indexing on /"
    else
      echo "[SKIPPED]  Spotlight indexing - mdutil returned an error"
    fi
  else
    echo "[SKIPPED]  Spotlight indexing - already disabled on /"
  fi
}

pause_timemachine() {
  local tm_auto tm_running
  tm_auto="$(defaults read /Library/Preferences/com.apple.TimeMachine AutoBackup 2>/dev/null || echo "0")"

  if [[ "$tm_auto" == "1" ]]; then
    if run_sudo tmutil disable >/dev/null 2>&1; then
      TM_CHANGED=1
      save_sys_state
      echo "[PAUSED]   Time Machine automatic backups"

      tm_running="$(tmutil status 2>/dev/null | awk -F'= ' '/Running/ { gsub(/[^0-9]/, "", $2); print $2 }')"
      if [[ "$tm_running" == "1" ]]; then
        if run_sudo tmutil stopbackup >/dev/null 2>&1; then
          echo "[STOPPED]  Active Time Machine backup"
        fi
      fi
    else
      echo "[SKIPPED]  Time Machine - tmutil failed (grant Terminal Full Disk Access if blocked)"
    fi
  else
    echo "[SKIPPED]  Time Machine - auto-backups already off or unconfigured"
  fi
}

restore_system_services() {
  local restore_spotlight="$1"
  local restore_tm="$2"
  local failed=0

  if (( restore_spotlight )); then
    if run_sudo mdutil -i on / >/dev/null 2>&1; then
      echo "[RESUMED]  Spotlight indexing on /"
      SPOTLIGHT_CHANGED=0
    else
      echo "[ERROR]    Failed to re-enable Spotlight. Run: sudo mdutil -i on /" >&2
      failed=1
    fi
  fi

  if (( restore_tm )); then
    if run_sudo tmutil enable >/dev/null 2>&1; then
      echo "[RESUMED]  Time Machine automatic backups"
      TM_CHANGED=0
    else
      echo "[ERROR]    Failed to re-enable Time Machine. Run: sudo tmutil enable" >&2
      failed=1
    fi
  fi

  if (( ! failed )); then
    rm -f "$SYS_STATE_FILE"
  else
    save_sys_state
  fi
}

restore_from_state_files() {
  local found=0

  if [[ -f "$STATE_FILE" ]]; then
    found=1
    local pid svc
    while read -r pid svc; do
      [[ -z "$pid" ]] && continue
      if kill -0 "$pid" 2>/dev/null; then
        if kill -CONT "$pid" 2>/dev/null; then
          echo "[RESUMED]  PID $pid ($svc)"
        fi
      fi
    done < "$STATE_FILE"
    rm -f "$STATE_FILE"
  fi

  if [[ -f "$SYS_STATE_FILE" ]]; then
    found=1
    local key val s_flag=0 t_flag=0
    while IFS='=' read -r key val; do
      [[ "$key" == "SPOTLIGHT" && "$val" == "1" ]] && s_flag=1
      [[ "$key" == "TIMEMACHINE" && "$val" == "1" ]] && t_flag=1
    done < "$SYS_STATE_FILE"

    if (( s_flag || t_flag )); then
      sudo -v || { echo "sudo required to restore Spotlight/Time Machine." >&2; exit 1; }
      restore_system_services "$s_flag" "$t_flag"
    else
      rm -f "$SYS_STATE_FILE"
    fi
  fi

  if (( ! found )); then
    echo "No saved state found. Everything appears normal."
  else
    echo "Restore complete."
  fi
}

if (( RESTORE_ONLY )); then
  restore_from_state_files
  exit 0
fi

cleanup() {
  (( CLEANED_UP )) && return
  CLEANED_UP=1

  echo "\nRestoring paused Apple services..."
  local pid svc
  for pid in "${(@k)PAUSED_PIDS}"; do
    [[ -z "$pid" ]] && continue
    svc="${PAUSED_PIDS[$pid]}"
    if kill -0 "$pid" 2>/dev/null; then
      if kill -CONT "$pid" 2>/dev/null; then
        echo "[RESUMED]  PID $pid ($svc)"
      fi
    fi
  done
  rm -f "$STATE_FILE"

  if (( SPOTLIGHT_CHANGED || TM_CHANGED )); then
    restore_system_services "$SPOTLIGHT_CHANGED" "$TM_CHANGED"
  fi

  stop_sudo_keepalive
  echo "Done. Everything is back to normal."
}

trap 'cleanup; exit 0' INT TERM HUP
trap 'cleanup' EXIT

pause_pass() {
  typeset -A running_map
  local pid exit_code label

  while read -r pid exit_code label; do
    if [[ "$pid" == <-> && "$label" == com.apple.* ]]; then
      running_map[$label]="$pid"
    fi
  done < <(launchctl list)

  local svc current_pid proc_state
  for svc in "${TARGET_SERVICES[@]}"; do
    [[ -n "${SKIPPED_SERVICES[$svc]:-}" ]] && continue

    current_pid="${running_map[$svc]:-}"
    [[ -z "$current_pid" ]] && continue
    [[ -n "${PAUSED_PIDS[$current_pid]:-}" ]] && continue

    proc_state="$(ps -o state= -p "$current_pid" 2>/dev/null || true)"
    if [[ "$proc_state" == *T* ]]; then
      continue
    fi

    if kill -STOP "$current_pid" 2>/dev/null; then
      PAUSED_PIDS[$current_pid]="$svc"
      echo "[PAUSED]   PID $current_pid ($svc)"
      save_state
    else
      SKIPPED_SERVICES[$svc]=1
      echo "[SKIPPED]  PID $current_pid ($svc) - protected by macOS/SIP"
    fi
  done
}

if (( PAUSE_SPOTLIGHT || PAUSE_TIMEMACHINE )); then
  start_sudo_keepalive
fi

echo "Starting Apple Quiet Mode..."
echo "Press Ctrl+C or close this terminal to restore everything.\n"

(( PAUSE_SPOTLIGHT )) && pause_spotlight
(( PAUSE_TIMEMACHINE )) && pause_timemachine
pause_pass

echo "\nActive: ${#PAUSED_PIDS} agents paused at 0% CPU. Watching every ${POLL_INTERVAL}s..."

while true; do
  sleep "$POLL_INTERVAL" &
  wait $! 2>/dev/null || true
  pause_pass
done
