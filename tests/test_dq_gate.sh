#!/usr/bin/env bash
# =====================================================================
# test_dq_gate.sh - proves a CRITICAL DQ failure blocks the mart refresh.
# Scenario: a new loan and its schedule arrive in src, but only the
# repayment feed is loaded (the loan feed is "late"). The repayments cannot
# get keys, so src and warehouse row counts disagree -> CRITICAL check 3
# fails -> etl.refresh_marts logs SKIPPED and raises an ALERT.
# Everything runs inside ONE transaction that is ROLLED BACK at the end,
# so the test leaves no trace in src, core or the logs.
# Run: docker compose exec db bash /microdw/tests/test_dq_gate.sh
# =====================================================================
set -euo pipefail
export PGUSER="${PGUSER:-$POSTGRES_USER}" PGDATABASE="${PGDATABASE:-$POSTGRES_DB}"
psql -X -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
-- A late-arriving loan: present in src, not yet loaded into core
INSERT INTO src.loan (loan_id, loan_code, member_id, branch_id, product_id, loan_cycle, purpose, principal,
                      interest_amount, total_repayable, term_weeks, disbursement_date, first_due_date,
                      maturity_date, status, outstanding_balance, updated_at)
SELECT max(loan_id) + 1, 'LGATETEST', 1, 1, 1, 1, 'Small trade', 10000, 288.46, 10288.46, 12,
       current_date, current_date + 7, current_date + 84, 'ACTIVE', 10288.46, now()
FROM src.loan;
INSERT INTO src.repayment (loan_id, instalment_no, due_date, due_amount, updated_at)
SELECT (SELECT max(loan_id) FROM src.loan), n, current_date + 7 * n, 857.37, now()
FROM generate_series(1, 12) n;

-- Load ONLY repayments (loan feed late), then run DQ and the gate
CALL etl.load_repayments('gate_test');
CALL dq.run_checks('gate_test');
CALL etl.refresh_marts('gate_test');

\echo '--- CRITICAL failures in this batch ---'
SELECT check_no, check_name, status, failing_count, details
FROM dq.check_result WHERE batch_id = 'gate_test' AND severity = 'CRITICAL' AND status = 'FAIL';
\echo '--- run log for this batch ---'
SELECT proc_name, status, rows_read, rows_inserted, rows_updated, message
FROM etl.run_log WHERE batch_id = 'gate_test' ORDER BY run_id;
SELECT CASE WHEN EXISTS (SELECT 1 FROM etl.run_log WHERE batch_id = 'gate_test'
                         AND proc_name = 'etl.refresh_marts' AND status = 'SKIPPED')
            THEN 'RESULT: PASS - critical DQ failure blocked the mart refresh'
            ELSE 'RESULT: FAIL - marts were not blocked' END AS result;
ROLLBACK;   -- leave no trace
SQL
