# Langfuse on the Box — As-Built Deployment Reference

> **Scope:** the live Langfuse instance running on the **Contabo box** (`77.216.243.98`) as a
> decoupled tenant of `shared-infra`. This is the *as-built* reference (what is actually running,
> verified **2026-12-25**), complementing the portability-focused `README.md` and the
> operator runbook in `../shared-infra/docs/box-operations.md`.

---

## 1. At a glance

| Property | Value |
|---|---|
| **Public dashboard** | `https://langfuse.kanmegne.com` (Cloudflare Access — SSO + `access-jwt` forward-auth) |
| **Public ingestion** | `https://langfuse-ingest.kanmegne.com` (PathPrefix `/api/public` only, **no Access** — key-authed SDKs) |
| **Host** | Contabo box, `deploy@77.216.243.98` |
| **Repo on the box** | `~/langfuse-selfhost` (HEAD = `0cae20e`) |
| **Version** | Langfuse **v3** (`langfuse:3` / `langfuse-worker:3`), ClickHouse `24.12`, Redis `7-alpine` |
| **Edge** | Cloudflare Tunnel → `shared-traefik:80` → `langfuse-web:3000` on `shared-infra-net` |
| **Secrets** | `.env.prod.sops` (SOPS + age; Mac key + box key) → decrypted to live `.env` on the box |

---

## 2. Architecture

```
          Browser (SSO)                         Off-box SDKs / CI (pk-lf/sk-lf)
                │                                             │
                ▼                                             ▼
   langfuse.kanmegne.com                          langfuse-ingest.kanmegne.com
   (Cloudflare Access: SSO)                       (NO Access — key auth only)
                │                                             │
                └──────────────► Cloudflare Tunnel ◄──────────┘
                                     │  (cloudflared → traefik:80)
                                     ▼
                              shared-traefik (v3.5)
                   router langfuse  ─ middlewares: https-proto, access-jwt
                   router langfuse-ingest ─ middlewares: https-proto   (PathPrefix /api/public)
                                     │
                                     ▼   http://langfuse-web:3000   (shared-infra-net)
   ┌─────────────────────────────── shared-infra-net ───────────────────────────────┐
   │                                                                                 │
   │   langfuse-web ──┐                        ┌── langfuse-clickhouse (BUNDLED)      │
   │   (UI + API)     │   async jobs / writes  │   OLAP: traces/observations         │
   │   langfuse-worker┘ ─────────────────────► └── langfuse-redis (BUNDLED, dedicated)│
   │        │                                       BullMQ queues/cache (noeviction)  │
   │        │ relational                                                              │
   │        ▼                                                                         │
   │   shared-postgres  (EXTERNAL — shared-infra Postgres, `langfuse` DB/role)        │
   │                                                                                  │
   │   On-box trace producers reach langfuse-web:3000 DIRECTLY (bypass tunnel+Access):│
   │     shared-litellm (gateway callback) · Retrieva backend/crew                    │
   └──────────────────────────────────────────────────────────────────────────────┘
                                     │  S3 API (blob)
                                     ▼
                     Cloudflare R2  (events/ + media/ prefixes, FORCE_PATH_STYLE=true)
```

### What is bundled vs external (the portability model)

| Layer | Treatment | Why |
|---|---|---|
| ClickHouse, dedicated Redis | **bundled** (`docker-compose.yml`) | Langfuse internals; travel with the app on every substrate |
| Postgres, S3 blob | **external** (shared-infra PG + Cloudflare R2) | shared capabilities; pointed at via `.env` |
| Everything env-specific | one SOPS-encrypted `.env` | switch box = edit `.env` + `make up`; switch to k8s = `deploy/cluster/` |

A **bare** host with no shared infra brings up its own Postgres + MinIO via
`docker compose -f docker-compose.yml -f docker-compose.bundled.yml up -d`.

---

## 3. Services (as-built)

| Container | Image | Role | Mem limit | Health |
|---|---|---|---|---|
| `langfuse-web` | `langfuse/langfuse:3` | UI + API (dashboard, public API, ingestion) | `LANGFUSE_WEB_MEM` (1g live) | `wget $(hostname -i):3000/api/public/health` |
| `langfuse-worker` | `langfuse/langfuse-worker:3` | async ingestion / background jobs → ClickHouse | `LANGFUSE_WORKER_MEM` (1g live) | `wget $(hostname -i):3030/api/health` |
| `langfuse-clickhouse` | `clickhouse-server:24.12` | OLAP store (traces/observations), user `101:101` | `CLICKHOUSE_MEM` (2g) | `wget localhost:8123/ping` |
| `langfuse-redis` | `redis:7-alpine` | BullMQ queues + cache, `--maxmemory-policy noeviction` | `REDIS_MEM` (384m) | `redis-cli -a $REDIS_AUTH ping` |

**External dependencies** (not in this compose): `shared-postgres` (relational), **Cloudflare R2**
(blob). Both reached over `shared-infra-net` / the S3 API.

**Volumes:** `langfuse_clickhouse_data`, `langfuse_clickhouse_logs`, `langfuse_redis_data`.

> **Healthcheck gotcha (already fixed, `78fe729`):** Langfuse binds the **container IP**, not
> loopback → the healthcheck probes `$(hostname -i)`, never `localhost`. A container can be
> fully working over the network yet show `unhealthy` if this is wrong.

---

## 4. Networking & edge

Two Traefik routers (files in `../shared-infra/traefik/dynamic.prod/`), both pointing at
`http://langfuse-web:3000`:

| Host | Router | Middlewares | Exposes |
|---|---|---|---|
| `langfuse.kanmegne.com` | `langfuse` | `https-proto`, **`access-jwt`** | full UI + API (human dashboard) |
| `langfuse-ingest.kanmegne.com` | `langfuse-ingest` | `https-proto` | **only** `/api/public/*` (SDK ingestion + public read) |

- **`https-proto`** forces `X-Forwarded-Proto=https` (TLS terminates at the Cloudflare edge; the
  tunnel speaks plain HTTP to `traefik:80`) so NextAuth builds correct `https://` callback URLs.
- **`access-jwt`** is defense-in-depth: a forged `Cf-Access-Jwt-Assertion` reaching Traefik over
  the Docker network is rejected `403`. The Langfuse Access app's **AUD** must be in the
  `access-verifier`'s `ACCESS_AUD_TAGS` (shared-infra `.env.prod`) — otherwise the host 403s.
- **On-box ingestion bypasses the edge entirely:** LiteLLM, Retrieva backend/crew live on
  `shared-infra-net` and POST to `langfuse-web:3000` by name — no tunnel, no Access. The
  `langfuse-ingest.*` host exists only for **off-box** SDK clients that can't present an Access JWT.

---

## 5. Configuration & secrets

- **Source of truth on the box = the live decrypted `.env`.** It is re-encrypted to the
  committable `.env.prod.sops` (SOPS + age, recipients = Mac key + box key).
- SOPS encrypts **values only** — keys and comments stay readable in `git diff`. Each encrypt
  writes **fresh ciphertext for every value**, so the blob diff is always large (expected).

### Secret inventory (43 vars)

| Group | Vars |
|---|---|
| Core/auth | `NEXTAUTH_URL`, `NEXTAUTH_SECRET`, `LANGFUSE_SALT`, `LANGFUSE_ENCRYPTION_KEY`, `AUTH_DISABLE_SIGNUP` |
| **Admin API** | `ADMIN_API_KEY` (see §7) |
| SSO (Authentik OIDC) | `AUTH_CUSTOM_CLIENT_ID/_SECRET/_ISSUER/_NAME/_SCOPE/_ALLOW_ACCOUNT_LINKING` |
| Relational DB | `DATABASE_URL` → `shared-postgres` `langfuse` DB |
| ClickHouse | `CLICKHOUSE_URL/_MIGRATION_URL/_USER/_PASSWORD/_CLUSTER_ENABLED` |
| Redis | `REDIS_HOST/_PORT/_AUTH` |
| R2 blob | `LANGFUSE_S3_EVENT_UPLOAD_*` + `LANGFUSE_S3_MEDIA_UPLOAD_*` (bucket/endpoint/keys/prefix) |
| Headless bootstrap | `LANGFUSE_INIT_ORG_*`, `_PROJECT_*`, `_USER_*` (see §6) |
| Image pins / memory | `LANGFUSE_IMAGE_TAG`, `CLICKHOUSE_IMAGE_TAG`, `*_MEM`, `*_MAX_OLD_SPACE` |

### Edit secrets

```bash
# On the box (prod):
cd ~/langfuse-selfhost
make prod-secrets-decrypt      # .env.prod.sops → .env  (only if .env absent)
# edit .env …
make prod-secrets-encrypt      # .env → .env.prod.sops  (commit the blob)

# From the Mac (targeted edit, in place):
make prod-secrets-edit         # sops opens .env.prod.sops in $EDITOR, re-encrypts on save
```

> **SOPS creation-rule gotcha:** `sops --encrypt <file>` picks age recipients from the **input
> filename** matching `.sops.yaml`. To get **both** prod recipients (Mac + box), the plaintext
> must be named `.env.prod` (matches the prod rule) — *not* an arbitrary temp name, which matches
> no rule and fails `no matching creation rules found`. `make prod-secrets-encrypt` already
> encrypts `.env` → use the Makefile targets rather than ad-hoc `sops` calls.

> **`git pull` on the box won't fast-forward** after a local `make prod-secrets-encrypt` (fresh
> ciphertext blocks the ff-merge). The live `.env` is source of truth → `git checkout -- .env.prod.sops`,
> `git pull --ff-only`, then re-encrypt if needed. Always confirm with `git log --oneline -1`.

---

## 6. Organizations & projects (how they exist)

Langfuse orgs/projects/API-keys live in **Postgres**, not in config — so the org list reflects the
**history of the `langfuse` database**, independent of this stack's config. Two orgs are live:

### "Platform" → `shared-infra` — created automatically (headless bootstrap)

Created on **first boot** by Langfuse's idempotent `LANGFUSE_INIT_*` bootstrap (set in `.env.prod`):

```
LANGFUSE_INIT_ORG_ID=platform            LANGFUSE_INIT_ORG_NAME=Platform
LANGFUSE_INIT_PROJECT_ID=shared-infra    LANGFUSE_INIT_PROJECT_NAME=shared-infra
LANGFUSE_INIT_PROJECT_PUBLIC_KEY=pk-lf-…  LANGFUSE_INIT_PROJECT_SECRET_KEY=sk-lf-…
```

The fixed keys are what **LiteLLM** uses as its trace callback, so they're known up front with no
UI step. The bootstrap **only creates these if missing** and never touches anything else — so it
can run on every boot safely and will **never** create a second org.

### "AI Agents" → 6 insurance agent projects — created in the **UI**

`Contract Clause Risk Explorer`, `Credit Decision Self-Check`, `Procurement Order Planner`,
`Policyholder QA`, `Quote Assistant`, `Underwriting Data Tools`.

These are **not** from this repo's automation:
- the headless bootstrap only makes one org (`Platform`);
- the **instance Admin API is Enterprise-gated on this plan** — `GET /api/admin/organizations`
  returns `{"error":"This feature is not available on your current plan."}`, so an org **cannot**
  be created via `/api/admin/*` here.

Therefore the "AI Agents" org was created via the **logged-in dashboard** ("New Organization" →
"New project"), by the owner (or a logged-in browser session). Projects inside it were either added
in the UI or minted by an **organization API key** (`POST /api/public/projects`, the OSS path —
see §7). Nothing in `langfuse-selfhost` created them.

---

## 7. Automation API — the three tiers

| Tier | Credential | Auth | Can create an **org**? | Can create **projects**? | Available on this plan? |
|---|---|---|---|---|---|
| **Instance Admin API** `/api/admin/*` | `ADMIN_API_KEY` | `Bearer` | ✅ (EE) | ✅ (EE) | ❌ **Enterprise only** (verified: plan error) |
| **Organization API key** `/api/public/projects` | org `pk-lf`/`sk-lf` | Basic | ❌ (must already exist) | ✅ projects + project keys | ✅ OSS |
| **Project API key** | project `pk-lf`/`sk-lf` | Basic | ❌ | ❌ (SDK/ingestion only) | ✅ OSS |

- **`ADMIN_API_KEY` is set and live** on the box (in `langfuse-web` env and `.env`), and now also
  backed into `.env.prod.sops` (it had drifted — set on the box, never committed). **But** the
  admin org-management endpoints require Langfuse **Enterprise**, so on the current (OSS/Hobby)
  plan the key authenticates yet the org endpoints return *"not available on your current plan."*
  Keep it set (it's harmless and needed if the instance is ever licensed), but **do not rely on
  `/api/admin/*` for org/project creation here.**
- **The working no-UI path on this plan = an organization API key** → `scripts/lf-create-project.sh`,
  which `POST`s to `/api/public/projects` + mints a project key. Mint the org key once in the UI:
  **Organization → Settings → API Keys**.

### Create a project without the UI (the OSS path)

```bash
# On the box (reaches langfuse-web:3000 on shared-infra-net, bypassing Access):
cd ~/langfuse-selfhost
LF_ORG_PUBLIC_KEY=pk-lf-… LF_ORG_SECRET_KEY=sk-lf-… \
  ./scripts/lf-create-project.sh "my-project" 0      # 0 = keep (no retention cap)
# prints PROJECT_ID / PUBLIC_KEY / SECRET_KEY (secret shown once — capture it)
```

Run it **on the box**. To run from the Mac against the public host you'd target
`LF_API_BASE=https://langfuse.kanmegne.com` **and** pass Cloudflare Access service-token headers —
simpler to just SSH in.

---

## 8. Operations

```bash
# connect (direct SSH is the reliable path — the 2-level ssh.int host has a TLS gap)
ssh -i ~/.ssh/retrieva_deploy deploy@77.216.243.98

cd ~/langfuse-selfhost
docker ps --format '{{.Names}}\t{{.Status}}' | grep langfuse   # health
make logs                                                       # follow logs
make ps                                                         # compose ps
make config                                                     # validate merged compose

# update to a newer image (after bumping LANGFUSE_IMAGE_TAG in .env / repo):
git pull --ff-only && make up                                   # recreate changed containers

# read the live admin key (authoritative):
docker exec langfuse-web printenv ADMIN_API_KEY
```

### Deployment paths (manual vs automated)

This repo supports **both** box-deployment options (see the shared-infra page
*Deploy to the Box — manual vs CI*):

- **Manual (SOPS):** the commands above — SSH in, `git pull`, `make up`. Use for first boot,
  a secrets change (`make prod-secrets-edit`), or a watched hotfix.
- **Automated (GitHub Actions) — `.github/workflows/deploy.yml`:** on **push to `main`**
  (docs-only changes skipped) the workflow reaches the box over **Cloudflare Access SSH**
  (`retrieva-deploy.kanmegne.com`) and runs **`deploy/remote-deploy.sh`** on the box:
  `git reset --hard <sha>` → `docker compose pull` → `up -d` → health-gate on `langfuse-web`
  (its compose healthcheck probes `/api/public/health`) → **auto-rollback to the previous commit**
  if it never goes healthy. Because this repo builds no image, the deployable unit is the **git
  commit** (which pins `LANGFUSE_IMAGE_TAG`), not a `:sha` image. Also runnable manually via
  *Actions → Deploy (prod) → Run workflow* (optional `ref`).

  **Required GitHub repo secrets** (reuse the other tenants' values — same box/user/Access app):
  | Secret | What |
  |---|---|
  | `BOX_SSH_PRIVATE_KEY` | private key of the box `deploy` user |
  | `CF_ACCESS_CLIENT_ID` | Cloudflare Access service-token Client-Id |
  | `CF_ACCESS_CLIENT_SECRET` | Access service-token Client-Secret |

  Optional repo variables: `BOX_SSH_HOST` (default `retrieva-deploy.kanmegne.com`), `BOX_SSH_USER`
  (default `deploy`). **The pipeline rolls the *config/commit*, never secrets** — a secrets change
  is still a SOPS edit on the box (`git reset --hard` leaves the untracked live `.env` intact).

- **Backups:** Postgres (`langfuse` DB) is in the nightly shared-infra R2 dump
  (`shared-infra-backup.timer`, 02:00 CET); **ClickHouse has no automated backup** — see
  `docs/backups.md` (run a restore drill at least once).

### Staying current — hands-off auto-update (`.github/workflows/auto-update.yml`)

The box is kept on the **newest image for the pinned tag** automatically:

- **What runs:** a **scheduled** workflow (02:30 UTC daily — *after* the nightly PG dump) + manual
  dispatch. It SSHes to the box (Cloudflare Access, same route as deploy) and runs
  **`deploy/remote-update.sh`**: `docker compose pull` → **if the image digest changed** → best-effort
  **ClickHouse snapshot** → `up -d` → health-gate on `langfuse-web` → **rollback by image digest** if it
  never goes healthy. "Nothing to do" when already newest (no restart).
- **Scope = within the pinned major.** `LANGFUSE_IMAGE_TAG=3` floats to the latest **3.x**, so fixes/
  minor releases land hands-off. It **deliberately does NOT cross to v4** (a breaking, migration-heavy
  major) on its own.
- **The stateful caveat (why this isn't "just track `:latest`"):** Langfuse runs **DB migrations on
  boot**. The health-gate + digest-rollback recover a failed *boot*; they **cannot** undo a bad
  *migration* (image rollback ≠ schema rollback). Mitigations baked in: the run is sequenced after the
  nightly PG backup, and does a pre-upgrade ClickHouse snapshot **if** `LANGFUSE_CH_BACKUP_S3` is set in
  `.env` (a full R2 URL prefix to an existing bucket; reuses the event-upload R2 creds). **Set that var
  to actually cover ClickHouse** — otherwise only Postgres is protected.
- **Major upgrade (v3 → v4) is a deliberate act:** read the Langfuse v3→v4 upgrade guide, snapshot
  ClickHouse + Postgres, then bump `LANGFUSE_IMAGE_TAG` to `4` in the box `.env` (`make prod-secrets-edit`)
  and `make up` (or dispatch the deploy). Don't let the tag float across a major.

---

## 9. Known issues / watch-list (verified 2026-12-25)

| Symptom | Notes |
|---|---|
| `langfuse-web` `RestartCount=9` | web had restarted 9× (last start 16:46 UTC); it recovers to `healthy`. Worth watching — tail logs after a restart; rule out OOM (`NODE_OPTIONS=--max-old-space-size` vs `mem_limit`) and ClickHouse/Redis dependency flaps. Not currently impacting the live UI. |
| `clickhouse` CPU spikes (262% at sample) | ClickHouse is bursty on ingestion; mem was ~800 MiB / 2 GiB — fine. Monitor if sustained. |
| `Error: Invalid credentials` in web logs | emitted by `verifyAuthHeaderAndReturnScope` when an API call presents a key the instance rejects (e.g. an admin call on the EE-gated endpoint, or a stale SDK key). Benign unless a specific client is failing. |
| `/api/admin/*` → *"not available on your current plan"* | **expected** — admin org API is Enterprise-gated (§7). Use an org API key instead. |

See `docs/troubleshooting.md` and `../shared-infra/docs/box-operations.md` §8 for the broader
box-level symptom table (403/404 at the edge, redis `NOAUTH`, SSO button missing, etc.).

---

## 10. Cross-references

- `README.md` — portability model, why this repo exists.
- `docs/adr/0001-dedicated-portable-repo.md` — the decision to make this a standalone portable repo.
- `docs/backups.md` — ClickHouse/Postgres/R2 backup + restore.
- `deploy/box/README.md` — registering the app at the box's shared edge.
- `deploy/cluster/` — the Helm values for moving box → Kubernetes.
- `../shared-infra/docs/box-operations.md` — the operator runbook for the whole box.
