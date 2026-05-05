#!/usr/bin/env bash
# =============================================================================
# memory_monitor.sh — Monitor memory utilisation and alert when threshold exceeded
#
# Usage:
#   ./memory_monitor.sh [--threshold <percent>] [--interval <seconds>] [--alert-cmd <cmd>]
#
# Options:
#   --threshold   Memory % that triggers an alert (default: 90)
#   --interval    Check interval in seconds (default: 60)
#   --alert-cmd   Command to run on alert (default: echo to stderr)
#
# Examples:
#   ./memory_monitor.sh --threshold 85 --interval 30
#   ./memory_monitor.sh --threshold 80 --alert-cmd "python3 /opt/scripts/alerting/alert_manager.py"
#
# Dependencies: bash 4+, /proc/meminfo (Linux)
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
THRESHOLD=90
INTERVAL=60
ALERT_CMD=""
HOSTNAME="$(hostname -f)"
LOG_PREFIX="[memory_monitor]"

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --threshold)  THRESHOLD="$2";  shift 2 ;;
    --interval)   INTERVAL="$2";   shift 2 ;;
    --alert-cmd)  ALERT_CMD="$2";  shift 2 ;;
    --help|-h)
      sed -n '2,15p' "$0" | sed 's/^# //'
      exit 0
      ;;
    *)
      echo "${LOG_PREFIX} Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# ---------------------------------------------------------------------------
# Helper: parse /proc/meminfo
# ---------------------------------------------------------------------------
get_meminfo_kb() {
  local field="$1"
  grep "^${field}:" /proc/meminfo | awk '{print $2}'
}

# ---------------------------------------------------------------------------
# Helper: calculate memory usage
# Returns: "used_mb total_mb used_pct"
# ---------------------------------------------------------------------------
get_memory_stats() {
  local mem_total mem_available mem_used used_pct used_mb total_mb

  mem_total=$(get_meminfo_kb "MemTotal")
  mem_available=$(get_meminfo_kb "MemAvailable")
  mem_used=$(( mem_total - mem_available ))

  used_mb=$(( mem_used / 1024 ))
  total_mb=$(( mem_total / 1024 ))
  used_pct=$(awk -v used="$mem_used" -v total="$mem_total" \
    'BEGIN { printf "%.1f", (used/total)*100 }')

  echo "${used_mb} ${total_mb} ${used_pct}"
}

# ---------------------------------------------------------------------------
# Helper: get swap usage
# Returns: "swap_used_mb swap_total_mb"
# ---------------------------------------------------------------------------
get_swap_stats() {
  local swap_total swap_free swap_used

  swap_total=$(get_meminfo_kb "SwapTotal")
  swap_free=$(get_meminfo_kb "SwapFree")
  swap_used=$(( swap_total - swap_free ))

  echo "$(( swap_used / 1024 )) $(( swap_total / 1024 ))"
}

# ---------------------------------------------------------------------------
# Helper: get top 5 memory-consuming processes
# ---------------------------------------------------------------------------
get_top_processes() {
  ps -eo pid,comm,%mem,rss --sort=-%mem --no-headers | head -5 | \
    awk '{printf "  PID=%-7s %-30s MEM=%s%% RSS=%sMB\n", $1, $2, $3, int($4/1024)}'
}

# ---------------------------------------------------------------------------
# Helper: fire alert
# ---------------------------------------------------------------------------
fire_alert() {
  local used_mb="$1"
  local total_mb="$2"
  local used_pct="$3"
  local swap_used_mb="$4"
  local swap_total_mb="$5"
  local timestamp
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  local message
  message=$(cat <<EOF
[ALERT] Memory usage critical on ${HOSTNAME}
Timestamp   : ${timestamp}
Memory      : ${used_mb} MB / ${total_mb} MB (${used_pct}%, threshold: ${THRESHOLD}%)
Swap        : ${swap_used_mb} MB / ${swap_total_mb} MB
Top procs   :
$(get_top_processes)
EOF
)

  echo "${LOG_PREFIX} ${message}" >&2

  if [[ -n "${ALERT_CMD}" ]]; then
    echo "${message}" | eval "${ALERT_CMD}" \
      --host "${HOSTNAME}" \
      --severity critical \
      --metric memory_usage \
      --value "${used_pct}" \
      --message "Memory usage ${used_pct}% (${used_mb}/${total_mb} MB) exceeds threshold ${THRESHOLD}%"
  fi
}

# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------
echo "${LOG_PREFIX} Starting memory monitor on ${HOSTNAME} (threshold=${THRESHOLD}%, interval=${INTERVAL}s)"

while true; do
  read -r USED_MB TOTAL_MB USED_PCT < <(get_memory_stats)
  read -r SWAP_USED_MB SWAP_TOTAL_MB < <(get_swap_stats)

  TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  echo "${LOG_PREFIX} ${TIMESTAMP} Memory=${USED_PCT}% (${USED_MB}/${TOTAL_MB} MB) Swap=${SWAP_USED_MB}/${SWAP_TOTAL_MB} MB"

  if awk -v usage="$USED_PCT" -v threshold="$THRESHOLD" \
       'BEGIN { exit !(usage+0 >= threshold+0) }'; then
    fire_alert "${USED_MB}" "${TOTAL_MB}" "${USED_PCT}" "${SWAP_USED_MB}" "${SWAP_TOTAL_MB}"
  fi

  sleep "${INTERVAL}"
done
