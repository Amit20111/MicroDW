-- =====================================================================
-- 03_facts.sql  -  fact tables of the MicroDW star schema
-- Every fact references dimension surrogate keys (FKs enforced: on this
-- data volume the integrity guarantee is worth the small load cost; the
-- Unknown (-1) rows mean a missing reference never blocks a load).
-- Only primary keys are created here. Secondary indexes are added in M3
-- as part of the measured before/after performance study.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Helper: create monthly range partitions [from_month, to_month] for a
-- partitioned table. Idempotent (IF NOT EXISTS). Used here and later by
-- ops when the calendar rolls forward.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE etl.create_monthly_partitions(
    p_table regclass, p_from date, p_to date)
LANGUAGE plpgsql AS $$
DECLARE
    m      date := date_trunc('month', p_from);
    parent text := p_table::text;                         -- e.g. core.fact_repayment
    child  text;
BEGIN
    WHILE m <= p_to LOOP
        child := parent || '_' || to_char(m, 'YYYYMM');   -- core.fact_repayment_202612
        EXECUTE format(
            'CREATE TABLE IF NOT EXISTS %s PARTITION OF %s FOR VALUES FROM (%L) TO (%L)',
            child, parent, m, (m + interval '1 month')::date);
        m := (m + interval '1 month')::date;
    END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- GRAIN: one row per loan disbursement (each loan is disbursed once, in full).
-- Transaction fact. Additive measures: principal, interest, total_repayable.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.fact_disbursement (
    loan_key             integer NOT NULL PRIMARY KEY REFERENCES core.dim_loan,
    disbursement_date    date    NOT NULL,
    disbursement_date_key integer NOT NULL REFERENCES core.dim_date,
    branch_key           integer NOT NULL REFERENCES core.dim_branch,
    member_key           integer NOT NULL REFERENCES core.dim_member,
    product_key          integer NOT NULL REFERENCES core.dim_product,
    principal_amount     numeric(12,2) NOT NULL,
    interest_amount      numeric(12,2) NOT NULL,
    total_repayable      numeric(12,2) NOT NULL,
    term_weeks           integer NOT NULL,
    loaded_at            timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- GRAIN: one row per loan per scheduled weekly instalment
--        (loan_key + instalment_no), carrying what was due and what was paid.
-- Partitioned by RANGE on due_date, one partition per month, because:
--   * it is by far the largest table (millions of rows, grows every week);
--   * reports filter by due period ("collection rate for month X"), so the
--     planner prunes to the relevant partitions instead of scanning all;
--   * old months can later be detached/archived without a huge DELETE.
-- A PK/unique constraint on a partitioned table MUST include the partition
-- key, so the PK is (loan_key, instalment_no, due_date), and the ETL's
-- ON CONFLICT target in M2 must use the same three columns.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.fact_repayment (
    loan_key        integer NOT NULL REFERENCES core.dim_loan,
    instalment_no   integer NOT NULL,
    due_date        date    NOT NULL,                      -- partition key
    due_date_key    integer NOT NULL REFERENCES core.dim_date,
    paid_date       date,
    paid_date_key   integer REFERENCES core.dim_date,      -- NULL = not (yet) paid
    branch_key      integer NOT NULL REFERENCES core.dim_branch,
    member_key      integer NOT NULL REFERENCES core.dim_member,
    product_key     integer NOT NULL REFERENCES core.dim_product,
    due_amount      numeric(12,2) NOT NULL,
    paid_amount     numeric(12,2) NOT NULL,
    days_late       integer,                               -- paid_date - due_date; NULL if unpaid
    loaded_at       timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (loan_key, instalment_no, due_date)
) PARTITION BY RANGE (due_date);

CALL etl.create_monthly_partitions('core.fact_repayment', '2022-01-01', '2027-12-01');
-- Safety net: a row outside the planned range lands here instead of failing
-- the load; DQ can alert on a non-empty default partition.
CREATE TABLE IF NOT EXISTS core.fact_repayment_default PARTITION OF core.fact_repayment DEFAULT;

-- ---------------------------------------------------------------------
-- GRAIN: one row per active loan per calendar day (periodic snapshot).
-- "Active" = disbursed on/before the day, not yet fully repaid and not
-- written off. Measures are SEMI-additive: they add across loans/branches
-- but must NOT be summed across days (use one snapshot_date at a time).
-- Kept for a rolling window (default 90 days) to bound size; see docs.
-- Partitioned monthly on snapshot_date so a one-day PAR query touches one
-- partition.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.fact_loan_snapshot (
    snapshot_date          date    NOT NULL,               -- partition key
    snapshot_date_key      integer NOT NULL REFERENCES core.dim_date,
    loan_key               integer NOT NULL REFERENCES core.dim_loan,
    branch_key             integer NOT NULL REFERENCES core.dim_branch,
    member_key             integer NOT NULL REFERENCES core.dim_member,
    product_key            integer NOT NULL REFERENCES core.dim_product,
    principal_outstanding  numeric(12,2) NOT NULL,         -- basis for PAR
    total_outstanding      numeric(12,2) NOT NULL,         -- principal + interest still owed
    overdue_amount         numeric(12,2) NOT NULL,         -- due to date minus paid to date
    days_past_due          integer NOT NULL,               -- age of oldest unpaid due instalment
    dpd_bucket             text    NOT NULL,               -- 'current','1-30','31-60','61-90','90+'
    loaded_at              timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (snapshot_date, loan_key)
) PARTITION BY RANGE (snapshot_date);

CALL etl.create_monthly_partitions('core.fact_loan_snapshot', '2026-01-01', '2027-12-01');
CREATE TABLE IF NOT EXISTS core.fact_loan_snapshot_default PARTITION OF core.fact_loan_snapshot DEFAULT;

-- ---------------------------------------------------------------------
-- GRAIN: one row per savings transaction (deposit or withdrawal) per member.
-- txn_id is kept as a degenerate dimension (traceable back to the source).
-- signed_amount (+deposit / -withdrawal) makes balances a simple SUM.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS core.fact_savings (
    txn_id          bigint  NOT NULL PRIMARY KEY,
    txn_date        date    NOT NULL,
    txn_date_key    integer NOT NULL REFERENCES core.dim_date,
    member_key      integer NOT NULL REFERENCES core.dim_member,
    branch_key      integer NOT NULL REFERENCES core.dim_branch,
    txn_type        text    NOT NULL,
    amount          numeric(12,2) NOT NULL,
    signed_amount   numeric(12,2) NOT NULL,
    loaded_at       timestamptz NOT NULL DEFAULT now()
);
