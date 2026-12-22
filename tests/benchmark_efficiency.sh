#!/usr/bin/env bash
# =====================================================================
# tests/benchmark_efficiency.sh
# One-command live efficiency & security verification for MicroDW.
#
# Runs Q1, Q2, and Q3 directly against PostgreSQL 16 (core vs. mart),
# measures live Execution Time (ms) & Shared Buffers, demonstrates
# cost-based index selectivity, and runs the 19-check RBAC/RLS suite.
#
# Usage:
#   docker compose exec db bash /microdw/tests/benchmark_efficiency.sh
# =====================================================================
set -euo pipefail

export PGUSER="${PGUSER:-${POSTGRES_USER:-dwh_admin}}"
export PGDATABASE="${PGDATABASE:-${POSTGRES_DB:-microdw}}"
export PGHOST="${PGHOST:-localhost}"
PSQL=(psql -X -v ON_ERROR_STOP=1)

cd /microdw

extract_metrics() {
  local sql_file="$1"
  local out exec_ms hit read_b total_b
  # Warm shared buffers once, then measure steady-state execution
  "${PSQL[@]}" -q -f "$sql_file" >/dev/null 2>&1 || true
  out="$("${PSQL[@]}" -f "$sql_file" 2>&1)"
  exec_ms="$(echo "$out" | awk '/Execution Time:/ {print $3; exit}')"
  hit="$(echo "$out" | awk '/Buffers: shared/ {for(i=1;i<=NF;i++) if($i ~ /^hit=/){sub("hit=","",$i); print $i; exit}}')"
  read_b="$(echo "$out" | awk '/Buffers: shared/ {for(i=1;i<=NF;i++) if($i ~ /^read=/){sub("read=","",$i); print $i; exit}}')"
  hit="${hit:-0}"
  read_b="${read_b:-0}"
  total_b=$((hit + read_b))
  echo "${exec_ms:-0} ${total_b}"
}

echo "======================================================================"
echo " MicroDW Live Efficiency Benchmark (PostgreSQL 16 — EXPLAIN ANALYZE)"
echo "======================================================================"

echo ""
echo "[1/4] Live Warehouse Row Counts"
"${PSQL[@]}" -c "
SELECT 'core.fact_repayment'    AS table_name, count(*) AS rows FROM core.fact_repayment
UNION ALL SELECT 'core.fact_loan_snapshot', count(*) FROM core.fact_loan_snapshot
UNION ALL SELECT 'core.fact_savings',       count(*) FROM core.fact_savings
UNION ALL SELECT 'core.fact_disbursement',  count(*) FROM core.fact_disbursement
UNION ALL SELECT 'mart.par_by_branch',      count(*) FROM mart.par_by_branch
UNION ALL SELECT 'mart.collection_rate',    count(*) FROM mart.collection_rate
ORDER BY 1;"

echo "[2/4] Query Speedup & Shared Buffer Reduction (Core Indexed vs. Mart)"
read -r q1_core_ms q1_core_buf <<< "$(extract_metrics database/perf/q1_after_core.sql)"
read -r q1_mart_ms q1_mart_buf <<< "$(extract_metrics database/perf/q1_after_mart.sql)"
read -r q2_core_ms q2_core_buf <<< "$(extract_metrics database/perf/q2_after_core.sql)"
read -r q2_mart_ms q2_mart_buf <<< "$(extract_metrics database/perf/q2_after_mart.sql)"
read -r q3_core_ms q3_core_buf <<< "$(extract_metrics database/perf/q3_after_core.sql)"
read -r q3_mart_ms q3_mart_buf <<< "$(extract_metrics database/perf/q3_after_mart.sql)"

awk -v c1="$q1_core_ms" -v m1="$q1_mart_ms" -v b1="$q1_core_buf" -v mb1="$q1_mart_buf" \
    -v c2="$q2_core_ms" -v m2="$q2_mart_ms" -v b2="$q2_core_buf" -v mb2="$q2_mart_buf" \
    -v c3="$q3_core_ms" -v m3="$q3_mart_ms" -v b3="$q3_core_buf" -v mb3="$q3_mart_buf" '
BEGIN {
  printf "\n%-28s | %10s | %10s | %9s | %12s\n", "Analytical Query", "Core (ms)", "Mart (ms)", "Speedup", "Buffers (C->M)"
  printf "%s\n", "-----------------------------+------------+------------+-----------+----------------"
  printf "%-28s | %10.2f | %10.2f | %8.1fx | %6d -> %-5d\n", "Q1: PAR30 by Branch (1d)",   c1, m1, (m1>0 ? c1/m1 : 0), b1, mb1
  printf "%-28s | %10.2f | %10.2f | %8.1fx | %6d -> %-5d\n", "Q2: 12-Mo Collection Rate",  c2, m2, (m2>0 ? c2/m2 : 0), b2, mb2
  printf "%-28s | %10.2f | %10.2f | %8.1fx | %6d -> %-5d\n", "Q3: Top 3 Branches/Region",  c3, m3, (m3>0 ? c3/m3 : 0), b3, mb3
}'

echo ""
echo "[3/4] Cost-Based Planner Selectivity Proof (Seq Scan vs. Bitmap Index Scan)"
unused_out="$("${PSQL[@]}" -f database/perf/unused_index.sql 2>&1)"
echo "$unused_out" | awk '
  /Parallel Seq Scan on fact_loan_snapshot_202612|Bitmap Index Scan on|Execution Time:/ {
    sub(/^[ \t]+/, "  ")
    print
  }
'

echo ""
echo "[4/4] RBAC, PII Masking & Native RLS Security Verification (19 Checks)"
if [[ -n "${REPORT_READER_PASSWORD:-}" && -n "${ANALYST_PADMA_PASSWORD:-}" ]]; then
  sec_out="$(bash /microdw/tests/test_security.sh)"
  echo "$sec_out" | tail -n 5
else
  echo "SKIP: role password env vars not set in this shell (run with .env loaded to verify 19/19 security checks)."
fi

echo ""
echo "Benchmark complete."
