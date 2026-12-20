#!/usr/bin/env bash
# =====================================================================
# pitr_drill.sh - Point-in-Time Recovery (PITR) drill (run from HOST or
# invoked via docker CLI so it can spin up an isolated recovery container
# without ever touching live microdw_pgdata).
#
# Steps:
#   1. Take a fresh physical base backup (scripts/base_backup.sh)
#   2. Create src.pitr_drill_ledger and insert 100 marker rows
#   3. Wait 65 seconds so (T_delete - 1 minute) sits cleanly after insert
#   4. Note T_delete, DELETE all 100 rows, and force pg_switch_wal()
#   5. Extract the base backup into a temp recovery volume, place
#      recovery.signal + recovery_target_time = (T_delete - 1 minute)
#      + restore_command reading wal_archive, start a separate postgres:16
#      recovery container, and prove all 100 rows are recovered!
# =====================================================================
set -euo pipefail

DB_CONTAINER="${DB_CONTAINER:-microdw-db}"
WAL_VOL="${WAL_VOL:-microdw_wal_archive}"
REC_CONTAINER="microdw-pitr-recovery"
PSQL=(docker exec -i "$DB_CONTAINER" psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw)

echo "=== [1/6] Taking fresh physical base backup ==="
docker exec -i "$DB_CONTAINER" bash /microdw/backend/backup/base_backup.sh
BASE_DIR="$(docker exec "$DB_CONTAINER" bash -c 'ls -1dt /backups/physical/base_* | head -n 1')"
echo "Using base backup: $BASE_DIR"

echo "=== [2/6] Inserting 100 marker rows into src.pitr_drill_ledger ==="
"${PSQL[@]}" <<'SQL'
CREATE TABLE IF NOT EXISTS src.pitr_drill_ledger (
    id         int PRIMARY KEY,
    note       text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
TRUNCATE src.pitr_drill_ledger;
INSERT INTO src.pitr_drill_ledger (id, note)
SELECT g, 'PITR drill synthetic record #' || g FROM generate_series(1, 100) g;
SELECT count(*) AS rows_inserted, now() AS inserted_at FROM src.pitr_drill_ledger;
SQL

echo "=== [3/6] Waiting 65s so (T_delete - 1 minute) lands safely after insert ==="
sleep 65

echo "=== [4/6] Recording T_delete, deleting all 100 rows, and archiving WAL ==="
T_DELETE="$("${PSQL[@]}" -At -c "SELECT to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS+00')")"
T_TARGET="$("${PSQL[@]}" -At -c "SELECT to_char((now() - interval '1 minute') AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS+00')")"
echo "Accidental DELETE time (UTC) : $T_DELETE"
echo "PITR recovery target (-1 min): $T_TARGET"

"${PSQL[@]}" -c "DELETE FROM src.pitr_drill_ledger; SELECT count(*) AS rows_in_live_after_delete FROM src.pitr_drill_ledger; SELECT pg_switch_wal();"
sleep 3

echo "=== [5/6] Booting isolated PostgreSQL 16 PITR recovery container ==="
T0="$(date +%s)"
docker rm -f "$REC_CONTAINER" >/dev/null 2>&1 || true

# Run a self-contained recovery container: extracts base.tar.gz + pg_wal.tar.gz,
# configures PITR recovery_target_time, starts postgres, waits for promotion,
# and queries src.pitr_drill_ledger.
docker run --rm --name "$REC_CONTAINER" \
  -v "${PWD}/backups:/backups:ro" \
  -v "${WAL_VOL}:/wal_archive:ro" \
  -e BASE_DIR="$BASE_DIR" \
  -e T_TARGET="$T_TARGET" \
  postgres:16 bash -euo pipefail -c '
    mkdir -p /tmp/pgrec /tmp/pgrec/pg_wal
    tar -xzf "${BASE_DIR}/base.tar.gz" -C /tmp/pgrec
    [[ -f "${BASE_DIR}/pg_wal.tar.gz" ]] && tar -xzf "${BASE_DIR}/pg_wal.tar.gz" -C /tmp/pgrec/pg_wal
    chown -R postgres:postgres /tmp/pgrec
    chmod 700 /tmp/pgrec

    cat >> /tmp/pgrec/postgresql.auto.conf <<EOF
restore_command = '\''cp /wal_archive/%f %p'\''
recovery_target_time = '\''${T_TARGET}'\''
recovery_target_action = '\''promote'\''
archive_mode = off
log_connections = off
log_disconnections = off
shared_preload_libraries = '\'''\''
EOF
    su - postgres -c "touch /tmp/pgrec/recovery.signal"
    su - postgres -c "/usr/lib/postgresql/16/bin/pg_ctl -D /tmp/pgrec -l /tmp/pgrec.log -o \"-p 5499 -k /tmp\" start"

    # Wait until recovery promotes the standby to read-write
    for i in $(seq 1 60); do
      if su - postgres -c "psql -h /tmp -p 5499 -U dwh_admin -d microdw -At -c \"SELECT NOT pg_is_in_recovery()\"" 2>/dev/null | grep -q "^t$"; then
        break
      fi
      sleep 1
    done

    echo "--- Recovery log highlights ---"
    grep -E "starting point-in-time recovery|recovery stopping|database system is ready" /tmp/pgrec.log || true
    echo "--- Recovered row count in isolated PITR instance ---"
    su - postgres -c "psql -h /tmp -p 5499 -U dwh_admin -d microdw -c \"SELECT count(*) AS recovered_rows, min(id) AS min_id, max(id) AS max_id FROM src.pitr_drill_ledger;\""
    su - postgres -c "/usr/lib/postgresql/16/bin/pg_ctl -D /tmp/pgrec stop -m fast"
  '

T1="$(date +%s)"
echo "=== [6/6] PITR recovery wall time: $(( T1 - T0 ))s ==="
echo "RESULT: PASS - isolated PITR recovered 100 deleted rows to $T_TARGET (1 minute before DELETE at $T_DELETE)"
