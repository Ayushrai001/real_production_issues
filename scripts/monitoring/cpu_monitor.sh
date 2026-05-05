#!/usr/bin/env bash
# =============================================================================
# cpu_monitor.sh — Monitor CPU utilisation and alert when threshold is exceeded
#
# Usage:
#   ./cpu_monitor.sh [--threshold <percent>] [--interval <seconds>] [--alert-cmd <cmd>]
#
# Options:
#   --threshold   CPU % that triggers an alert (default: 85)
#   --interval    Check interval in seconds (default: 60)
#   --alert-cmd   Command to run on alert (default: echo to stderr)
#
# Examples:
#   ./cpu_monitor.sh --threshold 90 --interval 30
#   ./cpu_monitor.sh --threshold 80 --alert-cmd "python3 /opt/scripts/alerting/alert_manager.py"
#
# Dependencies: bash 4+, mpstat (sysstat package) or /proc/stat fallback
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
THRESHOLD=85
INTERVAL=60
ALERT_CMD=""
HOSTNAME="$(hostname -f)"
LOG_PREFIX="[cpu_monitor]"

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --threshold)  THRESHOLD="$2";  shift 2 ;;
    --interval)   INTERVAL="$2";   shift 2 ;;
    --alert-cmd)  ALERT_CMD="$2";  shift 2 ;;
    --help|-h)
      sed -n '2,16p' "$0" | sed 's/^# //'
      exit 0
      ;;
    *)
      echo "${LOG_PREFIX} Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# ---------------------------------------------------------------------------
# Helper: get current CPU idle %
# ---------------------------------------------------------------------------
get_cpu_idle_percent() {
  if command -v mpstat &>/dev/null; then
    # Use mpstat for an accurate 1-second sample
    mpstat 1 1 | awk '/^Average/ { print $NF }'
  else
    # Fallback: read /proc/stat twice and calculate delta
    local cpu1 cpu2
    cpu1=$(grep '^cpu ' /proc/stat)
    sleep 1
    cpu2=$(grep '^cpu ' /proc/stat)

    local idle1 total1 idle2 total2
    # Fields: user nice system idle iowait irq softirq steal guest guest_nice
    idle1=$(echo "$cpu1" | awk '{print $5}')
    total1=$(echo "$cpu1" | awk '{sum=0; for(i=2;i<=NF;i++) sum+=$i; print sum}')
    idle2=$(echo "$cpu2" | awk '{print $5}')
    total2=$(echo "$cpu2" | awk '{sum=0; for(i=2;i<=NF;i++) sum+=$i; print sum}')

    local delta_idle delta_total
    delta_idle=$(( idle2 - idle1 ))
    delta_total=$(( total2 - total1 ))

    awk -v di="$delta_idle" -v dt="$delta_total" \
      'BEGIN { printf "%.1f", (di/dt)*100 }'
  fi
}

# ---------------------------------------------------------------------------
# Helper: get top 5 CPU-consuming processes
# ---------------------------------------------------------------------------
get_top_processes() {
  ps -eo pid,comm,%cpu --sort=-%cpu --no-headers | head -5 | \
    awk '{printf "  PID=%-7s %-30s CPU=%s%%\n", $1, $2, $3}'
}

# ---------------------------------------------------------------------------
# Helper: fire alert
# ---------------------------------------------------------------------------
fire_alert() {
  local cpu_usage="$1"
  local timestamp
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  local message
  message=$(cat <<EOF
[ALERT] CPU usage critical on ${HOSTNAME}
Timestamp : ${timestamp}
Usage     : ${cpu_usage}% (threshold: ${THRESHOLD}%)
Top procs :
$(get_top_processes)
EOF
)

  echo "${LOG_PREFIX} ${message}" >&2

  if [[ -n "${ALERT_CMD}" ]]; then
    echo "${message}" | eval "${ALERT_CMD}" \
      --host "${HOSTNAME}" \
      --severity critical \
      --metric cpu_usage \
      --value "${cpu_usage}" \
      --message "CPU usage ${cpu_usage}% exceeds threshold ${THRESHOLD}%"
  fi
}

# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------
echo "${LOG_PREFIX} Starting CPU monitor on ${HOSTNAME} (threshold=${THRESHOLD}%, interval=${INTERVAL}s)"

while true; do
  IDLE_PCT=$(get_cpu_idle_percent)
  CPU_PCT=$(awk -v idle="$IDLE_PCT" 'BEGIN { printf "%.1f", 100 - idle }')

  TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  echo "${LOG_PREFIX} ${TIMESTAMP} CPU=${CPU_PCT}%"

  if awk -v usage="$CPU_PCT" -v threshold="$THRESHOLD" \
       'BEGIN { exit !(usage+0 >= threshold+0) }'; then
    fire_alert "${CPU_PCT}"
  fi

  sleep "${INTERVAL}"
done
