# Runbook 03 — Runaway Query / Blocking Session

## 1. Symptoms
* Grafana **Longest Active Query (seconds)** spikes; CPU or active connections climb.
* ETL procedures or dashboard queries hang waiting on locks.
* Slow query log (`log_min_duration_statement = 1000`) fills with long-running SQL.

## 2. Immediate Diagnosis
```sql
-- 1. List active queries running longer than 5 seconds, longest first
SELECT pid,
       usename,
       application_name,
       state,
       wait_event_type,
       wait_event,
       now() - query_start AS duration,
       pg_blocking_pids(pid) AS blocked_by,
       left(query, 120) AS query_snippet
FROM pg_stat_activity
WHERE state <> 'idle'
  AND pid <> pg_backend_pid()
ORDER BY duration DESC;

-- 2. Check top cumulative SQL offenders via pg_stat_statements
SELECT calls,
       round(total_exec_time::numeric, 1) AS total_ms,
       round(mean_exec_time::numeric, 1)  AS mean_ms,
       left(query, 100) AS query_snippet
FROM pg_stat_statements
ORDER BY total_exec_time DESC
LIMIT 10;
```

## 3. Escalation & Safe Mitigation
1. **First try graceful cancel (`SIGINT`) — cancels only the query, keeps the client session intact:**
   ```sql
   SELECT pg_cancel_backend(<pid>);
   ```
2. **If the query ignores cancel (e.g., stuck in an idle-in-transaction lock or uninterruptible wait), terminate the backend (`SIGTERM`):**
   ```sql
   SELECT pg_terminate_backend(<pid>);
   ```
3. **Prevent recurrence:**
   * Set role-level `statement_timeout` for BI/analyst roles (e.g. `ALTER ROLE branch_analyst SET statement_timeout = '30s';`).
   * Capture `EXPLAIN (ANALYZE, BUFFERS)` for the offending query and add an index, partition predicate, or mart summary.

## 4. Recorded Break-and-Recover Drill Output

Raw output saved in [docs/evidence/ops/runbook03_drill.txt](../evidence/ops/runbook03_drill.txt) (executed via [tests/drills/drill_runbook03_runaway.sh](../../tests/drills/drill_runbook03_runaway.sh)):

```text
=== [2] Diagnose via pg_stat_activity ===
 pid  |    usename    | state  | wait_event_type | wait_event | duration_s | blocked_by |               query_snippet               
------+---------------+--------+-----------------+------------+------------+------------+-------------------------------------------
 1722 | report_reader | active | Timeout         | PgSleep    |       3.00 | {}         | SELECT /* runaway_drill */ pg_sleep(120);

Identified runaway backend PID: 1722
=== [3] Graceful cancel via pg_cancel_backend(1722) ===
 cancel_sent 
-------------
 t
Client exit code: 1
--- Client output ---
ERROR:  canceling statement due to user request
=== [4] Confirm query is gone from pg_stat_activity ===
Remaining runaway queries: 0
RESULT: PASS - runaway query diagnosed and cleanly cancelled via pg_cancel_backend()
```
