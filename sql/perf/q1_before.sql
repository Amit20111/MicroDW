-- =====================================================================
-- perf/q1_before.sql  -  Query 1 (BEFORE tuning): PAR30 by branch for 1 day
-- Anti-pattern measured: filtering via dim_date.full_date instead of
-- the partition key (s.snapshot_date) disables static partition pruning,
-- forcing PostgreSQL to scan EVERY partition of core.fact_loan_snapshot,
-- with no secondary index on (snapshot_date, branch_key).
-- =====================================================================
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    b.branch_code,
    b.branch_name,
    b.region_name,
    COUNT(*)                                                                      AS active_loans,
    SUM(s.principal_outstanding)                                                  AS principal_outstanding,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0) AS par30_principal,
    ROUND(
        100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)
              / NULLIF(SUM(s.principal_outstanding), 0),
        2
    ) AS par30_pct
FROM core.fact_loan_snapshot s
JOIN core.dim_date   d ON d.date_key   = s.snapshot_date_key
JOIN core.dim_branch b ON b.branch_key = s.branch_key
WHERE d.full_date = DATE '2026-12-17'
GROUP BY b.branch_code, b.branch_name, b.region_name
ORDER BY par30_pct DESC, principal_outstanding DESC;
