# MicroDW — Metabase Dashboard Guide (Milestone 3)

> Personal portfolio project on **synthetic data**. Metabase connects to PostgreSQL using the least-privilege, read-only role `report_reader` (`SELECT` on `mart.*` and `core.*`; zero write privileges).

---

## 1. Running & Provisioning

```powershell
# Start PostgreSQL, cron scheduler, and Metabase
docker compose up -d

# Wait for Metabase health, connect MicroDW (report_reader), create all 12 cards
# and the 4-tab "MicroDW MIS Dashboard", and export the JSON definition
.\.venv\Scripts\python.exe scripts\setup_metabase.py
```

Open **http://localhost:3000** and sign in with `MB_ADMIN_EMAIL` / `MB_ADMIN_PASSWORD` from `.env`.

Exported dashboard definition & SQL source: [microdw_dashboard_export.json](microdw_dashboard_export.json).

---

## 2. Dashboard Pages & Drill-Down Structure

| Tab / Page | Visualisations | Source Mart / View | Interactive Filters |
|---|---|---|---|
| **1. Portfolio Overview** | Latest KPI summary (Active Loans, Principal Outstanding, PAR30 %, PAR90 %), Monthly Disbursements (2022–2026), Overdue Bucket Aging (`Current`, `1-30`, `31-60`, `61-90`, `90+`), Monthly Active Members & Dropout Rate | `mart.par_by_branch`, `mart.portfolio_summary` | — |
| **2. PAR Trend by Region** | Daily PAR30 % multi-series line chart across the 90-day snapshot window; Regional PAR & Overdue Bucket Summary table | `mart.v_par_by_region_daily`, `mart.par_by_branch` | `Region` |
| **3. Collection Performance** | 12-Month Collection Rate % vs On-Time Rate % (2026); Regional Collection Bar Chart; Top 3 Branches per Region (2026 Collections + Latest PAR30) | `mart.collection_rate`, `mart.par_by_branch` | `Region` |
| **4. Branch Drill-Down** | Branch PAR & Overdue Buckets table, Branch Daily PAR30 % Trend, Branch 2026 Monthly Collection Rate % | `mart.par_by_branch`, `mart.collection_rate` | `Region` → `Branch Code` |

### How to Demo Region → Branch Drill-Down
1. Open **PAR Trend by Region** to identify the highest-PAR region (e.g., `Padma` or `Meghna`).
2. Select that region in the top **Region** filter and switch to the **Branch Drill-Down** tab.
3. The branch table narrows to only branches in that region, sorted by `PAR30 % DESC`.
4. Enter a branch code (e.g., `BR0042`) in the **Branch Code** filter to inspect that branch's 90-day PAR30 trajectory and 2026 monthly collection bar chart.

---

## 3. Why Every Ratio Query Re-Aggregates Sums
In all Metabase SQL questions, ratios like `PAR30 %` and `Collection Rate %` are computed as:
* `SUM(par30_principal) / NULLIF(SUM(principal_outstanding), 0)`
* `SUM(collected_capped) / NULLIF(SUM(due_amount), 0)`

Branch percentages are **never** averaged across branches or months, preventing Simpson's-paradox distortion when branches have different portfolio sizes.
