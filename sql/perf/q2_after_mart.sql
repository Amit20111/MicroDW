-- =====================================================================
-- perf/q2_after_mart.sql  -  Query 2 (AFTER: summary mart)
-- Rolls up mart.collection_rate safely (re-divides summed totals, never
-- averages branch percentages).
-- =====================================================================
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    year_month,
    region_name,
    SUM(instalments_due)                                                          AS instalments_due,
    SUM(due_amount)                                                               AS total_due,
    SUM(collected_capped)                                                         AS collected_capped,
    ROUND(100.0 * SUM(collected_capped) / NULLIF(SUM(due_amount), 0), 2)          AS collection_rate_pct
FROM mart.collection_rate
WHERE year = 2026
GROUP BY year_month, region_name
ORDER BY year_month, region_name;
