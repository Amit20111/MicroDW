# MicroDW — Performance Tuning Study (Milestone 3)

> Personal portfolio project on **synthetic data** (`3,119,668` repayment rows, `1,460,546` daily loan snapshot rows, `240,001` disbursements). **Every number below was measured directly with `EXPLAIN (ANALYZE, BUFFERS)` on PostgreSQL 16** (Docker, `shared_buffers=512MB`, `work_mem=64MB`, `effective_cache_size=2GB`). No numbers are estimated; every raw plan is saved under [docs/perf/](../evidence/perf/).

---

## 1. Before vs. After Summary (Measured)

| Query | Stage | Execution Time | Speedup vs Before | Shared Buffers (Hit + Read) | Buffer Reduction | Raw Plan |
|---|---|---:|---:|---:|---:|---|
| **Q1: PAR30 by branch (1 day)** | **Before** (naive `dim_date` join, no secondary index) | **165.809 ms** | 1.0× | **17,393** (489 hit + 16,904 read) | — | [before_q1_par30.txt](../evidence/perf/before_q1_par30.txt) |
| | **After — Core** (partition pruning + covering index + `VACUUM ANALYZE`) | **13.605 ms** | **12.2×** | **3,077** (2,972 hit + 105 read) | **−82.3%** | [after_q1_core.txt](../evidence/perf/after_q1_core.txt) |
| | **After — Mart** (`mart.par_by_branch`) | **1.039 ms** | **159.6×** | **323** (321 hit + 2 read) | **−98.1%** | [after_q1_mart.txt](../evidence/perf/after_q1_mart.txt) |
| **Q2: Collection rate (12 months, 2026)** | **Before** (naive `dim_date.year = 2026`, all 73 partitions scanned) | **423.736 ms** | 1.0× | **35,426** (35,403 hit + 23 read) | — | [before_q2_collection_12m.txt](../evidence/perf/before_q2_collection_12m.txt) |
| | **After — Core** (direct `due_date` range prunes 73 → 12 partitions) | **220.184 ms** | **1.9×** | **8,608** (6,968 hit + 1,640 read) | **−75.7%** | [after_q2_core.txt](../evidence/perf/after_q2_core.txt) |
| | **After — Mart** (`mart.collection_rate`) | **2.124 ms** | **199.5×** | **113** (107 hit + 6 read) | **−99.7%** | [after_q2_mart.txt](../evidence/perf/after_q2_mart.txt) |
| **Q3: Top 3 branches per region** | **Before** (both partitioned facts filtered via `dim_date`) | **432.655 ms** | 1.0× | **52,758** (52,758 hit + 0 read) | — | [before_q3_top3_region.txt](../evidence/perf/before_q3_top3_region.txt) |
| | **After — Core** (partition pruning + covering index on snapshot) | **97.532 ms** | **4.4×** | **11,653** (11,653 hit + 0 read) | **−77.9%** | [after_q3_core.txt](../evidence/perf/after_q3_core.txt) |
| | **After — Mart** (`mart.collection_rate` + `mart.par_by_branch`) | **3.880 ms** | **111.5×** | **439** (439 hit + 0 read) | **−99.2%** | [after_q3_mart.txt](../evidence/perf/after_q3_mart.txt) |

*Note on cache state:* `before_q1_par30.txt` ran with cold shared buffers (`read=16904`), whereas `before_q2` and `before_q3` were already warm in shared buffers (`hit=35403` and `hit=52758`). Shared buffer counts (8 KB pages touched) are cache-independent and show the true I/O work reduction (**75.7%–82.3%** from partition pruning + indexing alone, and **98.1%–99.7%** with reporting marts).

---

## 2. What Changed & Why It Worked

### Q1 — PAR30 by branch for one day (`2026-12-17`)
* **Before ([q1_before.sql](../../database/perf/q1_before.sql)):** Filtered `WHERE d.full_date = DATE '2026-12-17'` through `core.dim_date`. Because the partition key (`s.snapshot_date`) was not in the `WHERE` clause, PostgreSQL could not statically prune partitions and executed a **Parallel Seq Scan** across all populated snapshot partitions (`17,393` buffers).
* **After — Core ([q1_after_core.sql](../../database/perf/q1_after_core.sql)):** Filtering directly on `s.snapshot_date = DATE '2026-12-17'` pruned straight to 1 partition (`fact_loan_snapshot_202612`). Adding the covering index `ix_fact_loan_snapshot_date_branch (snapshot_date, branch_key) INCLUDE (principal_outstanding, days_past_due, dpd_bucket)` switched the plan to an **Index Only Scan**, dropping execution time from **165.809 ms → 13.605 ms** and buffers from **17,393 → 3,077**.
* **After — Mart ([q1_after_mart.sql](../../database/perf/q1_after_mart.sql)):** Querying `mart.par_by_branch` (pre-aggregated per `snapshot_date × branch_key`, indexed on `(snapshot_date, region_name)`) returned all 396 branches in **1.039 ms** (`323` buffers).

### Q2 — Collection rate for 12 months (`2026`)
* **Before ([q2_before.sql](../../database/perf/q2_before.sql)):** Filtered `WHERE d.year = 2026` through `core.dim_date`, scanning all **73 partitions** (`3.12M` rows, `35,426` buffers).
* **After — Core ([q2_after_core.sql](../../database/perf/q2_after_core.sql)):** Replacing the filter with `r.due_date >= DATE '2026-01-01' AND r.due_date < DATE '2027-01-01'` pruned **73 → 12 partitions** (`fact_repayment_202601`..`202612`), cutting buffers by **75.7%** (`35,426 → 8,608`) and execution time from **423.736 ms → 220.184 ms**. Notice PostgreSQL still chose `Parallel Seq Scan` on each of the 12 pruned partitions rather than `ix_fact_repayment_due_branch`—that is optimal because the query reads **100%** of the rows inside every 2026 partition!
* **After — Mart ([q2_after_mart.sql](../../database/perf/q2_after_mart.sql)):** Rolling up `mart.collection_rate` (`WHERE year = 2026`) cut execution time to **2.124 ms** (**199.5× faster**) and buffers to **113** (**−99.7%**).

### Q3 — Top 3 branches per region
* **Before ([q3_before.sql](../../database/perf/q3_before.sql)):** Combined full-table scans of both `fact_repayment` and `fact_loan_snapshot` (`52,758` buffers, **432.655 ms**).
* **After — Core ([q3_after_core.sql](../../database/perf/q3_after_core.sql)):** Direct partition predicates pruned both facts (`11,653` buffers, **97.532 ms**, **4.4× faster**).
* **After — Mart ([q3_after_mart.sql](../../database/perf/q3_after_mart.sql)):** Joining `mart.collection_rate` and `mart.par_by_branch` dropped execution time to **3.880 ms** (**111.5× faster**) and buffers to **439** (**−99.2%**).

---

## 3. When PostgreSQL Does NOT Use an Index (Measured)

Raw plan saved in [docs/perf/unused_index_example.txt](../evidence/perf/unused_index_example.txt) using [sql/perf/unused_index.sql](../../database/perf/unused_index.sql).

An index exists on `core.fact_loan_snapshot (dpd_bucket)` (`ix_fact_loan_snapshot_dpd_bucket`, inherited by every monthly partition).

| Case | Predicate | Share of Rows Matched | Plan Chosen | Execution Time | Shared Buffers |
|---|---|---:|---|---:|---:|
| **Case A (Low selectivity)** | `WHERE dpd_bucket = 'current'` | ~80% of snapshot rows | **Parallel Seq Scan** (index **NOT** used) | **106.212 ms** | **17,314** |
| **Case B (High selectivity)** | `WHERE dpd_bucket = '61-90'` | ~0.7% of snapshot rows | **Bitmap Index Scan** on `*_dpd_bucket_idx` (index **USED**) | **17.080 ms** | **8,515** |

**Why PostgreSQL ignored the index in Case A:**
1. After `VACUUM ANALYZE`, PostgreSQL's `pg_stats.most_common_freqs` knows `'current'` matches roughly **80%** of rows, which are scattered across nearly **100%** of heap pages.
2. Using the B-tree index would require reading the entire index **plus** visiting almost every heap page anyway—more total page reads (and more random I/O) than a single sequential scan.
3. In Case B (`'61-90'`), only ~0.7% of rows match, so a `Bitmap Index Scan` avoids scanning most heap pages and wins easily (**17.080 ms** vs **106.212 ms**).

*Interview takeaway:* Adding an index does not guarantee PostgreSQL will use it. The cost-based planner skips an index whenever selectivity is too low (or when a function wraps the indexed column, such as `to_char(due_date, 'YYYY') = '2026'`, which also breaks partition pruning).

---

## 4. DQ-Gated Mart Refresh Verification

Materialized views in `mart` (`mart.par_by_branch`, `mart.collection_rate`, `mart.portfolio_summary`) are created `WITH NO DATA` in [07_marts.sql](../../database/marts/07_marts.sql) and populated solely via `etl.refresh_marts` inside `scripts/run_etl.sh` after all 9 `CRITICAL` DQ checks pass.

Raw refresh output saved in [docs/perf/m3_mart_refresh.txt](../evidence/perf/m3_mart_refresh.txt):
* `dq.run_checks`: `SUCCESS | 0 CRITICAL fail, 5 WARNING fail` (`1,676.7 ms`)
* `etl.refresh_marts`: `SUCCESS | 3 mart object(s) refreshed` (`10,190.8 ms`)
* Resulting row counts: `mart.par_by_branch` = **36,432**, `mart.collection_rate` = **25,739**, `mart.portfolio_summary` = **60**.
* Exact numeric equivalence between `core` and `mart` verified with `EXCEPT` queries (`0` differences).
