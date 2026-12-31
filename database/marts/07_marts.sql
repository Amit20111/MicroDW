-- =====================================================================
-- 07_marts.sql  -  performance indexes and reporting marts (Milestone 3)
--
-- Non-destructive & idempotent (IF NOT EXISTS only; no DROP/TRUNCATE).
-- Materialized views in schema mart are created WITH NO DATA so that
-- population ALWAYS goes through the DQ-gated etl.refresh_marts(batch)
-- procedure (defined in database/etl/06_dq_checks.sql) after CRITICAL DQ checks pass.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Secondary indexes on core facts (added AFTER capturing M3 BEFORE plans)
-- ---------------------------------------------------------------------

-- Covering index on fact_loan_snapshot (inherited by every monthly partition):
-- supports single-day PAR30 / bucket queries with Index Only Scan on 1 partition.
CREATE INDEX IF NOT EXISTS ix_fact_loan_snapshot_date_branch
    ON core.fact_loan_snapshot (snapshot_date, branch_key)
    INCLUDE (principal_outstanding, days_past_due, dpd_bucket);

-- Bucket lookup index: useful for selective overdue buckets (e.g. '61-90'),
-- and intentionally demonstrates why PostgreSQL ignores an index on low-selectivity
-- values like dpd_bucket = 'current' (~80% of rows).
CREATE INDEX IF NOT EXISTS ix_fact_loan_snapshot_dpd_bucket
    ON core.fact_loan_snapshot (dpd_bucket);

-- Covering index on fact_repayment (inherited by all 73 monthly partitions):
-- supports 12-month collection-rate queries on pruned partitions with Index Only Scan.
CREATE INDEX IF NOT EXISTS ix_fact_repayment_due_branch
    ON core.fact_repayment (due_date, branch_key)
    INCLUDE (due_amount, paid_amount, paid_date);

-- Disbursement reporting index by date & branch.
CREATE INDEX IF NOT EXISTS ix_fact_disbursement_date_branch
    ON core.fact_disbursement (disbursement_date, branch_key)
    INCLUDE (principal_amount, total_repayable);

-- Refresh planner statistics after index creation.
ANALYZE core.dim_date, core.dim_branch, core.dim_member, core.dim_product, core.dim_loan;
ANALYZE core.fact_disbursement, core.fact_repayment, core.fact_loan_snapshot, core.fact_savings;

-- ---------------------------------------------------------------------
-- 2. mart.par_by_branch
-- GRAIN: one row per (snapshot_date, branch_key) using historical SCD2
--        branch attribution. Semi-additive across snapshot_date (never
--        sum principal_outstanding across days).
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS mart.par_by_branch AS
SELECT
    s.snapshot_date,
    b.branch_key,
    b.branch_id,
    b.branch_code,
    b.branch_name,
    b.area_name,
    b.region_name,
    COUNT(*)                                                                             AS active_loans,
    COUNT(*) FILTER (WHERE s.total_outstanding < 0)                                      AS negative_balance_loans,
    SUM(s.principal_outstanding)                                                         AS principal_outstanding,
    SUM(s.total_outstanding)                                                             AS total_outstanding,
    SUM(s.overdue_amount)                                                                AS overdue_amount,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = 'current'), 0)    AS current_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '1-30'), 0)       AS dpd_1_30_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '31-60'), 0)      AS dpd_31_60_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '61-90'), 0)      AS dpd_61_90_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '90+'), 0)        AS dpd_90_plus_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 0), 0)         AS par1_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)        AS par30_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 60), 0)        AS par60_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 90), 0)        AS par90_principal,
    ROUND(100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 0),  0)
          / NULLIF(SUM(s.principal_outstanding), 0), 2)                                  AS par1_pct,
    ROUND(100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)
          / NULLIF(SUM(s.principal_outstanding), 0), 2)                                  AS par30_pct,
    ROUND(100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 60), 0)
          / NULLIF(SUM(s.principal_outstanding), 0), 2)                                  AS par60_pct,
    ROUND(100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 90), 0)
          / NULLIF(SUM(s.principal_outstanding), 0), 2)                                  AS par90_pct
FROM core.fact_loan_snapshot s
JOIN core.dim_branch b ON b.branch_key = s.branch_key
GROUP BY s.snapshot_date, b.branch_key, b.branch_id, b.branch_code,
         b.branch_name, b.area_name, b.region_name
WITH NO DATA;

CREATE UNIQUE INDEX IF NOT EXISTS ux_mart_par_by_branch_pk
    ON mart.par_by_branch (snapshot_date, branch_key);
CREATE INDEX IF NOT EXISTS ix_mart_par_by_branch_date_region
    ON mart.par_by_branch (snapshot_date, region_name);
CREATE INDEX IF NOT EXISTS ix_mart_par_by_branch_code
    ON mart.par_by_branch (branch_code, snapshot_date);

-- ---------------------------------------------------------------------
-- 3. mart.collection_rate
-- GRAIN: one row per (month_start, branch_key), bucketed by due_date month.
-- Uses LEAST(paid_amount, due_amount) per instalment so overpayments cannot
-- mask defaults or push collection_rate_pct over 100%.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS mart.collection_rate AS
SELECT
    date_trunc('month', r.due_date)::date                                                AS month_start,
    to_char(date_trunc('month', r.due_date)::date, 'YYYY-MM')                            AS year_month,
    extract(year  FROM date_trunc('month', r.due_date)::date)::smallint                  AS year,
    extract(month FROM date_trunc('month', r.due_date)::date)::smallint                  AS month,
    b.branch_key,
    b.branch_id,
    b.branch_code,
    b.branch_name,
    b.area_name,
    b.region_name,
    COUNT(*)                                                                             AS instalments_due,
    COUNT(*) FILTER (WHERE r.paid_amount > 0)                                            AS instalments_paid,
    COUNT(*) FILTER (WHERE r.paid_date IS NOT NULL AND r.paid_date <= r.due_date)        AS instalments_on_time,
    SUM(r.due_amount)                                                                    AS due_amount,
    SUM(LEAST(r.paid_amount, r.due_amount))                                              AS collected_capped,
    SUM(r.paid_amount)                                                                   AS raw_paid_amount,
    COALESCE(SUM(LEAST(r.paid_amount, r.due_amount))
             FILTER (WHERE r.paid_date IS NOT NULL AND r.paid_date <= r.due_date), 0)    AS on_time_collected_capped,
    ROUND(100.0 * SUM(LEAST(r.paid_amount, r.due_amount))
          / NULLIF(SUM(r.due_amount), 0), 2)                                             AS collection_rate_pct,
    ROUND(100.0 * COALESCE(SUM(LEAST(r.paid_amount, r.due_amount))
                           FILTER (WHERE r.paid_date IS NOT NULL AND r.paid_date <= r.due_date), 0)
          / NULLIF(SUM(r.due_amount), 0), 2)                                             AS on_time_rate_pct
FROM core.fact_repayment r
JOIN core.dim_branch b ON b.branch_key = r.branch_key
GROUP BY date_trunc('month', r.due_date)::date,
         b.branch_key, b.branch_id, b.branch_code, b.branch_name, b.area_name, b.region_name
WITH NO DATA;

CREATE UNIQUE INDEX IF NOT EXISTS ux_mart_collection_rate_pk
    ON mart.collection_rate (month_start, branch_key);
CREATE INDEX IF NOT EXISTS ix_mart_collection_rate_year_region
    ON mart.collection_rate (year, region_name);
CREATE INDEX IF NOT EXISTS ix_mart_collection_rate_branch
    ON mart.collection_rate (branch_code, month_start);

-- ---------------------------------------------------------------------
-- 4. mart.portfolio_summary
-- GRAIN: one row per calendar month (2022-01 through latest active month).
-- Each domain (disbursement, repayment, members, savings, snapshot) is
-- aggregated in its own CTE before joining to the month spine -> ZERO
-- mixed-grain fan-out or double counting.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS mart.portfolio_summary AS
WITH bounds AS (
    SELECT date '2022-01-01' AS min_m,
           date_trunc('month', GREATEST(
               (SELECT max(disbursement_date) FROM core.fact_disbursement),
               (SELECT max(snapshot_date)     FROM core.fact_loan_snapshot)
           ))::date AS max_m
),
months AS (
    SELECT g::date AS month_start,
           (g + interval '1 month' - interval '1 day')::date AS month_end,
           to_char(g, 'YYYY-MM') AS year_month,
           extract(year  FROM g)::smallint AS year,
           extract(month FROM g)::smallint AS month
    FROM bounds b,
         generate_series(b.min_m, b.max_m, interval '1 month') g
),
disb AS (
    SELECT date_trunc('month', disbursement_date)::date AS month_start,
           COUNT(*)                                     AS loans_disbursed,
           SUM(principal_amount)                        AS principal_disbursed,
           SUM(total_repayable)                         AS total_repayable_disbursed,
           ROUND(AVG(principal_amount), 2)              AS avg_loan_size
    FROM core.fact_disbursement
    GROUP BY 1
),
coll AS (
    SELECT date_trunc('month', due_date)::date          AS month_start,
           COUNT(*)                                     AS instalments_due,
           SUM(due_amount)                              AS due_amount,
           SUM(LEAST(paid_amount, due_amount))          AS collected_capped,
           COALESCE(SUM(LEAST(paid_amount, due_amount))
                    FILTER (WHERE paid_date IS NOT NULL AND paid_date <= due_date), 0) AS on_time_collected
    FROM core.fact_repayment
    GROUP BY 1
),
sav AS (
    SELECT date_trunc('month', txn_date)::date          AS month_start,
           COALESCE(SUM(amount) FILTER (WHERE txn_type = 'DEPOSIT'), 0)    AS savings_deposits,
           COALESCE(SUM(amount) FILTER (WHERE txn_type = 'WITHDRAWAL'), 0) AS savings_withdrawals,
           SUM(signed_amount)                                              AS net_savings_flow
    FROM core.fact_savings
    GROUP BY 1
),
-- Member activity & dropout from current dim_member (1 row per natural member).
mem AS (
    SELECT m.month_start,
           COUNT(*) FILTER (WHERE dm.join_date <= m.month_start
                              AND (dm.dropout_date IS NULL OR dm.dropout_date > m.month_start)) AS active_members_start,
           COUNT(*) FILTER (WHERE dm.join_date <= m.month_end
                              AND (dm.dropout_date IS NULL OR dm.dropout_date > m.month_end))   AS active_members_end,
           COUNT(*) FILTER (WHERE dm.join_date BETWEEN m.month_start AND m.month_end)           AS new_members,
           COUNT(*) FILTER (WHERE dm.status = 'DROPPED'
                              AND dm.dropout_date BETWEEN m.month_start AND m.month_end)        AS dropped_members
    FROM months m
    CROSS JOIN core.dim_member dm
    WHERE dm.is_current AND dm.member_key > 0
    GROUP BY m.month_start
),
-- Latest available snapshot date inside each month (NULL for months outside snapshot window).
snap_day AS (
    SELECT date_trunc('month', snapshot_date)::date AS month_start,
           max(snapshot_date)                       AS snapshot_date
    FROM core.fact_loan_snapshot
    GROUP BY 1
),
snap AS (
    SELECT sd.month_start,
           sd.snapshot_date,
           COUNT(*)                                                                           AS active_loans,
           SUM(s.principal_outstanding)                                                       AS principal_outstanding,
           COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)      AS par30_principal,
           COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '1-30'), 0)     AS dpd_1_30_principal,
           COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '31-60'), 0)    AS dpd_31_60_principal,
           COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '61-90'), 0)    AS dpd_61_90_principal,
           COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.dpd_bucket = '90+'), 0)      AS dpd_90_plus_principal
    FROM snap_day sd
    JOIN core.fact_loan_snapshot s ON s.snapshot_date = sd.snapshot_date
    GROUP BY sd.month_start, sd.snapshot_date
)
SELECT
    m.month_start,
    m.year_month,
    m.year,
    m.month,
    COALESCE(d.loans_disbursed, 0)                      AS loans_disbursed,
    COALESCE(d.principal_disbursed, 0)                  AS principal_disbursed,
    COALESCE(d.total_repayable_disbursed, 0)            AS total_repayable_disbursed,
    COALESCE(d.avg_loan_size, 0)                        AS avg_loan_size,
    COALESCE(c.instalments_due, 0)                      AS instalments_due,
    COALESCE(c.due_amount, 0)                           AS due_amount,
    COALESCE(c.collected_capped, 0)                     AS collected_capped,
    ROUND(100.0 * c.collected_capped / NULLIF(c.due_amount, 0), 2)        AS collection_rate_pct,
    ROUND(100.0 * c.on_time_collected / NULLIF(c.due_amount, 0), 2)       AS on_time_rate_pct,
    mem.active_members_start,
    mem.active_members_end,
    mem.new_members,
    mem.dropped_members,
    ROUND(100.0 * mem.dropped_members
          / NULLIF((mem.active_members_start + mem.active_members_end) / 2.0, 0), 2) AS dropout_rate_pct,
    COALESCE(sv.savings_deposits, 0)                    AS savings_deposits,
    COALESCE(sv.savings_withdrawals, 0)                 AS savings_withdrawals,
    COALESCE(sv.net_savings_flow, 0)                    AS net_savings_flow,
    sn.snapshot_date,
    sn.active_loans,
    sn.principal_outstanding,
    sn.par30_principal,
    ROUND(100.0 * sn.par30_principal / NULLIF(sn.principal_outstanding, 0), 2)       AS par30_pct,
    sn.dpd_1_30_principal,
    sn.dpd_31_60_principal,
    sn.dpd_61_90_principal,
    sn.dpd_90_plus_principal
FROM months m
LEFT JOIN disb d   ON d.month_start   = m.month_start
LEFT JOIN coll c   ON c.month_start   = m.month_start
LEFT JOIN sav  sv  ON sv.month_start  = m.month_start
LEFT JOIN mem      ON mem.month_start = m.month_start
LEFT JOIN snap sn  ON sn.month_start  = m.month_start
ORDER BY m.month_start
WITH NO DATA;

CREATE UNIQUE INDEX IF NOT EXISTS ux_mart_portfolio_summary_pk
    ON mart.portfolio_summary (month_start);

-- ---------------------------------------------------------------------
-- 5. Helper views for safe ratio roll-ups (never average percentages!)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW mart.v_par_by_region_daily AS
SELECT
    snapshot_date,
    region_name,
    SUM(active_loans)                                                                    AS active_loans,
    SUM(principal_outstanding)                                                           AS principal_outstanding,
    SUM(par1_principal)                                                                  AS par1_principal,
    SUM(par30_principal)                                                                 AS par30_principal,
    SUM(par60_principal)                                                                 AS par60_principal,
    SUM(par90_principal)                                                                 AS par90_principal,
    SUM(dpd_1_30_principal)                                                              AS dpd_1_30_principal,
    SUM(dpd_31_60_principal)                                                             AS dpd_31_60_principal,
    SUM(dpd_61_90_principal)                                                             AS dpd_61_90_principal,
    SUM(dpd_90_plus_principal)                                                           AS dpd_90_plus_principal,
    ROUND(100.0 * SUM(par30_principal) / NULLIF(SUM(principal_outstanding), 0), 2)       AS par30_pct,
    ROUND(100.0 * SUM(par90_principal) / NULLIF(SUM(principal_outstanding), 0), 2)       AS par90_pct
FROM mart.par_by_branch
GROUP BY snapshot_date, region_name;

-- Thin regular views over the 3 materialized views so BI connectors that
-- discover objects via information_schema.tables (such as Power BI Desktop's
-- PostgreSQL Navigator, which skips relkind='m') see every mart natively.
CREATE OR REPLACE VIEW mart.v_par_by_branch AS
SELECT * FROM mart.par_by_branch;

CREATE OR REPLACE VIEW mart.v_collection_rate AS
SELECT * FROM mart.collection_rate;

CREATE OR REPLACE VIEW mart.v_portfolio_summary AS
SELECT * FROM mart.portfolio_summary;
