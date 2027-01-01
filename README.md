<div align="center">

# MicroDW — Microfinance Data Warehouse & Analytics Platform

**An end-to-end PostgreSQL 16 data warehouse, incremental ETL & data quality platform, BI reporting suite, and production-style database operations stack built for microfinance portfolio management.**

[![MicroDW CI](https://github.com/Amit20111/MicroDW/actions/workflows/ci.yml/badge.svg)](https://github.com/Amit20111/MicroDW/actions/workflows/ci.yml)
[![PostgreSQL 16](https://img.shields.io/badge/PostgreSQL-16-4169E1?style=for-the-badge&logo=postgresql&logoColor=white)](https://www.postgresql.org/docs/16/)
[![SQL & PL/pgSQL](https://img.shields.io/badge/SQL_%26_PL%2FpgSQL-ETL_%26_DQ-336791?style=for-the-badge&logo=postgresql&logoColor=white)](database/etl/05_etl_procedures.sql)
[![Microsoft Power BI](https://img.shields.io/badge/Microsoft_Power_BI-PBIP_%2B_DAX-F2C811?style=for-the-badge&logo=powerbi&logoColor=black)](docs/guides/powerbi/README.md)
[![Python 3](https://img.shields.io/badge/Python-OpenPyXL_%2B_psycopg-3776AB?style=for-the-badge&logo=python&logoColor=white)](backend/reporting/make_monthly_pack.py)
[![FastAPI](https://img.shields.io/badge/FastAPI-Analytics_REST_API-009688?style=for-the-badge&logo=fastapi&logoColor=white)](backend/api/main.py)
[![dbt Core](https://img.shields.io/badge/dbt_Core-Models_%26_Lineage-FF694B?style=for-the-badge&logo=dbt&logoColor=white)](dbt/README.md)
[![Docker Compose](https://img.shields.io/badge/Docker_Compose-6_Services-2496ED?style=for-the-badge&logo=docker&logoColor=white)](docker-compose.yml)
[![Prometheus](https://img.shields.io/badge/Prometheus-Alerting-E6522C?style=for-the-badge&logo=prometheus&logoColor=white)](monitoring/prometheus/alerts.yml)
[![Grafana](https://img.shields.io/badge/Grafana-Monitoring-F46800?style=for-the-badge&logo=grafana&logoColor=white)](monitoring/grafana/provisioning/dashboards/microdw_ops.json)
[![Bash & Cron](https://img.shields.io/badge/Bash_%26_Cron-Automation-4EAA25?style=for-the-badge&logo=gnubash&logoColor=white)](backend/etl/run_etl.sh)
[![draw.io](https://img.shields.io/badge/draw.io-Architecture-F08705?style=for-the-badge&logo=diagramsdotnet&logoColor=white)](docs/architecture/architecture.drawio)
[![Synthetic Data](https://img.shields.io/badge/Data-100%25_Synthetic-2ECC71?style=for-the-badge)](docs/design/problem_statement.md)

</div>

---

> **Note:** MicroDW is a personal portfolio project built on **100% synthetic data** (no real personal, institutional, or financial records are included). Every metric, row count, query timing, and recovery duration below is measured directly from saved command logs under [`docs/evidence/`](docs/evidence/).  
> **Documentation & Live Showcase:** [`Portfolio Micro-Site`](https://amit20111.github.io/MicroDW/) · [`Interactive Architecture`](https://amit20111.github.io/MicroDW/architecture/interactive.html) · [`Technical Design Document`](docs/TECHNICAL_DOCUMENTATION.md) · [`Unified API & Interface Reference`](docs/API_REFERENCE.md)

---

## Executive Summary

MicroDW models the data platform of a microfinance institution operating **400 branches across 6 regions** with hundreds of thousands of borrowers and millions of weekly loan instalments. It separates analytical reporting from transactional loan operations while delivering:

| Pillar | Measured Result |
|---|---|
| **Warehouse Scale** | **3.12M** weekly repayments (73 monthly partitions), **1.46M** daily loan snapshots, **900K** savings txns, **240K** loans, **180K** members |
| **Query Performance** | **111× – 199× speedup** (`423.7 ms → 2.1 ms`; up to **99.7%** fewer shared buffer reads via partition pruning, covering indexes & marts) |
| **Pipeline Reliability** | Atomic, idempotent incremental ETL (`0` duplicate writes on rerun), **15** automated DQ checks, and a fail-safe mart refresh gate |
| **Security & Governance** | Least-privilege RBAC, PII-masked views, native PostgreSQL Row-Level Security (**19 / 19** checks passing), connection & DDL audit logs |
| **Disaster Recovery** | Verified `pg_dump` full restore in **61.74 s** (`0` row diffs across 19 tables) & isolated Point-in-Time Recovery in **45.56 s** (`100 / 100` rows) |
| **Observability & Ops** | Live **Prometheus** (4 alert rules) + **Grafana** (6-panel ops dashboard) + **3** live-tested incident runbooks |

---

## Architecture

<p align="center">
  <a href="docs/architecture/architecture.drawio.svg">
    <img src="docs/architecture/architecture.drawio.svg" alt="MicroDW End-to-End Architecture Diagram (Animated Data Flow)" width="100%" />
  </a>
</p>

<p align="center">
  <a href="https://amit20111.github.io/MicroDW/architecture/interactive.html">
    <img src="https://img.shields.io/badge/Launch-Interactive_Data_Flow-2563EB?style=for-the-badge&logo=githubpages&logoColor=white" alt="Launch Interactive Data Flow" />
  </a>
  &nbsp;
  <a href="https://viewer.diagrams.net/?layers=1&nav=1&title=MicroDW_System_Architecture#Uhttps%3A%2F%2Fraw.githubusercontent.com%2FAmit20111%2FMicroDW%2Fmain%2Fdocs%2Farchitecture%2Farchitecture.drawio">
    <img src="https://img.shields.io/badge/Inspect_in-draw.io_Viewer-0D9488?style=for-the-badge&logo=diagramsdotnet&logoColor=white" alt="Inspect in draw.io Viewer" />
  </a>
  &nbsp;
  <a href="https://app.diagrams.net/#Uhttps%3A%2F%2Fraw.githubusercontent.com%2FAmit20111%2FMicroDW%2Fmain%2Fdocs%2Farchitecture%2Farchitecture.drawio">
    <img src="https://img.shields.io/badge/Open_%26_Edit_in-draw.io-F08705?style=for-the-badge&logo=diagramsdotnet&logoColor=white" alt="Open and Edit in draw.io" />
  </a>
  &nbsp;
  <a href="docs/architecture/architecture.drawio">
    <img src="https://img.shields.io/badge/Diagram_Source-.drawio-334155?style=for-the-badge" alt="draw.io Source File" />
  </a>
</p>

---

## Technology Stack & Tools

| Layer | Technologies & Tools | Folder | How They Are Used |
|---|---|---|---|
| **Database & Warehouse** | **PostgreSQL 16**, **SQL**, **PL/pgSQL**, **dbt Core** | [`database/`](database/), [`dbt/`](dbt/) | 6-layer schema (`src`, `staging`, `core`, `mart`, `etl`, `dq`), Kimball star schema, SCD Type 2, monthly range partitioning + lifecycle, covering indexes, materialized views, dbt models/tests/lineage, native RLS, `pg_stat_statements` |
| **Backend ETL & API** | **Bash**, **Python 3**, **FastAPI**, **OpenPyXL**, **psycopg** | [`backend/`](backend/) | Incremental watermark ETL wrapper (`flock` + out-of-band `FAILED` logging), read-only **FastAPI Analytics REST API** (`/docs` Swagger UI via `report_reader`), backup/PITR automation, Excel MIS Pack & Power BI `.pbip` generator |
| **Docker & Scheduling** | **Docker**, **Docker Compose**, **Linux `cron`** | [`docker/`](docker/), [`docker-compose.yml`](docker-compose.yml) | Reproducible 6-container platform with persistent volumes, drop-in PostgreSQL config (`conf.d`), and nightly ETL scheduler (`02:30 Asia/Dhaka`) |
| **Business Intelligence** | **Microsoft Power BI Desktop** (`.pbip`), **Power Query (M)**, **DAX**, **TMSL** | [`powerbi/`](powerbi/) | 7-table star model, custom executive FinTech theme, `Region → Area → Branch` hierarchy, **29 DAX measures** (semi-additive snapshots, weighted PAR, capped collection rate, WoW bps, target gauge), RLS roles, 4 multi-colored executive report pages |
| **Monitoring & Alerting** | **Prometheus**, **Alertmanager**, **Grafana**, **`postgres_exporter`**, **`node_exporter`** | [`monitoring/`](monitoring/) | Live metrics for connections, disk usage, longest query, top-5 slow queries (`pg_stat_statements`), ETL freshness, backup SLA age & WAL archiver; 4 Prometheus alert rules routed via Alertmanager webhooks & provisioned 7-panel Grafana dashboard |
| **Testing & Verification** | **Bash**, **SQL Checksums** | [`tests/`](tests/) | Automated idempotency, mid-job crash recovery, DQ gate, RBAC/RLS security (19 checks), and incident runbook break-and-recover drills |

---

## Microsoft Power BI Dashboard (4 Pages)

The Power BI Desktop project ([`powerbi/MicroDW_MIS.pbip`](powerbi/MicroDW_MIS.pbip)) ships with a custom multi-colored executive theme (`MicroDW_Executive_Theme.json`: light slate canvas, deep navy header banners, rounded white cards with elevation shadows, semantic traffic-light KPI palettes) and connects live to PostgreSQL via the read-only **`report_reader`** role over reporting mart views (`mart.v_par_by_branch`, `mart.v_collection_rate`, `mart.v_portfolio_summary`) and PII-masked `core.v_dim_member_masked`.

### 1. Portfolio Overview
*6 color-coded KPI cards (`415.50M` Active Portfolio, `17K` Active Loans, `10.91%` PAR30, `94.62%` Collection Rate, `946.29M` Net Savings Flow, `217` Branches > 10% PAR30), Monthly Disbursement Combo Chart, Regional Portfolio Donut, Overdue Aging Buckets, Dropout Rate & Net Savings Area Charts.*

<p align="center">
  <a href="powerbi/screenshots/01_portfolio_overview.png">
    <img src="powerbi/screenshots/01_portfolio_overview.png" alt="Power BI Page 1 — Executive Portfolio Overview" width="100%" />
  </a>
</p>

### 2. PAR Trend by Region
*Region dropdown slicer, 5 risk KPI cards (`PAR1 %`, `PAR30 %`, `PAR90 %`, `PAR30 WoW +24.8 bps`, `Active Portfolio`), 90-day multi-region `PAR30 %` trajectory, `Region → Area` PAR30 Principal Treemap, and expandable `Region → Area → Branch` Delinquency Matrix.*

<p align="center">
  <a href="powerbi/screenshots/02_par_trend_by_region.png">
    <img src="powerbi/screenshots/02_par_trend_by_region.png" alt="Power BI Page 2 — PAR Trend by Region" width="100%" />
  </a>
</p>

### 3. Collection Performance
*Year & Region dropdown slicers, `10.01bn` Total Due vs `9.48bn` Collected Capped KPIs, Monthly Collection vs On-Time dual-line trend, Regional comparison bars, `94.62%` vs `95.0%` Target KPI Gauge, and Branch Collection Leaderboard.*

<p align="center">
  <a href="powerbi/screenshots/03_collection_performance.png">
    <img src="powerbi/screenshots/03_collection_performance.png" alt="Power BI Page 3 — Collection Performance" width="100%" />
  </a>
</p>

### 4. Branch Drill-Down
*Cascading `Region → Area → Branch Code` dropdown slicers, branch KPI & `PAR30 Alert Flag` cards, 90-day `PAR30 %` trajectory, Monthly Collection column chart, Overdue Risk Tail (`DPD 1–90+`), and Branch Risk & Aging Breakdown table.*

<p align="center">
  <a href="powerbi/screenshots/04_branch_drilldown.png">
    <img src="powerbi/screenshots/04_branch_drilldown.png" alt="Power BI Page 4 — Branch Drill-Down" width="100%" />
  </a>
</p>

> *Full DAX measure library (29 measures) and Power BI RLS guide:* [`docs/guides/powerbi/README.md`](docs/guides/powerbi/README.md) · [`dax_measures.dax`](docs/guides/powerbi/dax_measures.dax) · *Screenshots folder:* [`powerbi/screenshots/`](powerbi/screenshots/README.md)

---

## Core Engineering Capabilities

### 1. Dimensional Data Modeling & Partitioning
* **Kimball Star Schema ([`data_dictionary.md`](docs/design/data_dictionary.md)):** 5 conformed dimensions (`dim_date`, SCD Type 2 `dim_branch` & `dim_member` with `row_hash` change detection and half-open `[valid_from, valid_to)` intervals, SCD Type 1 `dim_product` & `dim_loan`, plus `-1` Unknown sentinel keys) and 4 fact tables with explicitly documented grains.
* **Declarative Partitioning & Lifecycle ([`03_facts.sql`](database/ddl/03_facts.sql), [`09_partition_lifecycle.sql`](database/etl/09_partition_lifecycle.sql)):** `core.fact_repayment` (**3,119,656** rows) is range-partitioned monthly on `due_date` across 73 partitions (with `due_date` in the composite PK and `ON CONFLICT` target). `core.fact_loan_snapshot` (**1,460,546** rows) is partitioned monthly on `snapshot_date` over a rolling 90-day window, with automated future-partition pre-creation and non-destructive `DETACH PARTITION` lifecycle management via `etl.maintain_partitions` ([`test_partition_lifecycle.sh`](tests/test_partition_lifecycle.sh)).
* **Deterministic Synthetic Data ([`10_generate_src.sql`](database/seed/10_generate_src.sql)):** Pure-SQL `generate_series` + deterministic hashing (`hashint8extended`) producing realistic weekly schedules, seasonal disbursement peaks, **9.82%** late payers, a **90+ DPD** long tail (`1,501` loans), and intentionally planted operational anomalies (**200** duplicate NIDs, **500** null phones, **50** negative loan balances, **4** zero-loan branches) to test downstream quality checks.

<p align="center">
  <a href="docs/architecture/star_schema.drawio.svg">
    <img src="docs/architecture/star_schema.drawio.svg" alt="MicroDW Kimball Star Schema ERD" width="100%" />
  </a>
</p>

<p align="center">
  <a href="https://app.diagrams.net/#Uhttps%3A%2F%2Fraw.githubusercontent.com%2FAmit20111%2FMicroDW%2Fmain%2Fdocs%2Farchitecture%2Fstar_schema.drawio">
    <img src="https://img.shields.io/badge/Open_Star_Schema_in-draw.io-F08705?style=for-the-badge&logo=diagramsdotnet&logoColor=white" alt="Open Star Schema in draw.io" />
  </a>
</p>

### 2. Incremental ETL & Automated Data Quality Gate
* **Atomic, Idempotent Loads ([`05_etl_procedures.sql`](database/etl/05_etl_procedures.sql), [`etl_design.md`](docs/design/etl_design.md)):** Each procedure reads a watermark (`etl.watermark`) with a 10-minute late-commit overlap, stages into `UNLOGGED` tables, upserts with `IS DISTINCT FROM` guards so unchanged rows are untouched, advances the watermark, and logs row counts & duration to `etl.run_log` in one transaction.
* **Out-of-Band Failure Auditing ([`run_etl.sh`](backend/etl/run_etl.sh)):** Because a rolled-back PostgreSQL transaction also rolls back its own log row, the shell wrapper catches any non-zero exit, records `FAILED` in `etl.run_log` over a separate connection, emits an `ALERT:`, and halts the batch safely.
* **15 Automated Data Quality Checks ([`06_dq_checks.sql`](database/etl/06_dq_checks.sql)):** **9 `CRITICAL`** reconciliation/integrity checks and **6 `WARNING`** checks catching every planted operational defect. Any `CRITICAL` failure blocks `etl.refresh_marts` (`SKIPPED`).
* **Automated Proof Suites:**
  * **Idempotency ([`test_idempotency.txt`](docs/evidence/etl_dq/test_idempotency.txt)):** `PASS` — consecutive reruns produce identical 64-bit table fingerprints across all 8 `core` tables and **0** inserted/updated rows.
  * **Crash Recovery ([`test_kill_midway.txt`](docs/evidence/etl_dq/test_kill_midway.txt)):** `PASS` — terminating `etl.load_repayments` mid-transaction leaves `fact_repayment` and its watermark untouched, logs `FAILED` out-of-band, and recovers all **300** payments cleanly on rerun.
  * **DQ Gate ([`test_dq_gate.txt`](docs/evidence/etl_dq/test_dq_gate.txt)):** `PASS` — simulated late parent feed triggers 3 `CRITICAL` failures and blocks mart refreshes.

### 3. SQL Performance Engineering
All measurements captured via `EXPLAIN (ANALYZE, BUFFERS)` on PostgreSQL 16 (full write-up in [`performance_results.md`](docs/design/performance_results.md), raw query plans in [`docs/evidence/perf/`](docs/evidence/perf/)):

| Analytical Query | Baseline (`core` unindexed) | Tuned (`core` pruned + indexed) | Reporting Mart (`mart.*`) | Total Speedup | Buffer Reduction |
|---|---:|---:|---:|---:|---:|
| **PAR30 by Branch (1 Day)** | 165.809 ms *(17,393 buffers)* | 13.605 ms *(3,077 buffers)* | **1.039 ms** *(323 buffers)* | **159.6×** | **−98.1%** |
| **12-Month Collection Rate** | 423.736 ms *(35,426 buffers)* | 220.184 ms *(8,608 buffers)* | **2.124 ms** *(113 buffers)* | **199.5×** | **−99.7%** |
| **Top 3 Branches per Region** | 432.655 ms *(52,758 buffers)* | 97.532 ms *(11,653 buffers)* | **3.880 ms** *(439 buffers)* | **111.5×** | **−99.2%** |

* **Cost-Based Index Selectivity Study ([`unused_index_example.txt`](docs/evidence/perf/unused_index_example.txt)):** Demonstrates PostgreSQL's planner intentionally skipping `ix_fact_loan_snapshot_dpd_bucket` for low-selectivity `dpd_bucket = 'current'` (~80% of rows → `Parallel Seq Scan`, **106.212 ms**) while selecting `Bitmap Index Scan` for high-selectivity `dpd_bucket = '61-90'` (~0.7% of rows → **17.080 ms**).

### 4. Automated Excel MIS Pack & Standardized KPIs
* **Single Source of KPI Truth ([`metric_definitions.md`](docs/design/metric_definitions.md)):** Standardized definitions for **PAR30**, **capped collection rate** (`LEAST(paid_amount, due_amount)`), **semi-additive outstanding portfolio**, **disbursement**, **dropout rate**, and **overdue aging buckets** (`current`, `1-30`, `31-60`, `61-90`, `90+`).
* **Early-Warning Credit Risk Scoring ([`10_early_warning.sql`](database/marts/10_early_warning.sql)):** Combines 3 forward-looking microfinance signals per branch — week-over-week PAR30 spikes (`>= +150 bps`), chronic late borrowers (`>= 3` late instalments in 90 days), and 30-day net savings outflows — into a `0–100` risk score (`HIGH` / `MEDIUM` / `LOW`), refreshed via the DQ gate and served at `GET /api/v1/risk/early-warning`.
* **Monthly Excel MIS Pack ([`make_monthly_pack.py`](backend/reporting/make_monthly_pack.py)):** Generates a formatted 5-sheet workbook (`Executive Summary`, `Portfolio Trend`, `PAR by Branch`, `Collection Rate`, `Pivot Data`) featuring **30** live `SUMIFS` regional rollups, conditional formatting highlighting branches above the 10% PAR30 threshold (**217** of 396 branches), and a pure monthly-grain **4,752-row** Pivot Table (`MicroDW_PivotData`).

### 5. Security, Governance & Audit Logging
* **Least-Privilege RBAC ([`08_security.sql`](database/security/08_security.sql), [`security_notes.md`](docs/design/security_notes.md)):** Separate roles for administration (`dwh_admin`), ETL execution (`etl_runner`), BI consumption (`report_reader`), monitoring (`dwh_monitor` in `pg_monitor`), and regional analysis (`branch_analyst` `NOLOGIN` group with individual logins `analyst_padma` and `analyst_meghna` — zero shared credentials).
* **PII Masking & Native Row-Level Security:** Restricted roles are denied raw `core.dim_member` and read masked identifiers via `core.v_dim_member_masked` (`SYN******9770`, `***-****-6810`). Native RLS on `core.dim_branch` and all 4 fact tables scopes queries by unforgeable `session_user` via `SECURITY DEFINER` helpers (**19 / 19** security checks passing in [`test_security.txt`](docs/evidence/ops/test_security.txt)).
* **Auditability & Hardening:** Live `log_connections`, `log_disconnections`, `log_statement = 'ddl'`, and `log_min_duration_statement = 1000` ([`audit_log_sample.txt`](docs/evidence/ops/audit_log_sample.txt)), paired with a production TLS 1.3 + `scram-sha-256` `pg_hba.conf` blueprint.

### 6. Backups, Point-in-Time Recovery, Monitoring & Runbooks
* **Verified Backups & Restore Drills:**
  * Nightly logical backup ([`nightly_backup.sh`](backend/backup/nightly_backup.sh)): **157 MB** custom dump (`1,114` TOC entries verified via `pg_restore --list`, **39 s**), 7-day retention, atomic `.tmp` staging.
  * Timed restore drill ([`restore_drill.sh`](backend/backup/restore_drill.sh), [`restore_drill.txt`](docs/evidence/ops/restore_drill.txt)): Restored into an isolated database in **61.74 s** with **0** row-count differences across all 19 `src`/`core`/`mart` tables.
  * Physical base backup + PITR ([`base_backup.sh`](backend/backup/base_backup.sh), [`pitr_drill.sh`](backend/backup/pitr_drill.sh), [`pitr_drill.txt`](docs/evidence/ops/pitr_drill.txt)): **389 MB** base backup (**64 s**) + continuous WAL archiving; recovered **100 / 100** deleted rows to 1 minute prior inside an isolated PostgreSQL 16 recovery container in **45.56 s**.
* **Live Observability ([`monitoring_verification.txt`](docs/evidence/ops/monitoring_verification.txt)):** `pg_stat_statements`, `postgres_exporter`, `node_exporter`, **Prometheus** (`:9090`) with 4 alert rules (`MicroDWDiskUsageHigh > 80%`, `MicroDWBackupStale > 26h`, `MicroDWArchiveCommandFailing`, `MicroDWETLStale`), and **Grafana** (`:3001`) with an auto-provisioned 6-panel operations dashboard.

<p align="center">
  <a href="monitoring/grafana/ops_dashboard.png">
    <img src="monitoring/grafana/ops_dashboard.png" alt="MicroDW Live Grafana 6-Panel Operations Dashboard" width="100%" />
  </a>
</p>

* **Live-Tested Incident Runbooks:**
  1. [`01_disk_full_wal.md`](docs/runbooks/01_disk_full_wal.md) — Failing `archive_command` & WAL backlog recovery without manual WAL deletion ([drill log](docs/evidence/ops/runbook01_drill.txt)).
  2. [`02_db_wont_start.md`](docs/runbooks/02_db_wont_start.md) — Startup failure triage via `docker logs`, config recovery, and zero-data-loss verification ([drill log](docs/evidence/ops/runbook02_drill.txt)).
  3. [`03_runaway_query.md`](docs/runbooks/03_runaway_query.md) — Active session diagnosis (`pg_stat_activity`) and graceful query cancellation via `pg_cancel_backend()` ([drill log](docs/evidence/ops/runbook03_drill.txt)).

---

## Benchmark & Verify Efficiency Yourself

With the Docker stack running, run the **one-command efficiency & security suite** ([`tests/benchmark_efficiency.sh`](tests/benchmark_efficiency.sh)) to verify live `EXPLAIN (ANALYZE, BUFFERS)` query speedups, buffer reductions, cost-based index selectivity, and all `19 / 19` RBAC/RLS checks directly against PostgreSQL 16:

```powershell
docker compose exec db bash /microdw/tests/benchmark_efficiency.sh
```

Every push to `main` also runs an automated **GitHub Actions CI pipeline** ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) that provisions PostgreSQL 16, builds the warehouse, verifies the DQ circuit breaker, proves ETL idempotency & SCD2 history, runs all `19 / 19` security checks, and validates Power BI JSON, Draw.io XML, Python scripts, and documentation links.

---

## Quick Start

```powershell
# 1. Configure local environment (.env is git-ignored; set PG_PORT=5433 if port 5432 is in use)
Copy-Item .env.example .env

# 2. Launch all 6 Docker services (PostgreSQL 16, etl-cron, exporters, Prometheus, Grafana)
docker compose up -d --build

# 3. Initialize schemas, star model, 3.12M synthetic repayments, and initial load
docker compose exec db bash /microdw/backend/etl/build_warehouse.sh

# 4. Deploy incremental ETL, 15 DQ checks, covering indexes, marts, and RBAC/RLS security
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -f /microdw/database/etl/05_etl_procedures.sql `
  -f /microdw/database/etl/06_dq_checks.sql `
  -f /microdw/database/marts/07_marts.sql `
  -c "CREATE EXTENSION IF NOT EXISTS pg_stat_statements;"
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -v etl_pw=YOUR_ETL_PW -v reader_pw=YOUR_READER_PW `
  -v padma_pw=YOUR_PADMA_PW -v meghna_pw=YOUR_MEGHNA_PW -v monitor_pw=YOUR_MON_PW `
  -f /microdw/database/security/08_security.sql

# 5. Run the DQ-gated ETL pipeline, backups, and automated verification tests
docker compose exec etl-cron bash -c '. /etc/microdw.env && bash /microdw/backend/etl/run_etl.sh'
docker compose exec db bash /microdw/backend/backup/nightly_backup.sh
docker compose exec db bash /microdw/backend/backup/base_backup.sh
docker compose exec db bash /microdw/tests/test_security.sh

# 6. Generate Monthly Excel MIS Pack & open Power BI Desktop project
python -m venv .venv
.\.venv\Scripts\pip.exe install openpyxl "psycopg[binary]"
.\.venv\Scripts\python.exe backend/reporting/make_monthly_pack.py
# Open powerbi/MicroDW_MIS.pbip in Microsoft Power BI Desktop -> Refresh as report_reader
```

**Local Endpoints:** **FastAPI Swagger UI** `http://localhost:8000/docs` · **Power BI Desktop** `powerbi/MicroDW_MIS.pbip` · **Grafana** `http://localhost:3001` · **Prometheus** `http://localhost:9090` · **Alertmanager** `http://localhost:9093` · **PostgreSQL 16** `localhost:${PG_PORT}`

---

## Repository Structure

```text
MicroDW/
├── .github/workflows/ci.yml        # GitHub Actions CI (PG 16 build, DQ gate, idempotency, 19/19 security, link audit)
├── docker-compose.yml              # 6-service stack (PostgreSQL 16, etl-cron, exporters, Prometheus, Grafana)
├── database/                       # Database configuration, SQL DDL, ETL, Marts, Security & Tuning
│   ├── config/                     # postgresql.conf + conf.d/microdw.conf (tuning, WAL, pg_stat_statements, audit)
│   ├── ddl/                        # 01_schemas.sql .. 04_src_tables.sql (star schema + monthly partitions)
│   ├── etl/                        # 05_etl_procedures.sql, 06_dq_checks.sql, 09_partition_lifecycle.sql
│   ├── marts/                      # 07_marts.sql, 10_early_warning.sql (covering indexes, 4 matviews + BI views)
│   ├── security/                   # 07b_report_reader.sql, 08_security.sql (RBAC, PII masking, native RLS)
│   ├── seed/                       # Deterministic synthetic generator, initial load & row-count verifiers
│   └── perf/                       # Before/after & index-selectivity EXPLAIN (ANALYZE, BUFFERS) queries
├── backend/                        # Backend orchestration, REST API, backup/PITR & Python reporting scripts
│   ├── api/                        # Read-only FastAPI Analytics REST API + Dockerfile (Swagger UI :8000/docs)
│   ├── etl/                        # build_warehouse.sh, run_etl.sh (flock + out-of-band FAILED logging)
│   ├── backup/                     # nightly_backup.sh, base_backup.sh, restore_drill.sh, pitr_drill.sh
│   └── reporting/                  # make_monthly_pack.py (Excel MIS Pack), generate_powerbi_pbip.py
├── docker/
│   └── etl-cron/                   # Nightly cron scheduler image, crontab & entrypoint
├── dbt/                            # dbt-postgres analytics models, schema.yml tests & lineage DAG
├── monitoring/                     # Observability stack (Prometheus, Alertmanager, Grafana, Exporters)
│   ├── prometheus/                 # prometheus.yml, alerts.yml (4 alert rules)
│   ├── alertmanager/               # alertmanager.yml (severity-based webhook routing)
│   ├── grafana/                    # Provisioned datasource, 7-panel ops dashboard JSON & live screenshot
│   └── exporters/                  # Custom postgres_exporter SLA & top-5 slow-query metrics (queries.yaml)
├── powerbi/                        # Microsoft Power BI Desktop Project (.pbip)
│   ├── MicroDW_MIS.pbip            # Entry point (opens in Power BI Desktop)
│   ├── MicroDW_MIS.SemanticModel/  # 7-table star model, 29 DAX measures, Region hierarchy & RLS roles
│   ├── MicroDW_MIS.Report/         # 4 executive MIS pages + custom MicroDW_Executive_Theme.json
│   └── screenshots/                # Exported Power BI page screenshots
├── tests/                          # Automated benchmark, idempotency, crash-recovery, DQ gate, security & ops drills
└── docs/
    ├── index.html                  # One-link GitHub Pages Executive Portfolio Showcase
    ├── TECHNICAL_DOCUMENTATION.md  # Industry-standard Technical Design Document (TDD + ADRs)
    ├── API_REFERENCE.md            # Unified API & Interface Reference (SQL, Views, CLI, Metrics, RBAC)
    ├── architecture/               # Animated Draw.io architecture & Star Schema ERD + interactive.html explorer
    ├── design/                     # Problem statement, data dictionary, KPIs, tuning, security & design notes
    ├── guides/powerbi/             # Power BI setup guide & complete DAX measure library
    ├── runbooks/                   # 3 live-tested operational incident runbooks
    └── evidence/                   # Saved raw command outputs (foundation/, etl_dq/, perf/, ops/)
```
