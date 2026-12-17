# MicroDW — Project Problem Statement

> **Disclaimer:** MicroDW is a personal portfolio project built on **100% synthetic data**. No real member names, national IDs, phone numbers, branch names, or financial records are used anywhere in the project.

---

## 1. Business Context

A microfinance institution (MFI) operating a network of **400 branches across 6 regions** serves hundreds of thousands of borrowers and savers with weekly-instalment loan products (General, Agriculture, Micro-enterprise, Emergency, and Seasonal) alongside member savings accounts.

Day-to-day branch transactions are recorded in an operational Loan Management System (LMS). As the portfolio grows into millions of weekly repayment instalments and daily active-loan positions, management, regional officers, risk teams, and auditors require accurate, timely, and auditable Management Information System (MIS) reporting—without degrading operational workloads or compromising data governance.

---

## 2. Core Problems to Solve

1. **No Analytical Data Model or Historical Attribution**
   - Querying normalized operational LMS tables directly for portfolio risk (PAR30, overdue aging buckets) and multi-year collection trends is slow and error-prone.
   - Operational tables overwrite attributes in place. When a member transfers branches or a branch is reassigned to a new area/region, historical portfolio reports shift retroactively instead of reflecting the organizational hierarchy valid at disbursement.

2. **Fragile, Unlogged Data Loads and Silent Data Defects**
   - Operational systems often permit real-world data anomalies: duplicate national IDs, missing phone numbers, overpaid instalments producing negative loan balances, or late-arriving parent records.
   - Without watermark-based incremental loads, atomic transactions, idempotent upserts, and automated reconciliation checks, rerunning a pipeline duplicates data, a mid-run crash leaves half-loaded tables, and bad numbers silently reach executive dashboards.

3. **Inconsistent Metric Definitions and Slow Reporting Queries**
   - Without a single written metric specification and pre-aggregated reporting marts, different analysts calculate **PAR30**, **collection rate**, **outstanding portfolio**, **disbursement**, and **dropout rate** differently (e.g., mixed grains, double-counting across daily snapshots, or wrong denominators).
   - Unindexed, unpartitioned queries over millions of repayment and daily snapshot rows cause slow dashboard loads and manual spreadsheet rework.

4. **Security Exposure and Untested Database Operations**
   - Shared database logins expose sensitive PII (national IDs, phone numbers) and allow branch/regional analysts to query data outside their jurisdiction.
   - Without automated logical + physical backups, WAL archiving, tested Point-in-Time Recovery (PITR), live monitoring/alerting, and battle-tested incident runbooks, common production incidents (disk filling up from a failing `archive_command`, runaway queries, startup failures, or accidental deletes) risk prolonged downtime or irreversible data loss.

---

## 3. Project Objective

Design, build, verify, and operate **MicroDW**—an end-to-end **PostgreSQL 16** data warehouse running in Docker—that solves both the **data engineering** half (dimensional modeling, incremental logged ETL, data quality gating, query tuning, BI & Excel reporting) and the **database administration / operations** half (RBAC, PII masking, row-level security, backup/PITR, Prometheus/Grafana monitoring, and tested incident runbooks).

---

## 4. Scope Across Four Milestones

| Milestone | Scope & Deliverables | Evidence Kept |
|---|---|---|
| **M1 — Foundation, Data Model & Synthetic Data** | Dockerized PostgreSQL 16; 6-layer schema architecture (`src`, `staging`, `core`, `mart`, `etl`, `dq`); Kimball star schema with documented grains, SCD Type 2 on `dim_branch` and `dim_member`, and monthly range-partitioned `fact_repayment` (and `fact_loan_snapshot`); scalable deterministic synthetic dataset (default 3M+ repayment rows, scalable to 10M) with seasonality, late/default behaviour, and intentionally planted errors (200 duplicate NIDs, 500 null phones, 50 negative balances); data dictionary & Mermaid ER diagram. | Exact table/partition row counts, planted-error verification, ER diagram, data dictionary, design notes |
| **M2 — Incremental ETL & Data Quality** | Watermark-driven, idempotent PL/pgSQL load procedures (`etl.load_*`) with SCD Type 2 handling and `etl.run_log` auditing; shell wrapper (`scripts/run_etl.sh`) that logs `FAILED` runs out-of-band after transaction rollback and schedules via cron; 10+ automated checks in `dq.check_result`; fail-safe gate skipping mart refreshes on any `CRITICAL` failure; automated idempotency and mid-job kill recovery tests. | `etl.run_log`, `dq.check_result`, idempotency & kill-test outputs, `docs/etl_design.md` |
| **M3 — Tuning, Marts & MIS Reporting** | Single source of truth in `docs/metric_definitions.md`; DQ-gated reporting marts (`mart.par_by_branch`, `mart.collection_rate`, `mart.portfolio_summary`); measured `EXPLAIN (ANALYZE, BUFFERS)` before/after performance study on 3 slow queries + 1 unused-index case; Microsoft Power BI Desktop project (`.pbip`, star schema, DAX, RLS, region-to-branch drill-down) connected via read-only role; Python monthly Excel MIS pack (`SUMIFS`, pivot-ready table, conditional formatting). | Raw before/after `EXPLAIN` files, `docs/performance_results.md`, `powerbi/MicroDW_MIS.pbip`, DAX library, `.xlsx` pack |
| **M4 — Security, Backup, Monitoring & Ops** | Least-privilege roles (`dwh_admin`, `etl_runner`, `report_reader`, `branch_analyst`), PII-masked views, region-based Row-Level Security (RLS), SSL/`pg_hba.conf` notes, connection/DDL logging, and denial tests; nightly `pg_dump -Fc` + verification + retention, physical base backup + WAL archiving, timed `restore_drill.sh`, and scripted PITR drill; `pg_stat_statements` + `postgres_exporter` + Prometheus + Grafana with alerts (disk > 80%, backup > 26h); 3 runbooks verified by deliberately breaking the system; final `README.md` with architecture diagram and 5-minute demo script. | Measured restore & PITR times, role-denial logs, broken-and-recovered runbook outputs, `README.md` |
| **Final Review Pass** | Audit with zero code changes: verify every reported number comes from real command output, check SQL for double-counting/wrong denominators, check scripts for mid-failure data loss, and document the 5 hardest design decisions for interviews. | Audit checklist & interview explanations |

---

## 5. Engineering Principles & Constraints

- **Plain SQL & PL/pgSQL first:** All warehouse modeling, ETL, and data quality logic lives in PostgreSQL SQL / PL/pgSQL; Python is restricted to data generation (if used) and Excel report generation.
- **Explicit grains & safe aggregations:** Every fact table declares its grain in SQL comments; semi-additive daily snapshots are never summed across dates.
- **Idempotency & atomicity:** Every ETL load is safe to rerun and leaves zero partial state on failure.
- **Zero fabricated metrics:** Every row count, query timing, restore duration, and test result reported in documentation must come from saved command output under `docs/`.
- **Non-destructive discipline:** No `DROP`, `TRUNCATE` on `core`/`mart`, `rm -rf`, or manual WAL deletion; every destructive drill requires explicit approval.
