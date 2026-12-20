-- =====================================================================
-- gen/20_initial_load.sql  -  one-time FULL load src -> core (Milestone 1)
--
-- Run: psql -v as_of=2026-12-15 -v snapshot_days=90 -f sql/gen/20_initial_load.sql
--
-- This is the "day zero" bulk load that populates the star schema from the
-- simulated LMS. From Milestone 2 onward, incremental, watermark-driven,
-- logged procedures (sql/05_etl_procedures.sql) keep core in sync.
-- Runs in ONE transaction: either the whole warehouse loads or nothing does.
--
-- SCD2 lookups: a fact row picks the dimension version valid on the event
-- date (valid_from <= event_date < valid_to). At initial load every entity
-- has a single version valid from 1900-01-01, so this always matches, but
-- the same join pattern is reused by the incremental ETL.
-- =====================================================================
\set ON_ERROR_STOP on
\timing on

BEGIN;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM core.fact_repayment) OR EXISTS (SELECT 1 FROM core.dim_loan WHERE loan_key > 0) THEN
        RAISE EXCEPTION 'core already loaded - initial load runs only once (use the M2 incremental ETL)';
    END IF;
END $$;

CREATE TEMP TABLE load_param ON COMMIT DROP AS
SELECT :'as_of'::date AS as_of, :snapshot_days::int AS snapshot_days;

-- ---------------------------- dimensions ----------------------------
-- row_hash = fingerprint of the SCD2-tracked attributes. The M2 ETL
-- compares hashes instead of every column to detect a change.
INSERT INTO core.dim_branch (branch_id, branch_code, branch_name, area_name, region_name, opened_date,
                             row_hash, valid_from)
SELECT branch_id, branch_code, branch_name, area_name, region_name, opened_date,
       md5(concat_ws('|', branch_code, branch_name, area_name, region_name)),
       date '1900-01-01'
FROM src.branch;

INSERT INTO core.dim_member (member_id, member_code, full_name, national_id, phone, gender, date_of_birth,
                             branch_id, join_date, status, dropout_date, row_hash, valid_from)
SELECT member_id, member_code, full_name, national_id, phone, gender, date_of_birth,
       branch_id, join_date, status, dropout_date,
       -- coalesce: concat_ws silently skips NULLs, so NULL and '' would hash the same
       md5(concat_ws('|', branch_id, status, coalesce(phone, '<null>'))),
       date '1900-01-01'
FROM src.member;

INSERT INTO core.dim_product (product_id, product_code, product_name, interest_rate_flat)
SELECT product_id, product_code, product_name, interest_rate_flat FROM src.product;

INSERT INTO core.dim_loan (loan_id, loan_code, loan_cycle, purpose, term_weeks, disbursement_date,
                           first_due_date, maturity_date, status, closed_date, write_off_date)
SELECT loan_id, loan_code, loan_cycle, purpose, term_weeks, disbursement_date,
       first_due_date, maturity_date, status, closed_date, write_off_date
FROM src.loan;

ANALYZE core.dim_branch, core.dim_member, core.dim_product, core.dim_loan;

-- ------------------------------ facts -------------------------------
-- LEFT JOIN + coalesce(..., -1): a missing dimension row maps to Unknown
-- instead of silently dropping the fact (an INNER JOIN would lose rows
-- and make warehouse totals disagree with the source).

INSERT INTO core.fact_disbursement (loan_key, disbursement_date, disbursement_date_key, branch_key, member_key,
                                    product_key, principal_amount, interest_amount, total_repayable, term_weeks)
SELECT dl.loan_key, l.disbursement_date, core.date_key(l.disbursement_date),
       coalesce(db.branch_key, -1), coalesce(dm.member_key, -1), coalesce(dp.product_key, -1),
       l.principal, l.interest_amount, l.total_repayable, l.term_weeks
FROM src.loan l
JOIN core.dim_loan dl ON dl.loan_id = l.loan_id
LEFT JOIN core.dim_branch db ON db.branch_id = l.branch_id
     AND l.disbursement_date >= db.valid_from AND l.disbursement_date < db.valid_to
LEFT JOIN core.dim_member dm ON dm.member_id = l.member_id
     AND l.disbursement_date >= dm.valid_from AND l.disbursement_date < dm.valid_to
LEFT JOIN core.dim_product dp ON dp.product_id = l.product_id;

-- Repayments: branch/member version is taken as of the DISBURSEMENT date
-- (the loan belongs to the branch that disbursed it), so every instalment
-- of a loan rolls up to the same branch even if the member transfers.
INSERT INTO core.fact_repayment (loan_key, instalment_no, due_date, due_date_key, paid_date, paid_date_key,
                                 branch_key, member_key, product_key, due_amount, paid_amount, days_late)
SELECT fd.loan_key, r.instalment_no, r.due_date, core.date_key(r.due_date),
       r.paid_date, core.date_key(r.paid_date),           -- NULL in -> NULL out (strict function)
       fd.branch_key, fd.member_key, fd.product_key,
       r.due_amount, r.paid_amount,
       r.paid_date - r.due_date
FROM src.repayment r
JOIN core.dim_loan dl ON dl.loan_id = r.loan_id
JOIN core.fact_disbursement fd ON fd.loan_key = dl.loan_key;

INSERT INTO core.fact_savings (txn_id, txn_date, txn_date_key, member_key, branch_key, txn_type, amount, signed_amount)
SELECT s.txn_id, s.txn_date, core.date_key(s.txn_date),
       coalesce(dm.member_key, -1), coalesce(db.branch_key, -1),
       s.txn_type, s.amount,
       CASE WHEN s.txn_type = 'WITHDRAWAL' THEN -s.amount ELSE s.amount END
FROM src.savings_txn s
JOIN src.member m ON m.member_id = s.member_id
LEFT JOIN core.dim_member dm ON dm.member_id = s.member_id
     AND s.txn_date >= dm.valid_from AND s.txn_date < dm.valid_to
LEFT JOIN core.dim_branch db ON db.branch_id = m.branch_id
     AND s.txn_date >= db.valid_from AND s.txn_date < db.valid_to;

-- ---------------------------------------------------------------------
-- Daily loan snapshot for the last :snapshot_days days up to as_of.
-- For each (day d, loan active on d):
--   paid_to_date      = payments with paid_date <= d
--   due_to_date       = instalments with due_date <  d (due today = not yet late)
--   oldest_unpaid_due = earliest instalment due before d and not paid by d
--   days_past_due     = d - oldest_unpaid_due (0 if nothing overdue)
-- Principal outstanding is pro-rated: with flat interest every
-- instalment is principal and interest in the same proportion, so
-- principal_out = principal x (total_outstanding / total_repayable).
-- ---------------------------------------------------------------------
INSERT INTO core.fact_loan_snapshot (snapshot_date, snapshot_date_key, loan_key, branch_key, member_key, product_key,
                                     principal_outstanding, total_outstanding, overdue_amount, days_past_due, dpd_bucket)
WITH days AS (
    SELECT g.d::date AS d
    FROM load_param p,
         generate_series(p.as_of - (p.snapshot_days - 1), p.as_of, interval '1 day') AS g(d)
),
loan_days AS (               -- loans active on day d
    SELECT d.d, l.loan_id, l.principal, l.total_repayable
    FROM src.loan l
    JOIN days d ON l.disbursement_date <= d.d
               AND d.d < coalesce(l.closed_date,    'infinity'::date)   -- fully repaid -> not active
               AND d.d < coalesce(l.write_off_date, 'infinity'::date)   -- written off -> not active
),
agg AS (
    SELECT ld.d, ld.loan_id, ld.principal, ld.total_repayable,
           coalesce(sum(r.paid_amount) FILTER (WHERE r.paid_date <= ld.d), 0) AS paid_to_date,
           -- strictly before d: an instalment due TODAY is not overdue until tomorrow
           coalesce(sum(r.due_amount)  FILTER (WHERE r.due_date  <  ld.d), 0) AS due_to_date,
           min(r.due_date) FILTER (WHERE r.due_date < ld.d
                                     AND (r.paid_date IS NULL OR r.paid_date > ld.d)) AS oldest_unpaid_due
    FROM loan_days ld
    JOIN src.repayment r ON r.loan_id = ld.loan_id
    GROUP BY ld.d, ld.loan_id, ld.principal, ld.total_repayable
)
SELECT a.d, core.date_key(a.d), fd.loan_key, fd.branch_key, fd.member_key, fd.product_key,
       round(a.principal * (a.total_repayable - a.paid_to_date) / a.total_repayable, 2),
       a.total_repayable - a.paid_to_date,
       greatest(a.due_to_date - a.paid_to_date, 0),
       coalesce(a.d - a.oldest_unpaid_due, 0),
       CASE WHEN a.oldest_unpaid_due IS NULL        THEN 'current'
            WHEN a.d - a.oldest_unpaid_due <= 30    THEN '1-30'
            WHEN a.d - a.oldest_unpaid_due <= 60    THEN '31-60'
            WHEN a.d - a.oldest_unpaid_due <= 90    THEN '61-90'
            ELSE '90+' END
FROM agg a
JOIN core.dim_loan dl ON dl.loan_id = a.loan_id
JOIN core.fact_disbursement fd ON fd.loan_key = dl.loan_key;

COMMIT;

ANALYZE core.fact_disbursement, core.fact_repayment, core.fact_savings, core.fact_loan_snapshot;
