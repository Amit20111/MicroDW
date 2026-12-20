#!/usr/bin/env bash
# Inner recovery script executed inside a temporary postgres:16 container
# for Point-in-Time Recovery (PITR) verification without touching live pgdata.
set -euo pipefail

mkdir -p /tmp/pgrec /tmp/pgrec/pg_wal
tar -xzf "${BASE_DIR}/base.tar.gz" -C /tmp/pgrec
[[ -f "${BASE_DIR}/pg_wal.tar.gz" ]] && tar -xzf "${BASE_DIR}/pg_wal.tar.gz" -C /tmp/pgrec/pg_wal
chown -R postgres:postgres /tmp/pgrec
chmod 700 /tmp/pgrec

cat >> /tmp/pgrec/postgresql.auto.conf <<EOF
restore_command = 'cp /wal_archive/%f %p'
recovery_target_time = '${T_TARGET}'
recovery_target_action = 'promote'
archive_mode = off
log_connections = off
log_disconnections = off
shared_preload_libraries = ''
EOF

su - postgres -c "touch /tmp/pgrec/recovery.signal"
su - postgres -c "/usr/lib/postgresql/16/bin/pg_ctl -D /tmp/pgrec -l /tmp/pgrec.log -o '-p 5499 -k /tmp' start"

for i in $(seq 1 90); do
  if su - postgres -c "psql -h /tmp -p 5499 -U dwh_admin -d microdw -At -c 'SELECT NOT pg_is_in_recovery()'" 2>/dev/null | grep -q '^t$'; then
    break
  fi
  sleep 1
done

echo "--- Recovery log highlights ---"
grep -E "starting point-in-time recovery|restored log file|recovery stopping|database system is ready" /tmp/pgrec.log || tail -n 30 /tmp/pgrec.log
echo "--- Recovered row count in isolated PITR instance ---"
su - postgres -c "psql -h /tmp -p 5499 -U dwh_admin -d microdw -c 'SELECT count(*) AS recovered_rows, min(id) AS min_id, max(id) AS max_id, min(created_at) AS min_ts FROM src.pitr_drill_ledger;'"
su - postgres -c "/usr/lib/postgresql/16/bin/pg_ctl -D /tmp/pgrec stop -m fast"
