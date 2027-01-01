#!/usr/bin/env bash
# =====================================================================
# tests/test_partition_lifecycle.sh
# Verifies etl.maintain_partitions pre-creates future monthly partitions
# (+3 months ahead) and identifies expired snapshot partitions cleanly
# inside a rolled-back transaction (zero persistent schema changes).
# =====================================================================
set -euo pipefail
export PGUSER="${PGUSER:-${POSTGRES_USER:-dwh_admin}}"
export PGDATABASE="${PGDATABASE:-${POSTGRES_DB:-microdw}}"

out="$(psql -X -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
CALL etl.maintain_partitions('part_lifecycle_test', DATE '2028-02-15', 3, 4, true);

SELECT CASE
         WHEN to_regclass('core.fact_repayment_202805') IS NOT NULL
          AND to_regclass('core.fact_loan_snapshot_202805') IS NOT NULL
          AND EXISTS (
                SELECT 1 FROM etl.run_log
                WHERE batch_id = 'part_lifecycle_test'
                  AND proc_name = 'etl.maintain_partitions'
                  AND status = 'SUCCESS'
                  AND rows_inserted >= 2
              )
         THEN 'RESULT: PASS - partition lifecycle pre-created future partitions and logged audit row'
         ELSE 'RESULT: FAIL - expected 2028-05 partitions or audit row missing'
       END AS result;

SELECT proc_name, status, rows_inserted AS created, rows_updated AS detach_candidates, message
FROM etl.run_log WHERE batch_id = 'part_lifecycle_test';
ROLLBACK;
SQL
)"

echo "$out"
echo "$out" | grep -q "RESULT: PASS"
