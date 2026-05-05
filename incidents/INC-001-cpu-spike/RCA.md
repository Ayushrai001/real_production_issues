# RCA — [INC-001] CPU Spike — Application Server

> **Incident ID:** INC-001  
> **Date / Time (UTC):** 2024-01-15 14:32  
> **Duration:** 1 hour 47 minutes  
> **Severity:** P1  
> **Status:** Resolved  
> **Incident Commander:** @devops-lead  
> **Scribe:** @sre-engineer  

---

## 1. Problem Description

**Summary:**  
Production application servers experienced a sudden CPU spike to 100% utilisation across all 8 nodes, causing severe request latency degradation and partial service unavailability for end users.

**Affected Services:**  
- `api-gateway` (prod)  
- `order-processing-service` (prod)  
- Load balancer health checks began failing after 12 minutes  

**Environment:** Production (AWS us-east-1)  

**Business Impact:**  
- API error rate rose from 0.1% to 34% over 8 minutes  
- Checkout flow unavailable for ~23% of users  
- Estimated revenue impact: ~$18,000  
- SLA breached (99.9% uptime commitment)  

---

## 2. Symptoms

- [x] PagerDuty alert fired: `prod-api-cpu-critical` at `14:34 UTC`
- [x] CPU utilisation on all 8 app-server nodes reached 98–100%
- [x] Response time P99 increased from 180 ms to 14,200 ms
- [x] Load balancer health checks began returning `503`
- [x] 7 customer support tickets opened within 15 minutes
- [x] Log snippet:
  ```
  [2024-01-15 14:33:01] WARN  Request queue depth: 4821 (threshold: 500)
  [2024-01-15 14:33:04] ERROR Thread pool exhausted — rejecting request
  [2024-01-15 14:33:08] ERROR CPU throttling detected on worker pid=18843
  ```

---

## 3. Timeline

| Time (UTC) | Event |
|------------|-------|
| 14:32 | Grafana anomaly detection fires; CPU begins climbing |
| 14:34 | PagerDuty `prod-api-cpu-critical` pages on-call engineer |
| 14:37 | On-call engineer acknowledges; initial triage begins |
| 14:45 | Hypothesis: bad deployment — checked; last deploy was 6 hours ago |
| 14:52 | Identified runaway process via `top` and `perf` |
| 15:01 | Traced to a missing pagination limit in new product-search query |
| 15:08 | Emergency config flag deployed to disable unbounded search |
| 15:12 | CPU begins dropping across all nodes |
| 15:19 | CPU normalises; error rate returns to baseline |
| 16:19 | Incident declared resolved; war-room notes compiled |

---

## 4. Investigation Steps

### Step 1 — Initial Triage

```bash
# Check CPU usage per process
top -b -n 1 -o %CPU | head -20

# Check recent deployments
kubectl rollout history deployment/api-gateway -n production

# Check application logs for errors
kubectl logs -l app=api-gateway -n production --since=15m | grep -E "ERROR|WARN"
```

All nodes showed the same pattern simultaneously — ruling out a single rogue node.  
Last deployment was 6 hours prior with no anomalies — ruling out a broken deploy.

### Step 2 — Deep Dive

```bash
# Profile the highest-CPU Java process
PID=$(ps -eo pid,%cpu --sort=-%cpu | awk 'NR==2{print $1}')
sudo perf top -p "$PID" --stdio

# Check database slow-query log
tail -n 200 /var/log/mysql/slow-query.log

# Inspect active threads inside the JVM
kill -3 "$PID"   # trigger thread dump
```

`perf top` revealed that 70% of CPU cycles were consumed inside `ProductSearchService.search()`.  
The slow-query log showed a full table scan query running 200–400 ms per call with no `LIMIT` clause.  
The thread dump confirmed 300+ threads all blocked on the same DB query.

### Step 3 — Confirmation

A new feature flag (`enable_product_search_v2`) had been quietly enabled by a feature team 12 hours earlier during low-traffic hours.  
The new search code path called `SELECT * FROM products WHERE ...` without a `LIMIT`, causing a full table scan (12 M rows) on every request.  
At peak traffic (~1,400 RPS), this saturated all DB connections and caused thread-pool exhaustion, which in turn pegged all CPU cores.

---

## 5. Root Cause

**Root Cause:**  
A missing `LIMIT` clause in the new `ProductSearchService.search()` query path (introduced via feature flag `enable_product_search_v2`) caused full-table scans on every request, exhausting the DB connection pool and saturating all application-server CPU cores at peak traffic.

**Contributing Factors:**  
1. Feature flag enabled in production without load testing  
2. No query-level timeout configured on the JDBC connection pool  
3. Alerting threshold for query duration was set too high (10 s), delaying detection  

---

## 6. Fix Applied

### Immediate Mitigation

```bash
# Disable the feature flag via the config service API
curl -X POST https://config.internal/flags \
  -H "Content-Type: application/json" \
  -d '{"flag": "enable_product_search_v2", "enabled": false}'

# Restart the most severely degraded pods to clear thread-pool backlog
kubectl rollout restart deployment/api-gateway -n production
```

Disabling the flag immediately stopped the unbounded queries. Pod restarts drained the backlog within 4 minutes.

### Permanent Fix

- [x] PR [#412](https://github.com/example/repo/pull/412) — Add `LIMIT 100` and query timeout to `ProductSearchService.search()`  
- [x] PR [#413](https://github.com/example/repo/pull/413) — Add load-test gate to feature-flag promotion workflow  
- [ ] Ticket [OPS-881](https://jira.example.com/OPS-881) — Lower slow-query alert threshold to 500 ms — due 2024-01-22  

---

## 7. Diagrams / Screenshots

### CPU Utilisation During Incident

```
  100% ┤                    ████████████████████
   90% ┤                 ███                    ██
   80% ┤                                          ██
   70% ┤                                            ██
   60% ┤                                              ██
   50% ┤                                               ██
   20% ┤──────────────                                   ████──────
        14:30       14:45       15:00       15:15       15:30
        
   ▲ Feature flag enabled silently at ~02:00 UTC; traffic-driven
     impact only visible at peak load (14:32 UTC).
```

> 📷 **Screenshot placeholder** — attach Grafana CPU graph export:  
> `diagrams/cpu_utilisation_inc001.png`

![CPU utilisation graph](diagrams/cpu_utilisation_inc001.png)

### Request Flow Showing Bottleneck

```
  User Request
       │
       ▼
  [API Gateway]  ──►  [ProductSearchService]
                              │
                              ▼
                        [MySQL DB]
                    (full table scan, no LIMIT)
                    12 M rows × 1,400 RPS
                              │
                        DB conn pool exhausted
                              │
                        Thread pool exhausted
                              │
                         CPU @ 100%
```

> 📷 **Screenshot placeholder** — attach architecture diagram:  
> `diagrams/request_flow_bottleneck.png`

---

## 8. Lessons Learned

### What Went Well

- On-call response was fast (2-minute acknowledge time)  
- The `perf top` + thread-dump approach quickly pinpointed the offending code path  
- Config-service flag toggle allowed mitigation without a code deployment  

### What Went Poorly

- Feature flag was promoted to production without a load-test requirement  
- No query-level timeout meant a single bad query could cascade  
- Slow-query alert threshold was too generous to catch this early  

### Action Items

| Action | Owner | Due Date | Ticket |
|--------|-------|----------|--------|
| Add `LIMIT` and query timeout to `ProductSearchService` | @backend-team | 2024-01-18 | PR #412 |
| Add mandatory load-test gate for feature-flag promotion | @platform-team | 2024-01-22 | OPS-879 |
| Lower slow-query alert threshold to 500 ms | @sre-team | 2024-01-22 | OPS-881 |
| Update DB connection pool to enforce per-query timeout | @dba-team | 2024-01-25 | OPS-882 |
| Add runbook for CPU-spike triage | @sre-team | 2024-01-19 | OPS-883 |

---

## 9. References

- [Runbook — API Gateway CPU Spike](https://wiki.internal/runbooks/api-gateway-cpu)  
- [Grafana Dashboard — Production CPU](https://grafana.internal/d/prod-cpu)  
- [Feature Flag Service Docs](https://wiki.internal/feature-flags)  
- [Incident Slack thread #inc-2024-01-15](https://slack.com/archives/C123/p456)  
