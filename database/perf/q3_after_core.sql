-- =====================================================================
-- perf/q3_after_core.sql  -  Query 3 (AFTER: partition pruning + covering indexes)
-- Same top-3-branches-per-region ranking, with direct partition predicates
-- on both core.fact_repayment (12 partitions) and core.fact_loan_snapshot (1).
-- =====================================================================
EXPLAIN (ANALYZE, BUFFERS)
WITH coll_2026 AS (
    SELECT
        r.branch_key,
        SUM(r.due_amount)                       AS total_due_2026,
        SUM(LEAST(r.paid_amount, r.due_amount)) AS collected_2026
    FROM core.fact_repayment r
    WHERE r.due_date >= DATE '2026-01-01'
      AND r.due_date <  DATE '2027-01-01'
    GROUP BY r.branch_key
),
par_latest AS (
    SELECT
        s.branch_key,
        SUM(s.principal_outstanding)                                                  AS principal_outstanding,
        COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0) AS par30_principal
    FROM core.fact_loan_snapshot s
    WHERE s.snapshot_date = DATE '2026-12-17'
    GROUP BY s.branch_key
),
ranked AS (
    SELECT
        b.region_name,
        b.branch_code,
        b.branch_name,
        c.collected_2026,
        ROUND(100.0 * c.collected_2026 / NULLIF(c.total_due_2026, 0), 2)          AS collection_rate_pct,
        p.principal_outstanding,
        ROUND(100.0 * p.par30_principal / NULLIF(p.principal_outstanding, 0), 2)  AS par30_pct,
        ROW_NUMBER() OVER (PARTITION BY b.region_name ORDER BY c.collected_2026 DESC) AS rnk
    FROM core.dim_branch b
    JOIN coll_2026  c ON c.branch_key = b.branch_key
    JOIN par_latest p ON p.branch_key = b.branch_key
)
SELECT region_name, rnk, branch_code, branch_name, collected_2026,
       collection_rate_pct, principal_outstanding, par30_pct
FROM ranked
WHERE rnk <= 3
ORDER BY region_name, rnk;
