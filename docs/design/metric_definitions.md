# MicroDW — Metric Definitions

> Single source of truth for every MIS KPI in MicroDW. Personal portfolio project on **synthetic data**. Every metric states its grain, exact formula, source table, and known aggregation pitfalls so two reports never produce conflicting numbers.

---

## 1. Outstanding Portfolio

* **Business meaning:** Total remaining unpaid loan balance held by active borrowers as of a single reporting date $D$.
* **Source & grain:** `core.fact_loan_snapshot`, filtered to **one** `snapshot_date = D` (one row per active loan per day).
* **Primary measure (`principal_outstanding`):**
  $$\text{Outstanding Portfolio}(D) = \sum_{\text{snapshot\_date} = D} \text{principal\_outstanding}$$
  *(Microfinance industry standard tracks **principal** outstanding for portfolio size and PAR; `total_outstanding = principal + flat interest` is carried alongside it for accounting reconciliation.)*
* **Active loan inclusion rule:** Disbursed on or before $D$, not closed on or before $D$ (`D < closed_date`), and not written off on or before $D$ (`D < write_off_date`).
* **Aggregation rule (SEMI-ADDITIVE):** Safe to sum across loans, branches, areas, regions, and products on a single date $D$. **Never sum across multiple `snapshot_date` values**—that multiplies the portfolio by the number of days.
* **Known data-quality caveat:** The 50 planted overpaid loans have `total_outstanding < 0` (flagged by DQ check 12). They are included as-is in raw sums (net effect < 0.01% of portfolio) and counted separately so `mart` reconciles 1:1 with `core`.

---

## 2. Overdue Buckets (`current`, `1-30`, `31-60`, `61-90`, `90+`)

* **Business meaning:** Aging classification of each active loan as of snapshot date $D$, based on its oldest unpaid scheduled instalment.
* **Source & grain:** `core.fact_loan_snapshot` (`snapshot_date = D`).
* **Days Past Due (DPD):**
  $$\text{days\_past\_due}(D) = \begin{cases} 0 & \text{if no instalment with } \text{due\_date} < D \text{ is unpaid on } D \\ D - \min(\text{due\_date}) & \text{over instalments with } \text{due\_date} < D \text{ and } (\text{paid\_date IS NULL OR paid\_date} > D) \end{cases}$$
  *Note the strict `< D`: an instalment due **today** is not overdue until tomorrow.*
* **Bucket boundaries (mutually exclusive, collectively exhaustive):**

| Bucket | Condition | Included in PAR30? |
|---|---|---|
| `current` | `days_past_due = 0` | No |
| `1-30` | `1 <= days_past_due <= 30` | No (included in PAR1) |
| `31-60` | `31 <= days_past_due <= 60` | **Yes** |
| `61-90` | `61 <= days_past_due <= 90` | **Yes** |
| `90+` | `days_past_due > 90` | **Yes** |

---

## 3. PAR30 (Portfolio at Risk > 30 Days)

* **Business meaning:** Share of the active principal portfolio held in loans that have **at least one instalment more than 30 days overdue**.
* **Why "Portfolio at Risk" and not "Overdue Ratio":** Once a borrower is > 30 days late, the **entire remaining principal** of that loan (`principal_outstanding`) is at risk of default—not only the missed instalment (`overdue_amount`). Using `overdue_amount` in the numerator severely understates credit risk.
* **Source & grain:** `core.fact_loan_snapshot` on a single `snapshot_date = D`.
* **Formula:**
  $$\text{PAR30}(D) = \frac{\sum_{\text{snapshot\_date} = D,\; \text{days\_past\_due} > 30} \text{principal\_outstanding}}{\sum_{\text{snapshot\_date} = D} \text{principal\_outstanding}} \times 100$$
* **Canonical SQL (memorise for interviews):**
  ```sql
  SELECT
      b.branch_code,
      b.branch_name,
      b.region_name,
      COUNT(*)                                                                AS active_loans,
      SUM(s.principal_outstanding)                                            AS principal_outstanding,
      COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0) AS par30_principal,
      ROUND(
          100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)
                / NULLIF(SUM(s.principal_outstanding), 0),
          2
      ) AS par30_pct
  FROM core.fact_loan_snapshot s
  JOIN core.dim_branch b ON b.branch_key = s.branch_key
  WHERE s.snapshot_date = DATE '2026-12-17'
  GROUP BY b.branch_code, b.branch_name, b.region_name;
  ```
* **Roll-up warning (non-additive ratio):** Never average branch `par30_pct` values to get regional or company PAR30. Always re-aggregate `SUM(par30_principal) / NULLIF(SUM(principal_outstanding), 0)`.
* **Related thresholds:** `PAR1` (`days_past_due > 0`), `PAR60` (`days_past_due > 60`), `PAR90` (`days_past_due > 90`) use the same denominator.

---

## 4. Collection Rate

* **Business meaning:** Share of scheduled weekly instalment amounts due in period $P$ (e.g., calendar month) that have been collected.
* **Source & grain:** `core.fact_repayment`, filtered by `due_date` inside period $P$ (one row per loan × weekly instalment).
* **Formula (capped per instalment):**
  $$\text{Collection Rate}(P) = \frac{\sum_{\text{due\_date} \in P} \min(\text{paid\_amount},\; \text{due\_amount})}{\sum_{\text{due\_date} \in P} \text{due\_amount}} \times 100$$
* **Why cap at `LEAST(paid_amount, due_amount)`:** An overpayment or data-entry error on one loan (such as the 50 planted overpayment rows caught by DQ check 14) must not mask missed payments on other borrowers or push branch collection rate above 100%. Raw `SUM(paid_amount)` is stored alongside `collected_capped` in `mart.collection_rate` for cash reconciliation.
* **Companion metric — On-Time Collection Rate:** Uses the same denominator, with numerator `SUM(LEAST(paid_amount, due_amount)) FILTER (WHERE paid_date IS NOT NULL AND paid_date <= due_date)`.
* **Roll-up warning:** Never average monthly or branch percentages; always divide `SUM(collected_capped)` by `SUM(due_amount)`.

---

## 5. Disbursement

* **Business meaning:** Total loan volume and loan count issued to borrowers during period $P$.
* **Source & grain:** `core.fact_disbursement` (one row per loan disbursement, joined to `dim_branch` via `branch_key` for historical branch/region attribution).
* **Formulas (fully additive across time, branch, product, and member):**
  * `loans_disbursed = COUNT(*)`
  * `principal_disbursed = SUM(principal_amount)`
  * `total_repayable_disbursed = SUM(total_repayable)`
  * `avg_loan_size = ROUND(AVG(principal_amount), 2)`

---

## 6. Dropout Rate

* **Business meaning:** Share of active members who exited the programme during period $P$ (e.g., calendar month).
* **Source & grain:** `core.dim_member` filtered to `is_current AND member_key > 0` (guaranteed 1 row per member by DQ check 8, avoiding SCD2 double-counting).
* **Active member on date $d$:** `join_date <= d AND (dropout_date IS NULL OR dropout_date > d)`.
* **Formula:**
  $$\text{Dropout Rate}(P) = \frac{\text{Dropouts in } P}{\frac{1}{2}\big(\text{Active at start of } P + \text{Active at end of } P\big)} \times 100$$
  where `Dropouts in P` = count of members with `status = 'DROPPED'` and `dropout_date` within $[P_{\text{start}}, P_{\text{end}}]$.
* **Why average active members in the denominator:** Using ending active members shrinks the denominator when dropouts rise; averaging period-start and period-end active counts follows standard MFI (CGAP / MIX Market) convention.

---

## 7. Historical Attribution (SCD Type 2)

All fact tables join `dim_branch` and `dim_member` on their **surrogate key** (`branch_key`, `member_key`), which captures the version valid at loan disbursement (or savings transaction). Joining on surrogate keys guarantees:
1. **Zero join fan-out** (exact 1:1 PK lookup on the dimension).
2. **Historical stability** (if a branch moves areas/regions, historical PAR and disbursements stay with the region that managed them at the time).
