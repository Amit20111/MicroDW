#!/usr/bin/env bash
# =====================================================================
# test_security.sh - Proves least-privilege RBAC, PII masking, and RLS.
# Connects as report_reader, analyst_padma, analyst_meghna, and etl_runner
# and verifies both allowed operations and denied operations.
# =====================================================================
set -uo pipefail
export PGHOST="${PGHOST:-localhost}"
export PGDATABASE="${PGDATABASE:-microdw}"
pass=0; fail=0

expect_deny() {
  local role="$1" pw="$2" desc="$3" sql="$4"
  local out
  out=$(PGPASSWORD="$pw" psql -X -U "$role" -c "$sql" 2>&1)
  if echo "$out" | grep -Eqi "permission denied|must be owner"; then
    echo "PASS [DENIED]  $role -> $desc"
    pass=$((pass + 1))
  else
    echo "FAIL [NOT DENIED] $role -> $desc :: $out"
    fail=$((fail + 1))
  fi
}

expect_ok() {
  local role="$1" pw="$2" desc="$3" sql="$4"
  local out
  if out=$(PGPASSWORD="$pw" psql -X -At -U "$role" -c "$sql" 2>&1); then
    echo "PASS [ALLOWED] $role -> $desc :: $out"
    pass=$((pass + 1))
  else
    echo "FAIL [ERROR]   $role -> $desc :: $out"
    fail=$((fail + 1))
  fi
}

echo "=== 1. report_reader: read-only BI, NO raw PII, NO writes ==="
expect_ok   report_reader "$REPORT_READER_PASSWORD" "read mart.par_by_branch" \
            "SELECT count(*) FROM mart.par_by_branch"
expect_ok   report_reader "$REPORT_READER_PASSWORD" "read masked member PII view" \
            "SELECT member_code, full_name_masked, national_id_masked, phone_masked FROM core.v_dim_member_masked WHERE member_key > 0 AND phone_masked IS NOT NULL LIMIT 2"
expect_deny report_reader "$REPORT_READER_PASSWORD" "direct SELECT on raw core.dim_member (PII)" \
            "SELECT national_id, phone FROM core.dim_member LIMIT 1"
expect_deny report_reader "$REPORT_READER_PASSWORD" "direct SELECT on src.member" \
            "SELECT count(*) FROM src.member"
expect_deny report_reader "$REPORT_READER_PASSWORD" "DELETE on core.fact_savings" \
            "DELETE FROM core.fact_savings WHERE txn_id = -999"
expect_deny report_reader "$REPORT_READER_PASSWORD" "INSERT into core.dim_product" \
            "INSERT INTO core.dim_product (product_id, product_code, product_name) VALUES (999,'X','X')"

echo "=== 2. branch_analyst (analyst_padma & analyst_meghna): native RLS by region ==="
expect_ok   analyst_padma "$ANALYST_PADMA_PASSWORD" "core.dim_branch regions visible" \
            "SELECT string_agg(DISTINCT region_name, ','), count(*) FROM core.dim_branch"
expect_ok   analyst_padma "$ANALYST_PADMA_PASSWORD" "core.fact_loan_snapshot (latest day) scoped to Padma only" \
            "SELECT count(*), count(*) FILTER (WHERE b.region_name <> 'Padma') AS non_padma FROM core.fact_loan_snapshot s JOIN core.dim_branch b ON b.branch_key = s.branch_key WHERE s.snapshot_date = (SELECT max(snapshot_date) FROM core.fact_loan_snapshot)"
expect_ok   analyst_meghna "$ANALYST_MEGHNA_PASSWORD" "core.dim_branch regions visible" \
            "SELECT string_agg(DISTINCT region_name, ','), count(*) FROM core.dim_branch"
expect_ok   analyst_meghna "$ANALYST_MEGHNA_PASSWORD" "mart.v_par_by_branch_scoped regions visible" \
            "SELECT string_agg(DISTINCT region_name, ','), count(*) FROM mart.v_par_by_branch_scoped WHERE snapshot_date = (SELECT max(snapshot_date) FROM mart.v_par_by_branch_scoped)"
expect_ok   analyst_padma "$ANALYST_PADMA_PASSWORD" "masked member view (Padma only)" \
            "SELECT count(*), min(national_id_masked), min(phone_masked) FROM core.v_dim_member_masked WHERE is_current AND member_key > 0"
expect_deny analyst_padma "$ANALYST_PADMA_PASSWORD" "raw core.dim_member (PII)" \
            "SELECT national_id FROM core.dim_member LIMIT 1"
expect_deny analyst_padma "$ANALYST_PADMA_PASSWORD" "unscoped mart.par_by_branch" \
            "SELECT count(*) FROM mart.par_by_branch"
expect_deny analyst_padma "$ANALYST_PADMA_PASSWORD" "tamper core.user_region_access" \
            "UPDATE core.user_region_access SET region_name = 'Meghna' WHERE db_user = 'analyst_padma'"
expect_deny analyst_padma "$ANALYST_PADMA_PASSWORD" "DELETE on core.fact_loan_snapshot" \
            "DELETE FROM core.fact_loan_snapshot WHERE loan_key = -1"

echo "=== 3. etl_runner: read-only on src, cannot DROP core tables ==="
expect_ok   etl_runner "$ETL_RUNNER_PASSWORD" "read src.branch" \
            "SELECT count(*) FROM src.branch"
expect_deny etl_runner "$ETL_RUNNER_PASSWORD" "DELETE on src.branch" \
            "DELETE FROM src.branch WHERE branch_id = -1"
expect_deny etl_runner "$ETL_RUNNER_PASSWORD" "DROP core.dim_loan" \
            "DROP TABLE core.dim_loan"

# Strict RLS assertion: Padma sees ONLY Padma; Meghna sees ONLY Meghna
padma_reg=$(PGPASSWORD="$ANALYST_PADMA_PASSWORD" psql -X -At -U analyst_padma -c "SELECT string_agg(DISTINCT region_name, ',') FROM core.dim_branch")
meghna_reg=$(PGPASSWORD="$ANALYST_MEGHNA_PASSWORD" psql -X -At -U analyst_meghna -c "SELECT string_agg(DISTINCT region_name, ',') FROM core.dim_branch")
if [[ "$padma_reg" == "Padma" && "$meghna_reg" == "Meghna" ]]; then
  echo "PASS [RLS]     analyst_padma='$padma_reg', analyst_meghna='$meghna_reg'"
  pass=$((pass + 1))
else
  echo "FAIL [RLS]     analyst_padma='$padma_reg', analyst_meghna='$meghna_reg'"
  fail=$((fail + 1))
fi

echo "=== SUMMARY: passed=$pass failed=$fail ==="
[[ $fail -eq 0 ]]
