-- =====================================================================
-- 06_dq_checks.sql  -  data quality checks + mart refresh gate (Milestone 2)
--
-- dq.run_checks(batch) runs every check and writes one row per check to
-- dq.check_result. Severity:
--   CRITICAL - the numbers in reports would be WRONG (reconciliation
--              breaks, broken keys, broken SCD2, suspicious portfolio jump).
--              Any CRITICAL failure blocks the mart refresh.
--   WARNING  - known data-quality defects at entity level (duplicate NIDs,
--              missing phones, negative balances ...). They are reported
--              and tracked, but reports stay correct in aggregate, so they
--              do not block marts. (If every planted defect blocked the
--              marts, they would never refresh until the LMS was fixed.)
-- etl.refresh_marts(batch) is the gate: it refreshes marts only if the
-- batch has DQ results and none of them is a CRITICAL failure.
-- =====================================================================

CREATE TABLE IF NOT EXISTS dq.check_result (
    result_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id      text        NOT NULL,
    check_no      smallint    NOT NULL,
    check_name    text        NOT NULL,
    severity      text        NOT NULL CHECK (severity IN ('CRITICAL','WARNING')),
    status        text        NOT NULL CHECK (status IN ('PASS','FAIL')),
    failing_count numeric,                     -- rows failing, or the measured gap
    details       text,
    checked_at    timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS ix_check_result_batch ON dq.check_result (batch_id);

-- Helper: record one check. p_fail = number of failing rows (or the size
-- of the gap); the check passes when p_fail = 0.
CREATE OR REPLACE PROCEDURE dq.record(p_batch text, p_no int, p_name text, p_sev text,
                                      p_fail numeric, p_details text DEFAULT NULL)
LANGUAGE sql AS $$
    INSERT INTO dq.check_result (batch_id, check_no, check_name, severity, status, failing_count, details)
    VALUES (p_batch, p_no, p_name, p_sev,
            CASE WHEN coalesce(p_fail, 0) = 0 THEN 'PASS' ELSE 'FAIL' END,
            coalesce(p_fail, 0), p_details);
$$;

CREATE OR REPLACE PROCEDURE dq.run_checks(p_batch text)
LANGUAGE plpgsql AS $$
DECLARE
    v_start timestamptz := clock_timestamp();
    a numeric; b numeric; c numeric;
    d1 date; d2 date;
    v_fails bigint;
    v_summary text;
BEGIN
    -- ------------------------- CRITICAL --------------------------------
    -- 1. Loans: source count = warehouse count (dimension and fact)
    SELECT count(*) INTO a FROM src.loan;
    SELECT count(*) INTO b FROM core.dim_loan WHERE loan_key > 0;
    SELECT count(*) INTO c FROM core.fact_disbursement;
    CALL dq.record(p_batch, 1, 'loan row count src vs core', 'CRITICAL', abs(a - b) + abs(a - c),
                   format('src.loan=%s dim_loan=%s fact_disbursement=%s', a, b, c));

    -- 2. Disbursed principal: source sum = warehouse sum
    SELECT coalesce(sum(principal), 0) INTO a FROM src.loan;
    SELECT coalesce(sum(principal_amount), 0) INTO b FROM core.fact_disbursement;
    CALL dq.record(p_batch, 2, 'disbursed principal sum src vs core', 'CRITICAL', abs(a - b),
                   format('src=%s core=%s', a, b));

    -- 3. Repayment instalments: source count = warehouse count
    SELECT count(*) INTO a FROM src.repayment;
    SELECT count(*) INTO b FROM core.fact_repayment;
    CALL dq.record(p_batch, 3, 'repayment row count src vs core', 'CRITICAL', abs(a - b),
                   format('src=%s core=%s', a, b));

    -- 4. Amount collected: source sum = warehouse sum
    SELECT coalesce(sum(paid_amount), 0) INTO a FROM src.repayment;
    SELECT coalesce(sum(paid_amount), 0) INTO b FROM core.fact_repayment;
    CALL dq.record(p_batch, 4, 'paid amount sum src vs core', 'CRITICAL', abs(a - b),
                   format('src=%s core=%s', a, b));

    -- 5. Members: one current dimension row per source member
    SELECT count(*) INTO a FROM src.member;
    SELECT count(*) INTO b FROM core.dim_member WHERE is_current AND member_key > 0;
    CALL dq.record(p_batch, 5, 'member count src vs current dim_member', 'CRITICAL', abs(a - b),
                   format('src=%s core_current=%s', a, b));

    -- 6. Null / unknown keys: facts pointing at the Unknown (-1) member of
    --    a dimension (NOT NULL constraints already forbid real NULLs).
    SELECT (SELECT count(*) FROM core.fact_disbursement
             WHERE branch_key = -1 OR member_key = -1 OR product_key = -1)
         + (SELECT count(*) FROM core.fact_savings WHERE branch_key = -1 OR member_key = -1)
      INTO a;
    CALL dq.record(p_batch, 6, 'null/unknown dimension keys in facts', 'CRITICAL', a,
                   'fact rows mapped to key -1 (Unknown)');

    -- 7. Rows that fell into the default partition (due_date outside plan)
    SELECT count(*) INTO a FROM core.fact_repayment_default;
    CALL dq.record(p_batch, 7, 'rows in fact_repayment default partition', 'CRITICAL', a,
                   'due_date outside the 2022-01..2027-12 partitions');

    -- 8. SCD2 integrity: exactly one current version per member and per branch
    SELECT (SELECT count(*) FROM (SELECT member_id FROM core.dim_member WHERE member_key > 0
                                  GROUP BY member_id HAVING count(*) FILTER (WHERE is_current) <> 1) x)
         + (SELECT count(*) FROM (SELECT branch_id FROM core.dim_branch WHERE branch_key > 0
                                  GROUP BY branch_id HAVING count(*) FILTER (WHERE is_current) <> 1) y)
      INTO a;
    CALL dq.record(p_batch, 8, 'SCD2 exactly one current version', 'CRITICAL', a,
                   'members/branches with 0 or >1 current versions');

    -- 9. Day-over-day portfolio jump: total principal outstanding on the
    --    latest snapshot day vs the previous day must move less than 5%.
    SELECT max(snapshot_date) INTO d1 FROM core.fact_loan_snapshot;
    SELECT max(snapshot_date) INTO d2 FROM core.fact_loan_snapshot WHERE snapshot_date < d1;
    SELECT sum(principal_outstanding) INTO a FROM core.fact_loan_snapshot WHERE snapshot_date = d1;
    SELECT sum(principal_outstanding) INTO b FROM core.fact_loan_snapshot WHERE snapshot_date = d2;
    CALL dq.record(p_batch, 9, 'day-over-day portfolio change above 5%', 'CRITICAL',
                   CASE WHEN b IS NULL OR b = 0 THEN 0
                        WHEN abs(a - b) / b > 0.05 THEN round(100 * abs(a - b) / b, 2) ELSE 0 END,
                   format('%s=%s, %s=%s, change=%s%%', d2, b, d1, a,
                          CASE WHEN b > 0 THEN round(100 * (a - b) / b, 3) END));

    -- ------------------------- WARNING ---------------------------------
    -- 10. Duplicate national IDs (number of NIDs held by more than one member)
    SELECT count(*) INTO a FROM (
        SELECT national_id FROM core.dim_member
        WHERE is_current AND member_key > 0 AND national_id IS NOT NULL
        GROUP BY national_id HAVING count(*) > 1) d;
    CALL dq.record(p_batch, 10, 'duplicate national IDs', 'WARNING', a, 'NIDs shared by >1 current member');

    -- 11. Missing phone numbers
    SELECT count(*) INTO a FROM core.dim_member WHERE is_current AND member_key > 0 AND phone IS NULL;
    CALL dq.record(p_batch, 11, 'null phone numbers', 'WARNING', a, 'current members without phone');

    -- 12. Negative outstanding balance on the latest snapshot day
    SELECT count(*) INTO a FROM core.fact_loan_snapshot WHERE snapshot_date = d1 AND total_outstanding < 0;
    CALL dq.record(p_batch, 12, 'negative outstanding balance', 'WARNING', a,
                   format('loans with total_outstanding < 0 on %s', d1));

    -- 13. Disbursement after first due date (schedule starts before the money was paid out)
    SELECT count(*) INTO a FROM core.dim_loan WHERE loan_key > 0 AND disbursement_date > first_due_date;
    CALL dq.record(p_batch, 13, 'disbursement after first due date', 'WARNING', a, NULL);

    -- 14. Paid more than due on an instalment
    SELECT count(*) INTO a FROM core.fact_repayment WHERE paid_amount > due_amount;
    CALL dq.record(p_batch, 14, 'paid more than due', 'WARNING', a, 'instalments with paid_amount > due_amount');

    -- 15. Branches with zero loans
    SELECT count(*) INTO a FROM core.dim_branch b
    WHERE b.is_current AND b.branch_key > 0
      AND NOT EXISTS (SELECT 1 FROM core.fact_disbursement f
                      JOIN core.dim_branch b2 ON b2.branch_key = f.branch_key
                      WHERE b2.branch_id = b.branch_id);
    CALL dq.record(p_batch, 15, 'branches with zero loans', 'WARNING', a, NULL);

    SELECT count(*) FILTER (WHERE status = 'FAIL'),
           format('%s CRITICAL fail, %s WARNING fail',
                  count(*) FILTER (WHERE severity = 'CRITICAL' AND status = 'FAIL'),
                  count(*) FILTER (WHERE severity = 'WARNING'  AND status = 'FAIL'))
      INTO v_fails, v_summary
    FROM dq.check_result WHERE batch_id = p_batch;

    CALL etl.log_run(p_batch, 'dq.run_checks', 'SUCCESS', v_start, 15, v_fails, 0, v_summary);
END $$;

-- =====================================================================
-- Mart refresh gate. Fail-safe: no DQ results for the batch = skip.
-- Refreshes every materialised view in schema mart, plus the procedure
-- mart.refresh_summary_tables() if it exists (added in Milestone 3).
-- =====================================================================
CREATE OR REPLACE PROCEDURE etl.refresh_marts(p_batch text)
LANGUAGE plpgsql AS $$
DECLARE
    v_start    timestamptz := clock_timestamp();
    v_checks   int;
    v_critical int;
    v_mv       record;
    v_n        int := 0;
BEGIN
    SELECT count(*), count(*) FILTER (WHERE severity = 'CRITICAL' AND status = 'FAIL')
      INTO v_checks, v_critical
    FROM dq.check_result WHERE batch_id = p_batch;

    IF v_checks = 0 OR v_critical > 0 THEN
        CALL etl.log_run(p_batch, 'etl.refresh_marts', 'SKIPPED', v_start, 0, 0, 0,
                         CASE WHEN v_checks = 0 THEN 'no DQ results for this batch'
                              ELSE format('%s CRITICAL DQ check(s) failed', v_critical) END);
        RAISE WARNING 'ALERT: mart refresh skipped for batch % (critical DQ failures: %)', p_batch, v_critical;
        RETURN;
    END IF;

    FOR v_mv IN SELECT schemaname, matviewname FROM pg_matviews WHERE schemaname = 'mart' LOOP
        EXECUTE format('REFRESH MATERIALIZED VIEW %I.%I', v_mv.schemaname, v_mv.matviewname);
        v_n := v_n + 1;
    END LOOP;

    IF to_regprocedure('mart.refresh_summary_tables()') IS NOT NULL THEN
        EXECUTE 'CALL mart.refresh_summary_tables()';
        v_n := v_n + 1;
    END IF;

    CALL etl.log_run(p_batch, 'etl.refresh_marts', 'SUCCESS', v_start, 0, 0, v_n,
                     CASE WHEN v_n = 0 THEN 'gate passed; no marts defined yet (Milestone 3)'
                          ELSE format('%s mart object(s) refreshed', v_n) END);
END $$;
