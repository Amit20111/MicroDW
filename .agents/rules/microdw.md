# MicroDW project rules
- Goal: a microfinance data warehouse portfolio project on PostgreSQL 16 in Docker.
- All data is SYNTHETIC. Never include real names, NIDs or phone numbers.
- Schemas: src, staging, core, mart, etl, dq. Star schema, grain written as a comment above
  every fact table.
- Prefer plain SQL and PL/pgSQL. Python only for data generation and report scripts.
- All ETL must be idempotent and logged in etl.run_log.
- Never run DROP, TRUNCATE on core/mart, rm -rf or any destructive command without asking me
  first.
- Never invent performance numbers. Measure them and save raw output under docs/.
- Comment non-obvious SQL so I can explain every line in an interview.
- At the end of each task, write docs/ notes explaining WHY each design choice was made.
- Stop after each milestone and wait for my review.
