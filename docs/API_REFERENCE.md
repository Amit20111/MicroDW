# MicroDW — Unified API & Interface Reference

> **Document ID:** `MICRODW-API-001` · **Version:** `1.0` · **Engine:** PostgreSQL 16 / Docker Compose  
> **Scope:** Single consolidated reference for every callable interface in MicroDW — SQL stored procedures & functions, analytical read views, control tables, CLI/automation scripts, observability HTTP/Prometheus endpoints, and RBAC/RLS access contracts.  
> **Data Notice:** All datasets are **100% synthetic**; no real personal or institutional records exist in this system.

---

## Table of Contents
1. [Service Endpoints & Connection Parameters](#1-service-endpoints--connection-parameters)
2. [SQL Stored Procedures & Functions API](#2-sql-stored-procedures--functions-api)
3. [Analytical Read Views & Materialized Views Contract](#3-analytical-read-views--materialized-views-contract)
4. [Control & Audit Tables API](#4-control--audit-tables-api)
5. [CLI & Automation Scripts API](#5-cli--automation-scripts-api)
6. [Observability & HTTP Metrics API](#6-observability--http-metrics-api)
7. [Authentication, RBAC & RLS Access Matrix](#7-authentication-rbac--rls-access-matrix)

---

## 1. Service Endpoints & Connection Parameters

| Service | Container Name | Protocol / Endpoint | Internal Target | Auth Mechanism |
|---|---|---|---|---|
| **PostgreSQL 16** | `microdw-db` | `postgresql://<role>:<pw>@localhost:${PG_PORT}/microdw` | `db:5432` | Password (`scram-sha-256` / local bridge) |
| **Prometheus** | `microdw-prometheus` | `http://localhost:${PROM_PORT:-9090}` | `prometheus:9090` | Localhost network |
| **Grafana** | `microdw-grafana` | `http://localhost:${GRAFANA_PORT:-3001}` | `grafana:3000` | Basic / Session (`GRAFANA_ADMIN_USER`) |
| **Postgres Exporter** | `microdw-pg-exporter` | Internal only (`http://postgres_exporter:9187/metrics`) | `postgres_exporter:9187` | Connects to DB as `dwh_monitor` |
| **Node Exporter** | `microdw-node-exporter` | Internal only (`http://node_exporter:9100/metrics`) | `node_exporter:9100` | Internal Docker bridge |
| **ETL Scheduler** | `microdw-etl-cron` | Cron (`30 20 * * *` UTC = `02:30 Asia/Dhaka`) | `etl-cron` | Connects to DB as `etl_runner` |

### Environment Configuration (`.env.example`)
| Variable | Default | Purpose |
|---|---|---|
| `POSTGRES_USER` / `POSTGRES_PASSWORD` | `dwh_admin` / *(required)* | Superuser / warehouse administrator credentials |
| `POSTGRES_DB` | `microdw` | Target PostgreSQL database |
| `PG_PORT` | `5432` *(use `5433` if `5432` is busy)* | Host port mapped to container `5432` |
| `REPAY_TARGET` | `3000000` | Target row count for deterministic `fact_repayment` generation |
| `ETL_RUNNER_PASSWORD` | *(required)* | Password for least-privilege `etl_runner` role |
| `REPORT_READER_PASSWORD` | *(required)* | Password for read-only BI `report_reader` role |
| `ANALYST_PADMA_PASSWORD` | *(required)* | Password for Padma-scoped `analyst_padma` login |
| `ANALYST_MEGHNA_PASSWORD` | *(required)* | Password for Meghna-scoped `analyst_meghna` login |
| `PG_EXPORTER_PASSWORD` | *(required)* | Password for `dwh_monitor` (`pg_monitor`) role |
| `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` | `admin` / *(required)* | Grafana UI/API administrator login |

---

## 2. SQL Stored Procedures & Functions API

### 2.1 Partition Management (`database/ddl/03_facts.sql`)

| Routine | Signature | Behavior | Allowed Roles |
|---|---|---|---|
| `etl.create_monthly_partitions` | `PROCEDURE (p_table regclass, p_from date, p_to date)` | Idempotently creates monthly `RANGE` child partitions `<parent>_YYYYMM` covering `[p_from, p_to]`. | `dwh_admin`, `etl_runner` |

```sql
CALL etl.create_monthly_partitions('core.fact_repayment', DATE '2028-01-01', DATE '2028-12-01');
```

### 2.2 Watermark & Audit Helpers (`database/etl/05_etl_procedures.sql`)

| Routine | Signature | Return / Effect |
|---|---|---|
| `etl.get_watermark` | `FUNCTION (p_table text) RETURNS timestamptz` | Returns last loaded `updated_at` for `p_table`, or `1900-01-01` if unset. |
| `etl.set_watermark` | `PROCEDURE (p_table text, p_value timestamptz)` | Monotonically advances `etl.watermark.last_value` (`greatest(...)`); never moves backward. |
| `etl.overlap` | `FUNCTION () RETURNS interval` | Immutable constant returning `INTERVAL '10 minutes'` (late-commit safety overlap). |
| `etl.log_run` | `PROCEDURE (p_batch text, p_proc text, p_status text, p_started timestamptz, p_read bigint, p_ins bigint, p_upd bigint, p_msg text DEFAULT NULL)` | Inserts one audit row into `etl.run_log` with computed `duration_ms`. |

### 2.3 Incremental ETL Load Procedures (`database/etl/05_etl_procedures.sql`)

Every load procedure executes inside a single atomic transaction: read watermark (`- 10m` overlap) → truncate & fill `UNLOGGED` `staging.*` → idempotent upsert into `core.*` (`IS DISTINCT FROM` guards) → advance watermark → log to `etl.run_log`.

| Procedure | Signature | Source → Target | Semantics |
|---|---|---|---|
| `etl.load_branches` | `PROCEDURE (p_batch text)` | `src.branch` → `core.dim_branch` | **SCD Type 2** (`row_hash` MD5; same-day updates overwrite in place to avoid zero-length intervals). |
| `etl.load_products` | `PROCEDURE (p_batch text)` | `src.product` → `core.dim_product` | **SCD Type 1** upsert with `IS DISTINCT FROM` guard. |
| `etl.load_members` | `PROCEDURE (p_batch text)` | `src.member` → `core.dim_member` | **SCD Type 2** on `branch_id`, `status`, `phone`; Type 1 corrections on `full_name`, `date_of_birth`. |
| `etl.load_loans` | `PROCEDURE (p_batch text)` | `src.loan` → `core.dim_loan` + `core.fact_disbursement` | Upserts loan contract attributes and disbursement fact rows in one transaction. |
| `etl.load_repayments` | `PROCEDURE (p_batch text, p_test_sleep_s int DEFAULT 0)` | `src.repayment` → `core.fact_repayment` | Partition-aware upsert on `(loan_key, instalment_no, due_date)`. Optional `p_test_sleep_s` enables crash-recovery testing. |
| `etl.load_savings` | `PROCEDURE (p_batch text)` | `src.savings_txn` → `core.fact_savings` | Upserts deposit/withdrawal rows with `signed_amount` (`+amount` / `-amount`). |
| `etl.load_snapshot` | `PROCEDURE (p_batch text, p_to date DEFAULT current_date)` | `core.*` → `core.fact_loan_snapshot` | Catches up every missing calendar day through `p_to`, recomputing `p_to` idempotently and pruning closed loans for that day. |

```sql
-- Example: run a single incremental batch manually as etl_runner
CALL etl.load_branches('manual_20261231');
CALL etl.load_products('manual_20261231');
CALL etl.load_members('manual_20261231');
CALL etl.load_loans('manual_20261231');
CALL etl.load_repayments('manual_20261231');
CALL etl.load_savings('manual_20261231');
CALL etl.load_snapshot('manual_20261231', CURRENT_DATE);
```

### 2.4 Data Quality & Mart Refresh Gate (`database/etl/06_dq_checks.sql`)

| Procedure | Signature | Behavior |
|---|---|---|
| `dq.record` | `PROCEDURE (p_batch text, p_no int, p_name text, p_sev text, p_fail numeric, p_details text DEFAULT NULL)` | Inserts one check outcome (`PASS` if `p_fail = 0`, else `FAIL`) into `dq.check_result`. |
| `dq.run_checks` | `PROCEDURE (p_batch text)` | Executes all **15** automated checks (**9 `CRITICAL`**, **6 `WARNING`**) and logs summary to `etl.run_log`. |
| `etl.refresh_marts` | `PROCEDURE (p_batch text)` | **Circuit Breaker:** Refreshes all materialized views in `mart.*` **only if** `dq.check_result` for `p_batch` has `> 0` rows and `0` `CRITICAL` failures; otherwise logs `SKIPPED` and emits `WARNING: ALERT: ...`. |

```sql
CALL dq.run_checks('manual_20261231');
CALL etl.refresh_marts('manual_20261231');
```

### 2.5 Core Utility & RLS Security Functions (`02_dimensions.sql`, `08_security.sql`)

| Function | Signature | Volatility / Security | Purpose |
|---|---|---|---|
| `core.date_key` | `FUNCTION (d date) RETURNS integer` | `IMMUTABLE PARALLEL SAFE` | Pure arithmetic conversion `date` → `yyyymmdd` integer key. |
| `core.current_user_regions` | `FUNCTION () RETURNS text[]` | `STABLE SECURITY DEFINER` | Looks up allowed `region_name[]` from `core.user_region_access` using unforgeable `session_user`. |
| `core.current_user_branch_keys` | `FUNCTION () RETURNS integer[]` | `STABLE SECURITY DEFINER` | Resolves allowed `branch_key[]` for `session_user` without RLS policy recursion. |

---

## 3. Analytical Read Views & Materialized Views Contract

### 3.1 Reporting Materialized Views (`database/marts/07_marts.sql`)

| Object | Grain | Unique Key / Indexes | Allowed Roles | Aggregation Warning |
|---|---|---|---|---|
| `mart.par_by_branch` | `(snapshot_date, branch_key)` | `ux_mart_par_by_branch_pk`, `(snapshot_date, region_name)`, `(branch_code, snapshot_date)` | `dwh_admin`, `etl_runner` *(owner)*, `report_reader` | **Semi-additive:** never `SUM(principal_outstanding)` across multiple `snapshot_date`s; never `AVG(par30_pct)` (always `SUM(par30_principal) / SUM(principal_outstanding)`). |
| `mart.collection_rate` | `(month_start, branch_key)` | `ux_mart_collection_rate_pk`, `(year, region_name)`, `(branch_code, month_start)` | `dwh_admin`, `etl_runner` *(owner)*, `report_reader` | Capped per instalment via `LEAST(paid_amount, due_amount)`; roll up via `SUM(collected_capped) / SUM(due_amount)`. |
| `mart.portfolio_summary` | `(month_start)` | `ux_mart_portfolio_summary_pk` | `dwh_admin`, `etl_runner` *(owner)*, `report_reader` | Pre-aggregated monthly executive spine (2022-01 → latest active month); zero mixed-grain fan-out. |

### 3.2 Thin BI & Governance Views (`07_marts.sql`, `08_security.sql`)

| View | Underlying Source | Purpose | Allowed Roles |
|---|---|---|---|
| `mart.v_par_by_branch` | `mart.par_by_branch` | Regular view wrapper so BI tools inspecting `information_schema.tables` (e.g. Power BI PostgreSQL Navigator) discover the matview natively. | `dwh_admin`, `etl_runner`, `report_reader` |
| `mart.v_collection_rate` | `mart.collection_rate` | Regular view wrapper for BI Navigator discovery. | `dwh_admin`, `etl_runner`, `report_reader` |
| `mart.v_portfolio_summary` | `mart.portfolio_summary` | Regular view wrapper for BI Navigator discovery. | `dwh_admin`, `etl_runner`, `report_reader` |
| `mart.v_par_by_region_daily` | `mart.par_by_branch` | Safe weighted regional daily PAR rollup (`SUM(par30_principal) / SUM(principal_outstanding)`). | `dwh_admin`, `etl_runner`, `report_reader` |
| `mart.v_par_by_branch_scoped` | `mart.par_by_branch` | Region-filtered view for `branch_analyst` (`region_name = ANY(core.current_user_regions())`). | `dwh_admin`, `etl_runner`, `report_reader`, `branch_analyst` |
| `core.v_dim_member_masked` | `core.dim_member` | Masks PII (`full_name_masked`, `national_id_masked` → `SYN******9770`, `phone_masked` → `***-****-6810`, `birth_year` only); also region-scoped for `branch_analyst`. | `dwh_admin`, `etl_runner`, `report_reader`, `branch_analyst` |

---

## 4. Control & Audit Tables API

| Table | Primary Key | Key Columns | Consumers |
|---|---|---|---|
| `etl.watermark` | `source_table` | `last_value`, `updated_at` | ETL procedures (`etl.get_watermark` / `etl.set_watermark`) |
| `etl.run_log` | `run_id` | `batch_id`, `proc_name`, `status` (`SUCCESS`/`FAILED`/`SKIPPED`), `started_at`, `finished_at`, `duration_ms`, `rows_read`, `rows_inserted`, `rows_updated`, `message` | `run_etl.sh`, `postgres_exporter` (`microdw_etl`), ops triage |
| `etl.backup_log` | `backup_id` | `backup_type` (`logical_pg_dump`/`physical_basebackup`), `file_path`, `size_bytes`, `duration_s`, `status`, `verified`, `started_at`, `finished_at`, `notes` | `nightly_backup.sh`, `base_backup.sh`, `postgres_exporter` (`microdw_backup`) |
| `dq.check_result` | `result_id` | `batch_id`, `check_no` (`1..15`), `check_name`, `severity` (`CRITICAL`/`WARNING`), `status` (`PASS`/`FAIL`), `failing_count`, `details`, `checked_at` | `dq.run_checks`, `etl.refresh_marts`, audit queries |
| `core.user_region_access` | `db_user` | `region_name` | `SECURITY DEFINER` RLS helpers only (inaccessible to analysts/BI) |

---

## 5. CLI & Automation Scripts API

### 5.1 ETL & Warehouse Build (`backend/etl/`)

| Script | Invocation | Key Env Vars / Args | Exit Codes |
|---|---|---|---|
| `backend/etl/build_warehouse.sh` | `docker compose exec db bash /microdw/backend/etl/build_warehouse.sh` | `AS_OF=2026-12-15`, `SNAPSHOT_DAYS=90`, `REPAY_TARGET=3000000` | `0` = success; non-zero on error or if `src.*` already populated |
| `backend/etl/run_etl.sh` | `docker compose exec etl-cron bash -c '. /etc/microdw.env && bash /microdw/backend/etl/run_etl.sh'` | `BATCH_ID` (optional), `REPAY_TEST_SLEEP` (test hook), `PG*` | `0` = success; `1` = ETL step failed (out-of-band `FAILED` logged); `2` = marts `SKIPPED` by DQ gate; `3` = lock held by concurrent run (`flock`) |

### 5.2 Backup & Disaster Recovery (`backend/backup/`)

| Script | Invocation | Key Env Vars / Args | Output / Artifact |
|---|---|---|---|
| `backend/backup/nightly_backup.sh` | `docker compose exec db bash /microdw/backend/backup/nightly_backup.sh` | `RETENTION_DAYS=7` | `/backups/logical/microdw_<TS>.dump` (`pg_dump -Fc -Z 6`, verified via `pg_restore --list`) + row in `etl.backup_log` |
| `backend/backup/base_backup.sh` | `docker compose exec db bash /microdw/backend/backup/base_backup.sh` | `PGUSER`, `PGDATABASE` | `/backups/physical/base_<TS>/` (`pg_basebackup -Ft -z -X fetch`) + `pg_switch_wal()` + row in `etl.backup_log` |
| `backend/backup/restore_drill.sh` | `docker compose exec db bash /microdw/backend/backup/restore_drill.sh [dump_path]` | `DRILL_DB=microdw_restore_drill` | Restores latest dump into isolated DB (`pg_restore -j 4`) and diffs exact row counts across 19 `src`/`core`/`mart` tables |
| `backend/backup/pitr_drill.sh` | `bash backend/backup/pitr_drill.sh` *(host with Docker CLI)* | `DB_CONTAINER=microdw-db`, `WAL_VOL=microdw_wal_archive` | Spins up isolated `postgres:16` recovery container, recovers 100 deleted rows to `T_delete - 1 min`, cleans up temp resources |

### 5.3 Reporting & BI Generators (`backend/reporting/`)

| Script | Invocation | Connection Role | Output |
|---|---|---|---|
| `backend/reporting/make_monthly_pack.py` | `.\.venv\Scripts\python.exe backend/reporting/make_monthly_pack.py` | `report_reader` (reads `.env`) | `reports/MicroDW_Monthly_MIS_Pack.xlsx` (5 formatted sheets, 30 live `SUMIFS`, Pivot table, PAR30 > 10% CF) |
| `backend/reporting/generate_powerbi_pbip.py` | `.\.venv\Scripts\python.exe backend/reporting/generate_powerbi_pbip.py` | Offline generator (configures `localhost:5433` / `microdw`) | Regenerates `powerbi/MicroDW_MIS.pbip`, `model.bim` (29 DAX measures), `report.json` (4 pages), and `MicroDW_Executive_Theme.json` |

### 5.4 Automated Verification & Benchmark Suites (`tests/`)

| Script | Invocation | Proves |
|---|---|---|
| `tests/benchmark_efficiency.sh` | `docker compose exec db bash /microdw/tests/benchmark_efficiency.sh` | Live row counts, warm-cache Q1–Q3 `core` vs. `mart` speedup & buffer reduction, index selectivity, and `19/19` security checks |
| `tests/test_idempotency.sh` | `docker compose exec db bash /microdw/tests/test_idempotency.sh` | Consecutive ETL reruns yield identical 64-bit table fingerprints (`tests/sql/core_checksum.sql`) and `0` writes |
| `tests/test_kill_midway.sh` | `docker compose exec db bash /microdw/tests/test_kill_midway.sh` | Mid-transaction `pg_terminate_backend()` rolls back data + watermark, writes out-of-band `FAILED`, and recovers `300/300` rows |
| `tests/test_dq_gate.sh` | `docker compose exec db bash /microdw/tests/test_dq_gate.sh` | Simulated late parent feed triggers CRITICAL failures and blocks `etl.refresh_marts` (`SKIPPED`) inside a rolled-back transaction |
| `tests/test_security.sh` | `docker compose exec db bash /microdw/tests/test_security.sh` | `19/19` assertions across `report_reader`, `analyst_padma`, `analyst_meghna`, and `etl_runner` |

---

## 6. Observability & HTTP Metrics API

### 6.1 Prometheus HTTP API (`http://localhost:9090`)

| Endpoint | Method | Purpose |
|---|---|---|
| `/api/v1/targets` | `GET` | Verify scrape health of `postgres` (`postgres_exporter:9187`), `node` (`node_exporter:9100`), and `prometheus` |
| `/api/v1/rules` | `GET` | Inspect evaluation state of the 4 alert rules in `monitoring/prometheus/alerts.yml` |
| `/api/v1/alerts` | `GET` | List currently firing or pending alerts |
| `/api/v1/query?query=<promql>` | `GET` | Instant PromQL query against live warehouse metrics |

```powershell
# Example: query live verified backup age (hours) via Prometheus HTTP API
Invoke-RestMethod "http://localhost:9090/api/v1/query?query=microdw_backup_last_success_age_seconds/3600"
```

### 6.2 Custom `postgres_exporter` Metrics (`monitoring/exporters/queries.yaml`)

| Metric Name | Type | Source Query | Alert Rule Threshold |
|---|---|---|---|
| `microdw_etl_last_success_age_seconds` | `GAUGE` | `etl.run_log` (`MAX(finished_at) FILTER (WHERE status='SUCCESS')`) | `MicroDWETLStale`: `> 26h` (`warning`, `for: 5m`) |
| `microdw_etl_failed_runs_24h` | `GAUGE` | `etl.run_log` (`FAILED` count in last 24h) | Displayed in ops monitoring |
| `microdw_backup_last_success_age_seconds` | `GAUGE` | `etl.backup_log` (`status='SUCCESS' AND verified`) | `MicroDWBackupStale`: `> 26h` (`critical`, `for: 1m`) |
| `microdw_backup_latest_dump_size_bytes` | `GAUGE` | `etl.backup_log` (`backup_type='logical_pg_dump'`) | Capacity tracking |
| `microdw_longest_query_seconds` | `GAUGE` | `pg_stat_activity` (`state='active'`, client backends) | Grafana Panel 3 (Runaway query detection) |
| `microdw_wal_archiver_archived_count` | `COUNTER` | `pg_stat_archiver.archived_count` | Grafana Panel 6 |
| `microdw_wal_archiver_failed_count` | `COUNTER` | `pg_stat_archiver.failed_count` | `MicroDWArchiveCommandFailing`: `increase(...[5m]) > 0` (`critical`, `for: 30s`) |
| `node_filesystem_avail_bytes` / `_size_bytes` | `GAUGE` | `node_exporter` | `MicroDWDiskUsageHigh`: `> 80%` (`critical`, `for: 1m`) |

### 6.3 Grafana HTTP Endpoints (`http://localhost:3001`)

| Endpoint | Method | Purpose |
|---|---|---|
| `/api/health` | `GET` | Grafana service liveness & version check |
| `/d/microdw-ops/microdw-postgresql-and-operations` | `GET` | Auto-provisioned 6-panel operations dashboard (`monitoring/grafana/provisioning/dashboards/microdw_ops.json`) |

---

## 7. Authentication, RBAC & RLS Access Matrix

| Role | Login? | `src.*` | `staging.*` | `core.*` (non-PII) | `core.dim_member` (Raw PII) | `core.v_dim_member_masked` | `mart.*` Matviews | `mart.v_par_by_branch_scoped` | `etl.*` / `dq.*` | RLS Scope |
|---|---|---|---|---|---|---|---|---|---|---|
| `dwh_admin` | Yes *(Superuser)* | Full | Full | Full | Full | Full | Full | Full | Full | Bypass (Owner) |
| `etl_runner` | Yes | `SELECT` | `CRUD + TRUNCATE` | `CRUD` | `CRUD` | `SELECT` | **Owner** (`REFRESH`) | `SELECT` | `CRU + EXEC` | Full (`rls_full_access`) |
| `report_reader` | Yes | Denied | Denied | `SELECT` | **Denied** | `SELECT` (All, masked) | `SELECT` | `SELECT` | Denied | Full (`rls_full_access`) |
| `branch_analyst` | **No** *(Group)* | Denied | Denied | `SELECT` **(RLS)** | **Denied** | `SELECT` **(Region + masked)** | **Denied** | `SELECT` **(Region)** | Denied | `session_user` region only |
| `analyst_padma` | Yes *(in `branch_analyst`)* | Denied | Denied | Padma only | **Denied** | Padma only (masked) | **Denied** | Padma only (`72` branches) | Denied | `region_name = 'Padma'` |
| `analyst_meghna` | Yes *(in `branch_analyst`)* | Denied | Denied | Meghna only | **Denied** | Meghna only (masked) | **Denied** | Meghna only | Denied | `region_name = 'Meghna'` |
| `dwh_monitor` | Yes *(in `pg_monitor`)* | Denied | Denied | Denied | Denied | Denied | Denied | Denied | `SELECT` on `run_log`, `backup_log` | N/A |
