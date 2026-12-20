-- =====================================================================
-- perf/q2_before.sql  -  Query 2 (BEFORE tuning): Collection rate for 12 months (2026)
-- Anti-pattern measured: filtering on dim_date.year instead of a direct
-- range predicate on the partition key (r.due_date) defeats partition
-- pruning, scanning all 73 partitions (3.12M rows) of core.fact_repayment.
-- =====================================================================
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    d.year_month,
    b.region_name,
    COUNT(*)                                                                AS instalments_due,
    SUM(r.due_amount)                                                       AS total_due,
    SUM(LEAST(r.paid_amount, r.due_amount))                                 AS collected_capped,
    ROUND(
        100.0 * SUM(LEAST(r.paid_amount, r.due_amount)) / NULLIF(SUM(r.due_amount), 0),
        2
    ) AS collection_rate_pct
FROM core.fact_repayment r
JOIN core.dim_date   d ON d.date_key   = r.due_date_key
JOIN core.dim_branch b ON b.branch_key = r.branch_key
WHERE d.year = 2026
GROUP BY d.year_month, b.region_name
ORDER BY d.year_month, b.region_name;
