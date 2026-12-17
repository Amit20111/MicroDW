<div align="center">

# MicroDW — Microfinance Data Warehouse

**MicroDW simulates the data platform behind a microfinance programme—showing how to load, validate, secure, back up, monitor, and report on loan and savings data so management gets accurate MIS numbers on time without hurting the live system or exposing member data.**

[![PostgreSQL 16](https://img.shields.io/badge/PostgreSQL-16-4169E1?style=for-the-badge&logo=postgresql&logoColor=white)](https://www.postgresql.org/docs/16/)
[![Docker Compose](https://img.shields.io/badge/Docker_Compose-Ready-2496ED?style=for-the-badge&logo=docker&logoColor=white)](docker-compose.yml)
[![PL/pgSQL](https://img.shields.io/badge/SQL_%26_PL%2FpgSQL-Core_ETL-336791?style=for-the-badge&logo=postgresql&logoColor=white)](sql/05_etl_procedures.sql)
[![Metabase](https://img.shields.io/badge/Metabase-BI_Dashboard-509EE3?style=for-the-badge&logo=metabase&logoColor=white)](docs/metabase/README.md)
[![Python 3.14](https://img.shields.io/badge/Python-Excel_MIS_Pack-3776AB?style=for-the-badge&logo=python&logoColor=white)](scripts/make_monthly_pack.py)
[![Data](https://img.shields.io/badge/Data-100%25_Synthetic-2ECC71?style=for-the-badge)](docs/problem_statement.md)

[![Milestone 1](https://img.shields.io/badge/M1_Foundation-Complete-success?style=flat-square)](docs/data_dictionary.md)
[![Milestone 2](https://img.shields.io/badge/M2_ETL_%26_DQ-Complete-success?style=flat-square)](docs/etl_design.md)
[![Milestone 3](https://img.shields.io/badge/M3_Tuning_%26_MIS-Complete-success?style=flat-square)](docs/performance_results.md)
[![Milestone 4](https://img.shields.io/badge/M4_Security_%26_Ops-Planned-lightgrey?style=flat-square)](docs/problem_statement.md)

</div>

---

> **Disclaimer:** MicroDW is a **personal portfolio project built on 100% synthetic data**. Every member name (`Member 0000001`), national ID (`SYN##########`), phone number (`000-####-####`), branch, and loan transaction is deterministically generated. **Every metric, row count, and query timing below comes directly from saved command output under [`docs/`](docs/).**

---

## Problem Statement

A microfinance institution running **400 branches across 6 regions** manages hundreds of thousands of borrowers and millions of weekly loan instalments in an operational Loan Management System (LMS). Querying the LMS directly for portfolio risk (**PAR30**, overdue aging buckets, 12-month collection rate) degrades branch operations, overwrites historical branch/member attribution, lets operational data defects silently enter management reports, and lacks consistent KPI definitions.

**MicroDW** solves this with a layered **PostgreSQL 16** star-schema warehouse, watermark-driven idempotent ETL, fail-safe data quality gating, measured query tuning, a read-only Metabase dashboard, and an automated Excel monthly MIS pack. See the full [Problem Statement](docs/problem_statement.md).

---

## Architecture

```mermaid
flowchart LR
    SRC[("src.*<br/>Simulated LMS<br/>(6 tables + updated_at)")] -->|"watermark - 10 min<br/>(PL/pgSQL)"| STG["staging.*<br/>(UNLOGGED)"]
    STG -->|"Upsert + SCD Type 2<br/>(atomic CALL)"| CORE[("core.*<br/>Star Schema<br/>5 dims + 4 facts")]
    CORE -->|"90-day daily<br/>snapshot"| SNAP["core.fact_loan_snapshot<br/>(monthly partitions)"]
    CORE --> DQ["dq.run_checks<br/>(15 checks)"]
    SNAP --> DQ
    DQ -->|"0 CRITICAL fails"| MART[("mart.*<br/>3 Materialized Views<br/>+ Region View")]
    DQ -->|"Any CRITICAL fail"| SKIP["SKIPPED + ALERT"]
    MART -->|"report_reader<br/>(read-only)"| MB["Metabase<br/>4-Tab MIS Dashboard"]
    MART -->|"report_reader<br/>(read-only)"| XL["Excel MIS Pack<br/>SUMIFS + Pivot + CF"]
    CRON["etl-cron<br/>scripts/run_etl.sh<br/>(02:30 Asia/Dhaka)"] -.orchestrates & logs<br/>FAILED out-of-band.-> LOG[("etl.run_log")]
```

---

## Milestone Roadmap & Status

| Milestone | Tag | Scope | Status | Evidence |
|---|---|---|---|---|
| **M1 — Foundation & Data Model** | `m1` | Dockerized PostgreSQL 16, 6 schemas, Kimball star schema (SCD Type 2 on branch & member), monthly range-partitioned `fact_repayment` & `fact_loan_snapshot`, deterministic 3M+ synthetic dataset with planted defects | ![Complete](https://img.shields.io/badge/Complete-2ECC71?style=flat-square) | [data_dictionary.md](docs/data_dictionary.md), [m1_row_counts.txt](docs/m1_row_counts.txt), [m1_planted_errors.txt](docs/m1_planted_errors.txt), [design_notes_m1.md](docs/design_notes_m1.md) |
| **M2 — Incremental ETL & Data Quality** | `m2` | Watermark-driven PL/pgSQL procedures, SCD2 hash detection, `etl.run_log`, `run_etl.sh` with out-of-band `FAILED` logging & cron container, 15 DQ checks, critical DQ mart gate, idempotency & kill-midway tests | ![Complete](https://img.shields.io/badge/Complete-2ECC71?style=flat-square) | [etl_design.md](docs/etl_design.md), [dq_check_result_latest.txt](docs/m2/dq_check_result_latest.txt), [test_idempotency.txt](docs/m2/test_idempotency.txt), [test_kill_midway.txt](docs/m2/test_kill_midway.txt), [test_dq_gate.txt](docs/m2/test_dq_gate.txt) |
| **M3 — Tuning, Marts & MIS Reporting** | `m3` | Written KPI definitions, 3 DQ-gated materialized views, covering indexes & partition pruning with measured before/after `EXPLAIN (ANALYZE, BUFFERS)`, Metabase 4-tab dashboard (`report_reader`), Python Excel monthly pack | ![Complete](https://img.shields.io/badge/Complete-2ECC71?style=flat-square) | [metric_definitions.md](docs/metric_definitions.md), [performance_results.md](docs/performance_results.md), [docs/perf/](docs/perf/), [docs/metabase/](docs/metabase/README.md), [design_notes_m3.md](docs/design_notes_m3.md) |
| **M4 — Security, Backup, Monitoring & Ops** | — | RBAC, PII masking, region RLS, nightly `pg_dump` + WAL archiving + PITR drill, Prometheus/Grafana monitoring, 3 broken-and-recovered incident runbooks | ![Planned](https://img.shields.io/badge/Planned-95A5A6?style=flat-square) | Planned next |

---

## Measured Results

### 1. Synthetic Dataset Scale & Planted Errors (M1)

Measured at default laptop scale (`REPAY_TARGET=3,000,000`, `AS_OF=2026-12-15`, generator **77 s**, initial full load **239 s**; scalable via `REPAY_TARGET` to `10,000,000`):

| Layer / Table | Measured Rows | Notes |
|---|---:|---|
| `core.dim_date` | **2,191** | 2022-01-01 to 2027-12-31 (Friday weekend, Jul–Jun fiscal year) |
| `core.dim_branch` | **401** | 400 branches across 6 fictional river regions (48 areas) + `-1` Unknown (SCD Type 2) |
| `core.dim_member` | **180,001** | 180,000 members + `-1` Unknown (SCD Type 2 on branch, status, phone) |
| `core.dim_loan` | **240,001** | 240,000 loans + `-1` Unknown (SCD Type 1) |
| `core.fact_disbursement` | **240,000** | Grain: 1 row per loan disbursement |
| `core.fact_repayment` | **3,119,656** | Grain: 1 row per loan × weekly instalment; 73 monthly partitions (`default`: 0 rows) |
| `core.fact_loan_snapshot` | **1,426,533** | Grain: 1 row per active loan × day (90-day rolling window, monthly partitions) |
| `core.fact_savings` | **900,077** | Grain: 1 row per savings transaction |

* **Planted defects verified in both `src` and `core`:** **200** duplicate national IDs, **500** null phone numbers, **50** negative loan balances, **4** newly opened zero-loan branches (`BR0397`–`BR0400`).
* **Portfolio realism:** **9.82%** late payers (>7 days late/overdue), **1,501** loans in `90+` DPD (`36.31M` BDT principal), seasonal disbursement peaks in pre-Eid and cultivation months.

### 2. Incremental ETL & Data Quality Proof (M2)

* **15 automated checks (`dq.check_result`):** **9 / 9 `CRITICAL` checks PASS** (exact `src` vs `core` row-count & currency reconciliation to the paisa, `0` unknown keys, `0` default-partition rows, `0` SCD2 integrity violations, `-0.654%` day-over-day portfolio delta). **5 `WARNING` checks** catch every planted defect (`200` dup NIDs, `500` null phones, `50` negative balances, `50` overpaid instalments, `4` zero-loan branches).
* **Idempotency test ([`test_idempotency.txt`](docs/m2/test_idempotency.txt)):** `RESULT: PASS` — second consecutive run produced identical table checksums across all 8 `core` tables and **0** inserted/updated rows.
* **Mid-job kill test ([`test_kill_midway.txt`](docs/m2/test_kill_midway.txt)):** `RESULT: PASS` — `pg_terminate_backend` killed `etl.load_repayments` mid-transaction; `fact_repayment` checksum and watermark remained unchanged, `run_etl.sh` logged `FAILED` out-of-band with an `ALERT:`, and the recovery rerun loaded all **300** pending payments cleanly.
* **Critical DQ gate test ([`test_dq_gate.txt`](docs/m2/test_dq_gate.txt)):** `RESULT: PASS` — simulated late loan feed triggered 3 `CRITICAL` failures and blocked `etl.refresh_marts` (`SKIPPED`).

### 3. Query Performance Tuning (M3)

Every timing below was captured with `EXPLAIN (ANALYZE, BUFFERS)` on PostgreSQL 16 (raw plans in [`docs/perf/`](docs/perf/) — full write-up in [`docs/performance_results.md`](docs/performance_results.md)):

| Query | Before (`core` naive) | After (`core` pruned + indexed) | After (`mart` summary) | Speedup (Mart) | Buffer Reduction |
|---|---:|---:|---:|---:|---:|
| **Q1: PAR30 by branch (1 day)** | 165.809 ms *(17,393 buffers)* | 13.605 ms *(3,077 buffers)* | **1.039 ms** *(323 buffers)* | **159.6×** | **−98.1%** |
| **Q2: Collection rate (12 months)** | 423.736 ms *(35,426 buffers)* | 220.184 ms *(8,608 buffers)* | **2.124 ms** *(113 buffers)* | **199.5×** | **−99.7%** |
| **Q3: Top 3 branches per region** | 432.655 ms *(52,758 buffers)* | 97.532 ms *(11,653 buffers)* | **3.880 ms** *(439 buffers)* | **111.5×** | **−99.2%** |

* **Unused-index study ([`unused_index_example.txt`](docs/perf/unused_index_example.txt)):** On `ix_fact_loan_snapshot_dpd_bucket`, PostgreSQL ignores the B-tree index for low-selectivity `dpd_bucket = 'current'` (~80% of rows → `Parallel Seq Scan`, **106.212 ms**) and uses `Bitmap Index Scan` for selective `dpd_bucket = '61-90'` (~0.7% of rows → **17.080 ms**).

### 4. BI Dashboard & Monthly Excel Pack (M3)

* **Metabase (`http://localhost:3000`):** Connected via read-only role `report_reader`. 4 tabs (**Portfolio Overview**, **PAR Trend by Region**, **Collection Performance**, **Branch Drill-Down**), 12 verified SQL cards, interactive **Region → Branch** drill-down, exported to [`docs/metabase/microdw_dashboard_export.json`](docs/metabase/microdw_dashboard_export.json).
* **Excel Monthly MIS Pack (`scripts/make_monthly_pack.py`):** Generates a 5-sheet `.xlsx` workbook via `report_reader` (`Executive Summary`, `Portfolio Trend`, `PAR by Branch`, `Collection Rate`, `Pivot Data`) featuring **30 live `SUMIFS` formulas**, conditional formatting highlighting branches above the configurable **10% PAR30** threshold (**217** of 396 active branches), and a **4,752-row** Pivot-ready Excel Table (`MicroDW_PivotData`).

---

## Quick Start

```powershell
# 1. Configure local environment (edit passwords; set PG_PORT=5433 if local Postgres uses 5432)
Copy-Item .env.example .env

# 2. Start PostgreSQL 16, nightly ETL cron container, and Metabase
docker compose up -d --build

# 3. Build M1 (schemas, star schema, 3.12M synthetic repayments, initial load & verification)
docker compose exec db bash /microdw/scripts/build_m1.sh

# 4. Deploy M2 (incremental ETL + 15 DQ checks) & M3 (indexes, marts, read-only role)
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -f /microdw/sql/05_etl_procedures.sql `
  -f /microdw/sql/06_dq_checks.sql `
  -f /microdw/sql/07_marts.sql
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -v reader_password="YOUR_READER_PASSWORD" -f /microdw/sql/07b_report_reader.sql

# 5. Run the DQ-gated incremental ETL (populates mart.* materialized views)
docker compose exec etl-cron bash -c '. /etc/microdw.env && bash /microdw/scripts/run_etl.sh'

# 6. Run automated M2 test suite
docker compose exec db bash /microdw/tests/test_idempotency.sh
docker compose exec db bash /microdw/tests/test_kill_midway.sh
docker compose exec db bash /microdw/tests/test_dq_gate.sh

# 7. Provision Metabase 4-tab dashboard & generate Monthly Excel MIS Pack
python -m venv .venv
.\.venv\Scripts\pip.exe install openpyxl "psycopg[binary]"
.\.venv\Scripts\python.exe scripts/setup_metabase.py
.\.venv\Scripts\python.exe scripts/make_monthly_pack.py
```

---

## Repository Layout

```text
MicroDW/
├── docker-compose.yml            # PostgreSQL 16, etl-cron scheduler, Metabase
├── docker/etl-cron/              # Nightly cron container (02:30 Asia/Dhaka)
├── sql/
│   ├── 01_schemas.sql            # src, staging, core, mart, etl, dq
│   ├── 02_dimensions.sql         # dim_date, SCD2 dim_branch & dim_member, dim_product, dim_loan
│   ├── 03_facts.sql              # 4 facts (monthly range-partitioned repayment & snapshot)
│   ├── 04_src_tables.sql         # Simulated LMS operational source tables
│   ├── 05_etl_procedures.sql     # Watermark-driven, idempotent PL/pgSQL ETL + SCD2
│   ├── 06_dq_checks.sql          # 15 DQ checks + critical-failure mart refresh gate
│   ├── 07_marts.sql              # Covering indexes + 3 materialized views + region view
│   ├── 07b_report_reader.sql     # Least-privilege read-only role for BI
│   ├── gen/                      # Deterministic synthetic generator, initial load & verifiers
│   └── perf/                     # Before/after & unused-index EXPLAIN ANALYZE queries
├── scripts/
│   ├── build_m1.sh               # M1 build + row count / planted error capture
│   ├── run_etl.sh                # ETL wrapper with flock & out-of-band FAILED logging
│   ├── setup_metabase.py         # Automated Metabase setup, 12 cards & 4-tab dashboard export
│   └── make_monthly_pack.py      # Monthly Excel MIS pack (SUMIFS, Pivot Table, CF)
├── tests/                        # Automated idempotency, kill-midway & DQ gate tests
└── docs/
    ├── problem_statement.md      # Full project problem statement & scope
    ├── data_dictionary.md        # Schema reference & Mermaid ER diagrams
    ├── etl_design.md             # ETL/DQ design + real dq.check_result output
    ├── metric_definitions.md     # Single source of truth for KPI formulas
    ├── performance_results.md    # Measured before/after EXPLAIN study
    ├── design_notes_m1.md / m3.md
    ├── m2/                       # Saved M2 test & run_log outputs
    ├── perf/                     # Saved raw EXPLAIN (ANALYZE, BUFFERS) plans
    └── metabase/                 # Dashboard export JSON & verification logs
```
