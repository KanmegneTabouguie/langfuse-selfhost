# MISSION-001 — Self-host Langfuse in a portable, dedicated repo

**Mode:** Autonome + knowledge transfer. (The on-box *deploy* is Guidé-gated — see §Not executed.)
**Date:** 2026-12-24 · **Owner:** @KanmegneTabouguie

## Objective
Replace Langfuse Cloud (50k-units/mo · 30-day retention · capped projects/automation) with a
self-hosted instance on the Contabo box, packaged so a move to another box or a Kubernetes
cluster is **configuration, not a rebuild**.

## Acceptance criteria
- A dedicated repo whose app definition is substrate-independent.
- Box = external shared Postgres + R2; bare host = one overlay brings PG + MinIO.
- One SOPS `.env` switches substrate; edge registered via the house tenant pattern.
- Both compose variants render; the shared-infra edge change validates.

## Execution log (evidence-labelled)
- `[verified]` Anchored the env contract to Langfuse's official self-host compose (web+worker
  +ClickHouse+Redis+S3+Postgres; registry `docker.langfuse.com`; bundled Redis uses `REDIS_AUTH`).
- `[verified]` `docker compose config` renders the **box** variant → network `shared-infra-net`
  (external), `DATABASE_URL`→`postgres:5432`, S3→R2 with `FORCE_PATH_STYLE=true`.
- `[verified]` `docker compose config` renders the **bundled** variant → network `langfuse-net`
  (local), `DATABASE_URL`→`langfuse-postgres`, S3→`langfuse-minio`; adds postgres+minio services.
- `[verified]` `terraform validate` + `terraform fmt -check` pass on the shared-infra tunnel edit
  (langfuse ingress + DNS + owner-only Access app + AUD output).
- `[verified]` No plaintext secret committed (only `.env.example` + `.sops.yaml` with **public** age keys).
- `[verified]` Repo created + pushed: https://github.com/KanmegneTabouguie/langfuse-selfhost (public).

## Not executed (Guidé-gated — runs ON THE BOX)
- `[untested]` `make up` / `terraform apply` / `restart cloudflared` / Langfuse bootstrap keys /
  repoint shared-infra `LANGFUSE_HOST`. These touch production + create secrets that only exist
  after first boot. Full ordered runbook: `deploy/box/README.md`.

## Deliverables (cross-links)
- Decision record → [`docs/adr/0001-dedicated-portable-repo.md`](../adr/0001-dedicated-portable-repo.md)
- Reproduction tutorial (box) → [`deploy/box/README.md`](../../deploy/box/README.md) · (cluster) → [`deploy/cluster/README.md`](../../deploy/cluster/README.md)
- Troubleshooting → [`docs/troubleshooting.md`](../troubleshooting.md)
- Backups & DR → [`docs/backups.md`](../backups.md)
- Exercises → [`docs/exercises.md`](../exercises.md)

## What to learn from this mission
1. **App vs substrate separation** — why ClickHouse/Redis travel but Postgres/S3 are config.
2. **The tenant-at-the-edge pattern** — app repo owns the app; the host owns ingress/SSO.
3. **S3→R2 specifics** — path-style + public media endpoint vs internal endpoint.
4. **Self-host = you own durability** — PG + ClickHouse + R2 backups + a restore drill.

## Practice next (assessment)
Do **Exercise 3** (injected failure + ClickHouse restore) unaided, days from now, on a throwaway
bundled stack. Owning the skill = passing that, not having read this.
