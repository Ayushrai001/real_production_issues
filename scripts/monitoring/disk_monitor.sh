#!/usr/bin/env bash
# =============================================================================
# disk_monitor.sh — Monitor disk utilisation and alert when threshold exceeded
#
# Usage:
#   ./disk_monitor.sh [--threshold <percent>] [--interval <seconds>]
#                     [--paths <comma-separated-mount-points>] [--alert-cmd <cmd>]
#
# Options:
#   --threshold   Disk % that triggers an alert (default: 85)
#   --interval    Check interval in seconds (default: 300)
#   --paths       Comma-separated mount points to monitor (default: all local mounts)
#   --alert-cmd   Command to run on alert (default: echo to stderr)
#
# Examples:
#   ./disk_monitor.sh --threshold 80 --paths /,/var,/data
#   ./disk_monitor.sh --threshold 90 --alert-cmd "python3 /opt/scripts/alerting/alert_manager.py"
#
# Dependencies: bash 4+, df, awk
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
THRESHOLD=85
INTERVAL=300
MONITOR_PATHS=""
ALERT_CMD=""
HOSTNAME="$(hostname -f)"
LOG_PREFIX="[disk_monitor]"

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --threshold)  THRESHOLD="$2";    shift 2 ;;
    --interval)   INTERVAL="$2";     shift 2 ;;
    --paths)      MONITOR_PATHS="$2"; shift 2 ;;
    --alert-cmd)  ALERT_CMD="$2";    shift 2 ;;
    --help|-h)
      sed -n '2,17p' "$0" | sed 's/^# //'
      exit 0
      ;;
    *)
      echo "${LOG_PREFIX} Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# ---------------------------------------------------------------------------
# Helper: resolve mount points to monitor
# ---------------------------------------------------------------------------
get_mount_points() {
  if [[ -n "${MONITOR_PATHS}" ]]; then
    echo "${MONITOR_PATHS}" | tr ',' '\n'
  else
    # All local (non-tmpfs, non-devtmpfs) mount points
    df --output=target -x tmpfs -x devtmpfs 2>/dev/null | tail -n +2 || \
    df -l | awk 'NR>1 {print $6}'
  fi
}

# ---------------------------------------------------------------------------
# Helper: get disk usage for a single mount point
# Returns: "used_gb total_gb used_pct filesystem"
# ---------------------------------------------------------------------------
get_disk_stats() {
  local path="$1"
  df -BG --output=used,size,pcent,fstype,source "$path" 2>/dev/null | tail -1 | \
    awk '{
      gsub(/[G%]/, "");
      printf "%s %s %s %s %s", $1, $2, $3, $4, $5
    }'
}

# ---------------------------------------------------------------------------
# Helper: get top 10 largest directories under a path
# ---------------------------------------------------------------------------
get_top_dirs() {
  local path="$1"
  du -sh "${path}"/* 2>/dev/null | sort -rh | head -10 | \
    awk '{printf "  %-12s %s\n", $1, $2}'
}

# ---------------------------------------------------------------------------
# Helper: fire alert for a specific mount point
# ---------------------------------------------------------------------------
fire_alert() {
  local path="$1"
  local used_gb="$2"
  local total_gb="$3"
  local used_pct="$4"
  local fstype="$5"
  local device="$6"
  local timestamp
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  local message
  message=$(cat <<EOF
[ALERT] Disk usage critical on ${HOSTNAME}
Timestamp   : ${timestamp}
Mount       : ${path} (${fstype} on ${device})
Usage       : ${used_gb} GB / ${total_gb} GB (${used_pct}%, threshold: ${THRESHOLD}%)
Top dirs    :
$(get_top_dirs "${path}")
EOF
)

  echo "${LOG_PREFIX} ${message}" >&2

  if [[ -n "${ALERT_CMD}" ]]; then
    echo "${message}" | eval "${ALERT_CMD}" \
      --host "${HOSTNAME}" \
      --severity critical \
      --metric disk_usage \
      --value "${used_pct}" \
      --message "Disk ${path} is ${used_pct}% full (${used_gb}/${total_gb} GB) — threshold: ${THRESHOLD}%"
  fi
}

# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------
echo "${LOG_PREFIX} Starting disk monitor on ${HOSTNAME} (threshold=${THRESHOLD}%, interval=${INTERVAL}s)"

while true; do
  TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  while IFS= read -r MOUNT_POINT; do
    [[ -z "${MOUNT_POINT}" ]] && continue
    [[ ! -d "${MOUNT_POINT}" ]] && continue

    read -r USED_GB TOTAL_GB USED_PCT FSTYPE DEVICE < <(get_disk_stats "${MOUNT_POINT}")
    echo "${LOG_PREFIX} ${TIMESTAMP} ${MOUNT_POINT}: ${USED_PCT}% (${USED_GB}GB/${TOTAL_GB}GB)"

    if awk -v usage="$USED_PCT" -v threshold="$THRESHOLD" \
         'BEGIN { exit !(usage+0 >= threshold+0) }'; then
      fire_alert "${MOUNT_POINT}" "${USED_GB}" "${TOTAL_GB}" "${USED_PCT}" "${FSTYPE}" "${DEVICE}"
    fi
  done < <(get_mount_points)

  sleep "${INTERVAL}"
done
