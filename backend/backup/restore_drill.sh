#!/usr/bin/env bash
# =====================================================================
# restore_drill.sh - Timed restore into a SECOND database + row-count proof.
# Restores the latest logical dump from /backups/logical into database
# `microdw_restore_drill`, measures exact restore wall time, compares exact
# row counts of every src.* and core.* table against live `microdw`, and
# leaves `microdw` completely untouched.
# Run: docker compose exec db bash /microdw/backend/backup/restore_drill.sh
# =====================================================================
set -euo pipefail

export PGUSER="${PGUSER:-$POSTGRES_USER}"
export PGOPTIONS='-c client_min_messages=warning'
SRC_DB="${POSTGRES_DB:-microdw}"
DRILL_DB="${DRILL_DB:-microdw_restore_drill}"

# Safety guard: refuse to ever target the live warehouse database
if [[ "$DRILL_DB" == "$SRC_DB" || "$DRILL_DB" == "postgres" ]]; then
  echo "ERROR: DRILL_DB ('$DRILL_DB') must not be '$SRC_DB' or 'postgres'" >&2
  exit 1
fi

DUMP_FILE="${1:-$(ls -1t /backups/logical/microdw_*.dump 2>/dev/null | head -n 1)}"
if [[ -z "$DUMP_FILE" || ! -f "$DUMP_FILE" ]]; then
  echo "ERROR: no logical dump found in /backups/logical. Run nightly_backup.sh first." >&2
  exit 1
fi

echo "=== MicroDW Restore Drill ==="
echo "Dump file : $DUMP_FILE ($(stat -c %s "$DUMP_FILE") bytes)"
echo "Target DB : $DRILL_DB (live '$SRC_DB' is untouched)"

# Recreate the isolated drill database cleanly
psql -X -v ON_ERROR_STOP=1 -d postgres -c "DROP DATABASE IF EXISTS ${DRILL_DB} WITH (FORCE);"
psql -X -v ON_ERROR_STOP=1 -d postgres -c "CREATE DATABASE ${DRILL_DB};"

echo "--- Restoring with pg_restore -j 4 ---"
T0="$(date +%s.%N)"
# Note: --no-owner avoids role-ownership noise; errors inside dump still surface
pg_restore -U "$PGUSER" -d "$DRILL_DB" --no-owner -j 4 "$DUMP_FILE"
T1="$(date +%s.%N)"
RESTORE_S="$(awk -v a="$T0" -v b="$T1" 'BEGIN { printf "%.2f", b - a }')"
echo "Measured restore time: ${RESTORE_S} seconds"

echo "--- Comparing exact row counts: ${SRC_DB} vs ${DRILL_DB} ---"
COUNT_SQL="
SELECT n.nspname || '.' || c.relname AS tbl,
       (xpath('/row/cnt/text()',
              query_to_xml(format('SELECT count(*) AS cnt FROM %I.%I', n.nspname, c.relname),
                           false, true, '')))[1]::text::bigint AS cnt
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname IN ('src','core','mart') AND c.relkind IN ('r','p','m') AND NOT c.relispartition
ORDER BY 1;
"
psql -X -At -F'|' -d "$SRC_DB"   -c "$COUNT_SQL" > /tmp/counts_src.txt
psql -X -At -F'|' -d "$DRILL_DB" -c "$COUNT_SQL" > /tmp/counts_drill.txt

printf "%-28s | %12s | %12s | %s\n" "table_name" "$SRC_DB" "$DRILL_DB" "match"
printf "%-28s-+-%12s-+-%12s-+-%s\n" "----------------------------" "------------" "------------" "-----"
diffs=0
while IFS='|' read -r tbl c1; do
  c2="$(awk -F'|' -v t="$tbl" '$1==t{print $2}' /tmp/counts_drill.txt)"
  if [[ "$c1" == "$c2" ]]; then
    printf "%-28s | %12s | %12s | OK\n" "$tbl" "$c1" "$c2"
  else
    printf "%-28s | %12s | %12s | MISMATCH\n" "$tbl" "$c1" "${c2:-MISSING}"
    diffs=$((diffs + 1))
  fi
done < /tmp/counts_src.txt

# Clean up the temporary drill database so it does not consume extra disk
psql -X -v ON_ERROR_STOP=1 -d postgres -c "DROP DATABASE IF EXISTS ${DRILL_DB} WITH (FORCE);"

if [[ $diffs -eq 0 ]]; then
  echo "RESULT: PASS - restored in ${RESTORE_S}s; 0 row-count differences across all src/core/mart tables"
else
  echo "RESULT: FAIL - $diffs table(s) mismatched"; exit 1
fi
