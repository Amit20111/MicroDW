# Runbook 01 — Disk 98% Full / Failing `archive_command` Filling `pg_wal`

> **Golden Rule — NEVER delete WAL files by hand (`rm pg_wal/*`).** Deleting WAL files manually corrupts the cluster, breaks crash recovery, and invalidates PITR. When `pg_wal` fills the disk because `archive_command` is failing, **fix `archive_command` (or free non-WAL space temporarily) and let PostgreSQL archive and recycle the WAL files itself.**

---

## 1. Symptoms & Alerts
* Prometheus alert **`MicroDWDiskUsageHigh`** (> 80% disk usage) or **`MicroDWArchiveCommandFailing`** firing.
* `pg_stat_archiver.failed_count` rising and `last_failed_time > last_archived_time`.
* Many `.ready` files accumulating inside `$PGDATA/pg_wal/archive_status/`.
* PostgreSQL log repeats: `LOG: archive command failed with exit code ...`.

## 2. Immediate Triage (Read-Only Checks)
```sql
-- 1. Check WAL archiver health
SELECT archived_count, last_archived_wal, last_archived_time,
       failed_count, last_failed_wal, last_failed_time
FROM pg_stat_archiver;

-- 2. Inspect active archive_command
SHOW archive_command;

-- 3. Check WAL directory size & oldest unarchived segments
SELECT count(*) AS wal_files,
       pg_size_pretty(sum(size)) AS total_wal_size
FROM pg_ls_waldir();
```

Inside the container:
```bash
df -h /var/lib/postgresql/data /var/lib/postgresql/wal_archive
ls -1 /var/lib/postgresql/data/pg_wal/archive_status/*.ready | wc -l
```

## 3. Root Cause & Safe Remediation
1. **Check why `archive_command` failed:** destination disk full, missing directory, permission denied, unreachable remote store, or typo in command.
2. **If the destination archive disk is full:** free space on the **archive destination** (prune old archived WAL older than your oldest retained `pg_basebackup` using `pg_archivecleanup`), or move old logical dumps off the volume—**never touch `$PGDATA/pg_wal/`**.
3. **Fix `archive_command`** (either in `docker/postgres/conf.d/microdw.conf` or `ALTER SYSTEM SET archive_command = ...`) and reload PostgreSQL (`SELECT pg_reload_conf();`) — no restart required!
4. **Verify PostgreSQL recycles WAL automatically:**
   ```sql
   SELECT pg_reload_conf();
   -- Wait 10-30s, then force a checkpoint so recycled WAL segments are reclaimed:
   CHECKPOINT;
   SELECT archived_count, failed_count, last_archived_wal, last_archived_time
   FROM pg_stat_archiver;
   ```
5. Confirm `.ready` count in `pg_wal/archive_status/` drops to **0** and `pg_ls_waldir()` shrinks back to normal.

## 4. Recorded Break-and-Recover Drill Output

Raw output saved in [docs/evidence/ops/runbook01_drill.txt](../evidence/ops/runbook01_drill.txt) (executed via [tests/drills/drill_runbook01_wal.sh](../../tests/drills/drill_runbook01_wal.sh)):

```text
=== [1] Baseline BEFORE break ===
 archived_count | failed_count |    last_archived_wal     | last_failed_wal 
----------------+--------------+--------------------------+-----------------
             87 |            0 | 000000010000000100000018 | 
Unarchived .ready WAL files: 0

=== [3] Observe failure after archive_command = '/bin/false' + pg_switch_wal() ===
 archived_count | failed_count |    last_archived_wal     |     last_failed_wal      |       last_failed_time       
----------------+--------------+--------------------------+--------------------------+------------------------------
             87 |            3 | 000000010000000100000018 | 000000010000000100000019 | 2026-12-17 10:12:47.87986+00
Unarchived .ready WAL files: 1
/var/lib/postgresql/data/pg_wal/archive_status/000000010000000100000019.ready

=== [5] After ALTER SYSTEM RESET archive_command + pg_reload_conf() + CHECKPOINT ===
 archived_count | failed_count |    last_archived_wal     |      last_archived_time       
----------------+--------------+--------------------------+-------------------------------
             88 |            3 | 000000010000000100000019 | 2026-12-17 10:12:53.054968+00
Unarchived .ready WAL files: 0
RESULT: PASS - fixed archive_command; PostgreSQL archived and recycled WAL automatically
```
