#!/usr/bin/env bash
# =====================================================================
# nightly_backup.sh - Logical PostgreSQL backup (pg_dump -Fc)
#   * Dumps microdw in custom compressed format (-Fc -Z 6)
#   * Verifies archive integrity with pg_restore --list
#   * Enforces 7-day retention on /backups/logical
#   * Logs result into etl.backup_log (monitored by Prometheus >26h alert)
# Run: docker compose exec db bash /microdw/backend/backup/nightly_backup.sh
# =====================================================================
set -euo pipefail

export PGUSER="${PGUSER:-$POSTGRES_USER}"
export PGDATABASE="${PGDATABASE:-$POSTGRES_DB}"
export PGOPTIONS='-c client_min_messages=warning'

BACKUP_DIR="/backups/logical"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
mkdir -p "$BACKUP_DIR"

TS="$(date -u +%Y%m%dT%H%M%SZ)"
STARTED="$(date -u +%Y-%m-%dT%H:%M:%S.%NZ)"
T0="$(date +%s)"
DUMP_FILE="${BACKUP_DIR}/microdw_${TS}.dump"
TMP_DUMP="${DUMP_FILE}.tmp"
TOC_FILE="${DUMP_FILE}.toc"
trap 'rm -f "$TMP_DUMP"' EXIT

log_backup() {
  local status="$1" verified="$2" size_b="$3" dur="$4" notes="$5"
  psql -X -q -v ON_ERROR_STOP=1 \
    -v btype="logical_pg_dump" -v fpath="$DUMP_FILE" -v sizeb="$size_b" \
    -v dur="$dur" -v status="$status" -v ver="$verified" -v started="$STARTED" -v notes="$notes" <<'SQL'
INSERT INTO etl.backup_log (backup_type, file_path, size_bytes, duration_s, status, verified, started_at, notes)
VALUES (:'btype', :'fpath', :'sizeb'::bigint, :'dur'::numeric, :'status', :'ver'::boolean, :'started'::timestamptz, :'notes');
SQL
}

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) Starting logical backup -> $DUMP_FILE"
if ! pg_dump -Fc -Z 6 --no-owner -f "$TMP_DUMP" "$PGDATABASE"; then
  DUR="$(( $(date +%s) - T0 ))"
  log_backup "FAILED" "false" "0" "$DUR" "pg_dump failed"
  echo "ALERT: pg_dump FAILED" >&2
  exit 1
fi

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) Verifying dump archive with pg_restore --list ..."
if ! pg_restore --list "$TMP_DUMP" > "$TOC_FILE"; then
  DUR="$(( $(date +%s) - T0 ))"
  SIZE_B="$(stat -c %s "$TMP_DUMP" 2>/dev/null || echo 0)"
  log_backup "FAILED" "false" "$SIZE_B" "$DUR" "pg_restore --list verification failed"
  echo "ALERT: pg_restore --list FAILED for $TMP_DUMP" >&2
  exit 1
fi

# Atomic publish only AFTER pg_restore --list succeeds so restore_drill.sh
# never picks up a partial dump if killed halfway.
mv "$TMP_DUMP" "$DUMP_FILE"

TOC_LINES="$(wc -l < "$TOC_FILE")"
SIZE_B="$(stat -c %s "$DUMP_FILE")"
DUR="$(( $(date +%s) - T0 ))"

# Enforce 7-day retention
DELETED="$(find "$BACKUP_DIR" -maxdepth 1 -type f \( -name 'microdw_*.dump' -o -name 'microdw_*.dump.toc' \) -mtime +"$RETENTION_DAYS" -print -delete | wc -l)"

log_backup "SUCCESS" "true" "$SIZE_B" "$DUR" "verified (${TOC_LINES} TOC lines); retention=${RETENTION_DAYS}d (pruned=${DELETED})"
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) OK: ${DUMP_FILE} (${SIZE_B} bytes, ${TOC_LINES} TOC entries, ${DUR}s, pruned=${DELETED})"
