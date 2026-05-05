# Diagrams — INC-002 Memory Leak

Place supporting diagrams and screenshots for incident INC-002 in this folder.

## Suggested Files

| Filename | Description |
|----------|-------------|
| `heap_memory_growth_inc002.png` | Grafana heap memory growth graph |
| `heap_snapshot_analysis.png` | Chrome DevTools heap snapshot showing EventEmitter retention |
| `pod_oom_events.png` | Kubernetes events view showing OOMKill events |

## How to Capture a Node.js Heap Snapshot

```bash
# On a running pod (staging)
kubectl exec -it <pod-name> -n staging -- \
  node --inspect -e "
    const v8 = require('v8');
    v8.writeHeapSnapshot('/tmp/heap.heapsnapshot');
  "
kubectl cp staging/<pod-name>:/tmp/heap.heapsnapshot ./heap.heapsnapshot
```

Open `heap.heapsnapshot` in Chrome DevTools (DevTools → Memory → Load) and screenshot the retained-size view.
