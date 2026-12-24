# Troubleshooting — langfuse-selfhost

Failure modes tied to **this** stack's real config. Each entry: symptom → likely cause →
fix. The web container's health is `GET /api/public/health`; the worker's is
`/api/health` — start there.

## Startup / boot

### `langfuse-web` crashloops with an encryption-key error
**Symptom:** web exits immediately; logs mention `ENCRYPTION_KEY` / invalid key length.
**Cause:** `LANGFUSE_ENCRYPTION_KEY` must be **exactly 64 hex chars** (32 bytes).
**Fix:** `openssl rand -hex 32`, set it in `.env`, recreate: `make down && make up`.
Changing this key later makes existing encrypted secrets (e.g. stored LLM keys)
undecryptable — treat it as immutable once data exists.

### Web/worker stuck "waiting for clickhouse" / migrations fail
**Symptom:** repeated connection attempts to ClickHouse; worker never becomes healthy.
**Cause:** `CLICKHOUSE_URL` (HTTP, `:8123`) and `CLICKHOUSE_MIGRATION_URL` (native,
`clickhouse://:9000`) are **two different protocols/ports** — a common mix-up. Or the
ClickHouse container isn't healthy yet.
**Fix:** confirm both envs point at `langfuse-clickhouse` with the right ports (defaults
in `docker-compose.yml` are correct); check `docker logs langfuse-clickhouse`; wait out
`start_period` (30s). Migrations run automatically on web/worker boot.

### Redis "NOAUTH Authentication required" or evictions
**Symptom:** worker logs auth errors, or traces silently drop under load.
**Cause:** `REDIS_AUTH` mismatch between the redis `--requirepass` and the app env; or the
policy isn't `noeviction`.
**Fix:** one `REDIS_AUTH` value feeds both (it does in compose). Langfuse **requires**
`noeviction` (set in the bundled redis `command`) — never point Langfuse at shared-infra's
`volatile-lru` Redis (that's the whole reason Redis is bundled here).

## Networking / edge

### `make up` fails: network `shared-infra-net` not found
**Cause:** Langfuse joins the **external** shared network; shared-infra isn't up.
**Fix:** `make -C ../shared-infra net` (or `prod-up`) first. On a host without shared-infra
use `make up-bundled` (self-creates `langfuse-net`).

### Browser hits `https://langfuse.kanmegne.com` → Cloudflare Access loop or 404
**Causes & fixes:**
- Tunnel ingress / DNS not applied → `terraform apply` in shared-infra, then
  `docker ... restart cloudflared` (no hot-reload).
- Traefik route missing → the file `traefik/dynamic.prod/langfuse.yml` must be present;
  Traefik's file provider watches the dir (no restart needed).
- 403 from the `access-jwt` middleware → the Langfuse Access app's **AUD** isn't in
  `ACCESS_AUD_TAGS`; add `terraform output langfuse_app_aud` and restart `access-verifier`.

### Login redirects to the wrong host / "callback URL mismatch"
**Cause:** `NEXTAUTH_URL` ≠ the public URL the browser used, or the proxy didn't set
`X-Forwarded-Proto=https`.
**Fix:** `NEXTAUTH_URL=https://langfuse.kanmegne.com` exactly; ensure the Traefik route
carries the `https-proto` middleware (it does in `traefik-langfuse.yml`).

## Ingestion (traces not appearing)

### SDK/gateway gets 401 on `/api/public/ingestion`
**Cause:** wrong project API keys, or the client is pointed at the public **Access-gated**
host without an Access token.
**Fix:** on-box producers (LiteLLM, Retrieva) should POST to `http://langfuse-web:3000`
**directly on shared-infra-net** — the Access gate is for the *browser* UI only. Off-box
producers need a non-Access ingest host or an Access service-token. Verify keys match the
project (UI → Settings → API Keys, or the `LANGFUSE_INIT_PROJECT_*` you bootstrapped).

### Traces 200 but never show in the UI
**Cause:** the **worker** isn't processing the queue (Redis/ClickHouse down), or S3 event
upload fails.
**Fix:** `docker logs langfuse-worker`; check S3 — with R2 you **must** have
`..._FORCE_PATH_STYLE=true` and a reachable `..._ENDPOINT`; confirm the bucket exists.

### Media/images in a trace show broken links
**Cause:** the browser-facing `LANGFUSE_S3_MEDIA_UPLOAD_ENDPOINT` isn't reachable from the
user's browser (e.g. set to an internal name).
**Fix:** with R2 it must be the **public** R2 endpoint; with bundled MinIO it's
`MINIO_PUBLIC_URL` (host-published `:9090`), while `..._INTERNAL_ENDPOINT` stays the
container name.

## Capacity / data

### ClickHouse OOM-killed, or box memory pressure
**Cause:** `CLICKHOUSE_MEM` too low for trace volume (it's the heavy service).
**Fix:** raise `CLICKHOUSE_MEM` (2g default; the 24 GB box has headroom); if steady-state
pressure, revisit the box budget. Don't starve shared Postgres/LiteLLM to feed it.

### "I changed `LANGFUSE_IMAGE_TAG` and something broke"
**Cause:** a major bump (3→4) can carry schema migrations.
**Fix:** read the Langfuse release notes; back up PG **and** ClickHouse first
(`docs/backups.md`); bump the exact pinned patch deliberately, never float in prod.

## Recovery
- Config-only mistake: `make down && <edit .env> && make up` (volumes survive `down`).
- Data loss: restore from R2 per `docs/backups.md` (PG + ClickHouse), then start web/worker.
