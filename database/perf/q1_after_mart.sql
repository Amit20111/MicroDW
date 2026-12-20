-- =====================================================================
-- perf/q1_after_mart.sql  -  Query 1 (AFTER: summary mart)
-- Reads pre-aggregated mart.par_by_branch (396 rows for 1 day).
-- =====================================================================
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    branch_code,
    branch_name,
    region_name,
    active_loans,
    principal_outstanding,
    par30_principal,
    par30_pct
FROM mart.par_by_branch
WHERE snapshot_date = DATE '2026-12-17'
ORDER BY par30_pct DESC, principal_outstanding DESC;
