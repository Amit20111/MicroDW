-- =====================================================================
-- perf/unused_index.sql  -  Demonstrating when PostgreSQL IGNORES an index
--
-- Index exists: ix_fact_loan_snapshot_dpd_bucket ON core.fact_loan_snapshot (dpd_bucket)
-- Case A (LOW selectivity: dpd_bucket = 'current', ~80% of rows):
--   Reading 80% of the table via random B-tree lookups costs MORE I/O than
--   a single Sequential Scan, so the planner intentionally ignores the index.
-- Case B (HIGH selectivity: dpd_bucket = '61-90', ~0.7% of rows):
--   Same table, same column, same index — now the planner DOES use a Bitmap
--   Index Scan because only a tiny fraction of heap pages are needed.
-- =====================================================================
\echo '=== CASE A: Low selectivity (dpd_bucket = current, ~80% of rows) -> Index NOT used ==='
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*), SUM(principal_outstanding)
FROM core.fact_loan_snapshot
WHERE dpd_bucket = 'current';

\echo '=== CASE B: High selectivity (dpd_bucket = 61-90, ~0.7% of rows) -> Same index IS used ==='
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*), SUM(principal_outstanding)
FROM core.fact_loan_snapshot
WHERE dpd_bucket = '61-90';
