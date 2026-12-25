#!/usr/bin/env bash
# =============================================================================
# remote-deploy.sh — runs ON THE BOX, piped in over Cloudflare Access SSH by
# .github/workflows/deploy.yml:  ssh … "bash -s -- <git-ref>" < deploy/remote-deploy.sh
#
# langfuse-selfhost is a DEPLOYMENT CONFIG repo (no CI-built image — it runs upstream
# langfuse images pinned by LANGFUSE_IMAGE_TAG). So the deployable "version" is the GIT
# COMMIT of this repo: syncing the box's checkout to <git-ref> + `docker compose up -d`
# applies whatever changed (pinned image tags, compose, env wiring).
#
# Health-gates on the langfuse-web container (its compose healthcheck already probes
# /api/public/health on the container IP), and AUTO-ROLLS-BACK to the previous commit if
# the new one never goes healthy. Always exits non-zero when the intended deploy failed —
# even if rollback restored service — so a bad deploy can never report green.
# =============================================================================
set -euo pipefail

REF="${1:?usage: remote-deploy.sh <git-ref>}"
APP_DIR="${HOME}/langfuse-selfhost"
COMPOSE=(docker compose -f docker-compose.yml)   # reads ./.env automatically

test -d "$APP_DIR/.git" || { echo "❌ $APP_DIR is not a git checkout — bootstrap it manually first"; exit 1; }
cd "$APP_DIR"
# The live .env is the source of truth for secrets (untracked, machine-local). `git reset
# --hard` below only touches TRACKED files → .env is preserved. If .env is missing the app
# was never bootstrapped here: run `make prod-secrets-decrypt` once.
test -f .env || { echo "❌ .env missing in $APP_DIR — run: make prod-secrets-decrypt"; exit 1; }

# Current commit = the rollback target. (reset --hard leaves untracked .env alone; if a box
# operator edited secrets but never re-encrypted+pushed .env.prod.sops, the live .env still
# wins — only the committed encrypted copy would revert; re-run make prod-secrets-encrypt.)
PREV_REF="$(git rev-parse HEAD)"
echo "ℹ current commit: ${PREV_REF}  → target: ${REF}"

sync_to() {  # $1 = git ref to deploy
  git fetch --quiet origin
  git reset --hard "$1"
  "${COMPOSE[@]}" pull --quiet
  "${COMPOSE[@]}" up -d
  "${COMPOSE[@]}" ps
}

# langfuse-web is slow to boot (migrations; compose start_period is 90s) → poll ~120s.
check_health() {
  local st
  for i in $(seq 1 40); do
    st="$(docker inspect --format '{{.State.Health.Status}}' langfuse-web 2>/dev/null || echo none)"
    [ "$st" = "healthy" ] && { echo "✅ langfuse-web healthy after ~$(( i * 3 ))s"; return 0; }
    sleep 3
  done
  echo "last health status: ${st:-unknown}"
  return 1
}

echo "▶ deploying langfuse-selfhost@${REF}"
sync_to "$REF"
if check_health; then
  echo "🎉 deploy ${REF} is healthy"
  exit 0
fi

echo "❌ health gate FAILED for ${REF}. Diagnostics:"
"${COMPOSE[@]}" ps || true
docker logs langfuse-web --tail 80 2>&1 | sed 's/[A-Za-z0-9+/=]\{40,\}/<redacted>/g' || true

if [ "$PREV_REF" = "$REF" ]; then
  echo "⚠ already at ${REF}; no distinct previous commit to roll back to — left as-is."
  exit 1
fi

echo "↩ rolling back to the previous commit: ${PREV_REF}"
if sync_to "$PREV_REF" && check_health; then
  echo "✅ rolled back to ${PREV_REF} — service restored. The ${REF} deploy FAILED (see above)."
else
  echo "🔥 ROLLBACK to ${PREV_REF} is ALSO unhealthy — manual intervention needed."
  docker logs langfuse-web --tail 80 2>&1 | sed 's/[A-Za-z0-9+/=]\{40,\}/<redacted>/g' || true
fi
exit 1   # the intended deploy failed → always red, even when rollback restored service
