-- =====================================================================
-- gen/90_row_counts.sql  -  exact row count of every src and core table
-- Partitioned tables are counted at the parent (children are excluded
-- via NOT relispartition) so each logical table appears once.
-- query_to_xml runs a dynamic count(*) per table inside a single SELECT.
-- =====================================================================
SELECT n.nspname || '.' || c.relname AS table_name,
       CASE c.relkind WHEN 'p' THEN 'partitioned' ELSE 'table' END AS kind,
       (xpath('/row/cnt/text()',
              query_to_xml(format('SELECT count(*) AS cnt FROM %I.%I', n.nspname, c.relname),
                           false, true, '')))[1]::text::bigint AS row_count
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname IN ('src', 'core')
  AND c.relkind IN ('r', 'p')
  AND NOT c.relispartition
ORDER BY n.nspname DESC, c.relname;

-- Partition spread of the biggest fact (first and last few months)
SELECT c.relname AS partition, (xpath('/row/cnt/text()',
       query_to_xml(format('SELECT count(*) AS cnt FROM core.%I', c.relname), false, true, '')))[1]::text::bigint AS row_count
FROM pg_inherits i
JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'core.fact_repayment'::regclass
ORDER BY c.relname;
