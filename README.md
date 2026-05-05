# Real Production Issues — DevOps Incident Repository

> A structured knowledge base of real-world production incidents, root cause analyses (RCA), debugging strategies, and recovery playbooks from DevOps war-room scenarios.

---

## 📁 Repository Structure

```
real_production_issues/
├── templates/
│   └── RCA_template.md          # Reusable RCA markdown template
├── incidents/
│   ├── INC-001-cpu-spike/       # High CPU utilisation incident
│   ├── INC-002-memory-leak/     # Memory leak causing OOM kills
│   ├── INC-003-disk-full/       # Disk space exhaustion
│   └── INC-004-service-downtime/# Full service outage
└── scripts/
    ├── monitoring/              # Bash monitoring scripts
    │   ├── cpu_monitor.sh
    │   ├── memory_monitor.sh
    │   ├── disk_monitor.sh
    │   └── service_health_check.sh
    └── alerting/                # Python alerting scripts
        ├── alert_manager.py
        └── slack_notifier.py
```

---

## 🚨 Incident Index

| ID | Title | Severity | Status | Date |
|----|-------|----------|--------|------|
| [INC-001](incidents/INC-001-cpu-spike/RCA.md) | CPU Spike — Application Server | P1 | Resolved | 2024-01-15 |
| [INC-002](incidents/INC-002-memory-leak/RCA.md) | Memory Leak — Node.js Service | P1 | Resolved | 2024-02-03 |
| [INC-003](incidents/INC-003-disk-full/RCA.md) | Disk Full — Database Host | P2 | Resolved | 2024-03-10 |
| [INC-004](incidents/INC-004-service-downtime/RCA.md) | Service Downtime — API Gateway | P1 | Resolved | 2024-04-22 |

---

## 📋 RCA Template

Every incident follows the standard [RCA template](templates/RCA_template.md) which covers:

- **Problem Description** — What happened and when
- **Symptoms** — Observable indicators of the issue
- **Investigation Steps** — Chronological debugging trail
- **Root Cause** — Confirmed underlying cause
- **Fix Applied** — Immediate and long-term remediation
- **Lessons Learned** — Action items to prevent recurrence

---

## 🔧 Automation Scripts

### Monitoring (Bash)

| Script | Purpose |
|--------|---------|
| [`cpu_monitor.sh`](scripts/monitoring/cpu_monitor.sh) | Alert when CPU usage exceeds threshold |
| [`memory_monitor.sh`](scripts/monitoring/memory_monitor.sh) | Alert when memory usage is critically high |
| [`disk_monitor.sh`](scripts/monitoring/disk_monitor.sh) | Alert when disk utilisation exceeds threshold |
| [`service_health_check.sh`](scripts/monitoring/service_health_check.sh) | Poll service endpoints and alert on failure |

### Alerting (Python)

| Script | Purpose |
|--------|---------|
| [`alert_manager.py`](scripts/alerting/alert_manager.py) | Orchestrate and deduplicate alerts |
| [`slack_notifier.py`](scripts/alerting/slack_notifier.py) | Send formatted Slack notifications |

---

## 🤝 Contributing

1. Copy `templates/RCA_template.md` into a new `incidents/INC-XXX-<short-title>/` folder.
2. Fill in every section — leave nothing blank; use `N/A` where genuinely not applicable.
3. Add any supporting diagrams or screenshots to the `diagrams/` sub-folder.
4. Open a pull request with the incident ID in the title.

---

## 📜 License

MIT — see [LICENSE](LICENSE) for details.

