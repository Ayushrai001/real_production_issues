# RCA — [INC-002] Memory Leak — Node.js Service

> **Incident ID:** INC-002  
> **Date / Time (UTC):** 2024-02-03 03:18  
> **Duration:** 2 hours 34 minutes  
> **Severity:** P1  
> **Status:** Resolved  
> **Incident Commander:** @sre-lead  
> **Scribe:** @backend-engineer  

---

## 1. Problem Description

**Summary:**  
The production `notification-service` (Node.js) experienced a gradual memory leak that caused all 6 pod replicas to be OOM-killed by Kubernetes over a 2-hour window, resulting in a complete loss of push-notification delivery.

**Affected Services:**  
- `notification-service` (prod, all 6 replicas)  
- Downstream: `user-engagement-pipeline` (delayed event processing)  

**Environment:** Production (GKE us-central1)  

**Business Impact:**  
- Zero push notifications delivered for 2 h 34 min (~840,000 notifications queued)  
- User re-engagement campaign impacted; marketing SLA missed  
- Backlog took an additional 1 h 10 min to drain after recovery  

---

## 2. Symptoms

- [x] Alert fired: `notification-service-oom-kill` at `03:18 UTC`
- [x] Kubernetes event: `OOMKilled` on all 6 pods within 22 minutes of each other
- [x] Heap memory grew from ~280 MB to 512 MB (container limit) over ~90 minutes per pod
- [x] Notification delivery rate dropped from 12,000/min to 0
- [x] RabbitMQ queue depth for `push-notifications` climbed to 840,000 messages
- [x] Log snippet:
  ```
  [2024-02-03 03:17:44] WARN  Heap used: 498 MB / 512 MB (97%)
  [2024-02-03 03:17:59] FATAL ENOMEM: not enough memory
  [2024-02-03 03:18:01] Kubernetes terminated container (OOMKilled)
  ```

---

## 3. Timeline

| Time (UTC) | Event |
|------------|-------|
| 01:30 | Heap memory begins climbing above normal baseline (~280 MB) |
| 03:05 | First pod OOMKilled; Kubernetes restarts it |
| 03:12 | Second and third pods OOMKilled within 7 minutes |
| 03:18 | PagerDuty `notification-service-oom-kill` pages on-call |
| 03:22 | On-call engineer acknowledges; checks Kubernetes events |
| 03:30 | All 6 pods have been OOMKilled at least once; service fully down |
| 03:45 | Heap profiling snapshot captured from staging replica |
| 04:10 | Root cause identified: event listener leak in Redis pub/sub handler |
| 04:15 | Hotfix deployed — listener cleanup added |
| 04:22 | Pods stabilise; heap growth stops |
| 05:52 | Notification backlog fully drained; incident closed |

---

## 4. Investigation Steps

### Step 1 — Initial Triage

```bash
# Check pod status and recent events
kubectl get pods -n production -l app=notification-service
kubectl describe pod notification-service-xxx -n production | grep -A 5 "OOMKilled"

# Check memory metrics over the past 3 hours
kubectl top pods -n production -l app=notification-service

# Review recent deployments
kubectl rollout history deployment/notification-service -n production
```

All pods showed `OOMKilled` in `Last State`. Memory had been growing linearly — not a sudden spike — indicating a leak rather than a traffic burst.  
Last deployment was 14 hours prior; the leak pattern aligned with that deploy.

### Step 2 — Deep Dive

```bash
# Generate V8 heap snapshot on a staging replica
kubectl exec -it notification-service-staging-xxx -n staging -- \
  node -e "
    const v8 = require('v8');
    const fs = require('fs');
    const snap = v8.writeHeapSnapshot('/tmp/heap.heapsnapshot');
    console.log('Snapshot written to', snap);
  "

# Copy snapshot for local analysis
kubectl cp staging/notification-service-staging-xxx:/tmp/heap.heapsnapshot ./heap.heapsnapshot
```

Opened `heap.heapsnapshot` in Chrome DevTools → Memory tab:

- **Retained size** of `EventEmitter` objects: 187 MB (67% of heap)  
- Each `EventEmitter` held a reference chain back to an un-removed Redis subscription callback  
- Pattern repeated for every message processed since the last restart  

### Step 3 — Confirmation

Reviewed the diff introduced in the previous deployment (commit `a3f9c12`):

```javascript
// BEFORE (correct)
async function handleMessage(channel, message) {
  const handler = (ch, msg) => processNotification(ch, msg);
  redisSubscriber.on('message', handler);
  await processNotification(channel, message);
  redisSubscriber.removeListener('message', handler);  // ← THIS LINE WAS REMOVED
}

// AFTER (buggy — introduced in commit a3f9c12)
async function handleMessage(channel, message) {
  const handler = (ch, msg) => processNotification(ch, msg);
  redisSubscriber.on('message', handler);
  await processNotification(channel, message);
  // removeListener call accidentally deleted during refactor
}
```

Each call to `handleMessage()` registered a new listener and never removed it, causing the EventEmitter to accumulate closures indefinitely.

---

## 5. Root Cause

**Root Cause:**  
A `removeListener()` call was accidentally removed during a refactor in commit `a3f9c12`, causing the Redis pub/sub handler to register a new EventEmitter listener on every processed message without ever cleaning it up. Over time, the unbounded accumulation of listener closures exhausted the container's 512 MB heap limit.

**Contributing Factors:**  
1. No memory leak detection in the CI pipeline or staging environment  
2. Container memory limit was set at 512 MB with no headroom for growth  
3. Node.js `--max-old-space-size` not explicitly configured, allowing silent heap growth until OOM  
4. No heap-growth alert existed; the only alert was the Kubernetes OOMKill event  

---

## 6. Fix Applied

### Immediate Mitigation

```bash
# Immediately restart all pods to clear accumulated listeners and restore service
kubectl rollout restart deployment/notification-service -n production

# Temporarily increase memory limit to 768 MB to buy time for the fix
kubectl set resources deployment/notification-service \
  -c notification-service \
  --limits memory=768Mi -n production
```

Restarting the pods cleared the heap and restored notification delivery within 3 minutes.

### Permanent Fix

```javascript
// Fixed handleMessage — always clean up listeners
async function handleMessage(channel, message) {
  const handler = (ch, msg) => processNotification(ch, msg);
  redisSubscriber.on('message', handler);
  try {
    await processNotification(channel, message);
  } finally {
    redisSubscriber.removeListener('message', handler);  // restored in hotfix
  }
}
```

- [x] PR [#537](https://github.com/example/repo/pull/537) — Restore `removeListener` call (hotfix, deployed)  
- [x] PR [#541](https://github.com/example/repo/pull/541) — Add heap-growth alerting (Prometheus `process_heap_bytes`)  
- [ ] Ticket [OPS-902](https://jira.example.com/OPS-902) — Add memory leak detection to CI (`--expose-gc` + heapdump assertions) — due 2024-02-10  

---

## 7. Diagrams / Screenshots

### Heap Memory Growth Pattern

```
 512 MB ┤                                     ████  (OOMKill)
 480 MB ┤                                 ████
 400 MB ┤                         ████████
 320 MB ┤                 ████████
 280 MB ┤─────────────────
  
         01:30    02:00    02:30    03:00    03:18
         Deploy                            OOMKill
         
   Linear growth ≈ 1.5 MB/min → confirms listener accumulation
   (not a traffic spike)
```

> 📷 **Screenshot placeholder** — attach Grafana heap graph:  
> `diagrams/heap_memory_growth_inc002.png`

![Heap memory growth](diagrams/heap_memory_growth_inc002.png)

### Listener Accumulation (Chrome DevTools Heap Snapshot)

```
  Retained objects (EventEmitter closures):
  ┌──────────────────────────────────────────────┐
  │ EventEmitter × 184,320 instances             │
  │   → each holds 1 Redis message handler       │
  │   → each handler closes over processNotif()  │
  │   Total retained: 187 MB                     │
  └──────────────────────────────────────────────┘
```

> 📷 **Screenshot placeholder** — attach heap snapshot analysis:  
> `diagrams/heap_snapshot_analysis.png`

---

## 8. Lessons Learned

### What Went Well

- Kubernetes OOMKill alerting triggered quickly  
- Heap snapshot tooling was already available in the staging environment  
- The fix was small and could be deployed as a hotfix within minutes of confirmation  

### What Went Poorly

- Code review missed the deleted `removeListener` call  
- No automated memory leak tests in CI  
- Staging load was too low to surface the leak before production  
- No heap-growth alert existed — only the terminal OOMKill alert  

### Action Items

| Action | Owner | Due Date | Ticket |
|--------|-------|----------|--------|
| Add heap-growth Prometheus alert (threshold: +10 MB/min for 5 min) | @sre-team | 2024-02-08 | OPS-901 |
| Add memory leak detection step to CI pipeline | @platform-team | 2024-02-10 | OPS-902 |
| Add `EventEmitter` listener count to application metrics | @backend-team | 2024-02-10 | OPS-903 |
| Increase container memory limit to 768 MB (permanent) | @devops-team | 2024-02-07 | OPS-904 |
| Add PR checklist item: review EventEmitter/listener lifecycle | @engineering-mgr | 2024-02-09 | OPS-905 |

---

## 9. References

- [Node.js EventEmitter Memory Leak Docs](https://nodejs.org/api/events.html#events_emitter_setmaxlisteners_n)  
- [Runbook — notification-service OOM](https://wiki.internal/runbooks/notification-service-oom)  
- [Grafana Dashboard — notification-service memory](https://grafana.internal/d/notif-memory)  
- [Incident Slack thread #inc-2024-02-03](https://slack.com/archives/C123/p789)  
