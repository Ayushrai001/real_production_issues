# Diagrams — INC-004 Service Downtime

Place supporting diagrams and screenshots for incident INC-004 in this folder.

## Suggested Files

| Filename | Description |
|----------|-------------|
| `traffic_impact_inc004.png` | Datadog / Grafana traffic graph showing 100% error rate |
| `cert_rotation_broken_flow.png` | Architecture diagram of the broken cert-manager write flow |
| `openssl_error_output.png` | Terminal screenshot showing SSL handshake failure |
| `kong_error_logs.png` | Kong Gateway logs showing SSL context init failure |

## How to Inspect a Certificate in a Kubernetes Secret

```bash
# Decode and validate TLS cert from a Kubernetes secret
kubectl get secret kong-tls-cert -n production \
  -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -text

# Check cert expiry
kubectl get secret kong-tls-cert -n production \
  -o jsonpath='{.data.tls\.crt}' | base64 -d \
  | openssl x509 -noout -dates

# Test SSL handshake
openssl s_client -connect api.example.com:443 -servername api.example.com
```
