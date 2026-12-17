-- =====================================================================
-- gen/10_generate_src.sql  -  synthetic data generator for src.* (pure SQL)
--
-- Run (inside the db container):
--   psql -v repay_target=3000000 -v as_of=2026-12-15 -f sql/gen/10_generate_src.sql
--
-- Why pure SQL instead of Python: generate_series runs inside the server,
-- so millions of rows never cross the network and no host packages are
-- needed. Speed: a few minutes for 3M repayment rows on a laptop.
--
-- Determinism: every random value comes from pg_temp.rnd(id, salt), a hash
-- of (row id, salt). Same inputs -> same data on every run and every
-- machine, and it is safe under parallel query (random() is not).
--
-- Scale: repay_target sets the size. Kit ratios at 10M repayments are
-- 600k members / 800k loans; members and loans scale linearly with it.
-- Loan terms are 8/12/24 weeks (avg ~13 instalments), so 800k loans
-- produce ~10M instalment rows, matching the kit's ratio.
-- All data is SYNTHETIC: names are 'Member 0000001', NIDs 'SYN##########',
-- phones '000-####-####' (000 is not a valid mobile prefix).
-- =====================================================================
\set ON_ERROR_STOP on
\timing on

-- Everything below runs in ONE transaction: a failure anywhere leaves src
-- exactly as it was (empty), never half-generated.
BEGIN;

-- Refuse to run twice: the generator only fills empty src tables.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM src.loan) OR EXISTS (SELECT 1 FROM src.member) THEN
        RAISE EXCEPTION 'src is already populated - generator runs only on empty src tables';
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- Parameters (psql variables are not visible inside $$ bodies, so they
-- are materialised in a temp table and cross-joined where needed).
-- ---------------------------------------------------------------------
CREATE TEMP TABLE gen_param ON COMMIT DROP AS
SELECT :'as_of'::date                                  AS as_of,
       :repay_target::bigint                           AS repay_target,
       round(600000 * :repay_target::numeric / 10000000.0)::int AS members_n,
       round(800000 * :repay_target::numeric / 10000000.0)::int AS loans_n,
       400                                             AS branches_n,
       396                                             AS branches_with_members; -- 4 brand-new branches have no loans yet

SELECT * FROM gen_param;

-- Deterministic uniform random in [0,1): hash of (id, salt), keep 47 bits.
CREATE FUNCTION pg_temp.rnd(id bigint, salt bigint) RETURNS double precision
LANGUAGE sql IMMUTABLE AS $$
    SELECT (hashint8extended(id, salt) & 140737488355327)::float8 / 140737488355328.0
$$;

-- Member -> home branch. Exponent > 1 skews members toward low branch ids
-- so branch sizes vary (some big, some small), like a real network.
CREATE FUNCTION pg_temp.member_branch(m bigint) RETURNS int
LANGUAGE sql IMMUTABLE AS $$
    SELECT 1 + floor(power(pg_temp.rnd(m, 20), 1.15) * 396)::int
$$;

-- ---------------------------------------------------------------------
-- 1. Branches: 400 branches, 6 regions x 8 areas = 48 areas (~8 branches each).
-- Region names are river names (fictional regions, not real admin units).
-- ---------------------------------------------------------------------
INSERT INTO src.branch (branch_id, branch_code, branch_name, area_name, region_name, opened_date, updated_at)
SELECT b,
       'BR' || lpad(b::text, 4, '0'),
       'Branch ' || lpad(b::text, 4, '0'),
       r.region || ' Area ' || ((b - 1) % 48 % 8 + 1),
       r.region,
       CASE WHEN b > 396 THEN date '2026-12-01'                      -- new branches: zero loans (DQ check target)
            ELSE date '2010-01-01' + floor(pg_temp.rnd(b, 11) * 4000)::int END,
       timestamptz '2021-12-31 18:00+06'
FROM generate_series(1, 400) b
CROSS JOIN LATERAL (
    SELECT (ARRAY['Padma','Meghna','Jamuna','Karnaphuli','Teesta','Surma'])[((b - 1) % 48) / 8 + 1] AS region
) r;

-- ---------------------------------------------------------------------
-- 2. Products
-- ---------------------------------------------------------------------
INSERT INTO src.product (product_id, product_code, product_name, interest_rate_flat, updated_at) VALUES
 (1, 'GEN', 'General Loan',          0.1250, timestamptz '2021-12-31 18:00+06'),
 (2, 'AGR', 'Agriculture Loan',      0.1100, timestamptz '2021-12-31 18:00+06'),
 (3, 'MEL', 'Micro-enterprise Loan', 0.1300, timestamptz '2021-12-31 18:00+06'),
 (4, 'EMG', 'Emergency Loan',        0.1000, timestamptz '2021-12-31 18:00+06'),
 (5, 'SEA', 'Seasonal Loan',         0.1150, timestamptz '2021-12-31 18:00+06');

-- ---------------------------------------------------------------------
-- 3. Seasonal disbursement calendar.
-- Weight per day = growth trend x month factor x Eid uplift; Fridays = 0
-- (weekly holiday, branches closed). Month factors: post-harvest dip in
-- monsoon (Jul-Aug), peaks before Boro (Mar-Apr) and Aman (Oct-Nov)
-- cultivation. Eid uplift: x1.6 in the 3 weeks before each Eid
-- (approximate dates), when members borrow for trade stock.
-- ---------------------------------------------------------------------
CREATE TEMP TABLE gen_day AS
SELECT g.d::date AS d,
       CASE WHEN extract(isodow FROM g.d) = 5 THEN 0
            ELSE (1 + 0.15 * (g.d::date - date '2022-01-01') / 365.25)
               * (ARRAY[0.90,1.00,1.15,1.20,1.00,0.95,0.80,0.85,0.95,1.15,1.25,1.00])[extract(month FROM g.d)::int]
               * CASE WHEN EXISTS (
                        SELECT 1
                        FROM unnest(ARRAY[date '2022-05-03', date '2022-07-10', date '2023-04-22', date '2023-06-29',
                                          date '2024-04-11', date '2024-06-17', date '2025-03-31', date '2025-06-07',
                                          date '2026-03-21', date '2026-05-27']) AS e(eid)
                        WHERE g.d::date BETWEEN e.eid - 21 AND e.eid - 1)
                      THEN 1.6 ELSE 1 END
       END AS w
FROM gen_param p, generate_series(date '2022-01-01', p.as_of, interval '1 day') AS g(d);

-- Inverse-CDF lookup: split [0,1) into 100,000 slots, each slot owned by a
-- day in proportion to its weight. A loan picks a slot uniformly at random
-- -> busy days get more loans. Equality join on slot is cheap.
CREATE TEMP TABLE gen_slot AS
WITH c AS (
    SELECT d, w,
           sum(w) OVER (ORDER BY d) - w AS lo,     -- cumulative weight before this day
           sum(w) OVER (ORDER BY d)     AS hi,     -- cumulative weight including this day
           sum(w) OVER ()               AS tot
    FROM gen_day
)
SELECT s AS slot, d
FROM c, generate_series(floor(lo / tot * 100000)::int, floor(hi / tot * 100000)::int - 1) AS s
WHERE w > 0;
ALTER TABLE gen_slot ADD PRIMARY KEY (slot);

-- ---------------------------------------------------------------------
-- 4. Loans (staged in a temp table first: members' join dates and loan
-- cycles are derived from loan dates).
-- Behaviour classes: 90% GOOD, 7% LATE (pay 0-44 days late),
-- 3% DEFAULT (stop paying from a random instalment) -> 10% late payers in
-- total, and defaulters create the long tail past 90 days overdue.
-- ---------------------------------------------------------------------
CREATE TEMP TABLE gen_loan AS
SELECT l                                                    AS loan_id,
       m.member_id,
       pg_temp.member_branch(m.member_id)                   AS branch_id,
       s.d                                                  AS disbursement_date,
       t.term_weeks,
       CASE t.term_weeks
            WHEN 8  THEN CASE WHEN pg_temp.rnd(l, 4) < 0.5 THEN 4 ELSE 5 END   -- emergency / seasonal
            WHEN 12 THEN CASE WHEN pg_temp.rnd(l, 4) < 0.6 THEN 1 ELSE 2 END   -- general / agriculture
            ELSE         CASE WHEN pg_temp.rnd(l, 4) < 0.7 THEN 3 ELSE 1 END   -- micro-enterprise / general
       END                                                  AS product_id,
       -- base principal 8,000-80,000 BDT, skewed to small loans, rounded to 500
       round(((8000 + power(pg_temp.rnd(l, 5), 1.5) * 72000) / 500)::numeric) * 500 AS base_principal,
       CASE WHEN pg_temp.rnd(l, 6) < 0.90 THEN 'GOOD'
            WHEN pg_temp.rnd(l, 6) < 0.97 THEN 'LATE'
            ELSE 'DEFAULT' END                              AS behaviour,
       1 + floor(pg_temp.rnd(l, 7) * t.term_weeks)::int     AS default_from_instalment,
       (ARRAY['Livestock','Small trade','Crop cultivation','Tailoring','Poultry',
              'Fishery','Grocery shop','Rickshaw/van','Handicrafts','Housing repair'])
              [1 + floor(pg_temp.rnd(l, 8) * 10)::int]      AS purpose
FROM gen_param p
CROSS JOIN generate_series(1, p.loans_n) AS l
CROSS JOIN LATERAL (SELECT 1 + floor(pg_temp.rnd(l, 1) * p.members_n)::int AS member_id) m
CROSS JOIN LATERAL (SELECT CASE WHEN pg_temp.rnd(l, 3) < 0.35 THEN 8
                                WHEN pg_temp.rnd(l, 3) < 0.80 THEN 12
                                ELSE 24 END AS term_weeks) t
JOIN gen_slot s ON s.slot = floor(pg_temp.rnd(l, 2) * 100000)::int;

-- ---------------------------------------------------------------------
-- 5. Members. Join date = a few weeks before the first loan (members with
-- loans) or a random date (savings-only members, ~26% by Poisson).
-- ---------------------------------------------------------------------
INSERT INTO src.member (member_id, member_code, full_name, national_id, phone, gender, date_of_birth,
                        branch_id, join_date, status, dropout_date, updated_at)
SELECT m,
       'M' || lpad(m::text, 7, '0'),
       'Member ' || lpad(m::text, 7, '0'),
       -- m * 7919 mod 10^10 is a bijection for m < 10^10 (7919 is prime and
       -- shares no factor with 10^10), so NIDs look random but are unique
       -- until we plant duplicates on purpose.
       'SYN' || lpad(((m::bigint * 7919) % 10000000000)::text, 10, '0'),
       '000-' || lpad((m % 10000)::text, 4, '0') || '-' || lpad(((m::bigint * 7) % 10000)::text, 4, '0'),
       CASE WHEN pg_temp.rnd(m, 21) < 0.90 THEN 'F' ELSE 'M' END,   -- microfinance borrowers are mostly women
       date '1965-01-01' + floor(pg_temp.rnd(m, 22) * 12775)::int,  -- born 1965-1999
       pg_temp.member_branch(m),
       coalesce(fl.first_loan - 7 - floor(pg_temp.rnd(m, 23) * 60)::int,
                date '2022-01-01' + floor(pg_temp.rnd(m, 24) * (p.as_of - date '2022-01-10'))::int),
       'ACTIVE', NULL,
       timestamptz '2021-12-31 18:00+06'                             -- refined below
FROM gen_param p
CROSS JOIN generate_series(1, p.members_n) AS m
LEFT JOIN (SELECT member_id, min(disbursement_date) AS first_loan
           FROM gen_loan GROUP BY member_id) fl ON fl.member_id = m;

-- ---------------------------------------------------------------------
-- 6. Loans into src. loan_cycle = order of the loan within the member;
-- principal grows 15% per cycle (repeat borrowers get bigger loans).
-- Flat interest: interest = principal x rate x term/52.
-- ---------------------------------------------------------------------
INSERT INTO src.loan (loan_id, loan_code, member_id, branch_id, product_id, loan_cycle, purpose,
                      principal, interest_amount, total_repayable, term_weeks,
                      disbursement_date, first_due_date, maturity_date,
                      status, outstanding_balance, updated_at)
SELECT g.loan_id,
       'L' || lpad(g.loan_id::text, 8, '0'),
       g.member_id, g.branch_id, g.product_id, c.loan_cycle, g.purpose,
       a.principal,
       a.interest,
       a.principal + a.interest,
       g.term_weeks,
       g.disbursement_date,
       g.disbursement_date + 7,                                   -- first instalment one week later
       g.disbursement_date + 7 + (g.term_weeks - 1) * 7,
       'ACTIVE', a.principal + a.interest,                        -- status/balance finalised in step 8
       g.disbursement_date + time '10:00'
FROM gen_loan g
JOIN (SELECT loan_id,
             row_number() OVER (PARTITION BY member_id ORDER BY disbursement_date, loan_id)::int AS loan_cycle
      FROM gen_loan) c USING (loan_id)
JOIN src.product pr ON pr.product_id = g.product_id
CROSS JOIN LATERAL (
    SELECT round(g.base_principal * least(1 + 0.15 * (c.loan_cycle - 1), 2.0) / 500) * 500 AS principal
) pp
CROSS JOIN LATERAL (
    SELECT pp.principal, round(pp.principal * pr.interest_rate_flat * g.term_weeks / 52.0, 2) AS interest
) a;

-- ---------------------------------------------------------------------
-- 7. Repayment schedule + payments: one row per weekly instalment.
-- Equal instalments rounded to paisa; the last one absorbs the rounding
-- difference so the schedule sums exactly to total_repayable.
-- Payment date by behaviour:
--   GOOD    : on the due date (92%) or 1-3 days late
--   LATE    : 0-44 days late, skewed to short delays (rnd^2)
--   DEFAULT : like LATE until default_from_instalment, then never pays
-- Anything that would be paid after as_of is "not paid yet".
-- ---------------------------------------------------------------------
INSERT INTO src.repayment (loan_id, instalment_no, due_date, due_amount, paid_amount, paid_date, updated_at)
SELECT l.loan_id, n, s.due_date, s.due_amount,
       CASE WHEN pay.paid_date IS NOT NULL THEN s.due_amount ELSE 0 END,
       pay.paid_date,
       coalesce(pay.paid_date, l.disbursement_date) + time '17:00'   -- last time the LMS touched the row
FROM gen_param p
JOIN src.loan l ON true
JOIN gen_loan g ON g.loan_id = l.loan_id
CROSS JOIN LATERAL generate_series(1, l.term_weeks) AS n
CROSS JOIN LATERAL (
    SELECT l.first_due_date + (n - 1) * 7 AS due_date,
           CASE WHEN n < l.term_weeks THEN round(l.total_repayable / l.term_weeks, 2)
                ELSE l.total_repayable - round(l.total_repayable / l.term_weeks, 2) * (l.term_weeks - 1)
           END AS due_amount,
           l.loan_id::bigint * 100 + n AS k                          -- per-instalment random key
) s
CROSS JOIN LATERAL (
    SELECT CASE
             WHEN g.behaviour = 'DEFAULT' AND n >= g.default_from_instalment THEN NULL
             WHEN g.behaviour = 'GOOD'
                  THEN s.due_date + CASE WHEN pg_temp.rnd(s.k, 31) < 0.92 THEN 0
                                         ELSE 1 + floor(pg_temp.rnd(s.k, 32) * 3)::int END
             ELSE s.due_date + floor(power(pg_temp.rnd(s.k, 33), 2) * 45)::int
           END AS raw_paid_date
) r
CROSS JOIN LATERAL (
    SELECT CASE WHEN r.raw_paid_date <= p.as_of THEN r.raw_paid_date END AS paid_date
) pay;

-- ---------------------------------------------------------------------
-- 8. Finalise loan status and balance as of as_of.
--   CLOSED      : every instalment paid; closed_date = last payment date
--   WRITTEN_OFF : defaulters 365 days past maturity
--   ACTIVE      : everything else
-- ---------------------------------------------------------------------
UPDATE src.loan l
SET outstanding_balance = l.total_repayable - x.paid_total,
    status = CASE WHEN x.paid_cnt = l.term_weeks THEN 'CLOSED'
                  WHEN g.behaviour = 'DEFAULT' AND l.maturity_date + 365 <= p.as_of THEN 'WRITTEN_OFF'
                  ELSE 'ACTIVE' END,
    closed_date    = CASE WHEN x.paid_cnt = l.term_weeks THEN x.last_paid END,
    write_off_date = CASE WHEN x.paid_cnt < l.term_weeks AND g.behaviour = 'DEFAULT'
                               AND l.maturity_date + 365 <= p.as_of
                          THEN l.maturity_date + 365 END,
    updated_at = greatest(l.updated_at, x.last_paid + time '17:00')
FROM gen_param p, gen_loan g,
     (SELECT loan_id, sum(paid_amount) AS paid_total,
             count(paid_date) AS paid_cnt, max(paid_date) AS last_paid
      FROM src.repayment GROUP BY loan_id) x
WHERE x.loan_id = l.loan_id AND g.loan_id = l.loan_id;

-- ---------------------------------------------------------------------
-- 9. Member dropout: ~12% of members with no ACTIVE loan drop out
-- 30 days after their last loan closed (or 180 days after joining if they
-- never borrowed), provided that date is before as_of.
-- ---------------------------------------------------------------------
UPDATE src.member mb
SET status = 'DROPPED',
    dropout_date = d.dropout_date,
    updated_at = d.dropout_date + time '12:00'
FROM gen_param p,
     (SELECT m.member_id,
             coalesce(max(coalesce(l.closed_date, l.write_off_date)) + 30, m.join_date + 180) AS dropout_date
      FROM src.member m
      LEFT JOIN src.loan l ON l.member_id = m.member_id
      WHERE pg_temp.rnd(m.member_id, 25) < 0.12
      GROUP BY m.member_id, m.join_date
      HAVING count(*) FILTER (WHERE l.status = 'ACTIVE') = 0) d
WHERE mb.member_id = d.member_id AND d.dropout_date < p.as_of;

UPDATE src.member SET updated_at = join_date + time '09:00' WHERE status = 'ACTIVE';

-- ---------------------------------------------------------------------
-- 10. Savings: 2-8 transactions per member, spread evenly from join date
-- to as_of. Odd-numbered txns are deposits (500-2,000); even-numbered txns
-- are a withdrawal (100-300) 30% of the time. Alternation + amounts keep
-- every savings balance >= 0.
-- ---------------------------------------------------------------------
INSERT INTO src.savings_txn (txn_id, member_id, txn_date, txn_type, amount, updated_at)
SELECT m.member_id::bigint * 100 + k,
       m.member_id,
       t.txn_date,
       t.txn_type,
       CASE WHEN t.txn_type = 'DEPOSIT' THEN round((500 + pg_temp.rnd(m.member_id::bigint * 100 + k, 42) * 1500) / 50) * 50
            ELSE round((100 + pg_temp.rnd(m.member_id::bigint * 100 + k, 42) * 200) / 50) * 50 END,
       t.txn_date + time '11:00'
FROM gen_param p
JOIN src.member m ON true
CROSS JOIN LATERAL generate_series(1, 2 + floor(pg_temp.rnd(m.member_id, 30) * 7)::int) AS k
CROSS JOIN LATERAL (
    SELECT greatest(m.join_date, date '2022-01-01')
           + floor((p.as_of - greatest(m.join_date, date '2022-01-01'))
                   * (k - 1 + pg_temp.rnd(m.member_id::bigint * 100 + k, 40))
                   / (2 + floor(pg_temp.rnd(m.member_id, 30) * 7)))::int AS txn_date,
           CASE WHEN k % 2 = 0 AND pg_temp.rnd(m.member_id::bigint * 100 + k, 41) < 0.30
                THEN 'WITHDRAWAL' ELSE 'DEPOSIT' END AS txn_type
) t;

-- =====================================================================
-- 11. PLANTED DATA ERRORS (on purpose, for the M2 data quality checks)
-- =====================================================================

-- 11a. 200 duplicate national IDs: 200 members get the NID of the member
-- just before them. Chosen ids are spread evenly and never adjacent.
UPDATE src.member m
SET national_id = prev.national_id,
    updated_at  = (SELECT as_of FROM gen_param) + time '08:00'
FROM src.member prev, gen_param p
WHERE m.member_id IN (SELECT 1000 + i * (p.members_n / 250) FROM generate_series(1, 200) i)
  AND prev.member_id = m.member_id - 1;

-- 11b. 500 null phone numbers (different id series, offset by 7).
UPDATE src.member m
SET phone = NULL,
    updated_at = p.as_of + time '08:00'
FROM gen_param p
WHERE m.member_id IN (SELECT 1007 + i * (p.members_n / 600) FROM generate_series(1, 500) i);

-- 11c. 50 negative balances: 50 ACTIVE loans get one recent payment
-- recorded far above the instalment (a classic data-entry error), pushing
-- the loan balance below zero by 100-1,000 BDT.
CREATE TEMP TABLE gen_neg AS
SELECT l.loan_id, l.outstanding_balance,
       (SELECT max(instalment_no) FROM src.repayment r
         WHERE r.loan_id = l.loan_id AND r.paid_date IS NOT NULL) AS instalment_no
FROM src.loan l
WHERE l.status = 'ACTIVE' AND l.outstanding_balance > 0
  AND EXISTS (SELECT 1 FROM src.repayment r, gen_param p
              WHERE r.loan_id = l.loan_id AND r.paid_date > p.as_of - 30)
ORDER BY pg_temp.rnd(l.loan_id, 99)
LIMIT 50;

UPDATE src.repayment r
SET paid_amount = r.paid_amount + n.outstanding_balance + 100 + floor(pg_temp.rnd(n.loan_id, 98) * 900),
    updated_at  = p.as_of + time '08:00'
FROM gen_neg n, gen_param p
WHERE r.loan_id = n.loan_id AND r.instalment_no = n.instalment_no;

UPDATE src.loan l
SET outstanding_balance = l.total_repayable - x.paid_total,
    updated_at = p.as_of + time '08:00'
FROM gen_param p,
     (SELECT loan_id, sum(paid_amount) AS paid_total FROM src.repayment
      WHERE loan_id IN (SELECT loan_id FROM gen_neg) GROUP BY loan_id) x
WHERE l.loan_id = x.loan_id;

COMMIT;

ANALYZE src.branch, src.product, src.member, src.loan, src.repayment, src.savings_txn;
