-- =====================================================================
-- 04_src_tables.sql  -  simulated loan management system (LMS)
-- These tables play the role of the operational system the warehouse
-- extracts from. Every table has updated_at, which the M2 incremental
-- ETL uses as its watermark (rows with updated_at > last watermark
-- are "changed"). Constraints are deliberately loose (like many real
-- operational systems) so the planted data errors can exist:
--   * national_id is NOT unique        -> duplicate NIDs possible
--   * phone is nullable                -> null phones possible
--   * outstanding_balance has no CHECK -> negative balances possible
-- =====================================================================

CREATE TABLE IF NOT EXISTS src.branch (
    branch_id     integer PRIMARY KEY,
    branch_code   text    NOT NULL UNIQUE,
    branch_name   text    NOT NULL,
    area_name     text    NOT NULL,
    region_name   text    NOT NULL,
    opened_date   date    NOT NULL,
    updated_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS src.product (
    product_id          integer PRIMARY KEY,
    product_code        text    NOT NULL UNIQUE,
    product_name        text    NOT NULL,
    interest_rate_flat  numeric(5,4) NOT NULL,   -- annual flat rate, e.g. 0.1250 = 12.5%
    updated_at          timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS src.member (
    member_id      integer PRIMARY KEY,
    member_code    text    NOT NULL UNIQUE,
    full_name      text    NOT NULL,            -- synthetic placeholder, never a real name
    national_id    text,                        -- synthetic 'SYN##########'; NOT unique on purpose
    phone          text,                        -- synthetic '000-####-####'; nullable on purpose
    gender         char(1) NOT NULL,
    date_of_birth  date    NOT NULL,
    branch_id      integer NOT NULL REFERENCES src.branch,
    join_date      date    NOT NULL,
    status         text    NOT NULL,            -- ACTIVE | DROPPED
    dropout_date   date,
    updated_at     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS src.loan (
    loan_id              integer PRIMARY KEY,
    loan_code            text    NOT NULL UNIQUE,
    member_id            integer NOT NULL REFERENCES src.member,
    branch_id            integer NOT NULL REFERENCES src.branch,
    product_id           integer NOT NULL REFERENCES src.product,
    loan_cycle           integer NOT NULL,      -- 1 = member's first loan, 2 = second ...
    purpose              text    NOT NULL,
    principal            numeric(12,2) NOT NULL,
    interest_amount      numeric(12,2) NOT NULL,
    total_repayable      numeric(12,2) NOT NULL,
    term_weeks           integer NOT NULL,
    disbursement_date    date    NOT NULL,
    first_due_date       date    NOT NULL,
    maturity_date        date    NOT NULL,
    status               text    NOT NULL,      -- ACTIVE | CLOSED | WRITTEN_OFF
    closed_date          date,                  -- date the final payment cleared the loan
    write_off_date       date,
    outstanding_balance  numeric(12,2) NOT NULL,-- maintained by the LMS; no CHECK on purpose
    updated_at           timestamptz NOT NULL DEFAULT now()
);

-- One row per scheduled weekly instalment (schedule + actual payment in one row,
-- as many small-MFI systems store it).
CREATE TABLE IF NOT EXISTS src.repayment (
    loan_id        integer NOT NULL REFERENCES src.loan,
    instalment_no  integer NOT NULL,
    due_date       date    NOT NULL,
    due_amount     numeric(12,2) NOT NULL,
    paid_amount    numeric(12,2) NOT NULL DEFAULT 0,
    paid_date      date,
    updated_at     timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (loan_id, instalment_no)
);

CREATE TABLE IF NOT EXISTS src.savings_txn (
    txn_id      bigint  PRIMARY KEY,
    member_id   integer NOT NULL REFERENCES src.member,
    txn_date    date    NOT NULL,
    txn_type    text    NOT NULL,               -- DEPOSIT | WITHDRAWAL
    amount      numeric(12,2) NOT NULL,          -- always positive; direction is in txn_type
    updated_at  timestamptz NOT NULL DEFAULT now()
);

-- updated_at indexes: the incremental ETL filters on updated_at > watermark
CREATE INDEX IF NOT EXISTS ix_src_branch_upd    ON src.branch (updated_at);
CREATE INDEX IF NOT EXISTS ix_src_product_upd   ON src.product (updated_at);
CREATE INDEX IF NOT EXISTS ix_src_member_upd    ON src.member (updated_at);
CREATE INDEX IF NOT EXISTS ix_src_loan_upd      ON src.loan (updated_at);
CREATE INDEX IF NOT EXISTS ix_src_repayment_upd ON src.repayment (updated_at);
CREATE INDEX IF NOT EXISTS ix_src_savings_upd   ON src.savings_txn (updated_at);
