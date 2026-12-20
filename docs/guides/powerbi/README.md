# MicroDW — Microsoft Power BI Desktop Guide (Milestone 3)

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
* **DAX Library ([dax_measures.dax](dax_measures.dax)):** 26 production measures organized into 5 folders (`01 Portfolio & Risk`, `02 Overdue Buckets`, `03 Collections`, `04 Disbursements & Members`, `05 Alerts & Deltas`):
  * Semi-additive `Active Portfolio (BDT)` and `PAR30 Principal` anchored to `Latest Snapshot Date` so multi-day selections never double-count balances.
  * Weighted `PAR30 %` and capped `Collection Rate %` using `DIVIDE` over summed totals (never `AVERAGE` of branch percentages).
  * Time intelligence (`PAR30 WoW (bps)`) and branch alert flagging (`PAR30 Alert Flag`, `Branches Above 10% PAR30`).

---

## 3. Four Report Pages Included in `MicroDW_MIS.pbip`

| Page | Visuals & Features |
|---|---|
| **1. Portfolio Overview** | KPI cards (`Active Portfolio`, `Active Loans`, `PAR30 %`, `Collection Rate %`, `Branches Above 10% PAR30`), Monthly Disbursements bar chart (Eid & harvest seasonal peaks), Overdue Buckets breakdown (`Current`, `1-30`, `31-60`, `61-90`, `90+`) |
| **2. PAR Trend by Region** | Region slicer, 90-day multi-line `PAR30 %` trend by `region_name`, Regional PAR & Overdue summary matrix with `Region → Area → Branch` drill-down |
| **3. Collection Performance** | Year & Region slicers, 2026 `Collection Rate %` vs `On-Time Rate %` line chart, Regional Collection bar chart, Branch Collection & PAR leaderboard table |
| **4. Branch Drill-Down** | Region → Area → Branch slicers, Branch KPI cards (`Active Portfolio`, `PAR30 %`, `PAR30 WoW bps`, `Collection Rate %`), Branch 90-day `PAR30 %` trend, Branch monthly `Collection Rate %`, Branch detail table with `PAR30 Alert Flag` |

---

## 4. Demoing Row-Level Security (RLS) Inside Power BI Desktop

The Semantic Model mirrors MicroDW's PostgreSQL RLS policies with two built-in roles:
* **`Padma_Analyst`:** `[region_name] = "Padma"` on `dim_branch`
* **`Meghna_Analyst`:** `[region_name] = "Meghna"` on `dim_branch`

To demo in an interview: go to **Modeling → View as**, check **`Padma_Analyst`**, and click **OK**—every KPI, chart, and table immediately scopes to Padma's 72 branches only.

---

## 5. Saving Portfolio Screenshots

Once refreshed in Power BI Desktop, save screenshots of the 4 pages into `docs/powerbi/` (`01_overview.png`, `02_par_region.png`, `03_collections.png`, `04_branch_drilldown.png`) to embed visually in the main `README.md`.
