# Diagrams — INC-003 Disk Full

Place supporting diagrams and screenshots for incident INC-003 in this folder.

## Suggested Files

| Filename | Description |
|----------|-------------|
| `disk_utilisation_inc003.png` | Grafana disk utilisation graph showing growth over 3 days |
| `wal_archive_pipeline.png` | Architecture diagram of the WAL archival pipeline |
| `pg_stat_archiver_output.png` | Screenshot of pg_stat_archiver showing failure timestamps |

## Useful Commands for Capturing Diagnostics

```bash
# Disk usage breakdown
df -h /var/lib/postgresql
du -sh /var/lib/postgresql/data/* | sort -rh | head -20

# WAL archiver status
psql -U postgres -c "SELECT * FROM pg_stat_archiver \gx"

# S3 bucket size
aws s3api list-objects --bucket <bucket-name> \
  --query "[sum(Contents[].Size), length(Contents[])]"
```
