# Deploy on the box (Contabo, shared-infra tenant)

Langfuse runs as a **decoupled tenant** of the box's shared edge — exactly like
`ktayl-iam`/Odoo. This repo owns the app; the box owns the reverse proxy + tunnel. The
only thing that touches `shared-infra` is a **one-time edge registration**.

## Prerequisites
- `shared-infra` prod stack is up on the box (`make -C ../shared-infra prod-up`) → the
  `shared-infra-net` network, `postgres`, `litellm` and `traefik` exist.
- Cloudflare R2 bucket `langfuse` (or reuse the shared R2 account, new bucket).
- The box age key is in the `.env.prod.sops` recipients (already is — same `.sops.yaml`).

## 1. Create the Langfuse DB on the shared Postgres (idempotent)
```bash
# on the box, from shared-infra/
./scripts/new-project-db.sh langfuse "<LANGFUSE_DB_PASSWORD>"
```
(Fresh installs also get it from `postgres/init/06-langfuse.sql`.)

## 2. Fill prod secrets + start Langfuse
```bash
# on the box, from langfuse-selfhost/
make prod-secrets-edit          # fill NEXTAUTH_*, SALT, ENCRYPTION_KEY, CLICKHOUSE_PASSWORD,
                                # REDIS_AUTH, DATABASE_URL (…@postgres:5432/langfuse), R2 creds
make prod-secrets-decrypt       # → .env on the box
make up                         # web+worker+clickhouse+redis on shared-infra-net
make ps
```

## 3. Register at the box edge (the only shared-infra edits)
```bash
# a) Traefik route
cp deploy/box/traefik-langfuse.yml  ../shared-infra/traefik/dynamic.prod/langfuse.yml

# b) Cloudflare tunnel ingress + DNS + Access app
#    merge deploy/box/tunnel-langfuse.snippet.tf into
#    ../shared-infra/terraform/cloudflare-tunnel.tf  (see the 3 marked spots), then:
cd ../shared-infra/terraform && terraform apply
terraform output langfuse_app_aud        # copy the AUD

# c) access-verifier must accept the new app → add the AUD to ACCESS_AUD_TAGS
cd ../ && make prod-secrets-edit          # append the AUD to ACCESS_AUD_TAGS
docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d access-verifier

# d) cloudflared doesn't hot-reload tunnel config
docker compose -f docker-compose.yml -f docker-compose.prod.yml restart cloudflared
# Traefik watches the file provider → the route loads automatically.
```

## 4. Repoint the LiteLLM callback to self-hosted (in shared-infra .env.prod)
Set in `shared-infra`'s prod env so the gateway logs to your box, not Cloud:
```
LANGFUSE_HOST=https://langfuse.kanmegne.com
LANGFUSE_PUBLIC_KEY=<platform project public key>
LANGFUSE_SECRET_KEY=<platform project secret key>
```
Get the keys from the headless bootstrap (`LANGFUSE_INIT_PROJECT_*` in this repo's
`.env.prod`) or from the Langfuse UI → Project → Settings → API Keys. Then restart
LiteLLM. **Ingestion stays on-box:** LiteLLM reaches `http://langfuse-web:3000` by
service name on shared-infra-net (not the public Access-gated host) — set
`LANGFUSE_HOST=http://langfuse-web:3000` for the *gateway* if you want to skip the edge
entirely for server-to-server traces, and keep the public host for the browser UI.

## Verify
```bash
curl -fsS http://langfuse-web:3000/api/public/health   # from a box container on the net
# browser: https://langfuse.kanmegne.com  → Cloudflare Access → Langfuse login
```

## Moving to another box
1. Clone this repo on the new box; ensure its shared network/PG/R2 exist (or use
   `make up-bundled`).
2. `make prod-secrets-edit` → change `DATABASE_URL`, `NEXTAUTH_URL`, R2 endpoint.
3. `make up` (or `make up-bundled`), then repeat step 3 against that box's edge.
No image rebuilds, no schema work — Langfuse runs its own migrations on boot.
