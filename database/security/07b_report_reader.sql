-- =====================================================================
-- 07b_report_reader.sql  -  read-only role for BI (Metabase / Power BI)
-- Run with: psql -v reader_password='...' -f sql/07b_report_reader.sql
-- Least-privilege read-only access to mart (and core for drill-downs).
-- M4 (08_security.sql) tightens core.dim_member via PII-masked views
-- and adds branch_analyst with Row-Level Security.
-- =====================================================================
SELECT format('CREATE ROLE report_reader LOGIN PASSWORD %L', :'reader_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'report_reader')
\gexec

SELECT format('ALTER ROLE report_reader WITH LOGIN PASSWORD %L', :'reader_password')
\gexec

REVOKE ALL ON SCHEMA public FROM report_reader;
GRANT CONNECT ON DATABASE microdw TO report_reader;
GRANT USAGE ON SCHEMA mart, core TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA mart TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA core TO report_reader;
ALTER DEFAULT PRIVILEGES IN SCHEMA mart GRANT SELECT ON TABLES TO report_reader;
ALTER DEFAULT PRIVILEGES IN SCHEMA core GRANT SELECT ON TABLES TO report_reader;
