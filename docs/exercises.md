# Exercises — own this stack without the agent

Three exercises with checkable acceptance criteria. **Solutions are at the end** — try
first. All run in a **throwaway/local** context (the bundled overlay), so nothing can harm
the box's real data.

Prereqs: Docker + `docker compose`, `openssl`, and this repo cloned.

---

## Exercise 1 — Beginner: stand it up and capture a trace
**Goal:** prove you can boot Langfuse self-hosted from zero and ingest one trace.

**Tasks**
1. `cp .env.example .env`; generate and fill `NEXTAUTH_SECRET`, `LANGFUSE_SALT`
   (`openssl rand -base64 32`), `LANGFUSE_ENCRYPTION_KEY` (`openssl rand -hex 32`),
   `CLICKHOUSE_PASSWORD`, `REDIS_AUTH`, `POSTGRES_PASSWORD`, `MINIO_ROOT_PASSWORD`.
2. `make up-bundled`.
3. Open `http://localhost:3000`, create an account + a project, copy its public/secret keys.
4. Send one trace with the SDK or curl.

**Acceptance (checkable)**
- `docker compose -f docker-compose.yml -f docker-compose.bundled.yml ps` shows web,
  worker, clickhouse, redis, postgres, minio all **healthy**.
- The trace appears under the project in the UI within ~30s.

---

## Exercise 2 — Intermediate: prove the portability claim with config only
**Goal:** move a backing dependency from *bundled* to *external* **without touching any
compose file** — the repo's core promise.

**Tasks**
1. Start from a working Exercise 1 stack.
2. Swap **S3** from bundled MinIO to an external S3-compatible store (a second local MinIO,
   a MinIO you run separately, or a real R2 bucket). Change **only `.env`** — set the
   `LANGFUSE_S3_*_ENDPOINT`/keys/bucket — and start with the **box** compose
   (`make up`) pointing at your external store (bring up your own network/PG as needed, or
   keep PG bundled and only externalise S3 by mixing env).
3. Send a trace **with a media attachment**; confirm the blob lands in the external bucket.

**Acceptance (checkable)**
- `git status` shows **no** change to `docker-compose*.yml` — only `.env` differs.
- The object appears in the external bucket under the `events/` (and `media/`) prefix.

---

## Exercise 3 — Advanced: diagnose an injected failure + run a restore drill
**Goal:** read symptoms → root cause (using `troubleshooting.md`), and prove you can
recover ClickHouse data.

**Part A — injected failure.** In a fresh `.env`, set
`LANGFUSE_ENCRYPTION_KEY=deadbeef` (too short), `make up-bundled`. Observe, diagnose from
logs, fix, and get to healthy.

**Part B — restore drill.** On a working stack: (1) ingest a few traces; (2) back up
ClickHouse (`BACKUP DATABASE default TO S3(...)` per `docs/backups.md`) and dump the
Langfuse PG DB; (3) `make down -v`-equivalent wipe of the ClickHouse volume *only*;
(4) restore ClickHouse from the backup; (5) confirm the old traces render again.

**Acceptance (checkable)**
- Part A: you can state the exact root cause in one sentence and the stack reaches healthy
  after the fix.
- Part B: a trace created **before** the wipe is visible **after** the restore.

---
---

# Solutions (don't peek until you've tried)

### Exercise 1
- Missing any `:?`-required var makes `make up-bundled` fail fast with the var name — read
  the error, fill it. `ENCRYPTION_KEY` must be 64 hex (not base64).
- curl ingest (replace keys/host):
  ```bash
  curl -u "$PK:$SK" -X POST http://localhost:3000/api/public/ingestion \
    -H 'Content-Type: application/json' \
    -d '{"batch":[{"id":"'$(uuidgen)'","type":"trace-create","timestamp":"'$(date -u +%FT%TZ)'","body":{"id":"'$(uuidgen)'","name":"hello"}}]}'
  ```
- Not healthy? `docker logs langfuse-worker` + see `troubleshooting.md` → ClickHouse/Redis.

### Exercise 2
- The point: endpoints/keys/bucket are **env**, never baked. In `.env` set
  `LANGFUSE_S3_EVENT_UPLOAD_ENDPOINT` + `..._ACCESS_KEY_ID`/`..._SECRET_ACCESS_KEY`/`..._BUCKET`
  (and the `MEDIA` trio) to your external store; keep `..._FORCE_PATH_STYLE=true` for
  MinIO/R2. Because the overlay only *overrides* env, dropping it (use `make up`) falls back
  to the base file's `${...}` → your `.env`. `git status` proving no YAML changed is the
  grade.

### Exercise 3
- **Part A root cause:** `ENCRYPTION_KEY` is not 32 bytes → web refuses to start
  (`troubleshooting.md` → "encryption-key error"). Fix: `openssl rand -hex 32`.
- **Part B:** `RESTORE DATABASE default FROM S3(...)` must run on a ClickHouse whose schema
  matches the image tag; start web/worker only after restore so migrations don't race. The
  pre-wipe trace reappearing proves the OLAP store — not just PG — was recovered.
