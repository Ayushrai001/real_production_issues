# RCA — [INC-004] Service Downtime — API Gateway

> **Incident ID:** INC-004  
> **Date / Time (UTC):** 2024-04-22 11:05  
> **Duration:** 54 minutes  
> **Severity:** P1  
> **Status:** Resolved  
> **Incident Commander:** @platform-lead  
> **Scribe:** @sre-engineer  

---

## 1. Problem Description

**Summary:**  
A misconfigured TLS certificate rotation caused the production API Gateway to reject all inbound HTTPS connections, resulting in a complete service outage affecting 100% of external API traffic for 54 minutes.

**Affected Services:**  
- `api-gateway` (prod) — all HTTPS traffic rejected  
- All downstream microservices indirectly impacted (no requests routed through)  
- Mobile apps and third-party integrations unable to connect  

**Environment:** Production (AWS EKS, us-east-1, Kong API Gateway)  

**Business Impact:**  
- 100% of external API requests failed (approx. 2.4 M requests)  
- All mobile app users received connection errors  
- Third-party webhooks lost (non-retried events estimated at 12,000)  
- SLA breached; customer credits issued  
- Estimated revenue impact: ~$95,000  

---

## 2. Symptoms

- [x] Alert fired: `api-gateway-5xx-rate-critical` at `11:05 UTC` (error rate 100%)
- [x] Alert fired: `ssl-certificate-expiry-imminent` at `11:06 UTC`
- [x] All HTTPS requests returned `SSL_ERROR_RX_RECORD_TOO_LONG` or `ERR_SSL_VERSION_OR_CIPHER_MISMATCH`
- [x] Kong Gateway logs showed: `[error] SSL handshake failed`
- [x] Synthetic monitoring probes failed from all 5 global check locations
- [x] Customer support volume increased 40× within 10 minutes
- [x] Log snippet:
  ```
  2024/04/22 11:05:03 [error] 1234#0: *58291 SSL_do_handshake() failed (SSL: error:14094410:SSL routines:ssl3_read_bytes:sslv3 alert handshake failure) while SSL handshaking
  2024/04/22 11:05:03 [error] 1234#0: *58292 no suitable key found for algorithm "EC"
  2024/04/22 11:05:04 [crit]  1234#0: *58301 SSL_CTX_use_certificate_file("/etc/kong/ssl/tls.crt") failed (SSL: error:0906D06C:PEM routines:PEM_read_bio:no start line)
  ```

---

## 3. Timeline

| Time (UTC) | Event |
|------------|-------|
| 10:58 | Automated cert-manager certificate rotation job runs (scheduled monthly) |
| 10:59 | cert-manager issues new certificate and writes it to Kubernetes secret |
| 11:00 | Kong Gateway config reload triggered via admission webhook |
| 11:02 | Kong begins reloading workers with new TLS config |
| 11:05 | All Kong workers finish reload; new (broken) cert active; 100% SSL errors |
| 11:05 | `api-gateway-5xx-rate-critical` alert fires |
| 11:06 | `ssl-certificate-expiry-imminent` alert fires (spurious — points to old cert) |
| 11:09 | On-call engineer acknowledges; initial assumption is cert expiry |
| 11:17 | Engineer checks cert-manager logs; identifies rotation completed 19 min ago |
| 11:24 | New cert inspected; confirmed corrupted PEM (truncated base64 block) |
| 11:31 | Decision: roll back to previous certificate from Vault backup |
| 11:38 | Previous cert restored to Kubernetes secret |
| 11:40 | Kong config reload triggered manually |
| 11:45 | Kong workers reload with restored cert; SSL handshakes succeed |
| 11:59 | Error rate returns to baseline; incident declared resolved |

---

## 4. Investigation Steps

### Step 1 — Initial Triage

```bash
# Check Kong Gateway error logs
kubectl logs -l app=kong -n production --since=15m | grep -i "ssl\|error\|crit"

# Test SSL handshake directly
openssl s_client -connect api.example.com:443 -servername api.example.com 2>&1 | head -30

# Check certificate expiry
echo | openssl s_client -servername api.example.com \
  -connect api.example.com:443 2>/dev/null \
  | openssl x509 -noout -dates
```

`openssl s_client` output showed the handshake failing immediately with `handshake failure`.  
The certificate dates command returned an error — meaning the server couldn't even serve a cert to inspect.

### Step 2 — Deep Dive

```bash
# Inspect the TLS secret currently loaded in Kubernetes
kubectl get secret kong-tls-cert -n production \
  -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -text

# Output: error: 140DC009:PEM routines:PEM_read_bio:no start line
# → The PEM data in the secret is malformed

# Examine raw base64 content of the secret
kubectl get secret kong-tls-cert -n production \
  -o jsonpath='{.data.tls\.crt}' | wc -c
# Output: 847 characters (a valid 2048-bit RSA cert PEM should be ~1700+ chars)
# → Cert is truncated!

# Check cert-manager logs for the rotation
kubectl logs -l app=cert-manager -n cert-manager --since=1h | grep -i "error\|warn\|renew"
```

cert-manager logs showed:
```
E0422 10:59:12.334 cert-manager/controller "error issuing certificate" err="failed to encode certificate: context deadline exceeded"
W0422 10:59:12.335 cert-manager/controller "retrying after error" attempts=1
I0422 10:59:13.102 cert-manager/controller "successfully issued certificate"
```

The first attempt failed mid-write (context deadline exceeded). The retry succeeded and wrote the secret — but the Kubernetes secret was left in a corrupted state (partial PEM from the failed attempt concatenated with the retry's PEM, causing a malformed file).

### Step 3 — Confirmation

```bash
# Decode and inspect the raw PEM in the secret
kubectl get secret kong-tls-cert -n production \
  -o jsonpath='{.data.tls\.crt}' | base64 -d

# Output shows:
# -----BEGIN CERTIFICATE-----
# MIIDazCCAlOgAwIBAgIUX... (first 847 chars — truncated mid-block)
# -----BEGIN CERTIFICATE-----   ← second PEM block starts without END marker for the first
# MIIDazCCAlOgAwIBAgIUY...
# -----END CERTIFICATE-----
```

The failed first write left a partial certificate PEM in the secret. The subsequent retry appended a complete PEM, but without a proper `-----END CERTIFICATE-----` terminator for the first block, the entire file became invalid. Kong's nginx worker could not parse it, causing all SSL contexts to fail to initialise.

---

## 5. Root Cause

**Root Cause:**  
A cert-manager context timeout during certificate secret write left a partial PEM block in the `kong-tls-cert` Kubernetes secret. The subsequent retry appended a complete certificate without overwriting the corrupted data, producing a malformed PEM file. When Kong reloaded its TLS configuration from this secret, all workers failed to initialise SSL contexts, dropping 100% of HTTPS connections.

**Contributing Factors:**  
1. cert-manager's write retry did not atomically overwrite the secret — it appended to the existing (corrupted) value  
2. No pre-flight validation of the certificate PEM before triggering Kong reload  
3. The Kong reload was triggered automatically via admission webhook without a cert validity gate  
4. Rollback procedure was not documented; 7 minutes were spent determining the recovery path  

---

## 6. Fix Applied

### Immediate Mitigation

```bash
# Retrieve the last known-good cert from Vault
VAULT_TOKEN="$VAULT_PROD_TOKEN"
vault kv get -field=tls.crt secret/prod/kong-tls > /tmp/valid_cert.pem
vault kv get -field=tls.key secret/prod/kong-tls > /tmp/valid_key.pem

# Verify the cert before applying
openssl x509 -in /tmp/valid_cert.pem -noout -text | grep -E "Not After|Subject"

# Replace the corrupted secret
kubectl create secret tls kong-tls-cert \
  --cert=/tmp/valid_cert.pem \
  --key=/tmp/valid_key.pem \
  -n production \
  --dry-run=client -o yaml | kubectl apply -f -

# Force Kong config reload
kubectl rollout restart deployment/kong -n production
```

Kong workers reloaded with the restored certificate, restoring HTTPS connectivity within 5 minutes.

### Permanent Fix

- [x] PR [#714](https://github.com/example/repo/pull/714) — Add cert-manager atomic secret write (use `kubectl replace` not `patch`)  
- [x] PR [#715](https://github.com/example/repo/pull/715) — Add pre-reload PEM validation hook in Kong admission webhook  
- [ ] Ticket [OPS-971](https://jira.example.com/OPS-971) — Add cert rotation smoke test to deployment pipeline — due 2024-04-29  
- [ ] Ticket [OPS-972](https://jira.example.com/OPS-972) — Document cert rollback runbook — due 2024-04-26  

---

## 7. Diagrams / Screenshots

### Traffic Impact During Incident

```
  100% ┤         ████████████████████████████████████
   90% ┤        █                                    █
   80% ┤                                              █
   70% ┤                                               █
   60% ┤                                                █
    0% ┤─────────                                        ████──
  
         11:00    11:05    11:15    11:30    11:45    12:00
                  (cert    (triage)  (rollback  (resolved)
                   goes             decided)
                   live)
         
   Error rate (5xx): 0% → 100% → 0%
```

> 📷 **Screenshot placeholder** — attach Datadog traffic graph:  
> `diagrams/traffic_impact_inc004.png`

![Traffic impact graph](diagrams/traffic_impact_inc004.png)

### Certificate Rotation Flow (Broken State)

```
  cert-manager
       │
       ├─► Attempt 1: write to k8s secret
       │   (context deadline exceeded at 847 chars)
       │   Secret state: [PARTIAL PEM ← truncated]
       │
       └─► Attempt 2: retry write
           (appends to existing secret value — NOT atomic overwrite)
           Secret state: [PARTIAL PEM][COMPLETE PEM ← appended]
                          ^^^^^^^^^^^^^^ malformed — no END marker
                          
  Kong webhook detects secret update
       │
       ▼
  Kong reload with corrupted PEM
       │
       ▼
  nginx SSL context init fails → all workers reject handshakes
       │
       ▼
  100% HTTPS failure
```

> 📷 **Screenshot placeholder** — attach cert rotation architecture diagram:  
> `diagrams/cert_rotation_broken_flow.png`

---

## 8. Lessons Learned

### What Went Well

- Monitoring detected the outage within 5 seconds of it occurring  
- The cert backup in Vault enabled a clean rollback without re-issuing  
- On-call response and escalation were fast  

### What Went Poorly

- cert-manager retry logic was not atomic — a critical gap in the certificate pipeline  
- No PEM validity check before triggering Kong reload  
- Rollback procedure was undocumented; recovery time was extended by 7 minutes searching for backup location  
- The outage was 100% customer-facing; no graceful degradation was possible for TLS failures  

### Action Items

| Action | Owner | Due Date | Ticket |
|--------|-------|----------|--------|
| Fix cert-manager write to use atomic secret replacement | @platform-team | 2024-04-25 | OPS-970 |
| Add PEM validation pre-hook to Kong admission webhook | @platform-team | 2024-04-25 | OPS-971 |
| Document cert rollback runbook in wiki | @sre-team | 2024-04-26 | OPS-972 |
| Add cert rotation smoke test to deployment pipeline | @platform-team | 2024-04-29 | OPS-973 |
| Add alert for cert-manager error events (`kubectl events`) | @sre-team | 2024-04-26 | OPS-974 |

---

## 9. References

- [Runbook — API Gateway TLS Failure](https://wiki.internal/runbooks/api-gateway-tls)  
- [cert-manager Renewal Docs](https://cert-manager.io/docs/usage/certificate/#renewal)  
- [Kong TLS Configuration Docs](https://docs.konghq.com/gateway/latest/reference/configuration/#ssl_cert)  
- [Grafana Dashboard — API Gateway](https://grafana.internal/d/api-gw)  
- [Incident Slack thread #inc-2024-04-22](https://slack.com/archives/C123/p345)  
