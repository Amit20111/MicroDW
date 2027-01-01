{{ config(materialized='view') }}

-- Daily branch-level Portfolio at Risk (semi-additive across snapshot_date)
SELECT
    s.snapshot_date,
    b.branch_key,
    b.branch_code,
    b.branch_name,
    b.area_name,
    b.region_name,
    COUNT(*)::int AS active_loans,
    SUM(s.principal_outstanding) AS principal_outstanding,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0) AS par30_principal,
    COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 90), 0) AS par90_principal,
    ROUND(
        100.0 * COALESCE(SUM(s.principal_outstanding) FILTER (WHERE s.days_past_due > 30), 0)
        / NULLIF(SUM(s.principal_outstanding), 0),
        2
    ) AS par30_pct
FROM {{ source('core', 'fact_loan_snapshot') }} s
JOIN {{ source('core', 'dim_branch') }} b
  ON b.branch_key = s.branch_key
GROUP BY
    s.snapshot_date, b.branch_key, b.branch_code,
    b.branch_name, b.area_name, b.region_name
