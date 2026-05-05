# Diagrams — INC-001 CPU Spike

Place supporting diagrams and screenshots for incident INC-001 in this folder.

## Suggested Files

| Filename | Description |
|----------|-------------|
| `cpu_utilisation_inc001.png` | Grafana CPU utilisation graph showing the spike |
| `request_flow_bottleneck.png` | Architecture diagram highlighting the DB query bottleneck |
| `thread_dump_snippet.png` | Screenshot of thread dump showing blocked threads |

## How to Export from Grafana

1. Open the relevant Grafana dashboard panel.
2. Click the panel title → **Inspect** → **Data** or use **Share** → **Direct link rendered image**.
3. Save the exported PNG to this directory using the filenames listed above.
4. Update the `![alt](diagrams/filename.png)` references in `../RCA.md`.
