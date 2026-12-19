#!/bin/bash
# deploy.sh — Runs ON EC2 via AWS SSM Run Command.
# Downloads the application artifact from S3, deploys it, verifies health.
# Triggered by the GitHub Actions application pipeline.
#
# Usage: deploy.sh <s3-artifact-uri> <git-sha>
# Example: deploy.sh s3://bucket/artifacts/prod/camera-store-abc123.tar.gz abc12345

set -euo pipefail

ARTIFACT_URI="${1:?Usage: deploy.sh <s3-artifact-uri> <git-sha>}"
GIT_SHA="${2:?Usage: deploy.sh <s3-artifact-uri> <git-sha>}"

APP_DIR="/opt/camera-store"
APP_USER="csapp"
DEPLOY_TIMESTAMP=$(date +%Y%m%d%H%M%S)
RELEASE_DIR="$APP_DIR/releases/$DEPLOY_TIMESTAMP"
CURRENT_LINK="$APP_DIR/current"
BACKUP_LINK="$APP_DIR/previous"
WORK_DIR="/tmp/deploy-$DEPLOY_TIMESTAMP"

log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"; }
die() { log "ERROR: $*"; exit 1; }

log "=== camera-store deployment START ==="
log "Artifact: $ARTIFACT_URI"
log "Git SHA:  $GIT_SHA"
log "Release:  $DEPLOY_TIMESTAMP"

# ─── 1. Download artifact from S3 ────────────────────────────────────────────
mkdir -p "$WORK_DIR"
ARTIFACT_FILENAME=$(basename "$ARTIFACT_URI")

log "Downloading artifact..."
aws s3 cp "$ARTIFACT_URI" "$WORK_DIR/$ARTIFACT_FILENAME" \
  --no-progress \
  || die "Failed to download artifact from $ARTIFACT_URI"

log "Downloading checksum..."
aws s3 cp "${ARTIFACT_URI}.sha256" "$WORK_DIR/${ARTIFACT_FILENAME}.sha256" \
  || die "Failed to download artifact checksum"

# ─── 2. Verify artifact integrity ─────────────────────────────────────────────
log "Verifying artifact integrity..."
cd "$WORK_DIR"
sha256sum --check "${ARTIFACT_FILENAME}.sha256" \
  || die "Artifact integrity check FAILED — possible tampering detected"
log "Integrity check passed."

# ─── 3. Prepare release directory ────────────────────────────────────────────
mkdir -p "$RELEASE_DIR"

log "Extracting artifact to $RELEASE_DIR..."
tar -xzf "$WORK_DIR/$ARTIFACT_FILENAME" -C "$RELEASE_DIR" \
  || die "Failed to extract artifact"

# ─── 4. Install production dependencies ───────────────────────────────────────
log "Installing production Node.js dependencies..."
cd "$RELEASE_DIR"
npm ci --omit=dev --no-audit --no-fund \
  || die "npm ci failed"

# ─── 5. Copy .env from app home (populated from SSM at boot and on each deploy)
cp "$APP_DIR/.env" "$RELEASE_DIR/.env" \
  || die "Failed to copy .env — ensure it exists in $APP_DIR"

# ─── 6. Apply database migrations (idempotent) ───────────────────────────────
log "Applying database migrations..."
source "$RELEASE_DIR/.env"  # loads DATABASE_URL

for migration in "$RELEASE_DIR/migrations/"*.sql; do
  [ -f "$migration" ] || continue
  MIGRATION_NAME=$(basename "$migration")
  log "  Migration: $MIGRATION_NAME"
  psql "$DATABASE_URL" -f "$migration" \
    || die "Migration failed: $MIGRATION_NAME"
done

log "Migrations applied."

# ─── 7. Store previous release pointer for rollback ──────────────────────────
if [ -L "$CURRENT_LINK" ]; then
  PREV_RELEASE=$(readlink "$CURRENT_LINK")
  ln -sfn "$PREV_RELEASE" "$BACKUP_LINK"
  log "Previous release saved for rollback: $PREV_RELEASE"
fi

# ─── 8. Atomic symlink swap — minimises downtime ─────────────────────────────
log "Swapping symlink to new release..."
ln -sfn "$RELEASE_DIR" "$CURRENT_LINK"
chown -h "$APP_USER":"$APP_USER" "$CURRENT_LINK"

# ─── 9. Restart the application service ──────────────────────────────────────
log "Restarting camera-store service..."
systemctl restart camera-store \
  || die "Service restart failed"

# ─── 10. Health check (up to 60s) ────────────────────────────────────────────
log "Waiting for application to be healthy..."
HEALTH_OK=false
for i in $(seq 1 12); do
  RESPONSE=$(curl -sf --max-time 5 http://localhost:3000/api/health 2>/dev/null || echo "")
  if echo "$RESPONSE" | grep -q '"status":"ok"'; then
    HEALTH_OK=true
    log "Health check passed at attempt $i."
    break
  fi
  log "Health check attempt $i/12 — waiting 5s..."
  sleep 5
done

if [ "$HEALTH_OK" != "true" ]; then
  log "Health check FAILED after 60s. Initiating automatic rollback..."
  "$APP_DIR/deployment/rollback.sh" \
    || log "WARNING: Rollback also failed — manual intervention required"
  die "Deployment health check failed — rolled back to previous release"
fi

# ─── 11. Cleanup old releases (keep last 5) ──────────────────────────────────
log "Cleaning up old releases..."
ls -dt "$APP_DIR/releases/"*/ 2>/dev/null | tail -n +6 | xargs rm -rf || true

# ─── 12. Record deployment metadata ──────────────────────────────────────────
cat > "$APP_DIR/last-deployment.json" <<JSON
{
  "deployed_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "git_sha": "$GIT_SHA",
  "artifact": "$(basename $ARTIFACT_URI)",
  "release_dir": "$RELEASE_DIR"
}
JSON

log "=== camera-store deployment SUCCESS ==="
log "Release: $RELEASE_DIR"
log "SHA: $GIT_SHA"
