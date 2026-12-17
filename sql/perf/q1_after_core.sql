-- =====================================================================
-- perf/q1_after_core.sql  -  Query 1 (AFTER: partition pruning + covering index)
-- Direct predicate on s.snapshot_date prunes to 1 partition (2026-12),
-- and ix_fact_loan_snapshot_date_branch covers all needed columns.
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
JOIN core.dim_branch b ON b.branch_key = s.branch_key
WHERE s.snapshot_date = DATE '2026-12-17'
GROUP BY b.branch_code, b.branch_name, b.region_name
ORDER BY par30_pct DESC, principal_outstanding DESC;
