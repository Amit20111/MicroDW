# MicroDW ETL and data quality design (Milestone 2)

> Personal project on synthetic data. Every number below was produced by a command whose raw output is saved under [docs/evidence/etl_dq/](../evidence/etl_dq/).

## Flow

```mermaid
flowchart LR
    SRC[("src.* (LMS)")] -->|"updated_at > watermark - 10 min"| STG["staging.* (UNLOGGED)"]
    STG -->|"INSERT ... ON CONFLICT DO UPDATE<br/>WHERE IS DISTINCT FROM"| CORE[("core star schema")]
    CORE --> SNAP["etl.load_snapshot<br/>(from core)"]
    SNAP --> DQ["dq.run_checks<br/>15 checks"]
    DQ -->|"0 CRITICAL fails"| MART["etl.refresh_marts"]
    DQ -->|"any CRITICAL fail"| SKIP["SKIPPED + ALERT"]
    WRAP["scripts/run_etl.sh<br/>(cron 02:30 Dhaka)"] -.calls in order.-> STG
    WRAP -.on failure writes FAILED row.-> LOG[("etl.run_log")]
```

Order in [run_etl.sh](../../backend/etl/run_etl.sh): `load_branches → load_products → load_members → load_loans → load_repayments → load_savings → load_snapshot → dq.run_checks → refresh_marts`. Dimensions load before facts so fact key lookups find their dimension rows.

## Anatomy of one load procedure ([05_etl_procedures.sql](../../database/etl/05_etl_procedures.sql))

1. **Read watermark**: `etl.watermark.last_value` is the highest `src.updated_at` already loaded.
2. **Stage**: `TRUNCATE staging.x`, then copy `src` rows with `updated_at > watermark − 10 minutes`. The 10-minute overlap catches rows whose transaction committed late with an older timestamp; step 3 makes re-reading them harmless.
3. **Upsert**: `INSERT … ON CONFLICT (key) DO UPDATE … WHERE (cols) IS DISTINCT FROM (EXCLUDED.cols)`. A row that has not changed is not touched at all: no new row version and no `loaded_at` change. On non-partitioned tables `RETURNING (xmax = 0)` tells inserts apart from updates for the log; on partitioned tables (`fact_repayment`, `fact_loan_snapshot`), PostgreSQL 16 forbids retrieving system column `xmax` in `RETURNING`, so the procedures count new keys before the upsert and compute `rows_updated = affected - inserted`.
4. **Advance watermark**: forward only (`greatest`).
5. **Log**: one `etl.run_log` row with `rows_read`, `rows_inserted`, `rows_updated` and `duration_ms`.

All five steps are one transaction (the `CALL`). Data, watermark and log row commit together or not at all.

### Why the wrapper writes the FAILED row
When a procedure fails, PostgreSQL rolls back its whole transaction, **including the run_log row it would have written**. A log written from inside the failing transaction can never record that failure. So `run_etl.sh` catches the non-zero exit from `psql`, opens a **new connection**, inserts a `FAILED` row with the error text, prints an `ALERT:` line and stops the chain with exit code 1.

### Partitioned fact upsert
`fact_repayment` is partitioned on `due_date`, so its PK is `(loan_key, instalment_no, due_date)`. PostgreSQL only allows unique constraints on a partitioned table if they include the partition key. The `ON CONFLICT` target is therefore the same three columns; a target without `due_date` would have no matching unique index and the statement would error.

### SCD Type 2 (dim_member, dim_branch)
- **Tracked attributes** (member: branch_id, status, phone; branch: code, name, area, region) are fingerprinted in `row_hash = md5(...)`.
- If the hash changed, the current version is closed (`valid_to = change date`, `is_current = false`). The upsert then finds no current row and **inserts a new version** valid from the change date.
- If the hash is the same, the upsert conflicts on the partial unique index `(member_id) WHERE is_current`. It updates only Type 1 columns (name, NID, DOB …), and only if they differ.
- **Same-day change**: if the current version was opened today, it is overwritten in place instead of closed. Otherwise we would create an empty `[d, d)` version.
- Facts keep the version valid on the **disbursement date**, so a member transferring branch does not move their past loans.

### Snapshot
`etl.load_snapshot` builds the daily periodic snapshot **from core**, not from src. Its watermark is `max(snapshot_date)`: it catches up every missing day up to today and always recomputes today. Per day: compute into staging, upsert on `(snapshot_date, loan_key)`, then delete rows for that day whose loan is no longer active. Re-running produces the same set.

## Why the ETL is idempotent
| Mechanism | Effect on a rerun |
|---|---|
| `IS DISTINCT FROM` guard on every `DO UPDATE` | unchanged rows: 0 updates |
| SCD2 driven by `row_hash` comparison | no new versions without a real change |
| Watermark moved in the same transaction as the data | never ahead of or behind the data |
| Snapshot recomputed per day with upsert + stale delete | same day gives same rows |
| `flock` in the wrapper | two runs can never interleave |

## Data quality ([06_dq_checks.sql](../../database/etl/06_dq_checks.sql))

| # | Check | Severity | Why this severity |
|---|---|---|---|
| 1 | loan row count src vs `dim_loan` and `fact_disbursement` | CRITICAL | missing loans make every total wrong |
| 2 | disbursed principal sum src vs core | CRITICAL | money must reconcile |
| 3 | repayment row count src vs core | CRITICAL | " |
| 4 | paid amount sum src vs core | CRITICAL | " |
| 5 | member count src vs current `dim_member` | CRITICAL | " |
| 6 | facts mapped to Unknown (-1) keys | CRITICAL | rows would vanish from branch/region reports |
| 7 | rows in `fact_repayment_default` partition | CRITICAL | dates outside the plan; partition maintenance is missing |
| 8 | SCD2: exactly one current version | CRITICAL | 0 or 2 current rows break joins (lost rows or double counts) |
| 9 | day-over-day portfolio change > 5% | CRITICAL | typical sign of a partial or duplicated load |
| 10 | duplicate national IDs | WARNING | entity-level defect; totals still correct |
| 11 | null phone numbers | WARNING | " |
| 12 | negative outstanding balance | WARNING | flagged for correction at source |
| 13 | disbursement after first due date | WARNING | " |
| 14 | paid more than due | WARNING | " |
| 15 | branches with zero loans | WARNING | informational (new branches) |

**Gate:** `etl.refresh_marts(batch)` refreshes marts only if the batch has DQ results and **no CRITICAL check failed** (fail-safe: no results means skip). Otherwise it logs `SKIPPED` and raises `ALERT`, and the wrapper exits with code 2. The planted defects are WARNINGs on purpose. If they were CRITICAL, marts could never refresh until the LMS fixed its data.

## Scheduling
The `etl-cron` service ([docker/etl-cron](../../docker/etl-cron/)) is the postgres:16 image plus cron. It runs `run_etl.sh` at 20:30 UTC (02:30 Asia/Dhaka) and appends to `logs/etl.log`. Cron starts jobs with an empty environment, so the entrypoint writes the connection variables to `/etc/microdw.env` and the job sources them.

## Tests
| Test | Proves |
|---|---|
| [test_idempotency.sh](../../tests/test_idempotency.sh) | src changes (new + updated rows) load once; a second run leaves an identical core fingerprint and changes 0 rows |
| [test_kill_midway.sh](../../tests/test_kill_midway.sh) | a load killed after writing rows but before commit leaves `fact_repayment` and the watermark unchanged; the wrapper logs FAILED; a rerun recovers |
| [test_dq_gate.sh](../../tests/test_dq_gate.sh) | a CRITICAL failure (late loan feed, so counts disagree) blocks the mart refresh; runs inside a rolled-back transaction |

The kill test uses a fault-injection parameter, `etl.load_repayments(batch, p_test_sleep_s)`. It pauses after the upsert and before commit, which gives a deterministic window to kill the session. It defaults to 0 and only the test sets it.

## Known limitations
- Hard deletes in src are not detected; watermarks only see inserts and updates. A real LMS would need soft deletes or CDC.
- If an instalment's `due_date` changes in src (rescheduling), the PK changes. The old row would remain until a reconciliation job removes it. DQ check 3 would flag the count difference.
- `updated_at` must be maintained by the source. Rows changed without bumping it are invisible to incremental loads.

## Measured `dq.check_result` output

Raw output saved in [docs/evidence/etl_dq/dq_check_result_latest.txt](../evidence/etl_dq/dq_check_result_latest.txt) (latest batch after simulated changes and kill-recovery):

```text
 check_no |                check_name                | severity | status | failing_count |                             details                              
----------+------------------------------------------+----------+--------+---------------+------------------------------------------------------------------
        1 | loan row count src vs core               | CRITICAL | PASS   |             0 | src.loan=240001 dim_loan=240001 fact_disbursement=240001
        2 | disbursed principal sum src vs core      | CRITICAL | PASS   |          0.00 | src=9722621000.00 core=9722621000.00
        3 | repayment row count src vs core          | CRITICAL | PASS   |             0 | src=3119668 core=3119668
        4 | paid amount sum src vs core              | CRITICAL | PASS   |          0.00 | src=9477008489.17 core=9477008489.17
        5 | member count src vs current dim_member   | CRITICAL | PASS   |             0 | src=180001 core_current=180001
        6 | null/unknown dimension keys in facts     | CRITICAL | PASS   |             0 | fact rows mapped to key -1 (Unknown)
        7 | rows in fact_repayment default partition | CRITICAL | PASS   |             0 | due_date outside the 2022-01..2027-12 partitions
        8 | SCD2 exactly one current version         | CRITICAL | PASS   |             0 | members/branches with 0 or >1 current versions
        9 | day-over-day portfolio change above 5%   | CRITICAL | PASS   |             0 | 2026-12-16=418233133.58, 2026-12-17=415498549.75, change=-0.654%
       10 | duplicate national IDs                   | WARNING  | FAIL   |           200 | NIDs shared by >1 current member
       11 | null phone numbers                       | WARNING  | FAIL   |           500 | current members without phone
       12 | negative outstanding balance             | WARNING  | FAIL   |            50 | loans with total_outstanding < 0 on 2026-12-17
       13 | disbursement after first due date        | WARNING  | PASS   |             0 | 
       14 | paid more than due                       | WARNING  | FAIL   |            50 | instalments with paid_amount > due_amount
       15 | branches with zero loans                 | WARNING  | FAIL   |             4 | 
(15 rows)
```

## Saved M2 verification logs
- Baseline ETL run via `etl-cron`: [docs/evidence/etl_dq/initial_etl_run.txt](../evidence/etl_dq/initial_etl_run.txt)
- Baseline DQ check results: [docs/evidence/etl_dq/dq_check_result.txt](../evidence/etl_dq/dq_check_result.txt)
- Full `etl.run_log` table: [docs/evidence/etl_dq/etl_run_log.txt](../evidence/etl_dq/etl_run_log.txt)
- Idempotency & SCD2 proof (`RESULT: PASS`, 0 rows inserted/updated on rerun): [docs/evidence/etl_dq/test_idempotency.txt](../evidence/etl_dq/test_idempotency.txt)
- Mid-job kill & recovery proof (`RESULT: PASS`, rollback verified, `FAILED` row logged out-of-band, 300 rows recovered): [docs/evidence/etl_dq/test_kill_midway.txt](../evidence/etl_dq/test_kill_midway.txt)
- Critical DQ gate proof (`RESULT: PASS`, mart refresh `SKIPPED` on 3 critical failures): [docs/evidence/etl_dq/test_dq_gate.txt](../evidence/etl_dq/test_dq_gate.txt)
