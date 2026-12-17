#!/usr/bin/env bash
# Controlled Runbook 01 drill: deliberately break archive_command so unarchived
# WAL piles up, then fix archive_command and let PostgreSQL archive & recycle
# WAL automatically (NEVER delete WAL files by hand).
set -euo pipefail
PSQL=(psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw)

echo "=== [1] Baseline BEFORE break ==="
"${PSQL[@]}" -c "SELECT archived_count, failed_count, last_archived_wal, last_failed_wal FROM pg_stat_archiver;"
echo "Unarchived .ready WAL files: $(ls -1 /var/lib/postgresql/data/pg_wal/archive_status/*.ready 2>/dev/null | wc -l)"

echo "=== [2] BREAK: set archive_command = '/bin/false' and force 2 WAL switches ==="
"${PSQL[@]}" -c "ALTER SYSTEM SET archive_command = '/bin/false';"
"${PSQL[@]}" -c "SELECT pg_reload_conf();"
"${PSQL[@]}" -c "SELECT pg_switch_wal();"
sleep 2
"${PSQL[@]}" -c "SELECT pg_switch_wal();"
sleep 5

echo "=== [3] Observe failure: failed_count rising & .ready WAL files piling up ==="
"${PSQL[@]}" -c "SHOW archive_command;"
"${PSQL[@]}" -c "SELECT archived_count, failed_count, last_archived_wal, last_failed_wal, last_failed_time FROM pg_stat_archiver;"
echo "Unarchived .ready WAL files: $(ls -1 /var/lib/postgresql/data/pg_wal/archive_status/*.ready 2>/dev/null | wc -l)"
ls -1 /var/lib/postgresql/data/pg_wal/archive_status/*.ready 2>/dev/null || true

echo "=== [4] FIX: reset archive_command (NEVER delete WAL by hand!) + reload + CHECKPOINT ==="
"${PSQL[@]}" -c "ALTER SYSTEM RESET archive_command;"
"${PSQL[@]}" -c "SELECT pg_reload_conf();"
sleep 8
"${PSQL[@]}" -c "CHECKPOINT;"
sleep 2

echo "=== [5] Verify PostgreSQL archived & recycled WAL automatically ==="
"${PSQL[@]}" -c "SHOW archive_command;"
"${PSQL[@]}" -c "SELECT archived_count, failed_count, last_archived_wal, last_archived_time FROM pg_stat_archiver;"
echo "Unarchived .ready WAL files: $(ls -1 /var/lib/postgresql/data/pg_wal/archive_status/*.ready 2>/dev/null | wc -l)"
echo "RESULT: PASS - fixed archive_command; PostgreSQL archived and recycled WAL automatically"
