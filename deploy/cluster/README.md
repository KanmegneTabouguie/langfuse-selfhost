# Deploy on a Kubernetes cluster

The move from the box to a cluster is **configuration, not a rewrite** — Langfuse's
official Helm chart deploys the exact same component set (web + worker + ClickHouse +
Redis), and the same two externalised dependencies (Postgres, S3) are pointed at via
values.

```bash
helm repo add langfuse https://langfuse.github.io/langfuse-k8s
helm repo update
kubectl create namespace langfuse
# create the secrets your values reference (NEXTAUTH_SECRET, SALT, ENCRYPTION_KEY,
# CLICKHOUSE/REDIS auth, DB password, S3 keys) — or wire External Secrets Operator.
helm upgrade --install langfuse langfuse/langfuse -n langfuse \
  -f ../cluster/values.yaml
```

## What carries over unchanged from the box
| Concern | Box (compose) | Cluster (Helm) |
|---|---|---|
| web + worker | `langfuse/langfuse(-worker)` images | same images, chart-managed |
| ClickHouse | bundled container | `clickhouse.deploy: true` |
| Redis (dedicated) | bundled container | `redis.deploy: true` |
| Postgres | external → `postgres:5432` | `postgresql.deploy: false` → shared svc |
| S3 blob | external → R2 | `s3.deploy: false` → R2 |
| ingress/SSO | Traefik + Cloudflare Access | Ingress + forward-auth/Access |
| secrets | SOPS `.env.prod` | k8s Secret / External Secrets |

Only the **edge** and **secret delivery** are substrate-specific — the app contract is
identical. The `.env.prod` values map 1:1 onto the chart's keys (see `values.yaml`).

> If this platform's gitops repo adopts Langfuse, wrap this chart as an ArgoCD
> Application (app-of-apps) with these values + an ESO `ExternalSecret`, following the
> house Helm golden-path conventions.
