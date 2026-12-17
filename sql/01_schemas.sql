-- =====================================================================
-- 01_schemas.sql  -  layer schemas for MicroDW
-- src      : simulated loan management system (the "operational" source)
-- staging  : transient landing area for changed rows during ETL
-- core     : conformed star schema (dimensions + facts)
-- mart     : reporting summary tables / materialised views
-- etl      : run log, watermarks, ETL procedures
-- dq       : data quality checks and their results
-- Idempotent: safe to re-run.
-- =====================================================================
CREATE SCHEMA IF NOT EXISTS src;
CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS core;
CREATE SCHEMA IF NOT EXISTS mart;
CREATE SCHEMA IF NOT EXISTS etl;
CREATE SCHEMA IF NOT EXISTS dq;

COMMENT ON SCHEMA src     IS 'Simulated loan management system (synthetic data only)';
COMMENT ON SCHEMA staging IS 'Transient landing tables for incremental ETL';
COMMENT ON SCHEMA core    IS 'Star schema: conformed dimensions and fact tables';
COMMENT ON SCHEMA mart    IS 'Reporting marts, refreshed only after DQ checks pass';
COMMENT ON SCHEMA etl     IS 'ETL procedures, watermarks and run log';
COMMENT ON SCHEMA dq      IS 'Data quality checks and results';
