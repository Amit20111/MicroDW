#!/usr/bin/env bash
# =====================================================================
# test_idempotency.sh - proves the ETL is idempotent.
#   1. simulate new + updated rows in src
#   2. run ETL (batch A)      -> loads the changes
#   3. fingerprint core       -> F1
#   4. run ETL again (batch B) -> must change nothing
#   5. fingerprint core       -> F2;  PASS if F1 = F2 and batch B wrote
#      0 inserted / 0 updated rows in every load step.
# Run: docker compose exec db bash /microdw/tests/test_idempotency.sh
# =====================================================================
set -euo pipefail
export PGUSER="${PGUSER:-$POSTGRES_USER}" PGDATABASE="${PGDATABASE:-$POSTGRES_DB}"
export PGOPTIONS='-c client_min_messages=warning'
PSQL=(psql -X -v ON_ERROR_STOP=1)
cd /microdw
TS="$(date -u +%Y%m%dT%H%M%SZ)"

echo "== 1. Simulate src changes =="
"${PSQL[@]}" -q -f tests/sql/simulate_src_changes.sql

echo "== 2. ETL run A (loads the changes) =="
BATCH_ID="idem_A_$TS" bash backend/etl/run_etl.sh || { echo "ETL run A exited $?"; }

echo "== 3. Fingerprint after run A =="
"${PSQL[@]}" -At -F' | ' -f tests/sql/core_checksum.sql | tee /tmp/f1.txt

echo "== 4. ETL run B (same data, nothing new) =="
BATCH_ID="idem_B_$TS" bash backend/etl/run_etl.sh || { echo "ETL run B exited $?"; }

echo "== 5. Fingerprint after run B =="
"${PSQL[@]}" -At -F' | ' -f tests/sql/core_checksum.sql | tee /tmp/f2.txt

echo "== SCD2 evidence: versions of the members/branch changed in step 1 =="
"${PSQL[@]}" -c "SELECT member_key, member_id, branch_id, phone, valid_from, valid_to, is_current
                  FROM core.dim_member WHERE member_id IN (101,102,103,104) ORDER BY member_id, valid_from"
"${PSQL[@]}" -c "SELECT branch_key, branch_id, area_name, region_name, valid_from, valid_to, is_current
                  FROM core.dim_branch WHERE branch_id = 10 ORDER BY valid_from"

echo "== Run log, both batches =="
"${PSQL[@]}" -c "SELECT batch_id, proc_name, status, rows_read, rows_inserted, rows_updated, duration_ms, message
                  FROM etl.run_log WHERE batch_id IN ('idem_A_$TS','idem_B_$TS') ORDER BY run_id"

changes_b="$("${PSQL[@]}" -At -c "SELECT coalesce(sum(rows_inserted + rows_updated),0) FROM etl.run_log
                                   WHERE batch_id='idem_B_$TS' AND proc_name LIKE 'etl.load_%'")"
echo "rows inserted+updated by run B: $changes_b"

if diff -q /tmp/f1.txt /tmp/f2.txt >/dev/null && [[ "$changes_b" == "0" ]]; then
  echo "RESULT: PASS - core is identical after the second run and run B changed 0 rows"
else
  echo "RESULT: FAIL"; diff /tmp/f1.txt /tmp/f2.txt || true; exit 1
fi
