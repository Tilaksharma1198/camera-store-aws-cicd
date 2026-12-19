#!/bin/bash
# health-check.sh — Verifies camera-store is responding correctly.
# Can be run on EC2 directly, or via SSM Run Command from GitHub Actions.
#
# Exit code: 0 = healthy, 1 = unhealthy

set -euo pipefail

APP_URL="http://localhost:3000"
MAX_RETRIES="${1:-3}"
RETRY_INTERVAL=5

log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"; }

check_endpoint() {
  local endpoint="$1"
  local expected_pattern="${2:-}"

  RESPONSE=$(curl -sf --max-time 10 "${APP_URL}${endpoint}" 2>/dev/null) || return 1
  if [ -n "$expected_pattern" ]; then
    echo "$RESPONSE" | grep -q "$expected_pattern" || return 1
  fi
  return 0
}

PASS=0
FAIL=0

for attempt in $(seq 1 "$MAX_RETRIES"); do
  log "Health check attempt $attempt/$MAX_RETRIES..."

  # 1. API health endpoint (checks DB connectivity)
  if check_endpoint "/api/health" '"status":"ok"'; then
    log "  /api/health → OK"
    PASS=$((PASS + 1))
  else
    log "  /api/health → FAIL"
    FAIL=$((FAIL + 1))
    sleep "$RETRY_INTERVAL"
    continue
  fi

  # 2. Static HTML serves correctly
  if check_endpoint "/" "LensStore"; then
    log "  / (HTML) → OK"
  else
    log "  / (HTML) → FAIL"
    FAIL=$((FAIL + 1))
    sleep "$RETRY_INTERVAL"
    continue
  fi

  # 3. Products API returns JSON array
  if check_endpoint "/api/products" '"id"'; then
    log "  /api/products → OK"
  else
    log "  /api/products → FAIL"
    FAIL=$((FAIL + 1))
    sleep "$RETRY_INTERVAL"
    continue
  fi

  log "All health checks PASSED."
  exit 0
done

log "Health checks FAILED after $MAX_RETRIES attempts (pass=$PASS fail=$FAIL)"
exit 1
