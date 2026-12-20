# MicroDW — Microsoft Power BI Desktop Guide

> Personal portfolio project on **100% synthetic data**. Power BI Desktop connects to PostgreSQL 16 (`localhost:5433`, database `microdw`) using the least-privilege, read-only role **`report_reader`** (zero write access, zero raw PII access).

---

## 1. Open & Refresh the Power BI Project (`.pbip`)

1. Ensure PostgreSQL is running:
   ```powershell
   docker compose up -d db
   ```
2. Double-click **`powerbi/MicroDW_MIS.pbip`** (opens directly in Microsoft Power BI Desktop).
3. On first refresh (**Home → Refresh**):
   * Select **Database** credentials and sign in with:
     * **User name:** `report_reader`
     * **Password:** value of `REPORT_READER_PASSWORD` in `.env`
   * If Power BI Desktop shows an unencrypted local connection prompt for `localhost:5433`, click **OK** *(local Docker bridge uses plaintext; production `pg_hba.conf` enforces `hostssl` — see [security_notes.md](../../design/security_notes.md))*.
4. All 7 tables refresh directly from `core.*` and `mart.*` in a few seconds.

---

## 2. Semantic Model & Star Schema

```mermaid
erDiagram
    dim_date ||--o{ mart_par_by_branch : "full_date -> snapshot_date"
    dim_date ||--o{ mart_collection_rate : "full_date -> month_start"
    dim_date ||--o{ mart_portfolio_summary : "full_date -> month_start"
    dim_branch ||--o{ mart_par_by_branch : "branch_key"
    dim_branch ||--o{ mart_collection_rate : "branch_key"
```

* **Date Table:** `dim_date` (`full_date`, 2022–2027, Friday weekend, Jul–Jun Bangladesh fiscal year).
* **Hierarchy:** `dim_branch` defines **`Region Hierarchy`** (`region_name` → `area_name` → `branch_name`) for native expand/collapse drill-down in matrices and charts.
* **PII Governance:** `v_dim_member_masked` exposes only masked IDs (`SYN******9770`) and masked phones (`***-****-6810`); `report_reader` is denied `SELECT` on raw `core.dim_member`.
* **DAX Library ([dax_measures.dax](dax_measures.dax)):** 29 production measures organized into 5 folders (`01 Portfolio & Risk`, `02 Overdue Buckets`, `03 Collections`, `04 Disbursements & Members`, `05 Alerts & Deltas`):
  * Semi-additive `Active Portfolio (BDT)` and `PAR30 Principal` anchored to `Latest Snapshot Date` so multi-day selections never double-count balances.
  * Weighted `PAR30 %` and capped `Collection Rate %` using `DIVIDE` over summed totals (never `AVERAGE` of branch percentages).
  * Time intelligence (`PAR30 WoW (bps)`) and branch alert flagging (`PAR30 Alert Flag`, `Branches Above 10% PAR30`).

---

## 3. Executive Theme & Four Report Pages Included in `MicroDW_MIS.pbip`

The report bundles a custom FinTech executive theme (`MicroDW_Executive_Theme.json`) with a light slate canvas (`#EEF2F6`), navy page header banners (`#0F172A`), rounded white cards with drop shadows, semantic color-coded KPI strips, and navy-header tables/matrices.

| Page | Visuals & Features |
|---|---|
| **1. Portfolio Overview** | 6 color-coded KPI cards (`Active Portfolio`, `Active Loans`, `PAR30 %`, `Collection Rate %`, `Net Savings Flow`, `Branches > 10% PAR30`), Combo chart (`Principal Disbursed` bars vs `Loans Disbursed` line), Regional Portfolio Share Donut chart, Traffic-light Overdue Aging Bar chart (`Current`, `1-30`, `31-60`, `61-90`, `90+`), Dropout Rate % & Net Savings Flow shaded Area charts |
| **2. PAR Trend by Region** | Region dropdown slicer + 5 risk KPI cards (`PAR1 %`, `PAR30 %`, `PAR90 %`, `PAR30 WoW bps`, `Active Portfolio`), 90-day multi-region `PAR30 %` trend line, `Region → Area` PAR30 Principal Treemap, expandable `Region → Area → Branch` PAR Matrix |
| **3. Collection Performance** | Year & Region dropdown slicers + 4 collection KPI cards (`Total Due`, `Collected Capped`, `Collection Rate %`, `On-Time Rate %`), Monthly Collection vs On-Time dual-line chart, Regional grouped comparison bar chart, 95% Target KPI Gauge, Branch Collection & Portfolio Leaderboard table |
| **4. Branch Drill-Down** | Cascading `Region → Area → Branch Code` dropdown slicers + 4 branch KPI cards (`Active Portfolio`, `PAR30 %`, `Collection Rate %`, `Alert Flag`), Branch 90-day `PAR30 %` shaded Area chart, Monthly Collection Column chart, Overdue Risk Tail Bar chart (`DPD 1-30` to `90+`), Branch Risk Breakdown table |

---

## 4. Demoing Row-Level Security (RLS) Inside Power BI Desktop

The Semantic Model mirrors MicroDW's PostgreSQL RLS policies with two built-in roles:
* **`Padma_Analyst`:** `[region_name] = "Padma"` on `dim_branch`
* **`Meghna_Analyst`:** `[region_name] = "Meghna"` on `dim_branch`

To demo in an interview: go to **Modeling → View as**, check **`Padma_Analyst`**, and click **OK**—every KPI, chart, and table immediately scopes to Padma's 72 branches only.

---

## 5. Dashboard Screenshots (All 4 Pages)

Live captures stored under [`powerbi/screenshots/`](../../../powerbi/screenshots/README.md):

| Page | Preview |
|---|---|
| **1. Portfolio Overview** | ![Portfolio Overview](../../../powerbi/screenshots/01_portfolio_overview.png) |
| **2. PAR Trend by Region** | ![PAR Trend by Region](../../../powerbi/screenshots/02_par_trend_by_region.png) |
| **3. Collection Performance** | ![Collection Performance](../../../powerbi/screenshots/03_collection_performance.png) |
| **4. Branch Drill-Down** | ![Branch Drill-Down](../../../powerbi/screenshots/04_branch_drilldown.png) |
