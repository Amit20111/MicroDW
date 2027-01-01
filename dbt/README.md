# MicroDW — dbt Core Modeling & Lineage Layer

Optional `dbt-postgres` analytics layer built directly on top of MicroDW's `core.*` star schema (materialized into the isolated `dbt_analytics` schema so it never modifies `core.*` or `mart.*`).

## Data Lineage DAG

```mermaid
flowchart LR
    S1["source: core.fact_loan_snapshot"] --> M1["fct_branch_par_daily"]
    S2["source: core.dim_branch"] --> M1
    S2 --> M2["fct_regional_collections"]
    S3["source: core.fact_repayment"] --> M2
    M1 --> R1["rpt_executive_risk_watch"]
    M2 --> R1
```

## Quick Run
```powershell
pip install dbt-postgres
Copy-Item dbt/profiles.yml.example dbt/profiles.yml
dbt run  --project-dir dbt --profiles-dir dbt
dbt test --project-dir dbt --profiles-dir dbt
dbt docs generate --project-dir dbt --profiles-dir dbt
dbt docs serve    --project-dir dbt --profiles-dir dbt
```
