-- =====================================================================
-- gen/91_verify_planted.sql  -  prove the planted errors exist, and show
-- the realism targets (late payers, 90+ tail, seasonality).
-- Expected: 200 duplicated NIDs, 500 null phones, 50 negative balances.
-- =====================================================================
\echo '== Planted errors in src =='
SELECT 'duplicate national IDs (NIDs shared by >1 member)' AS check_name,
       count(*) AS found, 200 AS expected
FROM (SELECT national_id FROM src.member GROUP BY national_id HAVING count(*) > 1) d
UNION ALL
SELECT 'null phone numbers', count(*), 500 FROM src.member WHERE phone IS NULL
UNION ALL
SELECT 'negative loan balances', count(*), 50 FROM src.loan WHERE outstanding_balance < 0;

\echo '== Same errors carried into core (warehouse loads data as-is; DQ in M2 flags it) =='
SELECT 'core dup NIDs (current versions)' AS check_name, count(*) AS found
FROM (SELECT national_id FROM core.dim_member WHERE is_current AND member_key > 0
      GROUP BY national_id HAVING count(*) > 1) d
UNION ALL
SELECT 'core null phones', count(*) FROM core.dim_member WHERE is_current AND member_key > 0 AND phone IS NULL
UNION ALL
SELECT 'core negative outstanding (latest snapshot)', count(*)
FROM core.fact_loan_snapshot
WHERE snapshot_date = (SELECT max(snapshot_date) FROM core.fact_loan_snapshot) AND total_outstanding < 0;

\echo '== Late payers: share of loans with an instalment paid >7 days late, or unpaid >7 days past due =='
\echo '   (on-time payers may slip 1-3 days now and then; that is not counted as a late payer)'
SELECT round(100.0 * count(*) FILTER (WHERE has_late) / count(*), 2) AS pct_loans_late
FROM (SELECT r.loan_id,
             bool_or(r.paid_date - r.due_date > 7
                     OR (r.paid_date IS NULL AND r.due_date < date '2026-12-15' - 7)) AS has_late
      FROM src.repayment r GROUP BY r.loan_id) x;

\echo '== DPD bucket distribution on the latest snapshot day (long tail past 90) =='
SELECT dpd_bucket, count(*) AS loans, sum(principal_outstanding) AS principal_outstanding
FROM core.fact_loan_snapshot
WHERE snapshot_date = (SELECT max(snapshot_date) FROM core.fact_loan_snapshot)
GROUP BY dpd_bucket
ORDER BY array_position(ARRAY['current','1-30','31-60','61-90','90+'], dpd_bucket);

\echo '== Seasonality: loans disbursed per month (2025) =='
SELECT to_char(disbursement_date, 'YYYY-MM') AS month, count(*) AS loans
FROM src.loan WHERE disbursement_date >= '2025-01-01' AND disbursement_date < '2026-01-01'
GROUP BY 1 ORDER BY 1;

\echo '== Branches with zero loans =='
SELECT b.branch_code, b.opened_date
FROM src.branch b WHERE NOT EXISTS (SELECT 1 FROM src.loan l WHERE l.branch_id = b.branch_id)
ORDER BY 1;
