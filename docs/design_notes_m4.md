# M4 design notes: why it is built this way

> Personal portfolio project on **100% synthetic data**.

## Security (`sql/08_security.sql`, `docs/security_notes.md`)
- **No shared analyst logins:** `branch_analyst` is a `NOLOGIN` group role; individual named accounts (`analyst_padma`, `analyst_meghna`) inherit from it so audit logs (`log_connections=on`) always identify the person, not a shared password.
- **Unforgeable Row-Level Security via `session_user` + `core.user_region_access`:** Session variables (`SET app.region = ...`) can be spoofed by a connected client unless locked down. Instead, RLS policies call `SECURITY DEFINER` helpers that match `session_user` against an admin-only mapping table. *(Important PostgreSQL catch we verified in testing: inside a `SECURITY DEFINER` function, `current_user` evaluates to the function owner `dwh_admin`, so `session_user` must be used to identify the caller!)*
- **PII masking without granting raw table access:** `report_reader` and `branch_analyst` are revoked from `core.dim_member` and granted `core.v_dim_member_masked`, which masks `national_id` (`SYN******9770`), `phone` (`***-****-6810`), and exact DOB (`birth_year`).
- **Materialized view ownership & scoping:** PostgreSQL 16 requires materialized view ownership to run `REFRESH MATERIALIZED VIEW` (hence `etl_runner` owns the 3 marts while remaining `NOSUPERUSER`), and does not support native `CREATE POLICY` on materialized views (hence `branch_analyst` uses `mart.v_par_by_branch_scoped` while `core.*` tables enforce native table-level RLS).
- **Monitoring role naming:** PostgreSQL reserves the `pg_` prefix for built-in roles, so the exporter connects as `dwh_monitor` (member of built-in `pg_monitor`).

## Backups & PITR (`scripts/nightly_backup.sh`, `base_backup.sh`, `restore_drill.sh`, `pitr_drill.sh`)
- **Both logical and physical backups:** `pg_dump -Fc` is ideal for schema/table-level restores and migrations (verified automatically with `pg_restore --list` and timed via `restore_drill.sh` at **61.74 s** with 0 row-count differences). Physical `pg_basebackup` + continuous WAL archiving enables **Point-in-Time Recovery** to the exact second before an accidental `DELETE` (verified in **45.56 s** in an isolated recovery container, never touching live `pgdata`).
- **Backup audit table (`etl.backup_log`):** Recording every backup run inside Postgres lets `postgres_exporter` expose `microdw_backup_last_success_age_seconds` directly to Prometheus for the `> 26 hours` alert without extra textfile collectors.
- **Never delete WAL manually:** Demonstrated live in Runbook 01 (`01_disk_full_wal.md`)—fixing a broken `archive_command` and letting PostgreSQL archive & recycle `.ready` segments is the only safe recovery path.

## Monitoring & Ops (`docker/monitoring/`, `docker/postgres/conf.d/microdw.conf`)
- **Drop-in config via `config_file` + `include_dir`:** Keeps PostgreSQL defaults intact while making tuning, `pg_stat_statements`, WAL archiving, and audit logging version-controlled in `docker/postgres/conf.d/microdw.conf`.
- **Docker Desktop Windows compatibility for `node_exporter`:** Mounting `pgdata:/pgdata:ro` avoids Linux-only `:rslave` root mount errors on Docker Desktop while still exposing real disk usage of the VM volume holding PostgreSQL data.
- **Grafana provisioned as code:** Datasource (`prometheus.yml`) and 6-panel operations dashboard (`microdw_ops.json`) load automatically on container startup.
