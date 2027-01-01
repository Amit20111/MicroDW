{{ config(materialized='view') }}

-- Executive risk watch combining latest regional PAR30 with latest-month collections
WITH latest_par AS (
    SELECT
        snapshot_date,
        region_name,
        SUM(active_loans) AS active_loans,
        SUM(principal_outstanding) AS principal_outstanding,
        ROUND(
            100.0 * SUM(par30_principal) / NULLIF(SUM(principal_outstanding), 0),
            2
        ) AS regional_par30_pct,
        COUNT(*) FILTER (WHERE par30_pct > 10.0)::int AS branches_above_10pct_par30
    FROM {{ ref('fct_branch_par_daily') }}
    WHERE snapshot_date = (SELECT max(snapshot_date) FROM {{ ref('fct_branch_par_daily') }})
    GROUP BY snapshot_date, region_name
),
latest_coll AS (
    SELECT
        region_name,
        year_month AS latest_collection_month,
        collection_rate_pct,
        on_time_rate_pct
    FROM {{ ref('fct_regional_collections') }}
    WHERE month_start = (SELECT max(month_start) FROM {{ ref('fct_regional_collections') }})
)
SELECT
    p.snapshot_date,
    p.region_name,
    p.active_loans,
    p.principal_outstanding,
    p.regional_par30_pct,
    p.branches_above_10pct_par30,
    c.latest_collection_month,
    c.collection_rate_pct,
    c.on_time_rate_pct,
    CASE
        WHEN p.regional_par30_pct >= 12.0 THEN 'CRITICAL'
        WHEN p.regional_par30_pct >= 10.0 THEN 'WATCH'
        ELSE 'HEALTHY'
    END AS regional_status
FROM latest_par p
LEFT JOIN latest_coll c
  ON c.region_name = p.region_name
ORDER BY p.regional_par30_pct DESC
