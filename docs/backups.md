# Backups & restore

Self-hosting removes Cloud's managed durability — so Langfuse's state is now **yours to
back up**. Three stores hold data; back up all three.

| Store | What it holds | Where it lives | Backup method |
|---|---|---|---|
| **Postgres** (`langfuse` DB) | orgs, projects, users, API keys, prompts, dashboards, config | shared-infra Postgres | folds into shared-infra's existing PG dump → R2 |
| **ClickHouse** | traces, observations, scores (the bulk, high-volume) | bundled container volume | `clickhouse-backup` or `BACKUP ... TO Disk('r2')` → R2 |
| **S3 / R2** | raw event blobs + media attachments | Cloudflare R2 | already durable (R2); enable versioning |

## Postgres — reuse the box's existing job
The box already backs the shared Postgres to R2 (`shared-infra/deploy/backup-to-r2.sh`).
Because the `langfuse` DB lives on that same Postgres, a cluster-wide `pg_dumpall`
already captures it. If the script dumps per-DB, add `langfuse` to its list.

Restore: `psql -U postgres -d langfuse < langfuse.sql` (DB created by
`new-project-db.sh langfuse` first).

## ClickHouse — the one genuinely new backup
ClickHouse is the stateful service self-hosting adds. Simplest path — the built-in
`BACKUP` to an S3/R2 disk, on a cron:

```bash
# one-off (adjust creds/endpoint; run inside the clickhouse container or via clickhouse-client)
docker exec langfuse-clickhouse clickhouse-client --user "$CLICKHOUSE_USER" \
  --password "$CLICKHOUSE_PASSWORD" --query \
  "BACKUP DATABASE default TO S3('https://<acct>.r2.cloudflarestorage.com/langfuse-ch-backups/$(date +%F)', '<key>', '<secret>')"
```

Restore: `RESTORE DATABASE default FROM S3(...)` on a fresh ClickHouse before first web
start (or stop web/worker, restore, start). Langfuse re-runs ClickHouse migrations on
boot, so match the backup's schema version to the image tag you restore under.

> Alternative: the `altinity/clickhouse-backup` sidecar gives incremental + retention.
> Add it as a profile here if trace volume grows. At current volume the periodic `BACKUP
> TO S3` is proportionate (need-first).

## Disaster-recovery drill
At least once, prove a restore end to end on a throwaway target: restore PG + ClickHouse
from the latest R2 artifacts into a fresh `up-bundled` stack and confirm traces render.
Mirror shared-infra's `restore-drill.sh` discipline.
