-- =====================================================================
-- 07b_report_reader.sql  -  read-only role for BI (Power BI / Excel)
-- Run with: psql -v reader_password='...' -f database/security/07b_report_reader.sql
-- Least-privilege read-only access to mart + non-PII core tables (excludes
-- raw core.dim_member PII). 08_security.sql adds core.v_dim_member_masked,
-- branch_analyst, and native Row-Level Security.
-- =====================================================================
SELECT format('CREATE ROLE report_reader LOGIN PASSWORD %L', :'reader_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'report_reader')
\gexec

SELECT format('ALTER ROLE report_reader WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', :'reader_password')
\gexec

REVOKE ALL ON SCHEMA public FROM report_reader;
REVOKE ALL ON core.dim_member FROM report_reader;
GRANT CONNECT ON DATABASE microdw TO report_reader;
GRANT USAGE ON SCHEMA mart, core TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA mart TO report_reader;
GRANT SELECT ON core.dim_date, core.dim_branch, core.dim_product, core.dim_loan,
                core.fact_disbursement, core.fact_repayment, core.fact_loan_snapshot,
                core.fact_savings TO report_reader;
ALTER DEFAULT PRIVILEGES IN SCHEMA mart GRANT SELECT ON TABLES TO report_reader;
