# MicroDW — Technical Design & Architecture Documentation

| Field | Value |
|---|---|
| **Document ID** | `MICRODW-TDD-001` |
| **Version** | `1.0` |
| **Status** | Production-Style Reference (Verified) |
| **Platform** | PostgreSQL 16 · Docker Compose (6 Services) · Microsoft Power BI Desktop · Python 3 · Prometheus & Grafana |
| **API Reference** | [`docs/API_REFERENCE.md`](API_REFERENCE.md) |
| **Data Classification** | **100% Synthetic** — zero real personal, institutional, or financial records |

---

## 1. Executive Overview & Scope

### 1.1 Business Problem
Microfinance institutions (MFIs) operating large branch networks face chronic contention when portfolio risk (PAR30/PAR90), collection efficiency, member dropout, and savings flows are queried directly against transactional Loan Management Systems (LMS). Ad-hoc reporting degrades branch operations, produces conflicting KPI definitions (such as averaging branch percentages or double-counting daily loan balances), and lacks row-level regional isolation or verified disaster recovery.

### 1.2 System Objectives
MicroDW solves these challenges through a decoupled analytical warehouse modeled on an MFI network of **400 branches across 6 regions**:
1. **Dimensional Integrity:** Enforce explicit grains, SCD Type 2 history, and `-1` sentinel keys so historical branch/member reassignments never corrupt prior-period reporting.
2. **Reliable Incremental Ingestion:** Guarantee atomic, idempotent nightly loads with automated reconciliation and a fail-safe circuit breaker before marts refresh.
3. **Predictable Sub-5 ms Analytics:** Deliver `111×–199×` analytical query speedups through monthly range partitioning, covering indexes, and pre-aggregated reporting marts.
4. **Defense-in-Depth Security:** Enforce least-privilege RBAC, PII masking, native PostgreSQL Row-Level Security (`session_user`), and connection/DDL auditing.
5. **Verified Operational Resilience:** Prove recoverability via timed logical restores (`61.74 s`), isolated WAL Point-in-Time Recovery (`45.56 s`), Prometheus alerting, Grafana dashboards, and live-tested runbooks.

### 1.3 Non-Goals
- Real-time sub-second CDC streaming (MicroDW targets nightly batch MIS with a 10-minute late-commit safety overlap).
- Hosting real borrower PII or production external TLS certificates inside the local Docker Compose repository (a production `pg_hba.conf` TLS 1.3 + `scram-sha-256` blueprint is provided in [`docs/design/security_notes.md`](design/security_notes.md)).

---

## 2. System Architecture & Runtime Topology

### 2.1 Logical & Operational Architecture
<p align="center">
  <a href="architecture/architecture.drawio.svg">
    <img src="architecture/architecture.drawio.svg" alt="MicroDW System Architecture" width="100%" />
  </a>
</p>

> *Interactive step-by-step data-flow explorer:* [`docs/architecture/interactive.html`](architecture/interactive.html) · *Editable Draw.io source:* [`docs/architecture/architecture.drawio`](architecture/architecture.drawio)

### 2.2 End-to-End Execution Sequence (`①` → `⑨`)
1. **`①` Schedule & Audit:** `microdw-etl-cron` triggers `backend/etl/run_etl.sh` nightly at `20:30 UTC` (`02:30 Asia/Dhaka`) under a `flock` lock as `etl_runner`.
2. **`②` Incremental Extract (`wm − 10m`):** Each loader queries `src.*` via `INDEX(updated_at)` using `updated_at > etl.get_watermark(table) - interval '10 minutes'` into `UNLOGGED` `staging.*`.
3. **`③` Atomic Star Upsert:** Staging rows merge into `core.*` dimensions (SCD1/SCD2) and partitioned facts with `IS DISTINCT FROM` guards; watermark advancement and `etl.run_log` commit in the same transaction.
4. **`④` Data Quality Gate:** `dq.run_checks(batch)` executes **15** automated checks (`9` Critical, `6` Warning) and writes every outcome to `dq.check_result`.
5. **`⑤` Mart Release / `5×` Halt:** `etl.refresh_marts(batch)` refreshes all `mart.*` materialized views only when `0` Critical failures occur; otherwise it logs `SKIPPED`, emits an `ALERT`, and exits with code `2`.
6. **`⑥` BI Serving:** `report_reader` reads thin views (`mart.v_*`) and `core.v_dim_member_masked` into **Power BI Desktop** (`.pbip`) and the **Python/OpenPyXL** Monthly Excel MIS Pack.
7. **`⑦` Scoped Regional Access:** Individual analyst logins (`analyst_padma`, `analyst_meghna`) inherit `branch_analyst` and are isolated by native PostgreSQL RLS and `mart.v_par_by_branch_scoped`.
8. **`⑧` Backup & WAL Stream:** Nightly `pg_dump -Fc` writes verified logical dumps to `./backups/logical`, while `wal_level = replica` archives continuous WAL segments alongside `pg_basebackup` snapshots.
9. **`⑨` Observability Scrape:** `postgres_exporter` (`dwh_monitor`) and `node_exporter` expose metrics scraped every `15 s` by Prometheus (4 alert rules) and visualized in Grafana (6 ops panels).

### 2.3 Container & Storage Topology (`docker-compose.yml`)

| Service | Image / Build | Persistent Volumes / Mounts | Role |
|---|---|---|---|
| `db` (`microdw-db`) | `postgres:16` (`shm_size: 1g`) | `pgdata`, `wal_archive`, `./database/config`, `./backups` | Primary analytical warehouse & WAL archiver |
| `etl-cron` (`microdw-etl-cron`) | `./docker/etl-cron` | `./backend`, `./tests`, `./logs` | Nightly ETL scheduler (`cron`) |
| `postgres_exporter` | `quay.io/prometheuscommunity/postgres-exporter:v0.15.0` | `./monitoring/exporters/queries.yaml` | PostgreSQL + custom MicroDW SLA metrics |
| `node_exporter` | `prom/node-exporter:v1.8.2` | `pgdata:/pgdata:ro` | Host/volume disk utilization metrics |
| `prometheus` | `prom/prometheus:v2.55.1` | `prom_data`, `./monitoring/prometheus/` | TSDB (`15 s` scrape) & 4 alert rules (`:9090`) |
| `grafana` | `grafana/grafana:11.3.1` | `grafana_data`, `./monitoring/grafana/provisioning/` | Auto-provisioned 6-panel ops UI (`:3001`) |

---

## 3. Data Architecture & Dimensional Modeling

### 3.1 Six-Schema Separation
| Schema | Responsibility | Durability / Access |
|---|---|---|
| `src` | Simulated transactional LMS tables (`branch`, `product`, `member`, `loan`, `repayment`, `savings_txn`) with `updated_at` indexes | Logged; read-only for `etl_runner`, denied to BI/analysts |
| `staging` | Transient changed-row landing tables (`LIKE src.*`) + daily `staging.loan_snapshot` | **`UNLOGGED`** (zero WAL overhead); truncated per batch |
| `core` | Kimball star schema (5 conformed dimensions, 4 fact tables) + `v_dim_member_masked` + `user_region_access` | Logged; FKs enforced; native RLS on branch & fact tables |
| `mart` | Pre-aggregated materialized views + thin BI wrapper views (`v_*`) + `v_par_by_branch_scoped` | Owned by `etl_runner`; refreshed exclusively via DQ gate |
| `etl` | Watermarks (`etl.watermark`), execution audit (`etl.run_log`), backup audit (`etl.backup_log`), ETL procedures | Written by `etl_runner`; read by `dwh_monitor` |
| `dq` | Quality check history (`dq.check_result`) and validation procedures | Written by `etl_runner` during every batch |

### 3.2 Kimball Star Schema
<p align="center">
  <a href="architecture/star_schema.drawio.svg">
    <img src="architecture/star_schema.drawio.svg" alt="MicroDW Kimball Star Schema" width="100%" />
  </a>
</p>

| Table | Type / SCD | Explicit Grain | Partitioning | Verified Scale |
|---|---|---|---|---|
| `core.dim_date` | Conformed Time | 1 row / calendar day (`2022-01-01`..`2027-12-31`) | Unpartitioned | `2,191` rows |
| `core.dim_branch` | SCD Type 2 (`row_hash`) | 1 row / branch version (`[valid_from, valid_to)`) | Unpartitioned | `402` rows *(6 regions, 48 areas)* |
| `core.dim_member` | SCD Type 2 (`row_hash`) | 1 row / borrower version (branch, status, phone tracked) | Unpartitioned | `180,006` rows |
| `core.dim_product` | SCD Type 1 | 1 row / loan product | Unpartitioned | `6` rows |
| `core.dim_loan` | SCD Type 1 | 1 row / loan contract (descriptive attributes only) | Unpartitioned | `240,002` rows |
| `core.fact_disbursement` | Transaction Fact | 1 row / loan disbursement | Unpartitioned | `240,001` rows |
| `core.fact_repayment` | Transaction Fact | 1 row / `(loan_key, instalment_no, due_date)` | `RANGE (due_date)` — **73 monthly partitions** + default (`0` rows) | `3,119,668` rows |
| `core.fact_loan_snapshot` | Periodic Snapshot *(Semi-Additive)* | 1 row / active loan / `snapshot_date` | `RANGE (snapshot_date)` — monthly partitions, rolling 90d window | `1,460,546` rows |
| `core.fact_savings` | Transaction Fact | 1 row / savings transaction (`txn_id` degenerate dim) | Unpartitioned | `900,078` rows |

**Design Invariants:**
- **Sentinel Keys (`-1`):** Every dimension carries an explicit `Unknown` row (`key = -1`) so late-arriving facts load deterministically and are flagged by DQ Check #6 instead of aborting referential integrity.
- **Historical Attribution:** SCD Type 2 dimensions use a partial unique index `WHERE is_current` and half-open intervals `valid_from <= d < valid_to`, preventing duplicate current rows and zero-length same-day versions.

---

## 4. ETL Pipeline, Idempotency & Data Quality Engineering

### 4.1 Transactional & Failure-Handling Model
- **Watermark + Overlap:** Re-reading `updated_at > watermark - interval '10 minutes'` prevents missed records from transactions that started before a prior extraction and committed afterward.
- **Idempotency Guarantees:** Every `INSERT ... ON CONFLICT DO UPDATE` includes `IS DISTINCT FROM` predicates so unchanged rows generate `0` updates and `0` WAL churn. Proven via [`tests/test_idempotency.sh`](../tests/test_idempotency.sh): consecutive runs produce identical 64-bit table checksums across all 8 `core` tables and `0` modified rows.
- **Out-of-Band `FAILED` Auditing:** Because a rolled-back PostgreSQL procedure also rolls back its own `etl.run_log` insert, `backend/etl/run_etl.sh` traps non-zero exits, opens a fresh `psql` connection to record `status = 'FAILED'` with duration and truncated error text, emits `ALERT:`, and halts downstream dependent steps. Proven via [`tests/test_kill_midway.sh`](../tests/test_kill_midway.sh) (`300/300` rows recovered cleanly on rerun).
- **Concurrency Protection:** `run_etl.sh` acquires a non-blocking exclusive `flock` on `/tmp/microdw_etl.lock`; overlapping invocations exit immediately with code `3`.

### 4.2 Automated 15-Check Data Quality Specification (`database/etl/06_dq_checks.sql`)

| # | Check Name | Severity | Rule / Threshold | Gate Impact |
|---:|---|---|---|---|
| 1 | Loan row count `src` vs `core` | `CRITICAL` | `count(src.loan) = count(dim_loan > 0) = count(fact_disbursement)` | Blocks marts |
| 2 | Disbursed principal sum `src` vs `core` | `CRITICAL` | `sum(src.loan.principal) = sum(fact_disbursement.principal_amount)` | Blocks marts |
| 3 | Repayment row count `src` vs `core` | `CRITICAL` | `count(src.repayment) = count(fact_repayment)` | Blocks marts |
| 4 | Paid amount sum `src` vs `core` | `CRITICAL` | `sum(src.repayment.paid_amount) = sum(fact_repayment.paid_amount)` | Blocks marts |
| 5 | Current member count `src` vs `core` | `CRITICAL` | `count(src.member) = count(dim_member WHERE is_current AND key > 0)` | Blocks marts |
| 6 | Unknown (`-1`) dimension keys in facts | `CRITICAL` | `0` rows mapped to `-1` in `fact_disbursement` / `fact_savings` | Blocks marts |
| 7 | Default partition overflow | `CRITICAL` | `0` rows in `core.fact_repayment_default` | Blocks marts |
| 8 | SCD2 single current version | `CRITICAL` | Exactly `1` `is_current` row per `member_id` and `branch_id` | Blocks marts |
| 9 | Day-over-day portfolio jump guard | `CRITICAL` | `|latest_principal - prev_principal| / prev_principal <= 5%` | Blocks marts |
| 10 | Duplicate National IDs | `WARNING` | Flags `national_id` shared by `> 1` current member *(catches 200 planted)* | Logged only |
| 11 | Null phone numbers | `WARNING` | Flags current members with `phone IS NULL` *(catches 500 planted)* | Logged only |
| 12 | Negative outstanding balance | `WARNING` | Flags latest snapshot loans with `total_outstanding < 0` *(catches 50 planted)* | Logged only |
| 13 | Disbursement after first due date | `WARNING` | Flags `disbursement_date > first_due_date` | Logged only |
| 14 | Overpayment (`paid_amount > due_amount`) | `WARNING` | Tracks instalments exceeding scheduled due amount | Logged only |
| 15 | Branches with zero loans | `WARNING` | Flags active branches without disbursements *(catches 4 planted)* | Logged only |

---

## 5. SQL Performance Engineering & Database Tuning

### 5.1 PostgreSQL 16 Server Configuration (`database/config/conf.d/microdw.conf`)
| Parameter | Configured Value | Rationale |
|---|---|---|
| `shared_buffers` | `512MB` | Dedicated buffer cache sized for laptop/container RAM budget |
| `work_mem` | `64MB` | Keeps hash joins and sorts in memory without temp-disk spills |
| `maintenance_work_mem` | `512MB` | Accelerates index builds, `VACUUM`, and `pg_restore` |
| `effective_cache_size` | `2GB` | Guides planner toward index-only / bitmap index plans |
| `max_wal_size` | `4GB` | Reduces checkpoint frequency during bulk initial & snapshot loads |
| `shm_size` *(Docker)* | `1g` | Prevents POSIX shared-memory errors during parallel hash joins |
| `shared_preload_libraries` | `pg_stat_statements` | Tracks normalized query timings and buffer I/O (`max = 5000`, `track = 'all'`) |

### 5.2 Indexing & Partition Pruning Strategy (`database/marts/07_marts.sql`)
- `ix_fact_loan_snapshot_date_branch (snapshot_date, branch_key) INCLUDE (principal_outstanding, days_past_due, dpd_bucket)` — enables single-partition **Index Only Scans** for daily PAR queries.
- `ix_fact_repayment_due_branch (due_date, branch_key) INCLUDE (due_amount, paid_amount, paid_date)` — inherited across all 73 monthly partitions for 12-month collection queries.
- `ix_fact_loan_snapshot_dpd_bucket (dpd_bucket)` — serves high-selectivity overdue tail lookups (`'61-90'` ~0.7% rows → `Bitmap Index Scan`, `17.080 ms`) while PostgreSQL's cost-based planner intentionally skips it for `'current'` (~80% rows → `Parallel Seq Scan`, `106.212 ms`).

### 5.3 Measured `EXPLAIN (ANALYZE, BUFFERS)` Results (`docs/evidence/perf/`)

| Analytical Query | Baseline (`core` unindexed) | Tuned (`core` pruned + indexed) | Reporting Mart (`mart.*`) | Total Speedup | Buffer Reduction |
|---|---:|---:|---:|---:|---:|
| **Q1: PAR30 by Branch (1 Day)** | `165.809 ms` *(17,393 bufs)* | `13.605 ms` *(3,077 bufs)* | **`1.039 ms`** *(323 bufs)* | **159.6×** | **−98.1%** |
| **Q2: 12-Month Collection Rate** | `423.736 ms` *(35,426 bufs)* | `220.184 ms` *(8,608 bufs)* | **`2.124 ms`** *(113 bufs)* | **199.5×** | **−99.7%** |
| **Q3: Top 3 Branches / Region** | `432.655 ms` *(52,758 bufs)* | `97.532 ms` *(11,653 bufs)* | **`3.880 ms`** *(439 bufs)* | **111.5×** | **−99.2%** |

---

## 6. Business Intelligence & Semantic Layer

### 6.1 Standardized KPI Definitions (`docs/design/metric_definitions.md`)
- **PAR30 %:** `SUM(principal_outstanding WHERE days_past_due > 30) / SUM(principal_outstanding)` on a single `snapshot_date` (weighted ratio; never average branch percentages).
- **Capped Collection Rate %:** `SUM(LEAST(paid_amount, due_amount)) / SUM(due_amount)` so borrower overpayments cannot mask delinquent loans or exceed `100%`.
- **Semi-Additive Portfolio Balances:** All balance measures anchor to `MAX(snapshot_date)` (`[Latest Snapshot Date]`) in DAX and SQL so multi-day filters never sum balances across days.

### 6.2 BI Consumers
- **Microsoft Power BI Desktop (`powerbi/MicroDW_MIS.pbip`):** 7-table star semantic model (`model.bim`), **29 DAX measures**, `Region → Area → Branch` hierarchy, `Padma_Analyst` / `Meghna_Analyst` RLS roles, custom executive theme (`MicroDW_Executive_Theme.json`), and 4 executive pages connecting as `report_reader` over `mart.v_*` and `core.v_dim_member_masked`.
- **Automated Excel MIS Pack (`backend/reporting/make_monthly_pack.py`):** 5-sheet workbook with **30** live `SUMIFS` regional rollups, conditional formatting highlighting `217` branches above the `10%` PAR30 threshold, and a `4,752`-row monthly Pivot Table (`MicroDW_PivotData`).

---

## 7. Security Architecture, Governance & Compliance

- **Least-Privilege RBAC:** Seven distinct roles with `REVOKE ALL ON DATABASE microdw FROM PUBLIC` and `REVOKE CREATE ON SCHEMA public FROM PUBLIC`. Regional analysts use individual logins (`analyst_padma`, `analyst_meghna`) grouped under `NOLOGIN` role `branch_analyst` — zero shared credentials.
- **PII Protection:** Direct `SELECT` on `core.dim_member` is revoked from `report_reader` and `branch_analyst`. Masked views expose `SYN******9770`, `***-****-6810`, and `birth_year` only.
- **Unforgeable Native RLS:** Enabled on `core.dim_branch`, `core.fact_loan_snapshot`, `core.fact_disbursement`, `core.fact_repayment`, and `core.fact_savings`. Policies invoke `SECURITY DEFINER` helpers keyed on `session_user` (rather than forgeable session GUCs like `SET app.region`), verified by **19/19** passing assertions in [`tests/test_security.sh`](../tests/test_security.sh).
- **Audit Logging:** `log_connections = on`, `log_disconnections = on`, `log_statement = 'ddl'`, and `log_min_duration_statement = 1000` with structured prefix `%m [%p] %u@%d %h `.

---

## 8. High Availability, Backup & Disaster Recovery

| Mechanism | Script / Config | Verified Metric | Recovery Capability |
|---|---|---|---|
| **Nightly Logical Dump** | `backend/backup/nightly_backup.sh` (`pg_dump -Fc -Z 6`) | `157–159 MB` (`39 s`), `1,114–1,123` TOC entries verified via `pg_restore --list`, 7-day retention | Fast schema/table or full-DB logical recovery |
| **Timed Restore Drill** | `backend/backup/restore_drill.sh` (`pg_restore -j 4`) | **`61.74 s`** into isolated DB; **`0` row diffs** across all 19 `src`/`core`/`mart` tables | Proven logical RTO ~1 minute |
| **Physical Base Backup** | `backend/backup/base_backup.sh` (`pg_basebackup -Ft -z -X fetch`) | `389 MB` (`64 s`) + `pg_switch_wal()` verification | Foundation for Point-in-Time Recovery |
| **Continuous WAL Archiving** | `wal_level = replica`, `archive_mode = on`, `archive_timeout = 300` | Continuous segment archiving to `wal_archive` volume | Sub-minute RPO for accidental delete/drop recovery |
| **Isolated PITR Drill** | `backend/backup/pitr_drill.sh` | **`45.56 s`** in isolated PG 16 container; **`100 / 100`** deleted rows recovered to `T_delete - 1 min` | Proven point-in-time recovery without touching live `pgdata` |

---

## 9. Observability, Alerting & Incident Management

- **Metrics Pipeline:** `postgres_exporter` (`:9187`) + `node_exporter` (`:9100`) → **Prometheus** (`15 s` scrape/eval) → **Grafana** (`microdw-ops` 6-panel dashboard).
- **Alert Rules (`monitoring/prometheus/alerts.yml`):**
  1. `MicroDWDiskUsageHigh` (`critical`, `> 80%`, `for: 1m`)
  2. `MicroDWBackupStale` (`critical`, verified backup age `> 26 h`, `for: 1m`)
  3. `MicroDWArchiveCommandFailing` (`critical`, `increase(failed_count[5m]) > 0`, `for: 30s`)
  4. `MicroDWETLStale` (`warning`, last successful ETL age `> 26 h`, `for: 5m`)
- **Live-Tested Incident Runbooks (`docs/runbooks/`):**
  1. [`01_disk_full_wal.md`](runbooks/01_disk_full_wal.md) — Failing `archive_command` & WAL backlog remediation *(never delete WAL files manually)*.
  2. [`02_db_wont_start.md`](runbooks/02_db_wont_start.md) — Startup failure triage via `docker logs` and drop-in config rollback.
  3. [`03_runaway_query.md`](runbooks/03_runaway_query.md) — `pg_stat_activity` diagnosis and graceful cancellation via `pg_cancel_backend()`.

---

## 10. Verification, Testing & CI/CD

Every push and pull request to `main` triggers [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) on `ubuntu-latest` with a live `postgres:16` service container:
1. **Static Verification:** `py_compile` on Python scripts, JSON validation across all Power BI `.pbip` & Grafana files, XML validation on all Draw.io diagrams, and `0`-broken-link audit across all markdown files.
2. **Warehouse Build:** Runs `build_warehouse.sh` (`REPAY_TARGET=300000`, `SNAPSHOT_DAYS=15`), deploys ETL/DQ/marts/security SQL.
3. **Behavioral Suites:** Executes `test_dq_gate.sh` (`RESULT: PASS`), `test_idempotency.sh` (`0` rows changed on rerun + SCD2 proof), and `test_security.sh` (`19/19` PASS).

Local operators can additionally execute `docker compose exec db bash /microdw/tests/benchmark_efficiency.sh` for one-command live speedup, buffer, selectivity, and security verification.

---

## 11. Architectural Decision Records (ADRs)

| ADR | Decision | Context & Trade-Off |
|---|---|---|
| **ADR-001** | **Pure SQL / PL/pgSQL ETL + Bash/Cron** instead of Airflow/Spark | Keeps the warehouse lightweight, atomic, and zero-dependency at 3M–10M rows while demonstrating transactional SQL engineering; Python is reserved for Excel/PBIP generation. |
| **ADR-002** | **Declarative Monthly `RANGE` Partitioning** on `fact_repayment` & `fact_loan_snapshot` | Enables partition pruning (`159×–199×` speedup with covering indexes/marts) and future `DETACH PARTITION` archival without vacuum-heavy `DELETE`s. |
| **ADR-003** | **Out-of-Band `FAILED` Logging** in `run_etl.sh` | Because a failed PL/pgSQL `CALL` rolls back its own `etl.run_log` row, the shell wrapper records failure status on a new connection so alerting never misses silent crashes. |
| **ADR-004** | **`session_user` + `SECURITY DEFINER`** for Native RLS | Prevents analysts from spoofing region access via `SET app.region` and avoids infinite RLS policy recursion while keeping `core.user_region_access` unreadable to restricted roles. |
| **ADR-005** | **Thin Regular Views (`mart.v_*`)** over Materialized Views | Power BI Desktop's PostgreSQL Navigator queries `information_schema.tables` and skips `relkind = 'm'`; zero-overhead regular views expose every mart natively while retaining matview speed. |
| **ADR-006** | **`UNLOGGED` Staging Tables** | Eliminates redundant WAL writes for transient batch landing tables that are truncated and rebuilt on every run, reducing I/O and WAL archive volume. |
