# Automation Scripts

This directory contains Bash monitoring scripts and Python alerting scripts used to detect and notify on production incidents.

---

## Directory Structure

```
scripts/
├── monitoring/
│   ├── cpu_monitor.sh           # Monitor CPU utilisation
│   ├── memory_monitor.sh        # Monitor memory utilisation
│   ├── disk_monitor.sh          # Monitor disk utilisation
│   └── service_health_check.sh  # Poll HTTP/TCP service endpoints
└── alerting/
    ├── alert_manager.py         # Orchestrate and deduplicate alerts
    └── slack_notifier.py        # Send Slack notifications
```

---

## Monitoring Scripts (Bash)

All monitoring scripts follow the same interface:

```bash
./script.sh --threshold <N> --interval <seconds> --alert-cmd <command>
```

When a threshold is breached, the `--alert-cmd` receives the alert details via `stdin` and command-line flags.

### Quick start

```bash
# Make all scripts executable
chmod +x scripts/monitoring/*.sh

# Monitor CPU (alert at 85%, check every 60s)
./scripts/monitoring/cpu_monitor.sh --threshold 85 --interval 60

# Monitor memory (alert at 90%, check every 60s)
./scripts/monitoring/memory_monitor.sh --threshold 90 --interval 60

# Monitor disk (alert at 80%, check every 5 min, monitor / and /data)
./scripts/monitoring/disk_monitor.sh --threshold 80 --interval 300 --paths /,/data

# Monitor service health (check every 30s)
./scripts/monitoring/service_health_check.sh \
    --config scripts/monitoring/services.conf \
    --interval 30
```

### Connecting monitoring to alerting

Pass `--alert-cmd` to route alerts through `alert_manager.py`:

```bash
./scripts/monitoring/cpu_monitor.sh \
    --threshold 85 \
    --alert-cmd "python3 scripts/alerting/alert_manager.py --notifier slack --slack-webhook https://hooks.slack.com/services/..."
```

---

## Alerting Scripts (Python)

### Requirements

- Python 3.8+
- No external dependencies (uses stdlib only)

### alert_manager.py

Orchestrates alert deduplication and routing.

```bash
python3 scripts/alerting/alert_manager.py \
    --host web-prod-01 \
    --severity critical \
    --metric cpu_usage \
    --value 97.3 \
    --message "CPU usage 97.3% exceeds threshold 85%" \
    --notifier slack \
    --slack-webhook "$SLACK_WEBHOOK_URL"
```

Supported notifiers: `log` (default), `slack`, `pagerduty`

### slack_notifier.py

Send a formatted Slack alert or incident notification directly.

```bash
# Alert notification
python3 scripts/alerting/slack_notifier.py \
    --webhook "$SLACK_WEBHOOK_URL" \
    --message "CPU on web-01 is at 97%" \
    --severity critical \
    --host web-01 \
    --metric cpu_usage \
    --value 97

# Incident notification (with runbook/dashboard buttons)
python3 scripts/alerting/slack_notifier.py \
    --webhook "$SLACK_WEBHOOK_URL" \
    --incident-id INC-001 \
    --incident-title "CPU Spike — Application Server" \
    --severity critical \
    --host web-01 \
    --message "CPU has exceeded 95% threshold on all app-server nodes."
```

---

## Environment Variables

| Variable | Description |
|----------|-------------|
| `SLACK_WEBHOOK_URL` | Slack incoming webhook URL |
| `SLACK_CHANNEL` | Override default Slack channel (e.g. `#incidents`) |
| `PAGERDUTY_ROUTING_KEY` | PagerDuty Events API v2 routing key |
| `ALERT_DEDUP_WINDOW` | Deduplication window in seconds (default: 300) |
| `ALERT_STATE_FILE` | Path for alert dedup state file (default: `/tmp/alert_manager_state.json`) |
| `RUNBOOK_BASE_URL` | Base URL for runbook links in Slack messages |
| `DASHBOARD_BASE_URL` | Base URL for dashboard links in Slack messages |

---

## services.conf — Service Health Check Configuration

The `service_health_check.sh` script reads a configuration file listing services to monitor.

Format: `<name> <type> <target> [<expected_http_status>]`

See the sample [`monitoring/services.conf`](monitoring/services.conf) for a complete example.
