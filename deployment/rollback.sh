#!/bin/bash
# rollback.sh — Reverts to the previous successful release.
# Runs ON EC2 — triggered automatically on deploy failure, or manually via SSM.
#
# Usage: rollback.sh [release-dir]
# Without argument: reverts to symlink at /opt/camera-store/previous
# With argument:    reverts to the specified release directory

set -euo pipefail

APP_DIR="/opt/camera-store"
APP_USER="csapp"
CURRENT_LINK="$APP_DIR/current"
BACKUP_LINK="$APP_DIR/previous"

log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"; }
die() { log "ERROR: $*"; exit 1; }

log "=== camera-store rollback START ==="

TARGET_RELEASE="${1:-}"

if [ -n "$TARGET_RELEASE" ]; then
  [ -d "$TARGET_RELEASE" ] || die "Specified release not found: $TARGET_RELEASE"
elif [ -L "$BACKUP_LINK" ]; then
  TARGET_RELEASE=$(readlink "$BACKUP_LINK")
  [ -d "$TARGET_RELEASE" ] || die "Previous release directory no longer exists: $TARGET_RELEASE"
else
  # List available releases and pick the second-most-recent
  RELEASES=($(ls -dt "$APP_DIR/releases/"*/ 2>/dev/null))
  if [ "${#RELEASES[@]}" -lt 2 ]; then
    die "No previous release available for rollback"
  fi
  TARGET_RELEASE="${RELEASES[1]%/}"
fi

log "Rolling back to: $TARGET_RELEASE"

CURRENT_RELEASE=$(readlink "$CURRENT_LINK" 2>/dev/null || echo "none")
log "Current release: $CURRENT_RELEASE"

# Swap the symlink atomically
ln -sfn "$TARGET_RELEASE" "$CURRENT_LINK"
chown -h "$APP_USER":"$APP_USER" "$CURRENT_LINK"

log "Restarting service..."
systemctl restart camera-store || die "Service restart failed during rollback"

# Health check
log "Verifying rollback health..."
HEALTH_OK=false
for i in $(seq 1 12); do
  RESPONSE=$(curl -sf --max-time 5 http://localhost:3000/api/health 2>/dev/null || echo "")
  if echo "$RESPONSE" | grep -q '"status":"ok"'; then
    HEALTH_OK=true
    log "Rollback health check passed at attempt $i."
    break
  fi
  sleep 5
done

[ "$HEALTH_OK" = "true" ] || die "Service unhealthy after rollback — MANUAL INTERVENTION REQUIRED"

log "=== camera-store rollback SUCCESS ==="
log "Active release: $TARGET_RELEASE"
