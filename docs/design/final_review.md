# MicroDW — Final Review Pass & Hardening Log

> Personal portfolio project on **100% synthetic data**. Audit conducted after Milestone 4 following the four-point review pass.

---

## 1. Numbers Audit (Unmeasured / Derived Approximations Flagged)

Every table row count, ETL duration, `EXPLAIN (ANALYZE, BUFFERS)` timing, buffer count, restore time (**61.74 s**), PITR time (**45.56 s**), backup byte size, and security test result (**19 / 19**) was produced directly by commands whose raw outputs are saved under [`docs/`](.).

Three derived/approximate figures were identified during review:
1. **`docs/performance_results.md` & `README.md`:** `~80%` (`dpd_bucket = 'current'`) and `~0.7%` (`dpd_bucket = '61-90'`) are rounded percentages derived from the single-day counts in [m1_planted_errors.txt](../evidence/foundation/m1_planted_errors.txt) (`13,660 / 17,006 = 80.3%`, `111 / 17,006 = 0.65%`) rather than a saved multi-day query across all 92 snapshot days.
2. **`docs/metric_definitions.md`:** `net effect < 0.01% of portfolio` for the 50 planted negative-balance loans was an order-of-magnitude estimate, not a saved command output.
3. **`README.md`:** `157 MB` and `389 MB` are decimal MB conversions of the measured byte counts (`157,331,531` bytes = `150.0 MiB`; `389,644,538` bytes = `371.6 MiB`, displayed as `372M` by `ls -lh` in [base_backup.txt](../evidence/ops/base_backup.txt)).

---

## 2. SQL Double-Count & Denominator Audit

1. **Mixed-grain `Pivot Data` sheet in `scripts/make_monthly_pack.py` — FIXED:**
   * *Finding:* Previously joined monthly `mart.collection_rate` (12 rows per branch in 2026) with latest-day `mart.par_by_branch` (1 row per branch), repeating snapshot balances 12 times per branch so an unfiltered PivotTable sum would 12× double-count the portfolio.
   * *Resolution:* Removed the point-in-time snapshot columns from `Pivot Data` so it is purely additive monthly branch-level collection data (`mart.collection_rate`); point-in-time PAR stays on `PAR by Branch`.
2. **SCD Type 2 `branch_key` granularity (`mart.par_by_branch` vs `q1_after_core.sql`):**
   * *Finding:* `mart.par_by_branch` groups by `branch_key` (separating `area_name` changes), while `q1_after_core.sql` groups by `(branch_code, branch_name, region_name)`. Both match today (0 diffs) because `BR0010`'s new version (`branch_key=1601`) has 0 loans yet; once new loans are disbursed under `branch_key=1601`, `mart.par_by_branch` will emit 2 historical rows for `BR0010` on the same date (by design for historical area attribution).
3. **Negative balances in PAR30 denominator:**
   * *Finding:* The 50 planted negative-balance loans slightly reduce `SUM(principal_outstanding)` in the denominator rather than flooring at `0` (`GREATEST(principal_outstanding, 0)`). Documented explicitly in [metric_definitions.md](metric_definitions.md) so `mart` reconciles 1:1 with `core`.

---

## 3. Mid-Failure Script Safety Audit

1. **`scripts/nightly_backup.sh` & `scripts/base_backup.sh` — FIXED:**
   * *Finding:* Previously wrote directly to the final `.dump` / `base_<TS>/` path, so a mid-run crash could leave a partial artifact picked up as "latest" by `restore_drill.sh` / `pitr_drill.sh`.
   * *Resolution:* Both scripts now write to a `.tmp` staging path (with `trap` cleanup on exit) and atomically `mv` to the final name only after backup & verification succeed.
2. **`scripts/restore_drill.sh` — FIXED:**
   * *Finding:* Ran `DROP DATABASE IF EXISTS ${DRILL_DB} WITH (FORCE)` without guarding against `DRILL_DB=microdw`.
   * *Resolution:* Added an explicit guard refusing to run if `DRILL_DB` equals `SRC_DB` or `postgres`.
3. **`sql/05_etl_procedures.sql`:** Confirmed atomic—each procedure runs in a single PostgreSQL transaction (proven by [test_kill_midway.txt](../evidence/etl_dq/test_kill_midway.txt)).

---

## 4. Five Hardest Design Decisions (Interview Reference)

1. **Monthly range partitioning on `fact_repayment(due_date)` & PK `(loan_key, instalment_no, due_date)`:** Enables partition pruning (73 → 12 partitions, −75.7% buffers) and cheap partition detach/archiving. PostgreSQL requires the partition column in any unique/PK constraint (and `ON CONFLICT` target), and forbids `RETURNING (xmax = 0)` on partitioned tables in PostgreSQL 16—solved by counting new keys pre-upsert inside the same transaction.
2. **Out-of-band `FAILED` logging in `scripts/run_etl.sh`:** Because each ETL procedure runs atomically in one transaction, a failure or kill rolls back the data, the watermark, **and** any `etl.run_log` row written inside that transaction. The shell wrapper catches the non-zero exit and inserts the `FAILED` row over a fresh connection so every failure is audited without leaving half-loaded data.
3. **SCD Type 2 half-open intervals (`[valid_from, valid_to)`), `row_hash`, same-day overwrite, and disbursement-date attribution:** Guarantees no overlaps/gaps, idempotent reruns via single-hash comparison, no zero-length `[d, d)` versions on same-day updates, and stable historical regional rollups when members transfer branches.
4. **Two-tier Data Quality gating (`CRITICAL` vs `WARNING`) & capped collection rate:** Blocking mart refreshes only on `CRITICAL` integrity/reconciliation checks prevents known operational LMS defects (null phones, dup NIDs) from halting MIS reporting while still surfacing them daily. Capping per-instalment collected credit at `LEAST(paid_amount, due_amount)` prevents overpayments from masking defaults.
5. **Unforgeable Row-Level Security (`session_user` inside `SECURITY DEFINER`) & never deleting WAL manually:** Keying RLS to `session_user` (never a spoofable session GUC, and avoiding `current_user` inside `SECURITY DEFINER`) enforces strict regional isolation across `core.*` tables; and when a failing `archive_command` fills `pg_wal`, fixing `archive_command` and letting PostgreSQL archive/recycle WAL preserves crash recovery and PITR.
