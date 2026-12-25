# langfuse-selfhost

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

> Portable, config-driven self-host of **Langfuse** (LLM observability) for the
> ktayl / shared-infra platform. Runs today on the Contabo box as a decoupled **tenant**
> of shared-infra's edge; moving to another box — or a Kubernetes cluster — is a matter of
> **configuration**, not a rebuild.

Replaces **Langfuse Cloud** (free Hobby: 50k units/mo · 30-day retention · capped
orgs/projects/automation) with a self-hosted instance that removes those limits and keeps
LLM traces on infrastructure we control. See [ADR 0001](docs/adr/0001-dedicated-portable-repo.md).

---

## The portability model (why this repo exists)

| Layer | Treatment | Travels how |
|---|---|---|
| **Langfuse-only infra** — ClickHouse, a dedicated Redis | **bundled** in `docker-compose.yml` | always with the app |
| **Shared capabilities** — Postgres, S3 blob | **external** by default (shared-infra PG + R2); **bundled** via `docker-compose.bundled.yml` on a bare host | one toggle |
| **Environment config** — hostnames, secrets, DB/S3 URLs, image pins | one **SOPS-encrypted `.env`** | edit `.env` → `make up` |
| **Edge** — public ingress + SSO | the **substrate's** job | box: Traefik + Cloudflare Access snippets (`deploy/box/`) · cluster: Helm values (`deploy/cluster/`) |

**Switch substrate:**
- **Another box** (reusing its shared PG + an S3 bucket) → change the DB/S3 block in `.env`, `make up`, register the edge.
- **A bare box** (nothing provided) → `make up-bundled` (brings its own Postgres + MinIO + network).
- **A Kubernetes cluster** → `deploy/cluster/values.yaml` with the official Helm chart (same values, 1:1).

## Components (Langfuse v3/v4 architecture)

```
          ┌─────────────┐   ┌──────────────┐
  browser │ langfuse-web │   │ langfuse-    │  async ingest / jobs
  + SDKs →│  UI + API    │   │   worker     │
          └──────┬──────┘   └──────┬───────┘
      ┌──────────┼──────────┬──────┴───────┐
      ▼          ▼          ▼              ▼
  ClickHouse   Redis     Postgres       S3 / R2
  (bundled)  (bundled)  (external)     (external)
   traces     queues    metadata       blobs+media
```

## Quick start (current box)

```bash
# on the box — shared-infra prod must be up (provides shared-infra-net, postgres, litellm, traefik)
./  # see deploy/box/README.md for the full, ordered runbook:
#   1. shared-infra/scripts/new-project-db.sh langfuse "<pw>"      # DB on shared PG
#   2. make prod-secrets-edit  &&  make prod-secrets-decrypt       # fill + decrypt .env
#   3. make up                                                     # start the stack
#   4. register the edge (Traefik route + CF tunnel/Access) — deploy/box/
#   5. repoint shared-infra LANGFUSE_HOST → https://langfuse.kanmegne.com, restart LiteLLM
```

Local/dev or bare host:
```bash
cp .env.example .env    # fill secrets (openssl rand ... — see the file)
make up-bundled         # fully self-contained: + Postgres + MinIO + local network
open http://localhost:3000
```

## Make targets
| Target | Does |
|---|---|
| `make up` | start on the box (external shared PG + R2, joins `shared-infra-net`) |
| `make up-bundled` | start self-contained (bundled PG + MinIO, local net) |
| `make config` | render + validate the merged compose |
| `make down` / `logs` / `ps` / `pull` | lifecycle |
| `make secrets-edit` / `prod-secrets-edit` | edit the SOPS `.env(.prod).sops` in place |

## Secrets
SOPS + age, same recipients as shared-infra (Mac + box keys) so the box decrypts at
deploy. Only `*.sops` files are committed; the decrypted `.env` is gitignored. Generate:
`NEXTAUTH_SECRET`/`LANGFUSE_SALT` = `openssl rand -base64 32`; `LANGFUSE_ENCRYPTION_KEY` =
`openssl rand -hex 32` (exactly 64 hex chars).

## Image pinning
`LANGFUSE_IMAGE_TAG` defaults to the floating `3`; **pin an exact patch in `.env.prod`**
(find the latest at https://github.com/langfuse/langfuse/releases, e.g. `3.118.0`).
ClickHouse is pinned via `CLICKHOUSE_IMAGE_TAG`.

## Backups
ClickHouse + the `langfuse` Postgres DB + R2 — see [docs/backups.md](docs/backups.md).
Self-hosting means durability is yours; run the restore drill at least once.

## Docs
- [docs/box-deployment.md](docs/box-deployment.md) — **as-built reference for the live box instance** (architecture, edge, secrets, orgs/projects, automation API tiers, ops)
- [ADR 0001 — dedicated, portable repo](docs/adr/0001-dedicated-portable-repo.md)
- [deploy/box/](deploy/box/README.md) — the box runbook + edge snippets
- [deploy/cluster/](deploy/cluster/README.md) — Kubernetes (Helm) path
- [docs/backups.md](docs/backups.md) — backup & restore
- [docs/troubleshooting.md](docs/troubleshooting.md) — failure modes of this stack
- [docs/exercises.md](docs/exercises.md) — hands-on exercises (own it without the agent)
- [docs/learning/](docs/learning/index.md) — execution-as-teaching mission record
