# MicroDW — Security, SSL, `pg_hba.conf` & Audit Logging (Milestone 4)

> Personal portfolio project on **100% synthetic data**.

## 1. Least-Privilege Role Matrix (No Shared Analyst Logins)

| Role | Type | Purpose | Allowed | Explicitly Denied |
|---|---|---|---|---|
| `dwh_admin` | `LOGIN` (superuser) | DBA / schema migrations, break-glass ops | Full cluster admin | Never used by BI tools or analysts |
| `etl_runner` | `LOGIN` (`NOSUPERUSER`) | Scheduled ETL & mart refresh | `SELECT` on `src.*`; `CRUD/TRUNCATE` on `staging.*`; `CRUD` on `core.*`, `etl.*`, `dq.*`; owns `mart.*` matviews to run `REFRESH MATERIALIZED VIEW` | `DELETE`/`UPDATE` on `src.*`; `DROP TABLE` on `core.*`; `CREATE ROLE` |
| `report_reader` | `LOGIN` (`NOSUPERUSER`) | Metabase & Excel MIS pack | `SELECT` on `mart.*`, non-PII `core.*`, and `core.v_dim_member_masked` | Raw `core.dim_member` (PII), `src.*`, `staging.*`, `etl.*`, `dq.*`, all writes |
| `branch_analyst` | `NOLOGIN` group | Regional analyst privilege template | `SELECT` on RLS-protected `core.*` tables, `core.v_dim_member_masked`, `mart.v_par_by_branch_scoped` | All other regions' rows, raw `core.dim_member`, unscoped `mart.*`, `core.user_region_access`, all writes |
| `analyst_padma`, `analyst_meghna` | Individual `LOGIN`s in `branch_analyst` | Named personal logins (no shared credentials) | Scoped via `core.user_region_access` to `Padma` / `Meghna` respectively | Spoofing another region (`SET app.region` is not used; RLS reads unforgeable `current_user`) |
| `dwh_monitor` | `LOGIN` in `pg_monitor` | Prometheus `postgres_exporter` | Built-in `pg_monitor` stats + `SELECT` on `etl.run_log`, `etl.backup_log` | All business/member data |

## 2. PII Masking & Row-Level Security

* **PII masking (`core.v_dim_member_masked`):** Masks `national_id` (`SYN******1234`), `phone` (`***-****-1234`), `full_name` (`Member ***0001`), and reduces `date_of_birth` to `birth_year`. Because the view runs with owner privileges (`dwh_admin`), restricted roles never receive `SELECT` on raw `core.dim_member`.
* **Native PostgreSQL RLS:** Enabled on `core.dim_branch`, `core.fact_loan_snapshot`, `core.fact_disbursement`, `core.fact_repayment`, and `core.fact_savings`. Policies call `SECURITY DEFINER` helpers (`core.current_user_regions()`, `core.current_user_branch_keys()`) keyed by `current_user`.
* **Materialized view note:** PostgreSQL 16 does not support `CREATE POLICY` on materialized views directly, so `branch_analyst` is revoked from `mart.par_by_branch` and granted `mart.v_par_by_branch_scoped` instead.
* Verified output saved in [docs/evidence/ops/test_security.txt](../evidence/ops/test_security.txt).

## 3. SSL/TLS & Hardened `pg_hba.conf` (Production Reference)

Local Docker uses the isolated Compose bridge network. In production (VM / cloud deployment), enforce TLS and `scram-sha-256` with no `trust` or `md5` rules:

```conf
# postgresql.conf (production TLS settings)
ssl = on
ssl_cert_file = '/etc/postgresql/certs/server.crt'
ssl_key_file  = '/etc/postgresql/certs/server.key'   # chmod 0600, owned by postgres
ssl_min_protocol_version = 'TLSv1.3'
password_encryption = 'scram-sha-256'
```

```conf
# pg_hba.conf (production least-privilege network rules)
# TYPE   DATABASE   USER             ADDRESS          METHOD
local    all        dwh_admin                         peer
hostssl  microdw    etl_runner       10.20.1.10/32    scram-sha-256
hostssl  microdw    report_reader    10.20.2.0/24     scram-sha-256
hostssl  microdw    +branch_analyst  10.20.3.0/24     scram-sha-256
hostssl  microdw    dwh_monitor      10.20.4.10/32    scram-sha-256
host     all        all              0.0.0.0/0        reject
host     all        all              ::/0             reject
```

*Note:* Every remote connection uses `hostssl` (plaintext TCP is rejected), each role is pinned to its service subnet/IP, and `dwh_admin` is restricted to local Unix socket (`peer`) or a bastion host.

## 4. Connection & DDL Audit Logging

Enabled live in `microdw-db` (`docker-compose.yml` / `docker/postgres/microdw.conf`):
* `log_connections = on` and `log_disconnections = on` — records every login attempt, role, source IP, and session duration.
* `log_statement = 'ddl'` — logs every `CREATE`, `ALTER`, `DROP`, `GRANT`, and `REVOKE` statement for change auditing.
* `log_min_duration_statement = 1000` — logs slow queries exceeding 1 second.
* `log_line_prefix = '%m [%p] %u@%d %h '` — tags every log line with timestamp, PID, user, database, and client host.
