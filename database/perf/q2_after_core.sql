-- =====================================================================
-- perf/q2_after_core.sql  -  Query 2 (AFTER: partition pruning + covering index)
-- Direct range predicate on r.due_date prunes 73 partitions down to 12
-- (2026-01..2026-12) and uses ix_fact_repayment_due_branch.
-- =====================================================================
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    to_char(date_trunc('month', r.due_date), 'YYYY-MM')                     AS year_month,
    b.region_name,
    COUNT(*)                                                                AS instalments_due,
    SUM(r.due_amount)                                                       AS total_due,
    SUM(LEAST(r.paid_amount, r.due_amount))                                 AS collected_capped,
    ROUND(
        100.0 * SUM(LEAST(r.paid_amount, r.due_amount)) / NULLIF(SUM(r.due_amount), 0),
        2
    ) AS collection_rate_pct
FROM core.fact_repayment r
JOIN core.dim_branch b ON b.branch_key = r.branch_key
WHERE r.due_date >= DATE '2026-01-01'
  AND r.due_date <  DATE '2027-01-01'
GROUP BY date_trunc('month', r.due_date), b.region_name
ORDER BY year_month, b.region_name;
