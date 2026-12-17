<div align="center">

# MicroDW — Microfinance Data Warehouse & Analytics Platform

**An end-to-end PostgreSQL 16 data warehouse, incremental ETL & data quality platform, BI reporting suite, and production-style database operations stack built for microfinance portfolio management.**

[![PostgreSQL 16](https://img.shields.io/badge/PostgreSQL-16-4169E1?style=for-the-badge&logo=postgresql&logoColor=white)](https://www.postgresql.org/docs/16/)
[![SQL & PL/pgSQL](https://img.shields.io/badge/SQL_%26_PL%2FpgSQL-ETL_%26_DQ-336791?style=for-the-badge&logo=postgresql&logoColor=white)](sql/05_etl_procedures.sql)
[![Microsoft Power BI](https://img.shields.io/badge/Microsoft_Power_BI-PBIP_%2B_DAX-F2C811?style=for-the-badge&logo=powerbi&logoColor=black)](docs/powerbi/README.md)
[![Python 3](https://img.shields.io/badge/Python-OpenPyXL_%2B_psycopg-3776AB?style=for-the-badge&logo=python&logoColor=white)](scripts/make_monthly_pack.py)
[![Docker Compose](https://img.shields.io/badge/Docker_Compose-6_Services-2496ED?style=for-the-badge&logo=docker&logoColor=white)](docker-compose.yml)
[![Prometheus](https://img.shields.io/badge/Prometheus-Alerting-E6522C?style=for-the-badge&logo=prometheus&logoColor=white)](docker/monitoring/alerts.yml)
[![Grafana](https://img.shields.io/badge/Grafana-Monitoring-F46800?style=for-the-badge&logo=grafana&logoColor=white)](docker/monitoring/grafana/provisioning/dashboards/microdw_ops.json)
[![Bash & Cron](https://img.shields.io/badge/Bash_%26_Cron-Automation-4EAA25?style=for-the-badge&logo=gnubash&logoColor=white)](scripts/run_etl.sh)
[![draw.io](https://img.shields.io/badge/draw.io-Architecture-F08705?style=for-the-badge&logo=diagramsdotnet&logoColor=white)](docs/architecture.drawio)
[![Synthetic Data](https://img.shields.io/badge/Data-100%25_Synthetic-2ECC71?style=for-the-badge)](docs/problem_statement.md)

</div>

---

> **Note:** MicroDW is a personal portfolio project built on **100% synthetic data** (no real personal, institutional, or financial records are included). Every metric, row count, query timing, and recovery duration below is measured directly from saved command logs under [`docs/`](docs/).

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
  <a href="docs/architecture.drawio.svg">
    <img src="docs/architecture.drawio.svg" alt="MicroDW End-to-End Architecture Diagram" width="100%" />
  </a>
</p>

<p align="center">
  <a href="https://app.diagrams.net/#Uhttps%3A%2F%2Fraw.githubusercontent.com%2FAmit20111%2FMicroDW%2Fmain%2Fdocs%2Farchitecture.drawio">
    <img src="https://img.shields.io/badge/Open_%26_Edit_in-draw.io-F08705?style=for-the-badge&logo=diagramsdotnet&logoColor=white" alt="Open and Edit in draw.io" />
  </a>
  &nbsp;
  <a href="docs/architecture.drawio">
    <img src="https://img.shields.io/badge/Diagram_Source-architecture.drawio-334155?style=for-the-badge" alt="draw.io Source File" />
  </a>
</p>

---

## Technology Stack & Tools

| Layer | Technologies & Tools | How They Are Used |
|---|---|---|
| **Database & Data Warehouse** | **PostgreSQL 16**, **SQL**, **PL/pgSQL** | 6-layer schema (`src`, `staging`, `core`, `mart`, `etl`, `dq`), Kimball star schema, SCD Type 2 dimensions, monthly declarative range partitioning, covering indexes (`INCLUDE`), materialized views, native Row-Level Security, `pg_stat_statements` |
| **ETL & Scheduling** | **PL/pgSQL Procedures**, **Bash**, **Linux `cron`**, **`flock`** | Watermark-based incremental extraction (`updated_at`), `UNLOGGED` staging tables, atomic `INSERT ... ON CONFLICT DO UPDATE` upserts, out-of-band failure logging, scheduled nightly container (`02:30 Asia/Dhaka`) |
| **Business Intelligence** | **Microsoft Power BI Desktop** (`.pbip`), **Power Query (M)**, **DAX**, **TMSL** | Version-controlled Power BI Project with 7-table star schema, `Region → Area → Branch` hierarchy, **26** DAX measures (semi-additive snapshots, weighted PAR, capped collection rate, WoW basis points), built-in RLS roles, and 4 interactive report pages |
| **Automated MIS Reporting** | **Python 3**, **OpenPyXL**, **psycopg** | Generates an executive 5-sheet Excel Monthly MIS Pack (`.xlsx`) connected via a read-only role, featuring **30** live `SUMIFS` formulas, a Pivot-ready Excel Table (`4,752` rows), and conditional formatting for branches exceeding the 10% PAR30 threshold |
| **Backup & Disaster Recovery** | **`pg_dump -Fc`**, **`pg_restore`**, **`pg_basebackup`**, **WAL Archiving / PITR** | Compressed custom dumps verified via `pg_restore --list` with 7-day retention & atomic staging, physical base backups, continuous WAL archiving (`wal_level=replica`), automated timed restore drills, and scripted Point-in-Time Recovery |
| **Monitoring & Alerting** | **Prometheus**, **Grafana**, **`postgres_exporter`**, **`node_exporter`** | Real-time metrics for connections, disk utilization, longest active query, ETL freshness, backup SLA age, and WAL archiver health; 4 Prometheus alert rules (disk > 80%, backup > 26h, archive failure, ETL stale) and a provisioned 6-panel Grafana dashboard |
| **Infrastructure & Tooling** | **Docker**, **Docker Compose**, **Git**, **draw.io** | Reproducible 6-container platform with named volumes, drop-in PostgreSQL configuration (`conf.d`), automated bash verification suites, and `.drawio.svg` architecture documentation |

---

## Core Engineering Capabilities

### 1. Dimensional Data Modeling & Partitioning
* **Kimball Star Schema ([`data_dictionary.md`](docs/data_dictionary.md)):** 5 conformed dimensions (`dim_date`, SCD Type 2 `dim_branch` & `dim_member` with `row_hash` change detection and half-open `[valid_from, valid_to)` intervals, SCD Type 1 `dim_product` & `dim_loan`, plus `-1` Unknown sentinel keys) and 4 fact tables with explicitly documented grains.
* **Declarative Partitioning ([`03_facts.sql`](sql/03_facts.sql)):** `core.fact_repayment` (**3,119,656** rows) is range-partitioned monthly on `due_date` across 73 partitions (with `due_date` in the composite PK and `ON CONFLICT` target). `core.fact_loan_snapshot` (**1,460,546** rows) is partitioned monthly on `snapshot_date` over a rolling 90-day window.
* **Deterministic Synthetic Data ([`10_generate_src.sql`](sql/gen/10_generate_src.sql)):** Pure-SQL `generate_series` + deterministic hashing (`hashint8extended`) producing realistic weekly schedules, seasonal disbursement peaks, **9.82%** late payers, a **90+ DPD** long tail (`1,501` loans), and intentionally planted operational anomalies (**200** duplicate NIDs, **500** null phones, **50** negative loan balances, **4** zero-loan branches) to test downstream quality checks.

### 2. Incremental ETL & Automated Data Quality Gate
* **Atomic, Idempotent Loads ([`05_etl_procedures.sql`](sql/05_etl_procedures.sql), [`etl_design.md`](docs/etl_design.md)):** Each procedure reads a watermark (`etl.watermark`) with a 10-minute late-commit overlap, stages into `UNLOGGED` tables, upserts with `IS DISTINCT FROM` guards so unchanged rows are untouched, advances the watermark, and logs row counts & duration to `etl.run_log` in one transaction.
* **Out-of-Band Failure Auditing ([`run_etl.sh`](scripts/run_etl.sh)):** Because a rolled-back PostgreSQL transaction also rolls back its own log row, the shell wrapper catches any non-zero exit, records `FAILED` in `etl.run_log` over a separate connection, emits an `ALERT:`, and halts the batch safely.
* **15 Automated Data Quality Checks ([`06_dq_checks.sql`](sql/06_dq_checks.sql)):** **9 `CRITICAL`** reconciliation/integrity checks (exact `src` vs `core` row counts and currency sums to the paisa, unknown keys, default partition, SCD2 integrity, >5% day-over-day portfolio jump) and **6 `WARNING`** checks catching every planted operational defect. Any `CRITICAL` failure blocks `etl.refresh_marts` (`SKIPPED`).
* **Automated Proof Suites:**
  * **Idempotency ([`test_idempotency.txt`](docs/m2/test_idempotency.txt)):** `PASS` — consecutive reruns produce identical 64-bit table fingerprints across all 8 `core` tables and **0** inserted/updated rows.
  * **Crash Recovery ([`test_kill_midway.txt`](docs/m2/test_kill_midway.txt)):** `PASS` — terminating `etl.load_repayments` mid-transaction leaves `fact_repayment` and its watermark untouched, logs `FAILED` out-of-band, and recovers all **300** payments cleanly on rerun.
  * **DQ Gate ([`test_dq_gate.txt`](docs/m2/test_dq_gate.txt)):** `PASS` — simulated late parent feed triggers 3 `CRITICAL` failures and blocks mart refreshes.

### 3. SQL Performance Engineering
All measurements captured via `EXPLAIN (ANALYZE, BUFFERS)` on PostgreSQL 16 (full write-up in [`performance_results.md`](docs/performance_results.md), raw query plans in [`docs/perf/`](docs/perf/)):

| Analytical Query | Baseline (`core` unindexed) | Tuned (`core` pruned + indexed) | Reporting Mart (`mart.*`) | Total Speedup | Buffer Reduction |
|---|---:|---:|---:|---:|---:|
| **PAR30 by Branch (1 Day)** | 165.809 ms *(17,393 buffers)* | 13.605 ms *(3,077 buffers)* | **1.039 ms** *(323 buffers)* | **159.6×** | **−98.1%** |
| **12-Month Collection Rate** | 423.736 ms *(35,426 buffers)* | 220.184 ms *(8,608 buffers)* | **2.124 ms** *(113 buffers)* | **199.5×** | **−99.7%** |
| **Top 3 Branches per Region** | 432.655 ms *(52,758 buffers)* | 97.532 ms *(11,653 buffers)* | **3.880 ms** *(439 buffers)* | **111.5×** | **−99.2%** |

* **Cost-Based Index Selectivity Study ([`unused_index_example.txt`](docs/perf/unused_index_example.txt)):** Demonstrates PostgreSQL's planner intentionally skipping `ix_fact_loan_snapshot_dpd_bucket` for low-selectivity `dpd_bucket = 'current'` (~80% of rows → `Parallel Seq Scan`, **106.212 ms**) while selecting `Bitmap Index Scan` for high-selectivity `dpd_bucket = '61-90'` (~0.7% of rows → **17.080 ms**).

### 4. Business Intelligence & Automated Excel MIS Pack
* **Single Source of KPI Truth ([`metric_definitions.md`](docs/metric_definitions.md)):** Standardized definitions for **PAR30** (full outstanding principal of loans >30 DPD), **capped collection rate** (`LEAST(paid_amount, due_amount)` so overpayments never mask defaults), **semi-additive outstanding portfolio**, **disbursement**, **dropout rate**, and **overdue aging buckets** (`current`, `1-30`, `31-60`, `61-90`, `90+`).
* **Microsoft Power BI Desktop ([`powerbi/MicroDW_MIS.pbip`](powerbi/MicroDW_MIS.pbip), [`docs/powerbi/`](docs/powerbi/README.md)):** Connects via read-only `report_reader` (using regular views over `mart.*` materialized views for PostgreSQL Navigator compatibility). Includes a 7-table star schema, `Region → Area → Branch` hierarchy, **26 DAX measures** ([`dax_measures.dax`](docs/powerbi/dax_measures.dax)), **4 report pages** (*Portfolio Overview*, *PAR Trend by Region*, *Collection Performance*, *Branch Drill-Down*), and `Padma_Analyst`/`Meghna_Analyst` RLS roles.
* **Monthly Excel MIS Pack ([`make_monthly_pack.py`](scripts/make_monthly_pack.py)):** Generates a formatted 5-sheet workbook (`Executive Summary`, `Portfolio Trend`, `PAR by Branch`, `Collection Rate`, `Pivot Data`) featuring **30** live `SUMIFS` regional rollups, conditional formatting highlighting branches above the 10% PAR30 threshold (**217** of 396 branches), and a pure monthly-grain **4,752-row** Pivot Table (`MicroDW_PivotData`).

### 5. Security, Governance & Audit Logging
* **Least-Privilege RBAC ([`08_security.sql`](sql/08_security.sql), [`security_notes.md`](docs/security_notes.md)):** Separate roles for administration (`dwh_admin`), ETL execution (`etl_runner`), BI consumption (`report_reader`), monitoring (`dwh_monitor` in `pg_monitor`), and regional analysis (`branch_analyst` `NOLOGIN` group with individual logins `analyst_padma` and `analyst_meghna` — zero shared credentials).
* **PII Masking & Native Row-Level Security:** Restricted roles are denied raw `core.dim_member` and read masked identifiers via `core.v_dim_member_masked` (`SYN******9770`, `***-****-6810`). Native RLS on `core.dim_branch` and all 4 fact tables scopes queries by unforgeable `session_user` via `SECURITY DEFINER` helpers (**19 / 19** security checks passing in [`test_security.txt`](docs/m4/test_security.txt)).
* **Auditability & Hardening:** Live `log_connections`, `log_disconnections`, `log_statement = 'ddl'`, and `log_min_duration_statement = 1000` ([`audit_log_sample.txt`](docs/m4/audit_log_sample.txt)), paired with a production TLS 1.3 + `scram-sha-256` `pg_hba.conf` blueprint.

### 6. Backups, Point-in-Time Recovery, Monitoring & Runbooks
* **Verified Backups & Restore Drills:**
  * Nightly logical backup ([`nightly_backup.sh`](scripts/nightly_backup.sh)): **157 MB** custom dump (`1,114` TOC entries verified via `pg_restore --list`, **39 s**), 7-day retention, atomic `.tmp` staging.
  * Timed restore drill ([`restore_drill.sh`](scripts/restore_drill.sh), [`restore_drill.txt`](docs/m4/restore_drill.txt)): Restored into an isolated database in **61.74 s** with **0** row-count differences across all 19 `src`/`core`/`mart` tables.
  * Physical base backup + PITR ([`base_backup.sh`](scripts/base_backup.sh), [`pitr_drill.sh`](scripts/pitr_drill.sh), [`pitr_drill.txt`](docs/m4/pitr_drill.txt)): **389 MB** base backup (**64 s**) + continuous WAL archiving; recovered **100 / 100** deleted rows to 1 minute prior inside an isolated PostgreSQL 16 recovery container in **45.56 s**.
* **Live Observability ([`monitoring_verification.txt`](docs/m4/monitoring_verification.txt)):** `pg_stat_statements`, `postgres_exporter`, `node_exporter`, **Prometheus** (`:9090`) with 4 alert rules (`MicroDWDiskUsageHigh > 80%`, `MicroDWBackupStale > 26h`, `MicroDWArchiveCommandFailing`, `MicroDWETLStale`), and **Grafana** (`:3001`) with an auto-provisioned 6-panel operations dashboard.
* **Live-Tested Incident Runbooks:**
  1. [`01_disk_full_wal.md`](docs/runbooks/01_disk_full_wal.md) — Failing `archive_command` & WAL backlog recovery without manual WAL deletion ([drill log](docs/m4/runbook01_drill.txt)).
  2. [`02_db_wont_start.md`](docs/runbooks/02_db_wont_start.md) — Startup failure triage via `docker logs`, config recovery, and zero-data-loss verification ([drill log](docs/m4/runbook02_drill.txt)).
  3. [`03_runaway_query.md`](docs/runbooks/03_runaway_query.md) — Active session diagnosis (`pg_stat_activity`) and graceful query cancellation via `pg_cancel_backend()` ([drill log](docs/m4/runbook03_drill.txt)).

---

## Quick Start

```powershell
# 1. Configure local environment (.env is git-ignored; set PG_PORT=5433 if port 5432 is in use)
Copy-Item .env.example .env

# 2. Launch all 6 Docker services (PostgreSQL 16, etl-cron, exporters, Prometheus, Grafana)
docker compose up -d --build

# 3. Initialize schemas, star model, 3.12M synthetic repayments, and initial load
docker compose exec db bash /microdw/scripts/build_m1.sh

# 4. Deploy incremental ETL, 15 DQ checks, covering indexes, marts, and RBAC/RLS security
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -f /microdw/sql/05_etl_procedures.sql `
  -f /microdw/sql/06_dq_checks.sql `
  -f /microdw/sql/07_marts.sql `
  -c "CREATE EXTENSION IF NOT EXISTS pg_stat_statements;"
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -v etl_pw=YOUR_ETL_PW -v reader_pw=YOUR_READER_PW `
  -v padma_pw=YOUR_PADMA_PW -v meghna_pw=YOUR_MEGHNA_PW -v monitor_pw=YOUR_MON_PW `
  -f /microdw/sql/08_security.sql

# 5. Run the DQ-gated ETL pipeline, backups, and automated verification tests
docker compose exec etl-cron bash -c '. /etc/microdw.env && bash /microdw/scripts/run_etl.sh'
docker compose exec db bash /microdw/scripts/nightly_backup.sh
docker compose exec db bash /microdw/scripts/base_backup.sh
docker compose exec db bash /microdw/tests/test_security.sh

# 6. Generate Monthly Excel MIS Pack & open Power BI Desktop project
python -m venv .venv
.\.venv\Scripts\pip.exe install openpyxl "psycopg[binary]"
.\.venv\Scripts\python.exe scripts/make_monthly_pack.py
# Open powerbi/MicroDW_MIS.pbip in Microsoft Power BI Desktop -> Refresh as report_reader
```

**Local Endpoints:** **Power BI Desktop** `powerbi/MicroDW_MIS.pbip` · **Grafana** `http://localhost:3001` · **Prometheus** `http://localhost:9090` · **PostgreSQL 16** `localhost:${PG_PORT}`

---

## Repository Structure

```text
MicroDW/
├── docker-compose.yml              # 6-service platform (Postgres 16, etl-cron, exporters, Prometheus, Grafana)
├── docker/
│   ├── postgres/                   # Tuning, WAL archiving, pg_stat_statements & audit logging configs
│   ├── etl-cron/                   # Nightly ETL scheduler container
│   └── monitoring/                 # Prometheus scrape/alert rules, custom exporter queries & Grafana dashboard JSON
├── sql/
│   ├── 01_schemas.sql              # 6-layer schema architecture
│   ├── 02_dimensions.sql           # Conformed dimensions (SCD Type 2 on branch & member)
│   ├── 03_facts.sql                # 4 fact tables (monthly partitioned repayments & snapshots)
│   ├── 04_src_tables.sql           # Simulated operational LMS source tables
│   ├── 05_etl_procedures.sql       # Watermark-driven, atomic, idempotent PL/pgSQL ETL procedures
│   ├── 06_dq_checks.sql            # 15 automated DQ checks + critical-failure mart gate
│   ├── 07_marts.sql                # Covering indexes, 3 materialized views & Power BI wrapper views
│   ├── 08_security.sql             # Least-privilege RBAC, PII masking & native PostgreSQL RLS
│   ├── gen/                        # Deterministic synthetic data generator & verification scripts
│   └── perf/                       # Before/after & index-selectivity EXPLAIN (ANALYZE, BUFFERS) queries
├── powerbi/
│   ├── MicroDW_MIS.pbip            # Microsoft Power BI Desktop Project entry point
│   ├── MicroDW_MIS.SemanticModel/  # 7-table star model, 26 DAX measures, Region hierarchy & RLS roles
│   └── MicroDW_MIS.Report/         # 4 interactive MIS report pages + bundled base theme
├── scripts/
│   ├── build_m1.sh                 # Full schema & synthetic data bootstrap
│   ├── run_etl.sh                  # ETL orchestrator with flock & out-of-band failure logging
│   ├── nightly_backup.sh           # Compressed logical backup, TOC verification & 7-day retention
│   ├── base_backup.sh              # Physical base backup for PITR
│   ├── restore_drill.sh            # Timed second-database restore & row-count parity check
│   ├── pitr_drill.sh               # Scripted Point-in-Time Recovery drill
│   ├── make_monthly_pack.py        # Automated 5-sheet Excel MIS Pack generator
│   └── generate_powerbi_pbip.py    # Reproducible Power BI Project generator
├── tests/                          # Automated idempotency, crash-recovery, DQ gate, security & ops drills
└── docs/                           # Architecture (.drawio/.svg), data dictionary, KPIs, tuning, runbooks & logs
```
