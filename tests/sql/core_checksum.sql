-- =====================================================================
-- tests/sql/core_checksum.sql - order-independent fingerprint of core
-- For every core table: row count + sum of a 64-bit hash of each row's
-- content. loaded_at is excluded (it records WHEN a row was written, not
-- WHAT it contains). Two identical fingerprints = identical table content.
-- =====================================================================
SELECT 'dim_branch' AS tbl, count(*) AS rows, sum(hashtextextended(to_jsonb(t)::text, 0)::numeric) AS fingerprint FROM core.dim_branch t
UNION ALL SELECT 'dim_member', count(*), sum(hashtextextended(to_jsonb(t)::text, 0)::numeric) FROM core.dim_member t
UNION ALL SELECT 'dim_product', count(*), sum(hashtextextended(to_jsonb(t)::text, 0)::numeric) FROM core.dim_product t
UNION ALL SELECT 'dim_loan', count(*), sum(hashtextextended(to_jsonb(t)::text, 0)::numeric) FROM core.dim_loan t
UNION ALL SELECT 'fact_disbursement', count(*), sum(hashtextextended((to_jsonb(t) - 'loaded_at')::text, 0)::numeric) FROM core.fact_disbursement t
UNION ALL SELECT 'fact_repayment', count(*), sum(hashtextextended((to_jsonb(t) - 'loaded_at')::text, 0)::numeric) FROM core.fact_repayment t
UNION ALL SELECT 'fact_savings', count(*), sum(hashtextextended((to_jsonb(t) - 'loaded_at')::text, 0)::numeric) FROM core.fact_savings t
UNION ALL SELECT 'fact_loan_snapshot', count(*), sum(hashtextextended((to_jsonb(t) - 'loaded_at')::text, 0)::numeric) FROM core.fact_loan_snapshot t
ORDER BY 1;
