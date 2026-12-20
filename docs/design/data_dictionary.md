# MicroDW data dictionary

> Personal portfolio project. **All data is synthetic.** Member names are placeholders (`Member 0000001`), national IDs use a `SYN` prefix, and phone numbers use the invalid prefix `000-`.

Measured row counts are in [m1_row_counts.txt](../evidence/foundation/m1_row_counts.txt). They come from `scripts/build_m1.sh`, are never typed by hand, and are not repeated here.

## Layers (schemas)

| Schema | Purpose |
|---|---|
| `src` | Simulated loan management system (LMS), the operational source. Constraints are loose on purpose so data errors can exist. |
| `staging` | Landing tables for changed rows during incremental ETL (M2). |
| `core` | Star schema: conformed dimensions and facts. |
| `mart` | Reporting summaries, refreshed only after DQ checks pass (M3). |
| `etl` | Watermarks, run log, ETL procedures, partition helper. |
| `dq` | Data quality checks and results (M2). |

## ER diagram (core star schema)

```mermaid
erDiagram
    dim_date ||--o{ fact_disbursement : "disbursement_date_key"
    dim_date ||--o{ fact_repayment : "due_date_key / paid_date_key"
    dim_date ||--o{ fact_loan_snapshot : "snapshot_date_key"
    dim_date ||--o{ fact_savings : "txn_date_key"
    dim_branch ||--o{ fact_disbursement : branch_key
    dim_branch ||--o{ fact_repayment : branch_key
    dim_branch ||--o{ fact_loan_snapshot : branch_key
    dim_branch ||--o{ fact_savings : branch_key
    dim_member ||--o{ fact_disbursement : member_key
    dim_member ||--o{ fact_repayment : member_key
    dim_member ||--o{ fact_loan_snapshot : member_key
    dim_member ||--o{ fact_savings : member_key
    dim_product ||--o{ fact_disbursement : product_key
    dim_product ||--o{ fact_repayment : product_key
    dim_product ||--o{ fact_loan_snapshot : product_key
    dim_loan ||--|| fact_disbursement : loan_key
    dim_loan ||--o{ fact_repayment : loan_key
    dim_loan ||--o{ fact_loan_snapshot : loan_key

    dim_date {
        int date_key PK "yyyymmdd"
        date full_date
        text year_month
        bool is_weekend "Friday"
        text fiscal_year "Jul-Jun"
    }
    dim_branch {
        int branch_key PK
        int branch_id "natural key"
        text area_name
        text region_name
        date valid_from "SCD2"
        date valid_to "SCD2"
        bool is_current
    }
    dim_member {
        int member_key PK
        int member_id "natural key"
        text national_id
        text phone
        int branch_id
        text status
        date valid_from "SCD2"
        date valid_to "SCD2"
        bool is_current
    }
    dim_product {
        int product_key PK
        int product_id
        numeric interest_rate_flat
    }
    dim_loan {
        int loan_key PK
        int loan_id
        int loan_cycle
        int term_weeks
        text status
    }
    fact_disbursement {
        int loan_key PK
        numeric principal_amount
        numeric interest_amount
        numeric total_repayable
    }
    fact_repayment {
        int loan_key PK
        int instalment_no PK
        date due_date PK "partition key"
        numeric due_amount
        numeric paid_amount
        int days_late
    }
    fact_loan_snapshot {
        date snapshot_date PK "partition key"
        int loan_key PK
        numeric principal_outstanding
        numeric overdue_amount
        int days_past_due
        text dpd_bucket
    }
    fact_savings {
        bigint txn_id PK
        text txn_type
        numeric signed_amount
    }
```

Source system (`src`) relationships:

```mermaid
erDiagram
    branch ||--o{ member : "home branch"
    branch ||--o{ loan : disburses
    member ||--o{ loan : borrows
    product ||--o{ loan : "loan product"
    loan ||--|{ repayment : "weekly instalments"
    member ||--o{ savings_txn : saves
```

## Fact tables

| Fact | Grain | Type | Partitioning | Measures |
|---|---|---|---|---|
| `fact_disbursement` | One row per loan disbursement | Transaction | none | principal, interest, total_repayable (additive) |
| `fact_repayment` | One row per loan per scheduled weekly instalment | Transaction (schedule + payment) | RANGE monthly on `due_date` (2022-01 to 2027-12, plus a default partition) | due_amount, paid_amount (additive); days_late |
| `fact_loan_snapshot` | One row per active loan per day | Periodic snapshot | RANGE monthly on `snapshot_date` | principal_outstanding, total_outstanding, overdue_amount (**semi-additive**: never sum across days) |
| `fact_savings` | One row per savings transaction | Transaction | none | amount, signed_amount (additive) |

## Column reference

### core.dim_date
| Column | Type | Description |
|---|---|---|
| date_key | int PK | `yyyymmdd`, built by `core.date_key()` |
| full_date | date | Calendar date, 2022-01-01 to 2027-12-31 |
| year, quarter, month, month_name, year_month, iso_week, day_of_month | | Calendar attributes |
| day_of_week / day_name | smallint / text | ISO numbering, 1 = Monday |
| is_weekend | bool | True on Friday, the weekly holiday in Bangladesh |
| fiscal_year | text | Bangladesh fiscal year (July to June), e.g. `FY2026-27` |

### core.dim_branch (SCD Type 2)
| Column | Description |
|---|---|
| branch_key | Surrogate key; -1 = Unknown |
| branch_id | Natural key from `src.branch` |
| branch_code, branch_name | `BR0001`, `Branch 0001` |
| area_name, region_name | Flattened hierarchy: 48 areas in 6 regions. Region names are rivers, not real administrative units. |
| opened_date | Branch opening date |
| row_hash | md5 of the tracked attributes (code, name, area, region) |
| valid_from / valid_to / is_current | Half-open validity window `[valid_from, valid_to)` |

### core.dim_member (SCD Type 2)
| Column | Description |
|---|---|
| member_key | Surrogate key; -1 = Unknown |
| member_id, member_code | Natural key / code |
| full_name | Synthetic placeholder |
| national_id | `SYN##########`, deliberately not unique (200 planted duplicates) |
| phone | `000-####-####`, nullable (500 planted NULLs) |
| gender, date_of_birth | Synthetic |
| branch_id | Home branch for this version |
| join_date, status, dropout_date | Status is `ACTIVE` or `DROPPED` |
| row_hash | md5 of the tracked attributes (branch_id, status, phone) |
| valid_from / valid_to / is_current | SCD2 window |

### core.dim_product (SCD Type 1)
product_key, product_id, product_code, product_name, interest_rate_flat (annual flat rate).

### core.dim_loan (SCD Type 1)
loan_key, loan_id, loan_code, loan_cycle (1 = member's first loan), purpose, term_weeks (8, 12 or 24), disbursement_date, first_due_date, maturity_date, status (`ACTIVE` / `CLOSED` / `WRITTEN_OFF`), closed_date, write_off_date.

### core.fact_repayment
| Column | Description |
|---|---|
| loan_key, instalment_no, due_date | PK (the partition key must be part of it) |
| due_date_key / paid_date_key | Date keys; `paid_date_key` is NULL if unpaid |
| branch_key, member_key, product_key | Dimension versions valid on the **disbursement** date |
| due_amount / paid_amount | Scheduled amount / amount actually paid |
| days_late | paid_date − due_date; NULL if unpaid |

### core.fact_loan_snapshot
| Column | Description |
|---|---|
| snapshot_date, loan_key | PK |
| principal_outstanding | principal × (total_outstanding ÷ total_repayable). Flat interest means every instalment has the same principal share. |
| total_outstanding | total_repayable − paid up to the snapshot date |
| overdue_amount | max(due before the snapshot date − paid up to it, 0) |
| days_past_due | Snapshot date − the oldest instalment due before that date and still unpaid on it (0 if none) |
| dpd_bucket | `current`, `1-30`, `31-60`, `61-90`, `90+` |

### core.fact_disbursement / core.fact_savings
See [03_facts.sql](../../database/ddl/03_facts.sql). Every column is commented there.

## Source tables (`src`)
`branch`, `product`, `member`, `loan`, `repayment` (one row per instalment: schedule and payment), `savings_txn`. Every table has `updated_at`, indexed, which serves as the M2 incremental watermark. Full DDL: [04_src_tables.sql](../../database/ddl/04_src_tables.sql).

## Planted data errors (on purpose)
| Error | Where | How |
|---|---|---|
| 200 duplicate national IDs | `src.member.national_id` | 200 evenly spaced members copy the NID of the member before them |
| 500 null phone numbers | `src.member.phone` | Second evenly spaced id series, set to NULL |
| 50 negative balances | `src.loan.outstanding_balance` (plus snapshot `total_outstanding`) | One recent payment on 50 active loans is overstated, so the loan is overpaid by 100–1,000 BDT |

Proof of existence: [m1_planted_errors.txt](../evidence/foundation/m1_planted_errors.txt).
