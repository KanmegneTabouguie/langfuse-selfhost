#!/usr/bin/env bash
# =============================================================================
# remote-update.sh — runs ON THE BOX, piped in by .github/workflows/auto-update.yml:
#   ssh … "bash -s" < deploy/remote-update.sh
#
# HANDS-OFF version currency: pulls the newest image for the CURRENTLY PINNED tag
# (LANGFUSE_IMAGE_TAG, floating `3` by default → latest 3.x), and if the digest changed,
# recreates web+worker, health-gates, and ROLLS BACK BY IMAGE DIGEST if it never goes healthy.
#
# ⚠️  STATEFUL-APP CAVEAT: Langfuse runs DB migrations on boot. A failed *boot* is caught and
#     rolled back here; a bad *migration* may NOT be reversible by reverting the image. That is
#     why this does a best-effort ClickHouse snapshot first and relies on the nightly Postgres
#     dump (shared-infra-backup.timer, 02:00 CET) — the schedule runs AFTER it. To cross a MAJOR
#     version (v3→v4, breaking) change LANGFUSE_IMAGE_TAG deliberately; do not let it float across majors.
# =============================================================================
set -euo pipefail

APP_DIR="${HOME}/langfuse-selfhost"
cd "$APP_DIR"
test -f .env || { echo "❌ .env missing in $APP_DIR — run: make prod-secrets-decrypt"; exit 1; }

COMPOSE=(docker compose -f docker-compose.yml)   # reads ./.env automatically
WEB_IMG="docker.langfuse.com/langfuse/langfuse"
WK_IMG="docker.langfuse.com/langfuse/langfuse-worker"
TAG="$(grep -E '^LANGFUSE_IMAGE_TAG=' .env | head -1 | cut -d= -f2 | awk '{print $1}')"; TAG="${TAG:-3}"
echo "ℹ pinned tag: ${WEB_IMG}:${TAG}"

# rollback targets = the image IDs currently running
PREV_WEB="$(docker inspect --format '{{.Image}}' langfuse-web 2>/dev/null || true)"
PREV_WK="$(docker inspect --format '{{.Image}}' langfuse-worker 2>/dev/null || true)"

echo "▶ pulling newest ${TAG}…"
"${COMPOSE[@]}" pull langfuse-web langfuse-worker

NEW_WEB="$(docker image inspect --format '{{.Id}}' "${WEB_IMG}:${TAG}" 2>/dev/null || true)"
if [ -n "$PREV_WEB" ] && [ "$PREV_WEB" = "$NEW_WEB" ]; then
  echo "✅ already on the newest ${TAG} ($(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "${WEB_IMG}:${TAG}" 2>/dev/null)). Nothing to do."
  exit 0
fi
echo "⬆ new image available: $(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "${WEB_IMG}:${TAG}" 2>/dev/null) (was: $(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$PREV_WEB" 2>/dev/null || echo unknown))"

# --- best-effort ClickHouse snapshot BEFORE the upgrade (migrations are ~irreversible) -------
# Opt-in: set LANGFUSE_CH_BACKUP_S3 in .env to a full S3/R2 URL prefix (bucket must exist), e.g.
#   LANGFUSE_CH_BACKUP_S3=https://<acct>.r2.cloudflarestorage.com/langfuse-ch-backups
# Reuses the event-upload R2 credentials. Non-fatal: a backup failure WARNS, it does not block.
CH_B="$(grep -E '^LANGFUSE_CH_BACKUP_S3=' .env | head -1 | cut -d= -f2- | awk '{print $1}')"
if [ -n "$CH_B" ]; then
  CH_USER="$(grep -E '^CLICKHOUSE_USER=' .env | head -1 | cut -d= -f2- | awk '{print $1}')"
  CH_PASS="$(grep -E '^CLICKHOUSE_PASSWORD=' .env | head -1 | cut -d= -f2-)"
  R2_KEY="$(grep -E '^LANGFUSE_S3_EVENT_UPLOAD_ACCESS_KEY_ID=' .env | head -1 | cut -d= -f2-)"
  R2_SEC="$(grep -E '^LANGFUSE_S3_EVENT_UPLOAD_SECRET_ACCESS_KEY=' .env | head -1 | cut -d= -f2-)"
  STAMP="$(date +%F-%H%M)"
  echo "💾 ClickHouse snapshot → ${CH_B}/${STAMP}"
  docker exec langfuse-clickhouse clickhouse-client --user "${CH_USER:-langfuse}" --password "$CH_PASS" \
    --query "BACKUP DATABASE default TO S3('${CH_B}/${STAMP}', '${R2_KEY}', '${R2_SEC}')" \
    && echo "✅ ClickHouse snapshot done" || echo "⚠ ClickHouse snapshot FAILED — continuing (you opted hands-off)"
else
  echo "ℹ LANGFUSE_CH_BACKUP_S3 not set → skipping ClickHouse snapshot (Postgres has the nightly dump; ClickHouse not covered)."
fi

check_health() {  # langfuse-web → healthy (compose healthcheck probes /api/public/health); ~120s
  local st
  for i in $(seq 1 40); do
    st="$(docker inspect --format '{{.State.Health.Status}}' langfuse-web 2>/dev/null || echo none)"
    [ "$st" = "healthy" ] && { echo "✅ langfuse-web healthy after ~$(( i * 3 ))s"; return 0; }
    sleep 3
  done
  echo "last health status: ${st:-unknown}"; return 1
}

echo "▶ recreating web+worker on the new image…"
"${COMPOSE[@]}" up -d
"${COMPOSE[@]}" ps
if check_health; then
  echo "🎉 updated to $(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "${WEB_IMG}:${TAG}" 2>/dev/null) and healthy"
  exit 0
fi

echo "❌ health gate FAILED after update. Diagnostics:"
docker logs langfuse-web --tail 80 2>&1 | sed 's/[A-Za-z0-9+/=]\{40,\}/<redacted>/g' || true

if [ -z "$PREV_WEB" ]; then echo "⚠ no previous image to roll back to — left as-is."; exit 1; fi
echo "↩ rolling back by digest: web=${PREV_WEB} worker=${PREV_WK}"
docker tag "$PREV_WEB" "${WEB_IMG}:${TAG}"
[ -n "$PREV_WK" ] && docker tag "$PREV_WK" "${WK_IMG}:${TAG}"
"${COMPOSE[@]}" up -d
if check_health; then
  echo "✅ rolled back to the previous image — service restored. The update FAILED (see above)."
  echo "⚠ NOTE: if the failed image had already applied a DB migration, the schema is NOT reverted — check manually / restore from backup."
else
  echo "🔥 ROLLBACK is ALSO unhealthy — manual intervention needed (likely a migration; restore from backup)."
fi
exit 1   # a failed update is always red, even if rollback restored service
