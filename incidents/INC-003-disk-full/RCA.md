# RCA — [INC-003] Disk Full — Database Host

> **Incident ID:** INC-003  
> **Date / Time (UTC):** 2024-03-10 09:47  
> **Duration:** 3 hours 12 minutes  
> **Severity:** P2  
> **Status:** Resolved  
> **Incident Commander:** @dba-lead  
> **Scribe:** @sre-engineer  

---

## 1. Problem Description

**Summary:**  
The primary PostgreSQL database host (`db-prod-01`) ran out of disk space on the `/var/lib/postgresql` volume, causing all write operations to fail. Read operations continued but the service degraded significantly as connection queues filled.

**Affected Services:**  
- `orders-service` (prod) — writes failing; all order creation blocked  
- `inventory-service` (prod) — stock updates failing  
- `user-service` (prod) — profile update writes failing  
- Read-only operations on all services continued with degraded latency  

**Environment:** Production (bare-metal, `/var/lib/postgresql` on a 500 GB SSD)  

**Business Impact:**  
- Order creation completely blocked for 3 h 12 min  
- Estimated ~4,200 failed order attempts  
- Inventory counts drifted; required 45-minute reconciliation post-incident  
- No data loss (write-ahead log preserved)  

---

## 2. Symptoms

- [x] Alert fired: `db-prod-01-disk-critical` at `09:47 UTC` (disk at 98%)
- [x] PostgreSQL error: `ERROR: could not extend file "base/16384/pg_wal": No space left on device`
- [x] Application logs showed: `ERROR: db write failed: SQLSTATE 53100 (disk_full)`
- [x] `orders-service` error rate spiked to 100% on POST `/api/orders`
- [x] PgBouncer connection pool saturated at max connections (500)
- [x] Log snippet:
  ```
  [2024-03-10 09:47:03] ERROR  could not extend file "base/16384/orders_tbl": No space left on device
  [2024-03-10 09:47:03] ERROR  ERROR:  53100: could not write to file "pg_wal/000000010000001C00000041"
  [2024-03-10 09:47:08] FATAL  pre-existing shared memory block is still in use
  ```

---

## 3. Timeline

| Time (UTC) | Event |
|------------|-------|
| 09:10 | Disk utilisation crosses 90% — low-severity alert fires (acknowledged, not acted on) |
| 09:47 | Disk reaches 98%; critical alert fires; PostgreSQL write errors begin |
| 09:51 | On-call DBA acknowledges; identifies disk-full condition |
| 09:58 | `pg_wal` directory identified as primary consumer (187 GB of 500 GB) |
| 10:05 | Stale WAL segments confirmed; archived segments not being purged |
| 10:18 | WAL archiver S3 destination identified as full — archival silently failing |
| 10:30 | S3 lifecycle policy corrected; archiver backlog begins clearing |
| 10:45 | Manual deletion of oldest already-archived WAL segments begins |
| 11:22 | Disk drops to 72%; PostgreSQL resumes accepting writes |
| 12:59 | Incident resolved; inventory reconciliation complete |

---

## 4. Investigation Steps

### Step 1 — Initial Triage

```bash
# Check disk usage breakdown
df -h /var/lib/postgresql
du -sh /var/lib/postgresql/data/* | sort -rh | head -20

# Confirm PostgreSQL is rejecting writes
psql -U postgres -c "SELECT pg_is_in_recovery();"
tail -n 50 /var/log/postgresql/postgresql-16-main.log | grep -i "error\|fatal"
```

Output showed `/var/lib/postgresql` at 99.2% (496 GB / 500 GB).  
`du` revealed `pg_wal/` was 187 GB — abnormally large (normal is ~4 GB).

### Step 2 — Deep Dive

```bash
# Count WAL segments
ls /var/lib/postgresql/data/pg_wal/ | wc -l
# Output: 11,924 segments (normal: ~200)

# Check WAL archiver status
psql -U postgres -c "SELECT * FROM pg_stat_archiver;"
# last_archived_wal: 000000010000001900000012 (3 days ago!)
# last_failed_wal:   000000010000001900000013
# last_failed_time:  2024-03-07 02:14:39

# Check archive_command output
grep "archive_command" /var/lib/postgresql/data/postgresql.conf
# archive_command = 'aws s3 cp %p s3://db-wal-archive-prod/%f'

# Test S3 access manually
aws s3 ls s3://db-wal-archive-prod/ 2>&1
# An error occurred (StorageCapacityExceeded): The S3 bucket has exceeded its capacity
```

The WAL archiver had been silently failing for 3 days because the S3 destination bucket hit its 5 TB storage quota.  
With archival failing, PostgreSQL could not remove WAL segments (PostgreSQL only removes WAL once successfully archived), causing pg_wal to grow unchecked.

### Step 3 — Confirmation

```bash
# Verify S3 bucket size
aws s3api list-objects --bucket db-wal-archive-prod \
  --query "[sum(Contents[].Size), length(Contents[])]"
# [5368709120000, 284917]  → exactly 5 TB (quota hit)

# Confirm no lifecycle policy existed
aws s3api get-bucket-lifecycle-configuration --bucket db-wal-archive-prod
# NoSuchLifecycleConfiguration
```

The S3 bucket had no lifecycle policy to expire old WAL archives. Over time, the bucket filled to its 5 TB quota. The WAL archiver failed silently — PostgreSQL logs reported failures but no alert existed for `pg_stat_archiver.last_failed_time`.

---

## 5. Root Cause

**Root Cause:**  
The S3 WAL archive bucket (`db-wal-archive-prod`) had no lifecycle policy. Over several months, it filled to its 5 TB quota. The WAL archiver began silently failing on 2024-03-07, causing PostgreSQL to retain all WAL segments locally. After 3 days of accumulation, the 500 GB database disk was exhausted.

**Contributing Factors:**  
1. No lifecycle/expiry policy on the S3 WAL archive bucket  
2. No alert on `pg_stat_archiver.last_failed_time` or archiver failure count  
3. The 90% disk alert was acknowledged but not investigated 37 minutes before the outage  
4. S3 bucket quota never reviewed after initial provisioning 14 months prior  

---

## 6. Fix Applied

### Immediate Mitigation

```bash
# Step 1: Add S3 lifecycle policy to expire segments older than 30 days
aws s3api put-bucket-lifecycle-configuration \
  --bucket db-wal-archive-prod \
  --lifecycle-configuration file:///tmp/lifecycle.json
# lifecycle.json: expire objects older than 30 days

# Step 2: Delete oldest archived WAL segments to free S3 space
aws s3 rm s3://db-wal-archive-prod/ \
  --recursive \
  --exclude "*" \
  --include "0000000100000019*" \
  --include "000000010000001A*"

# Step 3: Once S3 archiver resumes, remove already-archived local WAL segments
# (ONLY segments confirmed archived — verified via pg_stat_archiver)
pg_archivecleanup /var/lib/postgresql/data/pg_wal \
  "$(psql -U postgres -t -c "SELECT last_archived_wal FROM pg_stat_archiver;")"
```

After S3 capacity freed up and the archiver resumed, local WAL segments were safely removed, dropping disk usage to 72%.

### Permanent Fix

- [x] PR [#618](https://github.com/example/repo/pull/618) — Add S3 lifecycle policy (30-day expiry) via Terraform  
- [x] PR [#619](https://github.com/example/repo/pull/619) — Add `pg_stat_archiver` monitoring alert  
- [ ] Ticket [OPS-940](https://jira.example.com/OPS-940) — Add disk-growth rate alert (not just threshold) — due 2024-03-17  
- [ ] Ticket [OPS-941](https://jira.example.com/OPS-941) — Quarterly review of S3 bucket quotas — due 2024-03-31  

---

## 7. Diagrams / Screenshots

### Disk Utilisation During Incident

```
 500 GB ┤                              ████ (disk full, writes fail)
 480 GB ┤                         █████
 450 GB ┤                    ██████
 400 GB ┤               ██████
 350 GB ┤          ██████
 300 GB ┤─────█████
 
         Mar 7   Mar 8   Mar 9   Mar 10   Mar 10   Mar 10
         02:14   (arch   (arch   09:00    09:47    11:22
         (arch   fails)  fails)           (alert)  (fix)
         fails)
         
   WAL accumulation rate: ~62 GB/day after archiver failure
```

> 📷 **Screenshot placeholder** — attach Grafana disk utilisation graph:  
> `diagrams/disk_utilisation_inc003.png`

![Disk utilisation graph](diagrams/disk_utilisation_inc003.png)

### WAL Archive Pipeline

```
  PostgreSQL
     │  writes WAL segments
     │  to pg_wal/
     ▼
  archive_command
  (aws s3 cp %p s3://...)
     │
     ▼                       ┌─────────────────────────┐
  S3 Bucket ────────────────►│ 5 TB quota EXCEEDED     │
  db-wal-archive-prod        │ StorageCapacityExceeded  │
  (no lifecycle policy)      │ archiver fails silently  │
                             └─────────────────────────┘
     │
     │ archiver fails → PostgreSQL
     │ cannot remove local WAL
     │ segments → pg_wal/ grows
     ▼
  pg_wal/ = 187 GB → disk full
```

> 📷 **Screenshot placeholder** — attach architecture diagram:  
> `diagrams/wal_archive_pipeline.png`

---

## 8. Lessons Learned

### What Went Well

- On-call DBA quickly identified the `pg_stat_archiver` failure  
- `pg_archivecleanup` allowed safe removal of local WAL without data risk  
- Incident was resolved without data loss  

### What Went Poorly

- The 90% disk alert was not acted on 37 minutes before the critical alert  
- There was no alert for WAL archiver failure — a critical gap  
- The S3 bucket had been provisioned 14 months prior with no ongoing capacity review  
- WAL accumulation rate of 62 GB/day gave only a 3-day window between archiver failure and disk full  

### Action Items

| Action | Owner | Due Date | Ticket |
|--------|-------|----------|--------|
| Add S3 lifecycle policy (30-day expiry) for WAL archive bucket | @dba-team | 2024-03-13 | OPS-939 |
| Add alert: `pg_stat_archiver.last_failed_time` not null for > 5 min | @sre-team | 2024-03-13 | OPS-940 |
| Add disk-growth rate alert (e.g., >10 GB/hour) | @sre-team | 2024-03-17 | OPS-941 |
| Escalation policy: 90% disk alert must be acknowledged AND investigated within 15 min | @sre-lead | 2024-03-17 | OPS-942 |
| Quarterly audit of S3 bucket quotas | @dba-team | 2024-03-31 | OPS-943 |

---

## 9. References

- [PostgreSQL WAL Archiving Docs](https://www.postgresql.org/docs/current/continuous-archiving.html)  
- [Runbook — Database Disk Full](https://wiki.internal/runbooks/db-disk-full)  
- [Grafana Dashboard — db-prod-01 storage](https://grafana.internal/d/db-storage)  
- [Incident Slack thread #inc-2024-03-10](https://slack.com/archives/C123/p012)  
