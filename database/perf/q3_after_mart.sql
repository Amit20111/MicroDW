-- =====================================================================
-- perf/q3_after_mart.sql  -  Query 3 (AFTER: summary marts)
-- Top 3 branches per region reading pre-aggregated mart.collection_rate
-- and mart.par_by_branch.
-- =====================================================================
EXPLAIN (ANALYZE, BUFFERS)
WITH coll_2026 AS (
    SELECT
        branch_key,
        region_name,
        branch_code,
        branch_name,
        SUM(due_amount)       AS total_due_2026,
        SUM(collected_capped) AS collected_2026
    FROM mart.collection_rate
    WHERE year = 2026
    GROUP BY branch_key, region_name, branch_code, branch_name
),
ranked AS (
    SELECT
        c.region_name,
        c.branch_code,
        c.branch_name,
        c.collected_2026,
        ROUND(100.0 * c.collected_2026 / NULLIF(c.total_due_2026, 0), 2) AS collection_rate_pct,
        p.principal_outstanding,
        p.par30_pct,
        ROW_NUMBER() OVER (PARTITION BY c.region_name ORDER BY c.collected_2026 DESC) AS rnk
    FROM coll_2026 c
    JOIN mart.par_by_branch p
      ON p.branch_key = c.branch_key
     AND p.snapshot_date = DATE '2026-12-17'
)
SELECT region_name, rnk, branch_code, branch_name, collected_2026,
       collection_rate_pct, principal_outstanding, par30_pct
FROM ranked
WHERE rnk <= 3
ORDER BY region_name, rnk;
