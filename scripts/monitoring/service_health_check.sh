#!/usr/bin/env bash
# =============================================================================
# service_health_check.sh — Poll HTTP/TCP service endpoints and alert on failure
#
# Usage:
#   ./service_health_check.sh --config <config-file> [--interval <seconds>]
#                             [--alert-cmd <cmd>]
#
# Options:
#   --config      Path to service config file (required, see format below)
#   --interval    Check interval in seconds (default: 30)
#   --alert-cmd   Command to run on alert (default: echo to stderr)
#
# Config file format (one service per line):
#   <name> <type> <target> [<expected_status>]
#
#   type=http   target=https://example.com/health  expected_status=200
#   type=tcp    target=db-host:5432
#
# Example config (services.conf):
#   api-gateway     http   https://api.example.com/health     200
#   database        tcp    db-prod-01:5432
#   redis-cache     tcp    redis-prod:6379
#   notification    http   https://notify.example.com/ping    200
#
# Dependencies: bash 4+, curl, nc (netcat)
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
CONFIG_FILE=""
INTERVAL=30
ALERT_CMD=""
HOSTNAME="$(hostname -f)"
LOG_PREFIX="[service_health_check]"
CONSECUTIVE_FAILURES_THRESHOLD=2   # alert after N consecutive failures

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --config)     CONFIG_FILE="$2";  shift 2 ;;
    --interval)   INTERVAL="$2";     shift 2 ;;
    --alert-cmd)  ALERT_CMD="$2";    shift 2 ;;
    --help|-h)
      sed -n '2,24p' "$0" | sed 's/^# //'
      exit 0
      ;;
    *)
      echo "${LOG_PREFIX} Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "${CONFIG_FILE}" ]]; then
  echo "${LOG_PREFIX} ERROR: --config is required" >&2
  exit 1
fi

if [[ ! -f "${CONFIG_FILE}" ]]; then
  echo "${LOG_PREFIX} ERROR: config file not found: ${CONFIG_FILE}" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# State tracking (associative arrays require bash 4+)
# ---------------------------------------------------------------------------
declare -A FAIL_COUNT      # consecutive failure count per service
declare -A ALERTED         # whether an alert has been sent for current outage

# ---------------------------------------------------------------------------
# Helper: check HTTP endpoint
# Returns exit code 0 (OK) or 1 (FAIL), prints status line
# ---------------------------------------------------------------------------
check_http() {
  local name="$1"
  local url="$2"
  local expected_status="${3:-200}"
  local timeout=10

  local http_code response_time
  http_code=$(curl -s -o /dev/null -w "%{http_code}" \
    --max-time "${timeout}" \
    --connect-timeout 5 \
    "${url}" 2>/dev/null || echo "000")

  if [[ "${http_code}" == "${expected_status}" ]]; then
    echo "OK   http_code=${http_code} url=${url}"
    return 0
  else
    echo "FAIL http_code=${http_code} (expected ${expected_status}) url=${url}"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Helper: check TCP endpoint
# ---------------------------------------------------------------------------
check_tcp() {
  local name="$1"
  local target="$2"
  local host="${target%%:*}"
  local port="${target##*:}"
  local timeout=5

  if nc -z -w "${timeout}" "${host}" "${port}" &>/dev/null; then
    echo "OK   tcp://${target}"
    return 0
  else
    echo "FAIL tcp://${target} (connection refused or timeout)"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Helper: fire alert
# ---------------------------------------------------------------------------
fire_alert() {
  local name="$1"
  local type="$2"
  local target="$3"
  local detail="$4"
  local fail_count="$5"
  local timestamp
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  local message
  message=$(cat <<EOF
[ALERT] Service health check FAILED on ${HOSTNAME}
Timestamp         : ${timestamp}
Service           : ${name}
Type              : ${type}
Target            : ${target}
Detail            : ${detail}
Consecutive fails : ${fail_count}
EOF
)

  echo "${LOG_PREFIX} ${message}" >&2

  if [[ -n "${ALERT_CMD}" ]]; then
    echo "${message}" | eval "${ALERT_CMD}" \
      --host "${HOSTNAME}" \
      --severity critical \
      --metric service_health \
      --value 0 \
      --message "Service '${name}' (${target}) health check failed ${fail_count} times"
  fi
}

# ---------------------------------------------------------------------------
# Helper: fire recovery notification
# ---------------------------------------------------------------------------
fire_recovery() {
  local name="$1"
  local target="$2"
  local timestamp
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  local message="[RECOVERY] Service '${name}' (${target}) is healthy again at ${timestamp}"
  echo "${LOG_PREFIX} ${message}"

  if [[ -n "${ALERT_CMD}" ]]; then
    echo "${message}" | eval "${ALERT_CMD}" \
      --host "${HOSTNAME}" \
      --severity info \
      --metric service_health \
      --value 1 \
      --message "${message}"
  fi
}

# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------
echo "${LOG_PREFIX} Starting service health monitor on ${HOSTNAME} (interval=${INTERVAL}s, config=${CONFIG_FILE})"

while true; do
  TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  while IFS= read -r line || [[ -n "$line" ]]; do
    # Skip blank lines and comments
    [[ -z "${line}" || "${line}" =~ ^# ]] && continue

    read -r NAME TYPE TARGET EXPECTED <<< "${line}"
    EXPECTED="${EXPECTED:-200}"

    # Initialise state for new services
    FAIL_COUNT["${NAME}"]="${FAIL_COUNT[${NAME}]:-0}"
    ALERTED["${NAME}"]="${ALERTED[${NAME}]:-0}"

    # Run the check
    DETAIL=""
    CHECK_OK=0
    case "${TYPE}" in
      http)
        DETAIL=$(check_http "${NAME}" "${TARGET}" "${EXPECTED}") || CHECK_OK=1 ;;
      tcp)
        DETAIL=$(check_tcp "${NAME}" "${TARGET}") || CHECK_OK=1 ;;
      *)
        echo "${LOG_PREFIX} ${TIMESTAMP} SKIP unknown type '${TYPE}' for ${NAME}"
        continue
        ;;
    esac

    if [[ ${CHECK_OK} -eq 0 ]]; then
      # Service is healthy
      echo "${LOG_PREFIX} ${TIMESTAMP} [${NAME}] ${DETAIL}"
      if [[ "${ALERTED[${NAME}]}" -eq 1 ]]; then
        fire_recovery "${NAME}" "${TARGET}"
      fi
      FAIL_COUNT["${NAME}"]=0
      ALERTED["${NAME}"]=0
    else
      # Service failed
      FAIL_COUNT["${NAME}"]=$(( FAIL_COUNT["${NAME}"] + 1 ))
      echo "${LOG_PREFIX} ${TIMESTAMP} [${NAME}] ${DETAIL} (consecutive failures: ${FAIL_COUNT[${NAME}]})"

      if [[ "${FAIL_COUNT[${NAME}]}" -ge "${CONSECUTIVE_FAILURES_THRESHOLD}" ]] && \
         [[ "${ALERTED[${NAME}]}" -eq 0 ]]; then
        fire_alert "${NAME}" "${TYPE}" "${TARGET}" "${DETAIL}" "${FAIL_COUNT[${NAME}]}"
        ALERTED["${NAME}"]=1
      fi
    fi

  done < "${CONFIG_FILE}"

  sleep "${INTERVAL}"
done
