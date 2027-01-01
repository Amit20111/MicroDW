{{ config(materialized='view') }}

-- Monthly regional capped collection and on-time repayment discipline
SELECT
    date_trunc('month', r.due_date)::date AS month_start,
    to_char(date_trunc('month', r.due_date)::date, 'YYYY-MM') AS year_month,
    b.region_name,
    COUNT(*)::bigint AS instalments_due,
    SUM(r.due_amount) AS due_amount,
    SUM(LEAST(r.paid_amount, r.due_amount)) AS collected_capped,
    ROUND(
        100.0 * SUM(LEAST(r.paid_amount, r.due_amount))
        / NULLIF(SUM(r.due_amount), 0),
        2
    ) AS collection_rate_pct,
    ROUND(
        100.0 * COALESCE(
            SUM(LEAST(r.paid_amount, r.due_amount))
            FILTER (WHERE r.paid_date IS NOT NULL AND r.paid_date <= r.due_date),
            0
        ) / NULLIF(SUM(r.due_amount), 0),
        2
    ) AS on_time_rate_pct
FROM {{ source('core', 'fact_repayment') }} r
JOIN {{ source('core', 'dim_branch') }} b
  ON b.branch_key = r.branch_key
GROUP BY 1, 2, 3
