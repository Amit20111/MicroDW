-- =====================================================================
-- 10_early_warning.sql - Early-Warning Credit Risk & Delinquency Mart
--
-- GRAIN: one row per active branch on the latest snapshot_date.
-- Combines three forward-looking microfinance risk signals:
--   1. Week-over-week PAR30 spike (par30_wow_bps >= 150 bps)
--   2. Chronic late borrowers (>= 3 late instalments in last 90 days)
--   3. 30-day net savings outflow (net_savings_30d < 0)
-- Refreshed automatically through the DQ-gated etl.refresh_marts(batch).
-- =====================================================================

CREATE MATERIALIZED VIEW IF NOT EXISTS mart.early_warning_signals AS
WITH snap_dates AS (
    SELECT max(snapshot_date) AS latest_dt,
           (max(snapshot_date) - interval '7 days')::date AS prev_7d_dt
    FROM core.fact_loan_snapshot
),
latest_par AS (
    SELECT s.snapshot_date, b.branch_key, b.branch_id, b.branch_code,
           b.branch_name, b.area_name, b.region_name,
           COUNT(*)::int AS active_loans,
           SUM(s.principal_outstanding) AS principal_outstanding,
           ROUND(100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)
                 / NULLIF(SUM(s.principal_outstanding), 0), 2) AS par30_pct,
           ROUND(100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 90), 0)
                 / NULLIF(SUM(s.principal_outstanding), 0), 2) AS par90_pct
    FROM core.fact_loan_snapshot s
    JOIN core.dim_branch b ON b.branch_key = s.branch_key
    JOIN snap_dates sd ON s.snapshot_date = sd.latest_dt
    GROUP BY s.snapshot_date, b.branch_key, b.branch_id, b.branch_code,
             b.branch_name, b.area_name, b.region_name
),
prev_par AS (
    SELECT s.branch_key,
           ROUND(100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)
                 / NULLIF(SUM(s.principal_outstanding), 0), 2) AS par30_pct_7d_ago
    FROM core.fact_loan_snapshot s
    JOIN snap_dates sd ON s.snapshot_date = sd.prev_7d_dt
    GROUP BY s.branch_key
),
chronic_late AS (
    SELECT branch_key, count(*) AS chronic_late_borrowers
    FROM (
        SELECT r.branch_key, r.member_key
        FROM core.fact_repayment r
        CROSS JOIN snap_dates sd
        WHERE r.due_date BETWEEN sd.latest_dt - interval '90 days' AND sd.latest_dt
          AND r.days_late > 0
        GROUP BY r.branch_key, r.member_key
        HAVING count(*) >= 3
    ) sub
    GROUP BY branch_key
),
sav_30d AS (
    SELECT s.branch_key,
           COALESCE(SUM(s.signed_amount), 0) AS net_savings_30d
    FROM core.fact_savings s
    CROSS JOIN snap_dates sd
    WHERE s.txn_date BETWEEN sd.latest_dt - interval '30 days' AND sd.latest_dt
    GROUP BY s.branch_key
),
scored AS (
    SELECT
        lp.snapshot_date,
        lp.branch_key,
        lp.branch_code,
        lp.branch_name,
        lp.area_name,
        lp.region_name,
        lp.active_loans,
        lp.principal_outstanding,
        lp.par30_pct,
        pp.par30_pct_7d_ago,
        ROUND((lp.par30_pct - COALESCE(pp.par30_pct_7d_ago, lp.par30_pct)) * 100.0, 1) AS par30_wow_bps,
        COALESCE(cl.chronic_late_borrowers, 0)::int AS chronic_late_borrowers,
        COALESCE(sv.net_savings_30d, 0)::numeric(14,2) AS net_savings_30d,
        (ROUND((lp.par30_pct - COALESCE(pp.par30_pct_7d_ago, lp.par30_pct)) * 100.0, 1) >= 150.0) AS wow_spike_flag,
        (COALESCE(sv.net_savings_30d, 0) < 0) AS savings_outflow_flag,
        LEAST(100, GREATEST(0, ROUND(
            LEAST(lp.par30_pct * 2.5, 45)
            + CASE WHEN (lp.par30_pct - COALESCE(pp.par30_pct_7d_ago, lp.par30_pct)) * 100.0 >= 150.0 THEN 25 ELSE 0 END
            + LEAST(COALESCE(cl.chronic_late_borrowers, 0) * 2.0, 20)
            + CASE WHEN COALESCE(sv.net_savings_30d, 0) < 0 THEN 10 ELSE 0 END
        )))::int AS risk_score
    FROM latest_par lp
    LEFT JOIN prev_par     pp ON pp.branch_key = lp.branch_key
    LEFT JOIN chronic_late cl ON cl.branch_key = lp.branch_key
    LEFT JOIN sav_30d      sv ON sv.branch_key = lp.branch_key
)
SELECT
    snapshot_date,
    branch_key,
    branch_code,
    branch_name,
    area_name,
    region_name,
    active_loans,
    principal_outstanding,
    par30_pct,
    par30_pct_7d_ago,
    par30_wow_bps,
    chronic_late_borrowers,
    net_savings_30d,
    wow_spike_flag,
    savings_outflow_flag,
    risk_score,
    CASE
        WHEN risk_score >= 55 OR par30_pct >= 15.0 OR wow_spike_flag THEN 'HIGH'
        WHEN risk_score >= 30 OR par30_pct >= 10.0                   THEN 'MEDIUM'
        ELSE 'LOW'
    END AS risk_tier
FROM scored
ORDER BY risk_score DESC, par30_pct DESC
WITH NO DATA;

CREATE UNIQUE INDEX IF NOT EXISTS ux_mart_early_warning_pk
    ON mart.early_warning_signals (branch_key);
CREATE INDEX IF NOT EXISTS ix_mart_early_warning_tier_region
    ON mart.early_warning_signals (risk_tier, region_name);

CREATE OR REPLACE VIEW mart.v_early_warning_signals AS
SELECT * FROM mart.early_warning_signals;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'etl_runner') THEN
        ALTER MATERIALIZED VIEW mart.early_warning_signals OWNER TO etl_runner;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'report_reader') THEN
        GRANT SELECT ON mart.early_warning_signals, mart.v_early_warning_signals TO report_reader;
    END IF;
END $$;
