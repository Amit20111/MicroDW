# Runbook 02 — Database Won't Start

## 1. Symptoms
* `docker compose ps` shows `microdw-db` in `Restarting` or `Exited (1)` state.
* Clients receive `connection refused` on port `5432` / `5433`.
* Prometheus `pg_up == 0`.

## 2. Immediate Diagnosis
**Never delete `pgdata` or `postmaster.pid` blindly.** Read the exact startup error first:
```bash
# 1. Inspect the last 50 lines of PostgreSQL startup logs
docker logs --tail 50 microdw-db

# 2. Check container exit code and OOM status
docker inspect microdw-db --format 'ExitCode={{.State.ExitCode}} OOMKilled={{.State.OOMKilled}} Error={{.State.Error}}'
```

Common root causes visible directly in `docker logs`:
| Log Message Pattern | Root Cause | Fix |
|---|---|---|
| `FATAL: unrecognized configuration parameter "..."` / `syntax error in file ...` | Bad edit in `conf.d/*.conf` or `postgresql.auto.conf` | Fix or remove the offending config line and restart |
| `FATAL: could not access file "pg_stat_statements"` | Invalid `shared_preload_libraries` module name | Correct library name in `conf.d/microdw.conf` |
| `FATAL: lock file "postmaster.pid" already exists` | Crash left stale lock (only remove if **zero** `postgres` PIDs exist!) | Verify `ps aux` has no running postgres, then investigate why it crashed |
| `OOMKilled=true` / `could not map anonymous shared memory` | `shared_buffers` exceeds container RAM or `shm_size` | Lower `shared_buffers` or raise `shm_size` in `docker-compose.yml` |

## 3. Remediation & Verification
1. Fix the root cause reported by `docker logs` (e.g., remove the broken config file in `docker/postgres/conf.d/`).
2. Restart the container cleanly:
   ```bash
   docker compose up -d db
   docker compose ps db
   ```
3. Confirm database health, recovery status, and data integrity:
   ```bash
   docker compose exec db pg_isready -U dwh_admin -d microdw
   docker compose exec db psql -U dwh_admin -d microdw -c "SELECT pg_is_in_recovery(), count(*) AS repayments FROM core.fact_repayment;"
   ```

## 4. Recorded Break-and-Recover Drill Output

Raw output saved in [docs/evidence/ops/runbook02_drill.txt](../evidence/ops/runbook02_drill.txt):

```text
=== [1] BREAK: add invalid parameter in docker/postgres/conf.d/99_break_test.conf and restart microdw-db ===
--- Container status during failure ---
Status=restarting Restarting=true ExitCode=1 OOMKilled=false
--- docker logs --tail 10 microdw-db ---
2026-12-17 10:13:07.086 GMT [1] LOG:  unrecognized configuration parameter "invalid_microdw_param" in file "/etc/postgresql/conf.d/99_break_test.conf" line 1
2026-12-17 10:13:07.086 GMT [1] FATAL:  configuration file "/etc/postgresql/conf.d/99_break_test.conf" contains errors

=== [2] FIX: remove invalid drop-in file and restart microdw-db ===
=== [3] VERIFY: container healthy, pg_isready OK, zero data loss ===
Status=running Health=healthy ExitCode=0
/var/run/postgresql:5432 - accepting connections
 pg_is_in_recovery | repayments 
-------------------+------------
 f                 |    3119668
RESULT: PASS - broken config diagnosed via docker logs, removed, and PostgreSQL restarted healthy with 0 data loss
```
