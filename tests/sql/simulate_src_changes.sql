-- =====================================================================
-- tests/sql/simulate_src_changes.sql
-- Simulates one day of activity in the loan management system (src):
--   NEW rows    : 1 member, 1 loan with its 12-week schedule, 1 savings deposit
--   UPDATED rows: 3 phone changes (SCD2), 1 member branch transfer (SCD2),
--                 1 branch moved to another area (SCD2),
--                 up to 500 overdue instalments now paid (+ loan balances)
-- All touched rows get updated_at = now(), so they are above the watermark.
-- New ids are max(id)+1, so the script can be run repeatedly.
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

-- New member (synthetic) -----------------------------------------------
INSERT INTO src.member (member_id, member_code, full_name, national_id, phone, gender, date_of_birth,
                        branch_id, join_date, status, updated_at)
SELECT m, 'M' || lpad(m::text, 7, '0'), 'Member ' || lpad(m::text, 7, '0'),
       'SYN' || lpad(((m::bigint * 7919) % 10000000000)::text, 10, '0'),
       '000-9999-' || lpad((m % 10000)::text, 4, '0'), 'F', date '1990-05-01',
       5, current_date - 7, 'ACTIVE', now()
FROM (SELECT max(member_id) + 1 AS m FROM src.member) x;

-- New loan for that member, disbursed 3 days ago, 12 weekly instalments --
INSERT INTO src.loan (loan_id, loan_code, member_id, branch_id, product_id, loan_cycle, purpose,
                      principal, interest_amount, total_repayable, term_weeks,
                      disbursement_date, first_due_date, maturity_date, status, outstanding_balance, updated_at)
SELECT l, 'L' || lpad(l::text, 8, '0'), m, 5, 1, 1, 'Small trade',
       20000, 576.92, 20576.92, 12,
       current_date - 3, current_date + 4, current_date + 4 + 77, 'ACTIVE', 20576.92, now()
FROM (SELECT max(loan_id) + 1 AS l FROM src.loan) a, (SELECT max(member_id) AS m FROM src.member) b;

INSERT INTO src.repayment (loan_id, instalment_no, due_date, due_amount, paid_amount, paid_date, updated_at)
SELECT l.loan_id, n, l.first_due_date + (n - 1) * 7,
       CASE WHEN n < 12 THEN 1714.74 ELSE 20576.92 - 1714.74 * 11 END, 0, NULL, now()
FROM src.loan l, generate_series(1, 12) n
WHERE l.loan_id = (SELECT max(loan_id) FROM src.loan);

INSERT INTO src.savings_txn (txn_id, member_id, txn_date, txn_type, amount, updated_at)
SELECT (SELECT max(member_id) FROM src.member)::bigint * 100 + 1,
       (SELECT max(member_id) FROM src.member), current_date, 'DEPOSIT', 1000, now();

-- SCD2 changes ------------------------------------------------------------
UPDATE src.member SET phone = '000-1111-' || lpad((member_id % 10000)::text, 4, '0'), updated_at = now()
WHERE member_id IN (101, 102, 103);

UPDATE src.member SET branch_id = CASE WHEN branch_id = 7 THEN 8 ELSE 7 END, updated_at = now()
WHERE member_id = 104;

UPDATE src.branch
SET area_name = CASE WHEN area_name = region_name || ' Area 1' THEN region_name || ' Area 2'
                     ELSE region_name || ' Area 1' END,
    updated_at = now()
WHERE branch_id = 10;

-- Payments received today for overdue instalments (not the final one) ---
CREATE TEMP TABLE sim_paid ON COMMIT DROP AS
SELECT r.loan_id, r.instalment_no
FROM src.repayment r
JOIN src.loan l ON l.loan_id = r.loan_id
WHERE l.status = 'ACTIVE' AND r.paid_date IS NULL
  AND r.due_date < current_date AND r.instalment_no < l.term_weeks
ORDER BY r.due_date DESC, r.loan_id, r.instalment_no
LIMIT 500;

UPDATE src.repayment r
SET paid_amount = r.due_amount, paid_date = current_date, updated_at = now()
FROM sim_paid p
WHERE r.loan_id = p.loan_id AND r.instalment_no = p.instalment_no;

UPDATE src.loan l
SET outstanding_balance = l.total_repayable - x.paid, updated_at = now()
FROM (SELECT loan_id, sum(paid_amount) AS paid FROM src.repayment
      WHERE loan_id IN (SELECT loan_id FROM sim_paid) GROUP BY loan_id) x
WHERE l.loan_id = x.loan_id;

COMMIT;

SELECT 'members' AS src_table, count(*) FILTER (WHERE updated_at > now() - interval '1 minute') AS touched_now FROM src.member
UNION ALL SELECT 'branches', count(*) FILTER (WHERE updated_at > now() - interval '1 minute') FROM src.branch
UNION ALL SELECT 'loans', count(*) FILTER (WHERE updated_at > now() - interval '1 minute') FROM src.loan
UNION ALL SELECT 'repayments', count(*) FILTER (WHERE updated_at > now() - interval '1 minute') FROM src.repayment
UNION ALL SELECT 'savings', count(*) FILTER (WHERE updated_at > now() - interval '1 minute') FROM src.savings_txn;
