# M3 design notes: why it is built this way

> Personal portfolio project on **synthetic data**.

## Reporting marts as materialized views (`sql/07_marts.sql`)
- **Materialized views vs. plain views:** Plain views would re-scan hundreds of thousands or millions of rows on every dashboard load. Materialized views pre-aggregate to branch-day (`36,432` rows), branch-month (`25,739` rows), and company-month (`60` rows), cutting measured report latency from **165–433 ms** down to **1.0–3.9 ms** (**111×–199×** speedup) and buffer reads by **98%–99.7%**.
- **Created `WITH NO DATA`:** Prevents unverified data from appearing in `mart`. Population happens strictly inside `etl.refresh_marts(batch)` after all 9 `CRITICAL` data quality checks pass.
- **Independent refresh order:** Each materialized view queries `core.*` directly rather than chaining one materialized view off another, so `REFRESH MATERIALIZED VIEW` order inside `etl.refresh_marts` can never produce stale downstream marts.
- **No mixed-grain fan-out in `mart.portfolio_summary`:** Disbursements, repayments, savings, member counts, and latest month-end snapshots each live at different grains. Each is aggregated in its own CTE keyed by `month_start` before `LEFT JOIN`ing onto a single monthly calendar spine.

## Metric definitions (`docs/metric_definitions.md`)
- **PAR30 uses full `principal_outstanding`, not `overdue_amount`:** Industry standard (CGAP / MIX Market)—when a borrower is > 30 days overdue, the entire remaining loan principal is at risk of default.
- **Capped collection rate (`LEAST(paid_amount, due_amount)`):** Overpayments on one loan (including the 50 planted overpayment errors) cannot offset missed instalments on other loans or push collection rate above 100%. Raw `paid_amount` is stored alongside `collected_capped` for cash reconciliation.
- **Never average ratios:** `mart.v_par_by_region_daily`, all Metabase queries, and the Excel Executive Summary always divide summed numerators by summed denominators (`SUM(par30_principal) / SUM(principal_outstanding)`).

## Indexing & partition pruning (`docs/performance_results.md`)
- **Covering indexes (`INCLUDE`) on partitioned facts:** `ix_fact_loan_snapshot_date_branch` includes `(principal_outstanding, days_past_due, dpd_bucket)` so single-day PAR30 queries use an **Index Only Scan** on one pruned monthly partition (`13.6 ms` vs `165.8 ms` before).
- **Direct partition-key predicates:** Filtering on `dim_date.full_date` or `dim_date.year` prevented PostgreSQL static partition pruning because the planner could not know which partition dates matched before joining `dim_date`. Writing `snapshot_date = DATE '2026-12-17'` or `due_date >= DATE '2026-01-01' AND due_date < DATE '2027-01-01'` pruned **73 → 12** repayment partitions and **4 → 1** active snapshot partition.
- **Intentional unused-index study:** `ix_fact_loan_snapshot_dpd_bucket` proves why PostgreSQL's cost-based planner ignores a B-tree index on low-selectivity predicates (`dpd_bucket = 'current'`, ~80% of rows → `Parallel Seq Scan`) while using the exact same index on selective predicates (`dpd_bucket = '61-90'`, ~0.7% of rows → `Bitmap Index Scan`).

## BI & Excel reporting
- **Dedicated read-only role (`report_reader`):** Metabase and `scripts/make_monthly_pack.py` never use `dwh_admin`. Credentials stay in `.env` (git-ignored).
- **Automated Metabase provisioning (`scripts/setup_metabase.py`) + JSON export:** Reproducible 4-tab dashboard (`Portfolio Overview`, `PAR Trend by Region`, `Collection Performance`, `Branch Drill-Down`) with interactive Region → Branch filters instead of undocumented manual clicking.
- **Live Excel formulas (`scripts/make_monthly_pack.py`):** Executive Summary regional totals use `SUMIFS` / `COUNTIF` / `COUNTIFS` against the detail sheets, with conditional formatting linked to a configurable PAR30 alert threshold cell (`$B$5 = 10%`) and a flat Excel `Table` (`MicroDW_PivotData`) ready for PivotTables.
- **Host port 5433 note:** Because a native Windows PostgreSQL service already listens on host port `5432`, `.env` maps `PG_PORT=5433` for host tools (`make_monthly_pack.py`), while container-to-container traffic (`metabase`, `etl-cron` → `db:5432`) remains on standard port `5432`.
