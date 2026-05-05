# RCA — [INC-XXX] <Short Title>

> **Incident ID:** INC-XXX  
> **Date / Time (UTC):** YYYY-MM-DD HH:MM  
> **Duration:** X hours Y minutes  
> **Severity:** P1 / P2 / P3  
> **Status:** Open / In Progress / Resolved  
> **Incident Commander:** @username  
> **Scribe:** @username  

---

## 1. Problem Description

<!--
Provide a concise, factual description of what happened.
Include the affected service(s), environment (prod/staging), and business impact.
-->

**Summary:**  
_One or two sentences describing the incident._

**Affected Services:**  
- Service A  
- Service B  

**Environment:** Production / Staging / DR  

**Business Impact:**  
_Describe customer-facing impact, error rates, revenue loss, SLA breach, etc._

---

## 2. Symptoms

<!--
List every observable indicator that was reported or detected.
Include metrics, logs, alerts, and user reports.
-->

- [ ] Alert fired: `<alert name>` at `HH:MM UTC`
- [ ] Error rate increased to `X%` on endpoint `/api/...`
- [ ] Latency P99 exceeded `X ms`
- [ ] Customer support tickets: X tickets opened
- [ ] Log snippet:
  ```
  [YYYY-MM-DD HH:MM:SS] ERROR <message>
  ```

---

## 3. Timeline

<!--
Chronicle every key event in chronological order.
Be precise with timestamps (UTC).
-->

| Time (UTC) | Event |
|------------|-------|
| HH:MM | Alert triggered / Issue first observed |
| HH:MM | On-call engineer paged |
| HH:MM | Investigation started |
| HH:MM | Hypothesis A tested |
| HH:MM | Root cause identified |
| HH:MM | Fix deployed |
| HH:MM | Service restored |
| HH:MM | Incident closed |

---

## 4. Investigation Steps

<!--
Walk through the debugging process step by step.
Include commands run, dashboards checked, and conclusions drawn.
-->

### Step 1 — Initial Triage

```bash
# Example commands used during investigation
top -b -n 1
journalctl -u <service> --since "10 minutes ago"
```

_What was observed and what was ruled out._

### Step 2 — Deep Dive

```bash
# Further investigation commands
```

_Findings and next hypothesis._

### Step 3 — Confirmation

_How the root cause was confirmed._

---

## 5. Root Cause

<!--
State the single confirmed root cause.
Avoid listing multiple causes — if there are multiple contributing factors,
list them as "contributing factors" below.
-->

**Root Cause:**  
_A single, precise statement of the underlying cause._

**Contributing Factors:**  
1. _Factor 1_  
2. _Factor 2_  

---

## 6. Fix Applied

### Immediate Mitigation

<!--
Describe the short-term fix that restored service.
-->

```bash
# Commands / config changes applied
```

_Explanation of why this worked._

### Permanent Fix

<!--
Describe the long-term fix to prevent recurrence.
Link to the PR / ticket tracking the permanent fix.
-->

- [ ] PR / Ticket: [TICKET-XXX](https://link)  
- [ ] Target completion date: YYYY-MM-DD  

---

## 7. Diagrams / Screenshots

<!--
Insert architecture diagrams, metric graphs, or log screenshots here.
Store image files in the diagrams/ sub-folder of this incident directory.
-->

### Architecture / Impact Diagram

```
[ Placeholder — add diagram or screenshot here ]
```

![Incident diagram](diagrams/architecture.png)

### Metrics During Incident

![CPU / Memory graph](diagrams/metrics_during_incident.png)

---

## 8. Lessons Learned

<!--
What went well? What went poorly? What should change?
Be honest and blameless — focus on systems and processes, not individuals.
-->

### What Went Well

- _Item 1_
- _Item 2_

### What Went Poorly

- _Item 1_
- _Item 2_

### Action Items

| Action | Owner | Due Date | Ticket |
|--------|-------|----------|--------|
| Add alert for X | @engineer | YYYY-MM-DD | TICKET-XXX |
| Increase timeout for Y | @engineer | YYYY-MM-DD | TICKET-XXX |
| Update runbook for Z | @engineer | YYYY-MM-DD | TICKET-XXX |

---

## 9. References

- [Runbook — Service Name](https://link)
- [Dashboard — Grafana](https://link)
- [Postmortem Policy](https://link)
- [Incident Slack thread](https://link)
