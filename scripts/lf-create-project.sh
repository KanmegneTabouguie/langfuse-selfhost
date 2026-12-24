#!/usr/bin/env bash
# =============================================================================
# lf-create-project.sh — create a Langfuse PROJECT + a project API key via the
# Organizations API, using an ORGANIZATION-scoped key. No UI.
#
#   LF_ORG_PUBLIC_KEY=pk-lf-… LF_ORG_SECRET_KEY=sk-lf-… \
#     ./scripts/lf-create-project.sh "<project name>" [retention_days]
#
# Prints:  PROJECT_ID / PUBLIC_KEY / SECRET_KEY   (the secret is shown once — capture it)
#
# WHY an org key: project-scoped keys cannot create projects; only an organization
# API key can (make one once in the Langfuse UI: Organization → Settings → API Keys).
# WHERE to run: ON THE BOX — it calls the API via a curl container on shared-infra-net
# (http://langfuse-web:3000), which bypasses the Cloudflare Access gate on the public
# host. Override LF_API_BASE / LF_NET for other substrates.
# =============================================================================
set -euo pipefail

NAME="${1:?usage: lf-create-project.sh \"<project name>\" [retention_days]}"
RETENTION="${2:-0}"                      # 0 = keep (no auto-deletion)
: "${LF_ORG_PUBLIC_KEY:?set LF_ORG_PUBLIC_KEY (organization API key)}"
: "${LF_ORG_SECRET_KEY:?set LF_ORG_SECRET_KEY}"
BASE="${LF_API_BASE:-http://langfuse-web:3000}"
NET="${LF_NET:-shared-infra-net}"
IMG="${LF_CURL_IMAGE:-docker.io/curlimages/curl:8.11.1}"

api(){ docker run --rm --network "$NET" "$IMG" -sS \
         -u "${LF_ORG_PUBLIC_KEY}:${LF_ORG_SECRET_KEY}" \
         -H "Content-Type: application/json" "$@"; }

json_val(){ sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" | head -1; }

# 1) create the project (if a project with this name exists, reuse it)
resp="$(api -X POST "$BASE/api/public/projects" \
          -d "{\"name\":\"${NAME}\",\"retention\":${RETENTION}}" || true)"
pid="$(printf '%s' "$resp" | json_val id)"
if [ -z "$pid" ]; then
  pid="$(api "$BASE/api/public/projects" \
         | tr '{' '\n' | grep "\"name\":\"${NAME}\"" | json_val id)"
fi
[ -n "$pid" ] || { echo "ERROR: could not create/find project '${NAME}'" >&2; echo "$resp" >&2; exit 1; }

# 2) create a project API key (for the app SDK / ingestion)
key="$(api -X POST "$BASE/api/public/projects/${pid}/apiKeys" \
        -d '{"note":"created by lf-create-project.sh"}')"
pk="$(printf '%s' "$key" | json_val publicKey)"
sk="$(printf '%s' "$key" | json_val secretKey)"
[ -n "$pk" ] && [ -n "$sk" ] || { echo "ERROR: project ${pid} created but key mint failed" >&2; echo "$key" >&2; exit 1; }

echo "PROJECT_ID=${pid}"
echo "PUBLIC_KEY=${pk}"
echo "SECRET_KEY=${sk}"
