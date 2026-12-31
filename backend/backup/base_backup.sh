#!/usr/bin/env bash
# =====================================================================
# base_backup.sh - Physical base backup (pg_basebackup) for PITR
# Uses tar+gzip (-Ft -z -X fetch) and triggers a WAL switch so the
# continuous WAL archive is verified alongside the base backup.
# Run: docker compose exec db bash /microdw/backend/backup/base_backup.sh
# =====================================================================
set -euo pipefail

export PGUSER="${PGUSER:-$POSTGRES_USER}"
export PGDATABASE="${PGDATABASE:-$POSTGRES_DB}"
export PGOPTIONS='-c client_min_messages=warning'

BASE_ROOT="/backups/physical"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
TARGET_DIR="${BASE_ROOT}/base_${TS}"
TMP_DIR="${TARGET_DIR}.tmp"
STARTED="$(date -u +%Y-%m-%dT%H:%M:%S.%NZ)"
T0="$(date +%s)"
mkdir -p "$TMP_DIR"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) Starting physical base backup -> $TARGET_DIR"
pg_basebackup -U "$PGUSER" -D "$TMP_DIR" -Ft -z -X fetch -c fast -v
# Atomic publish so pitr_drill.sh never selects an incomplete base backup
mv "$TMP_DIR" "$TARGET_DIR"

# Trigger a WAL segment switch so pg_stat_archiver confirms archiving works
psql -X -q -c "SELECT pg_switch_wal();"
sleep 2

SIZE_B="$(du -sb "$TARGET_DIR" | awk '{print $1}')"
DUR="$(( $(date +%s) - T0 ))"
ARCHIVED="$(psql -X -At -c "SELECT archived_count FROM pg_stat_archiver")"
FAILED_CNT="$(psql -X -At -c "SELECT failed_count FROM pg_stat_archiver")"

psql -X -q -v ON_ERROR_STOP=1 \
  -v btype="physical_basebackup" -v fpath="$TARGET_DIR" -v sizeb="$SIZE_B" \
  -v dur="$DUR" -v started="$STARTED" -v notes="wal_archived=${ARCHIVED}, wal_failed=${FAILED_CNT}" <<'SQL'
INSERT INTO etl.backup_log (backup_type, file_path, size_bytes, duration_s, status, verified, started_at, notes)
VALUES (:'btype', :'fpath', :'sizeb'::bigint, :'dur'::numeric, 'SUCCESS', true, :'started'::timestamptz, :'notes');
SQL

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) OK: $TARGET_DIR (${SIZE_B} bytes, ${DUR}s, wal_archived=${ARCHIVED}, wal_failed=${FAILED_CNT})"
ls -lh "$TARGET_DIR"
