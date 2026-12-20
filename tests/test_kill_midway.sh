#!/usr/bin/env bash
# =====================================================================
# test_kill_midway.sh - proves a job killed halfway leaves nothing half-loaded
# and that the wrapper still logs the FAILED row.
#   1. record 300 new payments in src (pending changes)
#   2. fingerprint fact_repayment + read the src.repayment watermark
#   3. start run_etl.sh with the test hook REPAY_TEST_SLEEP=30: the
#      repayment upsert writes its rows, then pauses BEFORE commit
#   4. while it pauses, kill the backend with pg_terminate_backend
#   5. verify: fact_repayment fingerprint and watermark unchanged (the
#      upsert was rolled back), FAILED row present (written by the wrapper)
#   6. recovery: a normal rerun loads the 300 payments exactly once
# Run: docker compose exec db bash /microdw/tests/test_kill_midway.sh
# =====================================================================
set -uo pipefail
export PGUSER="${PGUSER:-$POSTGRES_USER}" PGDATABASE="${PGDATABASE:-$POSTGRES_DB}"
export PGOPTIONS='-c client_min_messages=warning'
PSQL=(psql -X -v ON_ERROR_STOP=1)
cd /microdw
TS="$(date -u +%Y%m%dT%H%M%SZ)"
FP_SQL="SELECT count(*), sum(hashtextextended((to_jsonb(t) - 'loaded_at')::text, 0)::numeric) FROM core.fact_repayment t"
WM_SQL="SELECT last_value FROM etl.watermark WHERE source_table='src.repayment'"

echo "== 1. Pending change: 300 overdue instalments paid today in src =="
"${PSQL[@]}" -q <<'SQL'
BEGIN;
CREATE TEMP TABLE k ON COMMIT DROP AS
SELECT r.loan_id, r.instalment_no FROM src.repayment r JOIN src.loan l USING (loan_id)
WHERE l.status = 'ACTIVE' AND r.paid_date IS NULL AND r.due_date < current_date
  AND r.instalment_no < l.term_weeks
ORDER BY r.loan_id, r.instalment_no LIMIT 300;
UPDATE src.repayment r SET paid_amount = r.due_amount, paid_date = current_date, updated_at = now()
FROM k WHERE r.loan_id = k.loan_id AND r.instalment_no = k.instalment_no;
COMMIT;
SQL

echo "== 2. State before =="
before_fp="$("${PSQL[@]}" -At -c "$FP_SQL")";  before_wm="$("${PSQL[@]}" -At -c "$WM_SQL")"
echo "fact_repayment (count|fingerprint): $before_fp"
echo "src.repayment watermark: $before_wm"

echo "== 3. Start ETL with a 30 s pause inside load_repayments (before commit) =="
BATCH="kill_$TS"
BATCH_ID="$BATCH" REPAY_TEST_SLEEP=30 bash backend/etl/run_etl.sh > /tmp/kill_etl.out 2>&1 &
etl_pid=$!

# Wait until the repayment load is sleeping inside its transaction
pid=""
for i in $(seq 1 120); do
  pid="$("${PSQL[@]}" -At -c "SELECT pid FROM pg_stat_activity
                               WHERE query LIKE 'CALL etl.load_repayments%' AND wait_event = 'PgSleep' LIMIT 1")"
  [[ -n "$pid" ]] && break
  sleep 1
done
[[ -z "$pid" ]] && { echo "RESULT: FAIL - load_repayments never reached the pause"; cat /tmp/kill_etl.out; exit 1; }

echo "Uncommitted rows written by the paused job (seen from inside it, invisible to others):"
"${PSQL[@]}" -At -c "SELECT 'backend pid=' || pid || ', xact age=' || (now() - xact_start)::text || ', state=' || state
                     FROM pg_stat_activity WHERE pid = $pid"

echo "== 4. Kill it (pg_terminate_backend) =="
"${PSQL[@]}" -At -c "SELECT pg_terminate_backend($pid)"
wait "$etl_pid"; rc=$?
echo "--- wrapper output (exit code $rc) ---"; cat /tmp/kill_etl.out; echo "---"

echo "== 5. State after kill =="
after_fp="$("${PSQL[@]}" -At -c "$FP_SQL")";  after_wm="$("${PSQL[@]}" -At -c "$WM_SQL")"
echo "fact_repayment (count|fingerprint): $after_fp"
echo "src.repayment watermark: $after_wm"
"${PSQL[@]}" -c "SELECT run_id, proc_name, status, rows_read, rows_inserted, rows_updated, left(message, 90) AS message
                 FROM etl.run_log WHERE batch_id = '$BATCH' ORDER BY run_id"
failed="$("${PSQL[@]}" -At -c "SELECT count(*) FROM etl.run_log WHERE batch_id='$BATCH'
                               AND proc_name='etl.load_repayments' AND status='FAILED'")"
success="$("${PSQL[@]}" -At -c "SELECT count(*) FROM etl.run_log WHERE batch_id='$BATCH'
                                AND proc_name='etl.load_repayments' AND status='SUCCESS'")"

ok=1
[[ "$before_fp" == "$after_fp" ]] || { echo "CHECK FAIL: fact_repayment changed"; ok=0; }
[[ "$before_wm" == "$after_wm" ]] || { echo "CHECK FAIL: watermark moved"; ok=0; }
[[ "$failed" == "1" && "$success" == "0" ]] || { echo "CHECK FAIL: FAILED row missing or SUCCESS present"; ok=0; }
[[ "$rc" == "1" ]] || { echo "CHECK FAIL: wrapper exit code $rc (expected 1)"; ok=0; }
grep -q '^ALERT:' /tmp/kill_etl.out || { echo "CHECK FAIL: no ALERT line"; ok=0; }

echo "== 6. Recovery: normal rerun picks the 300 payments up exactly once =="
BATCH_ID="recover_$TS" bash backend/etl/run_etl.sh > /tmp/recover.out 2>&1; echo "rerun exit code: $?"
"${PSQL[@]}" -c "SELECT proc_name, status, rows_read, rows_inserted, rows_updated FROM etl.run_log
                 WHERE batch_id = 'recover_$TS' AND proc_name = 'etl.load_repayments'"
recovered="$("${PSQL[@]}" -At -c "SELECT rows_updated FROM etl.run_log WHERE batch_id='recover_$TS'
                                  AND proc_name='etl.load_repayments'")"
[[ "$recovered" == "300" ]] || { echo "CHECK FAIL: recovery updated $recovered rows (expected 300)"; ok=0; }

if [[ $ok == 1 ]]; then
  echo "RESULT: PASS - killed job left fact_repayment and watermark untouched, FAILED row logged by wrapper, rerun recovered 300 rows"
else
  echo "RESULT: FAIL"; exit 1
fi
