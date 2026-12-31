#!/usr/bin/env bash
# =====================================================================
# build_warehouse.sh - Full warehouse build: DDL -> synthetic src data -> initial
# core load -> row counts + planted-error proof (saved under docs/).
#
# Run from the host:
#   docker compose up -d
#   docker compose exec db bash /microdw/backend/etl/build_warehouse.sh
#
# Safe to re-run DDL (IF NOT EXISTS); the generator and the initial load
# each refuse to run if their target tables already contain data, so this
# script never overwrites or truncates anything.
# =====================================================================
set -euo pipefail

AS_OF="${AS_OF:-2026-12-15}"            # fixed "today" of the simulation -> reproducible data
SNAPSHOT_DAYS="${SNAPSHOT_DAYS:-90}"    # rolling window for the daily loan snapshot
REPAY_TARGET="${REPAY_TARGET:-3000000}" # target fact_repayment rows (10000000 = kit full scale)

cd /microdw
export PGOPTIONS='-c client_min_messages=warning'   # hide "already exists, skipping" notices on re-runs
PSQL=(psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB")

echo "== [1/4] DDL =="
for f in database/ddl/01_schemas.sql database/ddl/02_dimensions.sql database/ddl/03_facts.sql database/ddl/04_src_tables.sql; do
  echo "-- $f"
  "${PSQL[@]}" -q -f "$f"
done

echo "== [2/4] Generate synthetic src data (repay_target=$REPAY_TARGET, as_of=$AS_OF) =="
start=$(date +%s)
"${PSQL[@]}" -v repay_target="$REPAY_TARGET" -v as_of="$AS_OF" -f database/seed/10_generate_src.sql
echo "generator wall time: $(( $(date +%s) - start ))s"

echo "== [3/4] Initial load src -> core (snapshot_days=$SNAPSHOT_DAYS) =="
start=$(date +%s)
"${PSQL[@]}" -v as_of="$AS_OF" -v snapshot_days="$SNAPSHOT_DAYS" -f database/seed/20_initial_load.sql
echo "initial load wall time: $(( $(date +%s) - start ))s"

echo "== [4/4] Row counts and planted-error verification =="
mkdir -p docs/evidence/foundation
{
  echo "# MicroDW M1 row counts  (generated $(date -u +%Y-%m-%dT%H:%M:%SZ), REPAY_TARGET=$REPAY_TARGET, AS_OF=$AS_OF)"
  "${PSQL[@]}" -f database/seed/90_row_counts.sql
} | tee docs/evidence/foundation/m1_row_counts.txt
{
  echo "# MicroDW M1 planted-error verification  (generated $(date -u +%Y-%m-%dT%H:%M:%SZ))"
  "${PSQL[@]}" -f database/seed/91_verify_planted.sql
} | tee docs/evidence/foundation/m1_planted_errors.txt

echo "M1 build complete."
