-- =====================================================================
-- 08_security.sql  -  RBAC, PII masking, Row-Level Security & audit (M4)
--
-- Run with:
--   psql -v etl_pw='...' -v reader_pw='...' -v padma_pw='...' -v meghna_pw='...' \
--        -v monitor_pw='...' -f database/security/08_security.sql
--
-- Roles (least privilege, NO shared analyst logins):
--   dwh_admin      : superuser / warehouse administrator (already exists)
--   etl_runner     : runs ETL procedures, refreshes marts; read-only on src
--   report_reader  : BI read-only (Power BI / Excel); NO raw PII access
--   branch_analyst : NOLOGIN group role; RLS restricts every query to the
--                    individual user's assigned region(s)
--   analyst_padma  : named LOGIN member of branch_analyst -> region 'Padma'
--   analyst_meghna : named LOGIN member of branch_analyst -> region 'Meghna'
--   dwh_monitor    : monitoring role (pg_monitor) for postgres_exporter
-- =====================================================================

-- 1. Create / update roles idempotently (passwords passed via psql vars)
SELECT format('CREATE ROLE etl_runner LOGIN PASSWORD %L', :'etl_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'etl_runner') \gexec
SELECT format('ALTER ROLE etl_runner WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', :'etl_pw') \gexec

SELECT format('CREATE ROLE report_reader LOGIN PASSWORD %L', :'reader_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'report_reader') \gexec
SELECT format('ALTER ROLE report_reader WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', :'reader_pw') \gexec

SELECT 'CREATE ROLE branch_analyst NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE'
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'branch_analyst') \gexec

SELECT format('CREATE ROLE analyst_padma LOGIN PASSWORD %L IN ROLE branch_analyst', :'padma_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'analyst_padma') \gexec
SELECT format('ALTER ROLE analyst_padma WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', :'padma_pw') \gexec
GRANT branch_analyst TO analyst_padma;

SELECT format('CREATE ROLE analyst_meghna LOGIN PASSWORD %L IN ROLE branch_analyst', :'meghna_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'analyst_meghna') \gexec
SELECT format('ALTER ROLE analyst_meghna WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', :'meghna_pw') \gexec
GRANT branch_analyst TO analyst_meghna;

SELECT format('CREATE ROLE dwh_monitor LOGIN PASSWORD %L IN ROLE pg_monitor', :'monitor_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'dwh_monitor') \gexec
SELECT format('ALTER ROLE dwh_monitor WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE', :'monitor_pw') \gexec
GRANT pg_monitor TO dwh_monitor;

-- Lock down PUBLIC schema & database connect defaults
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON DATABASE microdw FROM PUBLIC;
GRANT CONNECT ON DATABASE microdw TO etl_runner, report_reader, branch_analyst, dwh_monitor;

-- ---------------------------------------------------------------------
-- 2. Backup audit table (read by Prometheus postgres_exporter for the
--    "last backup > 26h" alert)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS etl.backup_log (
    backup_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    backup_type   text        NOT NULL CHECK (backup_type IN ('logical_pg_dump', 'physical_basebackup')),
    file_path     text        NOT NULL,
    size_bytes    bigint,
    duration_s    numeric(10,2),
    status        text        NOT NULL CHECK (status IN ('SUCCESS', 'FAILED')),
    verified      boolean     NOT NULL DEFAULT false,
    started_at    timestamptz NOT NULL,
    finished_at   timestamptz NOT NULL DEFAULT clock_timestamp(),
    notes         text
);

-- ---------------------------------------------------------------------
-- 3. Unforgeable user -> region mapping for Row-Level Security
-- Using current_user against this table (not a session GUC) ensures an
-- analyst cannot run SET app.region = '...' to see another region's data.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.user_region_access (
    db_user     name PRIMARY KEY,
    region_name text NOT NULL
);

INSERT INTO core.user_region_access (db_user, region_name) VALUES
    ('analyst_padma',  'Padma'),
    ('analyst_meghna', 'Meghna')
ON CONFLICT (db_user) DO UPDATE SET region_name = EXCLUDED.region_name;

-- SECURITY DEFINER helper owned by dwh_admin so analysts cannot read or
-- modify core.user_region_access, and policies never recurse.
-- Uses session_user (the authenticated login) because current_user inside
-- a SECURITY DEFINER function evaluates to the function owner (dwh_admin).
CREATE OR REPLACE FUNCTION core.current_user_regions() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = core, pg_temp AS $$
    SELECT COALESCE(array_agg(region_name), ARRAY[]::text[])
    FROM core.user_region_access
    WHERE db_user = session_user
$$;

CREATE OR REPLACE FUNCTION core.current_user_branch_keys() RETURNS integer[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = core, pg_temp AS $$
    SELECT COALESCE(array_agg(b.branch_key), ARRAY[]::integer[])
    FROM core.dim_branch b
    JOIN core.user_region_access u ON u.region_name = b.region_name
    WHERE u.db_user = session_user
$$;

REVOKE EXECUTE ON FUNCTION core.current_user_regions(), core.current_user_branch_keys() FROM PUBLIC;
GRANT  EXECUTE ON FUNCTION core.current_user_regions(), core.current_user_branch_keys() TO branch_analyst, report_reader, etl_runner;

-- ---------------------------------------------------------------------
-- 4. Masked view for member PII (national_id and phone)
-- Masks national_id -> 'SYN******1234', phone -> '***-****-1234'.
-- Runs with view-owner privileges (dwh_admin) so restricted roles can
-- query masked attributes WITHOUT having SELECT on raw core.dim_member.
-- For branch_analyst, rows are ALSO scoped to their assigned region(s).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW core.v_dim_member_masked AS
SELECT
    m.member_key,
    m.member_id,
    m.member_code,
    -- Keep synthetic placeholder readable without exposing real PII format
    'Member ***' || right(m.member_code, 4) AS full_name_masked,
    CASE
        WHEN m.national_id IS NULL THEN NULL
        ELSE left(m.national_id, 3) || '******' || right(m.national_id, 4)
    END AS national_id_masked,
    CASE
        WHEN m.phone IS NULL THEN NULL
        ELSE '***-****-' || right(m.phone, 4)
    END AS phone_masked,
    m.gender,
    extract(year FROM m.date_of_birth)::int AS birth_year,
    m.branch_id,
    m.join_date,
    m.status,
    m.dropout_date,
    m.valid_from,
    m.valid_to,
    m.is_current
FROM core.dim_member m
WHERE
    -- Admins, ETL, and company-wide report_reader see all members (still masked)
    pg_has_role(current_user, 'report_reader', 'MEMBER')
    OR pg_has_role(current_user, 'etl_runner', 'MEMBER')
    OR current_user = 'dwh_admin'
    -- Regional analysts see ONLY members belonging to branches in their region
    OR m.branch_id IN (
        SELECT DISTINCT b.branch_id
        FROM core.dim_branch b
        WHERE b.region_name = ANY(core.current_user_regions())
    );

COMMENT ON VIEW core.v_dim_member_masked IS
    'PII-masked member view (hides raw national_id, phone, exact DOB). Region-scoped for branch_analyst.';

-- Region-scoped reporting view over mart.par_by_branch (PostgreSQL does not
-- allow CREATE POLICY on materialized views directly, so branch_analyst
-- queries this view while core.* tables enforce native table-level RLS).
CREATE OR REPLACE VIEW mart.v_par_by_branch_scoped AS
SELECT *
FROM mart.par_by_branch
WHERE pg_has_role(current_user, 'report_reader', 'MEMBER')
   OR pg_has_role(current_user, 'etl_runner', 'MEMBER')
   OR current_user = 'dwh_admin'
   OR region_name = ANY(core.current_user_regions());

-- ---------------------------------------------------------------------
-- 5. Native Row-Level Security (RLS) on core branch & fact tables
-- ---------------------------------------------------------------------
ALTER TABLE core.dim_branch         ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.fact_loan_snapshot ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.fact_disbursement  ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.fact_repayment     ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.fact_savings       ENABLE ROW LEVEL SECURITY;

-- Drop & recreate policies cleanly (DDL on policies is non-destructive to data)
DO $$
DECLARE
    t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['dim_branch','fact_loan_snapshot','fact_disbursement','fact_repayment','fact_savings'] LOOP
        EXECUTE format('DROP POLICY IF EXISTS rls_full_access ON core.%I', t);
        EXECUTE format('DROP POLICY IF EXISTS rls_branch_analyst_region ON core.%I', t);
    END LOOP;
END $$;

-- Full access for ETL and company-wide BI reader (dwh_admin is superuser)
CREATE POLICY rls_full_access ON core.dim_branch         FOR ALL TO etl_runner, report_reader USING (true) WITH CHECK (true);
CREATE POLICY rls_full_access ON core.fact_loan_snapshot FOR ALL TO etl_runner, report_reader USING (true) WITH CHECK (true);
CREATE POLICY rls_full_access ON core.fact_disbursement  FOR ALL TO etl_runner, report_reader USING (true) WITH CHECK (true);
CREATE POLICY rls_full_access ON core.fact_repayment     FOR ALL TO etl_runner, report_reader USING (true) WITH CHECK (true);
CREATE POLICY rls_full_access ON core.fact_savings       FOR ALL TO etl_runner, report_reader USING (true) WITH CHECK (true);

-- Strict region isolation for branch_analyst
CREATE POLICY rls_branch_analyst_region ON core.dim_branch
    FOR SELECT TO branch_analyst
    USING (region_name = ANY(core.current_user_regions()));

CREATE POLICY rls_branch_analyst_region ON core.fact_loan_snapshot
    FOR SELECT TO branch_analyst
    USING (branch_key = ANY(core.current_user_branch_keys()));

CREATE POLICY rls_branch_analyst_region ON core.fact_disbursement
    FOR SELECT TO branch_analyst
    USING (branch_key = ANY(core.current_user_branch_keys()));

CREATE POLICY rls_branch_analyst_region ON core.fact_repayment
    FOR SELECT TO branch_analyst
    USING (branch_key = ANY(core.current_user_branch_keys()));

CREATE POLICY rls_branch_analyst_region ON core.fact_savings
    FOR SELECT TO branch_analyst
    USING (branch_key = ANY(core.current_user_branch_keys()));

-- ---------------------------------------------------------------------
-- 6. Least-privilege GRANTs / REVOKEs
-- ---------------------------------------------------------------------

-- etl_runner: read-only on src; read/write on staging, core, etl, dq; owns marts to refresh them
GRANT USAGE ON SCHEMA src, staging, core, mart, etl, dq TO etl_runner;
GRANT SELECT ON ALL TABLES IN SCHEMA src TO etl_runner;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA staging TO etl_runner;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA core TO etl_runner;
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA etl, dq TO etl_runner;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA core, etl, dq TO etl_runner;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA core, etl, dq TO etl_runner;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA etl, dq TO etl_runner;
GRANT SELECT ON ALL TABLES IN SCHEMA mart TO etl_runner;
-- Allow etl_runner to REFRESH MATERIALIZED VIEW without superuser privileges
ALTER MATERIALIZED VIEW mart.par_by_branch     OWNER TO etl_runner;
ALTER MATERIALIZED VIEW mart.collection_rate   OWNER TO etl_runner;
ALTER MATERIALIZED VIEW mart.portfolio_summary OWNER TO etl_runner;
-- Re-grant SELECT after owner change so dwh_admin & report_reader keep read access
GRANT SELECT ON mart.par_by_branch, mart.collection_rate, mart.portfolio_summary TO report_reader;

-- report_reader: read-only on mart + non-PII core tables + masked member view (NO raw dim_member, NO src/staging/etl/dq)
REVOKE ALL ON SCHEMA src, staging, etl, dq FROM report_reader;
REVOKE ALL ON core.dim_member, core.user_region_access FROM report_reader;
GRANT USAGE ON SCHEMA mart, core TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA mart TO report_reader;
GRANT SELECT ON core.dim_date, core.dim_branch, core.dim_product, core.dim_loan,
                core.fact_disbursement, core.fact_repayment, core.fact_loan_snapshot,
                core.fact_savings, core.v_dim_member_masked TO report_reader;

-- branch_analyst: read-only on RLS-protected core tables + masked view + region-scoped mart view
REVOKE ALL ON SCHEMA src, staging, etl, dq FROM branch_analyst;
REVOKE ALL ON core.dim_member, core.user_region_access FROM branch_analyst;
REVOKE ALL ON mart.par_by_branch, mart.collection_rate, mart.portfolio_summary, mart.v_par_by_region_daily FROM branch_analyst;
GRANT USAGE ON SCHEMA core, mart TO branch_analyst;
GRANT SELECT ON core.dim_date, core.dim_branch, core.dim_product, core.dim_loan,
                core.fact_disbursement, core.fact_repayment, core.fact_loan_snapshot,
                core.fact_savings, core.v_dim_member_masked, mart.v_par_by_branch_scoped TO branch_analyst;

-- dwh_monitor: monitoring queries on etl.run_log and etl.backup_log
GRANT USAGE ON SCHEMA etl TO dwh_monitor;
GRANT SELECT ON etl.run_log, etl.backup_log TO dwh_monitor;
