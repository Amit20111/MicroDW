#!/usr/bin/env bash
# =====================================================================
# run_etl.sh - MicroDW incremental ETL wrapper
#
#   docker compose exec db bash /microdw/scripts/run_etl.sh        (manual)
#   cron in the etl-cron container runs it nightly                 (scheduled)
#
# Order: branches -> products -> members -> loans -> repayments -> savings
#        -> snapshot -> DQ checks -> mart refresh (gated by DQ).
# Each CALL is its own transaction. If one fails:
#   * PostgreSQL rolls back that procedure's data, its watermark move AND
#     its own etl.run_log row (they were all in the same transaction);
#   * so THIS script writes the FAILED row from a new connection, prints
#     an ALERT line and stops (later steps depend on earlier ones).
# Exit codes: 0 = success, 1 = ETL step failed, 2 = marts skipped by DQ gate,
#             3 = another run is already in progress.
# Connection settings come from the standard PG* / POSTGRES_* env vars.
# =====================================================================
set -uo pipefail     # no -e: failures are handled explicitly below

export PGUSER="${PGUSER:-$POSTGRES_USER}"
export PGDATABASE="${PGDATABASE:-$POSTGRES_DB}"
export PGOPTIONS='-c client_min_messages=warning'
PSQL=(psql -X -q -v ON_ERROR_STOP=1)
BATCH="${BATCH_ID:-etl_$(date -u +%Y%m%dT%H%M%SZ)}"

# One run at a time: a second concurrent run exits instead of racing.
exec 9>/tmp/microdw_etl.lock
if ! flock -n 9; then
  echo "ALERT: another ETL run is in progress - exiting"; exit 3
fi

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) [$BATCH] $*"; }

# Write a FAILED row in a NEW session (the failed transaction is gone).
# psql variables (:'name') quote the error text safely; -c does not
# expand variables, so the SQL comes in on stdin.
log_failure() {
  local proc="$1" started="$2" err="$3"
  "${PSQL[@]}" -v batch="$BATCH" -v proc="$proc" -v started="$started" -v msg="$err" <<'SQL'
INSERT INTO etl.run_log (batch_id, proc_name, status, started_at, finished_at, duration_ms, message)
VALUES (:'batch', :'proc', 'FAILED', :'started'::timestamptz, clock_timestamp(),
        round((extract(epoch FROM clock_timestamp() - :'started'::timestamptz) * 1000)::numeric, 1),
        left(:'msg', 2000));
SQL
}

run_step() {
  local proc="$1"; shift
  local call="CALL ${proc}('${BATCH}'$*)"
  local started err
  started="$(date -u +%Y-%m-%dT%H:%M:%S.%NZ)"
  log "start $proc"
  if err="$("${PSQL[@]}" -c "$call" 2>&1)"; then
    log "ok    $proc"
  else
    log_failure "$proc" "$started" "$err"
    echo "ALERT: MicroDW ETL step $proc FAILED in batch $BATCH: $(echo "$err" | tr '\n' ' ' | cut -c1-300)"
    exit 1
  fi
}

log "ETL batch start"
run_step etl.load_branches
run_step etl.load_products
run_step etl.load_members
run_step etl.load_loans
run_step etl.load_repayments "${REPAY_TEST_SLEEP:+, $REPAY_TEST_SLEEP}"
run_step etl.load_savings
run_step etl.load_snapshot
run_step dq.run_checks

# Mart refresh decides for itself (gate inside the procedure); we read
# back its status to raise the alert and set the exit code.
run_step etl.refresh_marts
status="$("${PSQL[@]}" -At -c "SELECT status FROM etl.run_log WHERE batch_id='${BATCH}' AND proc_name='etl.refresh_marts' ORDER BY run_id DESC LIMIT 1")"
if [[ "$status" == "SKIPPED" ]]; then
  echo "ALERT: MicroDW mart refresh SKIPPED in batch $BATCH - critical DQ check failed:"
  "${PSQL[@]}" -c "SELECT check_no, check_name, failing_count, details FROM dq.check_result
                   WHERE batch_id='${BATCH}' AND severity='CRITICAL' AND status='FAIL' ORDER BY check_no"
  exit 2
fi

"${PSQL[@]}" -c "SELECT proc_name, status, rows_read, rows_inserted, rows_updated, duration_ms, message
                 FROM etl.run_log WHERE batch_id='${BATCH}' ORDER BY run_id"
log "ETL batch complete"
