# ADR 0001 — Self-host Langfuse in a dedicated, substrate-portable repo

**Status:** Accepted · **Date:** 2026-12-24 · **Owner:** @KanmegneTabouguie

## Context

Langfuse was consumed as **Langfuse Cloud** (free Hobby: 50k units/mo, 30-day retention,
caps on orgs/projects). shared-infra's ADR 0005 named "self-host Langfuse v3 on the box"
as the **escape hatch** once those limits bite. They now do: the 50k cap, 30-day
retention, data sovereignty, and — the trigger — the **project-automation** limits of the
free tier (programmatic org/project/key creation via the Admin API).

The question wasn't only *whether* to self-host, but *how to package it* so that moving
from the current box to **another box or a Kubernetes cluster** is **configuration, not a
from-scratch rebuild**.

## Decision

**A dedicated repo (`langfuse-selfhost`), not an addition to shared-infra's compose**, with
a strict split between the **application** (travels) and the **substrate** (swapped by
config):

1. **Langfuse-only stateful infra is bundled** (ClickHouse + a dedicated Redis). These are
   Langfuse internals and must travel with the app on every substrate. The dedicated Redis
   is deliberate — v3 drives its own BullMQ queues and must not collide with shared-infra's
   Redis (used by Retrieva).
2. **Shared capabilities are external by default** (Postgres, S3 blob) — pointed by `.env`
   at the box's shared Postgres + Cloudflare R2 (honouring shared-infra's mutualised-
   capabilities model). A one-file **bundled overlay** brings them up locally for a bare host.
3. **All environment-specific config is one SOPS-encrypted `.env`** (same age recipients as
   shared-infra, so the box decrypts at deploy). Switch substrate = edit `.env`.
4. **The edge (ingress/SSO) is the substrate's job**, registered once. The box is wired via
   the house **tenant pattern** (a Traefik file-provider route + a Cloudflare Tunnel ingress
   + an Access app) — the same decoupling `ktayl-iam`/Odoo use. The repo ships the exact
   snippets. A cluster uses the official Helm chart with the same externalised deps.

## Consequences

- **Positive:** removes the 50k cap + 30-day retention + project/automation limits; data
  stays on EU infra we control; box→box move is `.env` + `make up` + edge registration;
  box→cluster is the Helm values (1:1 key mapping), not a rewrite; Langfuse stays fully
  decoupled from shared-infra's lifecycle (independent deploy, just a tenant of its edge).
- **Negative / trade-offs:**
  - **ClickHouse is a new stateful service** we must back up and patch (see `backups.md`).
  - Self-hosting means **we own durability** (PG + ClickHouse + R2 backups + a restore drill).
  - A small amount of config lives in *two* repos (the app here; the edge registration in
    shared-infra) — accepted, and identical to how every other box tenant works.
  - The LiteLLM gateway callback must be **repointed** from `cloud.langfuse.com` to the
    self-hosted host (and ideally to `langfuse-web:3000` on-net for server-to-server traces).

## Alternatives rejected

- **Bake Langfuse into shared-infra's `docker-compose.yml`.** Couples Langfuse's lifecycle
  to shared-infra, bloats an already large compose, and makes a box→cluster move a rewrite.
  The dedicated repo + tenant-at-the-edge pattern is what keeps it portable.
- **Reuse shared-infra's Redis.** v3/BullMQ expects its own Redis (`noeviction`); sharing
  risks queue collisions with Retrieva. Bundling a dedicated Redis is cheap and clean.
- **Langfuse v2 (single container, no ClickHouse).** Lighter, but EOL/deprecated — wrong
  signal for a production showcase.
- **Stay on Cloud.** The status quo the triggers above outgrew.

## References
- shared-infra ADR 0005 (one Langfuse project per product; the self-host escape hatch)
- Official self-host compose: https://github.com/langfuse/langfuse/blob/main/docker-compose.yml
- Helm chart: https://github.com/langfuse/langfuse-k8s
