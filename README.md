<div align="center">

# MicroDW — Microfinance Data Warehouse

**MicroDW simulates the data platform behind a microfinance programme—showing how to load, validate, secure, back up, monitor, and report on loan and savings data so management gets accurate MIS numbers on time without hurting the live system or exposing member data.**

[![PostgreSQL 16](https://img.shields.io/badge/PostgreSQL-16-4169E1?style=for-the-badge&logo=postgresql&logoColor=white)](https://www.postgresql.org/docs/16/)
[![Docker Compose](https://img.shields.io/badge/Docker_Compose-6_Services-2496ED?style=for-the-badge&logo=docker&logoColor=white)](docker-compose.yml)
[![PL/pgSQL](https://img.shields.io/badge/SQL_%26_PL%2FpgSQL-Core_ETL-336791?style=for-the-badge&logo=postgresql&logoColor=white)](sql/05_etl_procedures.sql)
[![Power BI](https://img.shields.io/badge/Microsoft_Power_BI-PBIP_%2B_DAX-F2C811?style=for-the-badge&logo=powerbi&logoColor=black)](docs/powerbi/README.md)
[![Prometheus](https://img.shields.io/badge/Prometheus-Alerts_%26_Metrics-E6522C?style=for-the-badge&logo=prometheus&logoColor=white)](docker/monitoring/alerts.yml)
[![Grafana](https://img.shields.io/badge/Grafana-Ops_Dashboard-F46800?style=for-the-badge&logo=grafana&logoColor=white)](docker/monitoring/grafana/provisioning/dashboards/microdw_ops.json)
[![Python 3.14](https://img.shields.io/badge/Python-Excel_MIS_Pack-3776AB?style=for-the-badge&logo=python&logoColor=white)](scripts/make_monthly_pack.py)
[![Data](https://img.shields.io/badge/Data-100%25_Synthetic-2ECC71?style=for-the-badge)](docs/problem_statement.md)

[![Milestone 1](https://img.shields.io/badge/M1_Foundation-Complete-success?style=flat-square)](docs/data_dictionary.md)
[![Milestone 2](https://img.shields.io/badge/M2_ETL_%26_DQ-Complete-success?style=flat-square)](docs/etl_design.md)
[![Milestone 3](https://img.shields.io/badge/M3_Tuning_%26_MIS-Complete-success?style=flat-square)](docs/performance_results.md)
[![Milestone 4](https://img.shields.io/badge/M4_Security_%26_Ops-Complete-success?style=flat-square)](docs/security_notes.md)

</div>

---

> **Personal Project Disclaimer:** MicroDW is a **personal portfolio project built on 100% synthetic data**. Every member name (`Member 0000001`), national ID (`SYN##########`), phone number (`000-####-####`), branch, and loan transaction is deterministically generated—no real people or institutions are represented. **Every row count, query timing, restore duration, and test result below comes directly from saved command output under [`docs/`](docs/).**

---

## Problem Statement

A microfinance institution running **400 branches across 6 regions** manages hundreds of thousands of borrowers and millions of weekly loan instalments in an operational Loan Management System (LMS). Querying the LMS directly for portfolio risk (**PAR30**, overdue buckets, 12-month collection rate) degrades branch operations, overwrites historical branch/member attribution, lets operational defects enter management reports, and exposes sensitive PII without tested backups, PITR, monitoring, or incident runbooks.

**MicroDW** delivers both the **data warehouse / MIS engineering half** and the **PostgreSQL server administration / operations half** in one reproducible Docker Compose stack. See the full [Problem Statement](docs/problem_statement.md).

---

## Architecture

<p align="center">
  <a href="docs/architecture.drawio.svg">
    <img src="docs/architecture.drawio.svg" alt="MicroDW Multi-Colored draw.io Architecture Diagram" width="100%" />
  </a>
</p>

<p align="center">
  <a href="https://app.diagrams.net/#Uhttps%3A%2F%2Fraw.githubusercontent.com%2FAmit20111%2FMicroDW%2Fmain%2Fdocs%2Farchitecture.drawio">
    <img src="https://img.shields.io/badge/Open_%26_Edit_in-draw.io-F08705?style=for-the-badge&logo=diagramsdotnet&logoColor=white" alt="Open and Edit in draw.io" />
  </a>
  &nbsp;
  <a href="docs/architecture.drawio">
    <img src="https://img.shields.io/badge/Source-docs%2Farchitecture.drawio-334155?style=for-the-badge" alt="draw.io Source File" />
  </a>
</p>

<details>
<summary><b>View Interactive Color-Coded Mermaid Diagram</b></summary>

```mermaid
flowchart LR
    classDef srcStyle fill:#0284C7,stroke:#38BDF8,stroke-width:2.5px,color:#FFFFFF,font-weight:bold
    classDef stgStyle fill:#0369A1,stroke:#7DD3FC,stroke-width:2px,stroke-dasharray:5 3,color:#E0F2FE,font-weight:bold
    classDef coreStyle fill:#6D28D9,stroke:#A78BFA,stroke-width:2.5px,color:#FFFFFF,font-weight:bold
    classDef dqStyle fill:#D97706,stroke:#FBBF24,stroke-width:2.5px,color:#FFFFFF,font-weight:bold
    classDef skipStyle fill:#BE123C,stroke:#FB7185,stroke-width:2.5px,color:#FFFFFF,font-weight:bold
    classDef martStyle fill:#059669,stroke:#34D399,stroke-width:2.5px,color:#FFFFFF,font-weight:bold
    classDef rlsStyle fill:#9D174D,stroke:#F472B6,stroke-width:2.5px,color:#FFFFFF,font-weight:bold
    classDef cronStyle fill:#0891B2,stroke:#22D3EE,stroke-width:2px,color:#FFFFFF,font-weight:bold
    classDef bkpStyle fill:#E11D48,stroke:#FDA4AF,stroke-width:2px,color:#FFFFFF,font-weight:bold
    classDef monStyle fill:#EA580C,stroke:#FB923C,stroke-width:2.5px,color:#FFFFFF,font-weight:bold

    SRC[("src.*<br/>Simulated LMS<br/>6 tables + updated_at")]:::srcStyle -->|"watermark - 10 min"| STG["staging.*<br/>UNLOGGED"]:::stgStyle
    STG -->|"Atomic Upsert + SCD2"| CORE[("core.*<br/>Star Schema + RLS<br/>5 dims + 4 facts")]:::coreStyle
    CORE -->|"90-day daily"| SNAP["core.fact_loan_snapshot<br/>Monthly Partitions"]:::coreStyle
    CORE --> DQ["dq.run_checks<br/>15 Checks"]:::dqStyle
    SNAP --> DQ
    DQ -->|"0 CRITICAL fails"| MART[("mart.*<br/>3 Materialized Views<br/>1.0–3.9 ms")]:::martStyle
    DQ -->|"Any CRITICAL fail"| SKIP["SKIPPED + ALERT"]:::skipStyle
    MART -->|"report_reader"| PBI["Power BI Desktop<br/>.pbip • 26 DAX • 4 Pages"]:::dqStyle
    MART -->|"report_reader"| XL["Excel MIS Pack<br/>30 SUMIFS + Pivot + CF"]:::martStyle
    CORE -->|"branch_analyst RLS"| ANA["analyst_padma /<br/>analyst_meghna"]:::rlsStyle
    CRON["etl-cron 02:30 Dhaka<br/>scripts/run_etl.sh"]:::cronStyle -.orchestrates & logs<br/>FAILED out-of-band.-> LOG[("etl.run_log")]:::cronStyle
    CORE -->|"pg_dump + basebackup + WAL"| BKP[("Backups & PITR<br/>Restore 61.7s / PITR 45.6s")]:::bkpStyle
    CORE -->|"dwh_monitor"| EXP["postgres_exporter +<br/>node_exporter"]:::monStyle
    EXP --> PROM["Prometheus :9090<br/>4 Alert Rules"]:::monStyle
    PROM --> GRAF["Grafana :3001<br/>6-Panel Ops Dashboard"]:::monStyle
```

</details>

---

## Job Requirement → Project Mapping

| Job Requirement | How MicroDW Demonstrates It | Verified Evidence |
|---|---|---|
| **Dimensional Data Modeling** | Kimball star schema (5 conformed dims, 4 facts with documented grains, SCD Type 2 on `dim_branch` & `dim_member`, monthly range-partitioned `fact_repayment` & `fact_loan_snapshot`) | [data_dictionary.md](docs/data_dictionary.md), [02_dimensions.sql](sql/02_dimensions.sql), [03_facts.sql](sql/03_facts.sql) |
| **Incremental ETL & Data Quality** | Watermark-driven PL/pgSQL procedures, `INSERT ... ON CONFLICT DO UPDATE` with `IS DISTINCT FROM` guards, out-of-band `FAILED` wrapper logging, cron scheduling, 15 DQ checks & critical mart gate | [etl_design.md](docs/etl_design.md), [test_idempotency.txt](docs/m2/test_idempotency.txt), [test_kill_midway.txt](docs/m2/test_kill_midway.txt), [test_dq_gate.txt](docs/m2/test_dq_gate.txt) |
| **SQL Performance Tuning** | Covering indexes (`INCLUDE`), direct partition-key pruning (73 → 12 partitions), `VACUUM ANALYZE`, pre-aggregated marts, and a cost-based unused-index study—all measured with `EXPLAIN (ANALYZE, BUFFERS)` | [performance_results.md](docs/performance_results.md), [docs/perf/](docs/perf/) |
| **MIS & BI Reporting** | Written KPI specification (`PAR30`, capped collection rate, dropout rate, overdue buckets), 4-page **Microsoft Power BI Desktop** project (`.pbip`, star schema, 26 DAX measures, Region → Area → Branch hierarchy & RLS), and automated Excel MIS pack (`SUMIFS`, Pivot Table, conditional formatting) | [metric_definitions.md](docs/metric_definitions.md), [powerbi/MicroDW_MIS.pbip](powerbi/MicroDW_MIS.pbip), [docs/powerbi/](docs/powerbi/README.md), [make_monthly_pack.py](scripts/make_monthly_pack.py) |
| **Database Security & Governance** | Least-privilege roles (`dwh_admin`, `etl_runner`, `report_reader`, `branch_analyst` with personal logins `analyst_padma` / `analyst_meghna`), PII-masked view, native region RLS, SSL/`pg_hba.conf` hardening, connection & DDL logging | [08_security.sql](sql/08_security.sql), [security_notes.md](docs/security_notes.md), [test_security.txt](docs/m4/test_security.txt), [audit_log_sample.txt](docs/m4/audit_log_sample.txt) |
| **Backup, Restore & PITR** | Automated `pg_dump -Fc` with `pg_restore --list` verification & 7-day retention, `pg_basebackup` + continuous WAL archiving, timed second-database restore drill, and scripted Point-in-Time Recovery drill | [nightly_backup.txt](docs/m4/nightly_backup.txt), [base_backup.txt](docs/m4/base_backup.txt), [restore_drill.txt](docs/m4/restore_drill.txt), [pitr_drill.txt](docs/m4/pitr_drill.txt) |
| **Monitoring, Alerting & Incident Ops** | `pg_stat_statements`, `postgres_exporter`, `node_exporter`, Prometheus (disk > 80% & backup > 26h alerts), Grafana 6-panel ops dashboard, and 3 incident runbooks verified by breaking the system on purpose | [monitoring_verification.txt](docs/m4/monitoring_verification.txt), [01_disk_full_wal.md](docs/runbooks/01_disk_full_wal.md), [02_db_wont_start.md](docs/runbooks/02_db_wont_start.md), [03_runaway_query.md](docs/runbooks/03_runaway_query.md) |

---

## Real Measured Results

### M1 — Foundation & Synthetic Scale (`tag: m1`)
* Default laptop scale (`REPAY_TARGET=3,000,000`, `AS_OF=2026-12-15`; generator **77 s**, initial full load **239 s**; scalable to `10M`):
  * `core.fact_repayment`: **3,119,656** rows (73 monthly partitions; `default`: **0**), `core.fact_loan_snapshot`: **1,426,533** rows (90-day window), `core.fact_savings`: **900,077**, `core.fact_disbursement`: **240,000**, `core.dim_member`: **180,001**, `core.dim_branch`: **401** (400 branches in 6 regions + `-1` Unknown).
* **Planted defects verified ([m1_planted_errors.txt](docs/m1_planted_errors.txt)):** **200** duplicate national IDs, **500** null phone numbers, **50** negative balances, **4** zero-loan branches; **9.82%** late payers (>7 days); **1,501** loans in `90+` DPD.

### M2 — Incremental ETL & Data Quality (`tag: m2`)
* **15 DQ checks ([dq_check_result_latest.txt](docs/m2/dq_check_result_latest.txt)):** **9 / 9 `CRITICAL` PASS** (exact `src` vs `core` count & sum parity to the paisa, `0` unknown keys, `0` SCD2 errors, `-0.654%` day-over-day delta); **5 `WARNING` checks** catch all planted defects.
* **Automated tests:** Idempotency **PASS** (**0** rows inserted/updated on rerun, identical checksums); Mid-job kill **PASS** (rollback verified, `FAILED` logged out-of-band, **300** payments recovered on rerun); Critical DQ gate **PASS** (`etl.refresh_marts` logged `SKIPPED`).

### M3 — Query Tuning, Marts & MIS Reporting (`tag: m3`)
Measured with `EXPLAIN (ANALYZE, BUFFERS)` ([performance_results.md](docs/performance_results.md), raw plans in [`docs/perf/`](docs/perf/)):

| Query | Before (`core` naive) | After (`core` pruned + indexed) | After (`mart`) | Speedup (Mart) | Buffer Reduction |
|---|---:|---:|---:|---:|---:|
| **Q1: PAR30 by branch (1 day)** | 165.809 ms *(17,393 buffers)* | 13.605 ms *(3,077 buffers)* | **1.039 ms** *(323 buffers)* | **159.6×** | **−98.1%** |
| **Q2: Collection rate (12 months)** | 423.736 ms *(35,426 buffers)* | 220.184 ms *(8,608 buffers)* | **2.124 ms** *(113 buffers)* | **199.5×** | **−99.7%** |
| **Q3: Top 3 branches per region** | 432.655 ms *(52,758 buffers)* | 97.532 ms *(11,653 buffers)* | **3.880 ms** *(439 buffers)* | **111.5×** | **−99.2%** |

* **Unused-index study:** `dpd_bucket = 'current'` (~80% of rows) → planner skips index (`Parallel Seq Scan`, **106.212 ms**); `dpd_bucket = '61-90'` (~0.7% of rows) → planner uses `Bitmap Index Scan` (**17.080 ms**).
* **BI & Excel:** **Microsoft Power BI Desktop** project ([`powerbi/MicroDW_MIS.pbip`](powerbi/MicroDW_MIS.pbip), star schema with 7 Postgres tables, `Region → Area → Branch` hierarchy, **26** DAX measures including semi-additive `Active Portfolio` & `PAR30 WoW bps`, `Padma_Analyst`/`Meghna_Analyst` RLS roles, and 4 report pages); Excel pack with 5 sheets, **30** `SUMIFS` formulas, conditional formatting above **10% PAR30** (**217** branches flagged), and a **4,752-row** Pivot Table.

### M4 — Security, Backup, PITR, Monitoring & Ops (`tag: m4`)
* **RBAC, PII Masking & RLS ([test_security.txt](docs/m4/test_security.txt)):** **19 / 19 PASS** — `analyst_padma` sees only `Padma` (**72** branches, **3,239** active loans, **0** non-Padma rows); `report_reader` & analysts denied raw `core.dim_member`, `src.*`, and all writes; `core.v_dim_member_masked` hides NID/phone (`SYN******9770`, `***-****-6810`).
* **Backups & Measured Restore / PITR:**
  * Logical backup (`nightly_backup.sh`): **157 MB**, **1,114** TOC entries verified with `pg_restore --list`, **39 s**.
  * Timed restore drill (`restore_drill.sh`): **61.74 s** into `microdw_restore_drill`, **0** row-count differences across all 19 `src`/`core`/`mart` tables.
  * Physical base backup (`base_backup.sh`): **389 MB**, **64 s**, continuous WAL archiving active.
  * Point-in-Time Recovery drill ([pitr_drill.txt](docs/m4/pitr_drill.txt)): **100** rows deleted at `10:09:37+00`, recovered in an isolated `postgres:16` instance to `10:08:37+00` (**1 minute prior**) in **45.56 s** — all **100 / 100** rows recovered.
* **Monitoring:** Prometheus (`http://localhost:9090`) scraping `postgres_exporter` & `node_exporter` (**UP**) with 4 alert rules (`MicroDWDiskUsageHigh > 80%`, `MicroDWBackupStale > 26h`, `MicroDWArchiveCommandFailing`, `MicroDWETLStale`); Grafana (`http://localhost:3001`) with 6-panel ops dashboard.
* **Tested Incident Runbooks (all 3 broken & recovered on purpose):**
  1. [01_disk_full_wal.md](docs/runbooks/01_disk_full_wal.md) — Broke `archive_command = '/bin/false'` (`failed_count`: 0 → 3, `.ready` WAL piled up), fixed `archive_command` (**never deleted WAL by hand**), PostgreSQL archived & cleared `.ready` back to **0**.
  2. [02_db_wont_start.md](docs/runbooks/02_db_wont_start.md) — Injected invalid `conf.d` parameter (`Status=restarting ExitCode=1`), diagnosed via `docker logs`, removed bad file, restarted healthy (`3,119,668` repayments intact).
  3. [03_runaway_query.md](docs/runbooks/03_runaway_query.md) — Launched 120 s `report_reader` query, diagnosed PID `1722` via `pg_stat_activity`, cancelled cleanly via `pg_cancel_backend(1722)`.

---

## 5-Minute Live Demo Script

1. **Minute 1 — Star Schema & Partitioning:** Show [data_dictionary.md](docs/data_dictionary.md) ER diagram and explain why `fact_repayment` is range-partitioned monthly on `due_date` with PK `(loan_key, instalment_no, due_date)`. Run `SELECT count(*) FROM core.fact_repayment;` (`3,119,668`).
2. **Minute 2 — Idempotent ETL, Out-of-Band Failure Logging & DQ Gate:** Show `etl.run_log` and `dq.check_result` (`0 CRITICAL`, `5 WARNING` catching the planted 200 dup NIDs / 500 null phones / 50 negative balances). Explain why a rolled-back transaction also rolls back its own log row, so `run_etl.sh` writes `FAILED` from a separate connection.
3. **Minute 3 — Measured Query Tuning & BI Reporting:** Walk through the **159.6×–199.5×** speedup in [performance_results.md](docs/performance_results.md) and the unused-index example (`current` vs `61-90`). Open **`powerbi/MicroDW_MIS.pbip`** in Power BI Desktop to show the star model, semi-additive DAX measures, **Region → Area → Branch** drill-down, and **View as `Padma_Analyst`** RLS; then open the Excel MIS Pack to show live `SUMIFS` and conditional formatting.
4. **Minute 4 — Security (PII Masking & Native RLS):** Run `tests/test_security.sh` (or query `core.dim_branch` side-by-side as `analyst_padma` vs `analyst_meghna`, and show `report_reader` denied on `core.dim_member` while reading `core.v_dim_member_masked`).
5. **Minute 5 — Operations, PITR & Monitoring:** Open Grafana (`http://localhost:3001`) and Prometheus Alerts (`http://localhost:9090/alerts`). Highlight the **61.74 s** restore drill, **45.56 s** PITR drill (`100` deleted rows recovered to `-1 min`), and the golden WAL rule from Runbook 01 (*fix `archive_command`, never delete WAL files manually*).

---

## Quick Start

```powershell
# 1. Configure local secrets (.env is git-ignored; set PG_PORT=5433 if local Postgres uses 5432)
Copy-Item .env.example .env

# 2. Start all 6 Docker services (Postgres 16, etl-cron, exporters, Prometheus, Grafana)
docker compose up -d --build

# 3. Build M1 (star schema + 3.12M synthetic repayments + initial load)
docker compose exec db bash /microdw/scripts/build_m1.sh

# 4. Deploy M2 (ETL + DQ), M3 (indexes + marts), M4 (RBAC + RLS + pg_stat_statements)
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -f /microdw/sql/05_etl_procedures.sql `
  -f /microdw/sql/06_dq_checks.sql `
  -f /microdw/sql/07_marts.sql `
  -c "CREATE EXTENSION IF NOT EXISTS pg_stat_statements;"
docker compose exec db psql -X -v ON_ERROR_STOP=1 -U dwh_admin -d microdw `
  -v etl_pw=YOUR_ETL_PW -v reader_pw=YOUR_READER_PW `
  -v padma_pw=YOUR_PADMA_PW -v meghna_pw=YOUR_MEGHNA_PW -v monitor_pw=YOUR_MON_PW `
  -f /microdw/sql/08_security.sql

# 5. Run DQ-gated ETL, logical & physical backups, and security verification
docker compose exec etl-cron bash -c '. /etc/microdw.env && bash /microdw/scripts/run_etl.sh'
docker compose exec db bash /microdw/scripts/nightly_backup.sh
docker compose exec db bash /microdw/scripts/base_backup.sh
docker compose exec db bash /microdw/tests/test_security.sh

# 6. Generate Monthly Excel MIS Pack & open Power BI Project (.pbip)
python -m venv .venv
.\.venv\Scripts\pip.exe install openpyxl "psycopg[binary]"
.\.venv\Scripts\python.exe scripts/make_monthly_pack.py
# Open powerbi/MicroDW_MIS.pbip in Microsoft Power BI Desktop -> Refresh as report_reader
```

*Services:* **Power BI Desktop** `powerbi/MicroDW_MIS.pbip` (connects to `localhost:${PG_PORT}`) · **Grafana** `http://localhost:3001` · **Prometheus** `http://localhost:9090` · **PostgreSQL 16** `localhost:${PG_PORT}`
