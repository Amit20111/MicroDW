-- =====================================================================
-- 05_etl_procedures.sql  -  incremental, logged, idempotent ETL (Milestone 2)
--
-- Pattern used by every load procedure:
--   1. read the watermark (last src.updated_at already loaded)
--   2. copy src rows with updated_at > watermark - overlap into staging
--   3. upsert staging -> core with INSERT ... ON CONFLICT DO UPDATE,
--      updating only when something actually differs (IS DISTINCT FROM)
--   4. advance the watermark
--   5. write rows_read / rows_inserted / rows_updated / duration to etl.run_log
-- All five steps run inside ONE transaction (the CALL). If anything fails,
-- PostgreSQL rolls back everything, including the log row from step 5.
-- That is why backend/etl/run_etl.sh writes the FAILED row itself, from a
-- separate connection, after the failed CALL.
--
-- Why idempotent:
--   * upserts with IS DISTINCT FROM guards: re-applying the same rows
--     changes nothing (0 inserted, 0 updated);
--   * SCD2 only opens a new version when the row_hash really changed;
--   * the watermark only moves forward, inside the same transaction as
--     the data, so data and watermark can never disagree.
-- Overlap: each run re-reads 10 minutes before the watermark, to catch
-- rows whose transaction committed late with an older updated_at. The
-- guards above make re-reading harmless.
-- =====================================================================

-- ------------------------------------------------------------------
-- Control tables
-- ------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS etl.watermark (
    source_table  text PRIMARY KEY,            -- e.g. 'src.member'
    last_value    timestamptz NOT NULL,        -- max(updated_at) already loaded
    updated_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS etl.run_log (
    run_id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id       text        NOT NULL,       -- one id per run_etl.sh execution
    proc_name      text        NOT NULL,
    status         text        NOT NULL CHECK (status IN ('SUCCESS','FAILED','SKIPPED')),
    started_at     timestamptz NOT NULL,
    finished_at    timestamptz NOT NULL DEFAULT clock_timestamp(),
    duration_ms    numeric(12,1),
    rows_read      bigint,
    rows_inserted  bigint,
    rows_updated   bigint,
    message        text
);
CREATE INDEX IF NOT EXISTS ix_run_log_batch ON etl.run_log (batch_id);
CREATE INDEX IF NOT EXISTS ix_run_log_proc_time ON etl.run_log (proc_name, started_at DESC);

-- Seed watermarks ONCE from the data the M1 initial (full) load already
-- covered. ON CONFLICT DO NOTHING: re-running this file never resets them.
INSERT INTO etl.watermark (source_table, last_value)
SELECT t, v FROM (
    SELECT 'src.branch'      AS t, max(updated_at) AS v FROM src.branch
    UNION ALL SELECT 'src.product',     max(updated_at) FROM src.product
    UNION ALL SELECT 'src.member',      max(updated_at) FROM src.member
    UNION ALL SELECT 'src.loan',        max(updated_at) FROM src.loan
    UNION ALL SELECT 'src.repayment',   max(updated_at) FROM src.repayment
    UNION ALL SELECT 'src.savings_txn', max(updated_at) FROM src.savings_txn
) s
WHERE v IS NOT NULL
ON CONFLICT (source_table) DO NOTHING;

-- ------------------------------------------------------------------
-- Staging tables: same shape as src, emptied at the start of each load.
-- UNLOGGED: no WAL for throwaway data, so faster. Their content is rebuilt
-- every run, so losing it in a crash is irrelevant.
-- ------------------------------------------------------------------
CREATE UNLOGGED TABLE IF NOT EXISTS staging.branch      (LIKE src.branch);
CREATE UNLOGGED TABLE IF NOT EXISTS staging.product     (LIKE src.product);
CREATE UNLOGGED TABLE IF NOT EXISTS staging.member      (LIKE src.member);
CREATE UNLOGGED TABLE IF NOT EXISTS staging.loan        (LIKE src.loan);
CREATE UNLOGGED TABLE IF NOT EXISTS staging.repayment   (LIKE src.repayment);
CREATE UNLOGGED TABLE IF NOT EXISTS staging.savings_txn (LIKE src.savings_txn);
-- Computed snapshot rows for one day before they are merged into core
CREATE UNLOGGED TABLE IF NOT EXISTS staging.loan_snapshot (LIKE core.fact_loan_snapshot);

-- ------------------------------------------------------------------
-- Helpers
-- ------------------------------------------------------------------
CREATE OR REPLACE FUNCTION etl.get_watermark(p_table text) RETURNS timestamptz
LANGUAGE sql STABLE AS $$
    SELECT coalesce((SELECT last_value FROM etl.watermark WHERE source_table = p_table),
                    timestamptz '1900-01-01')
$$;

-- Move the watermark forward only (greatest), never backward.
CREATE OR REPLACE PROCEDURE etl.set_watermark(p_table text, p_value timestamptz)
LANGUAGE sql AS $$
    INSERT INTO etl.watermark (source_table, last_value) VALUES (p_table, p_value)
    ON CONFLICT (source_table) DO UPDATE
       SET last_value = greatest(etl.watermark.last_value, EXCLUDED.last_value),
           updated_at = now()
    WHERE p_value IS NOT NULL;
$$;

CREATE OR REPLACE PROCEDURE etl.log_run(
    p_batch text, p_proc text, p_status text, p_started timestamptz,
    p_read bigint, p_ins bigint, p_upd bigint, p_msg text DEFAULT NULL)
LANGUAGE sql AS $$
    INSERT INTO etl.run_log (batch_id, proc_name, status, started_at, finished_at, duration_ms,
                             rows_read, rows_inserted, rows_updated, message)
    VALUES (p_batch, p_proc, p_status, p_started, clock_timestamp(),
            round((extract(epoch FROM clock_timestamp() - p_started) * 1000)::numeric, 1),
            p_read, p_ins, p_upd, p_msg);
$$;

-- Overlap window re-read on every run (see header).
CREATE OR REPLACE FUNCTION etl.overlap() RETURNS interval
LANGUAGE sql IMMUTABLE AS $$ SELECT interval '10 minutes' $$;

-- ==================================================================
-- etl.load_branches - SCD Type 2 on dim_branch
-- ==================================================================
CREATE OR REPLACE PROCEDURE etl.load_branches(p_batch text)
LANGUAGE plpgsql AS $$
DECLARE
    v_start  timestamptz := clock_timestamp();
    v_wm     timestamptz := etl.get_watermark('src.branch');
    v_max    timestamptz;
    v_read   bigint; v_closed bigint; v_fixed bigint; v_ins bigint; v_upd bigint;
BEGIN
    TRUNCATE staging.branch;                      -- staging only; never core/mart
    INSERT INTO staging.branch SELECT * FROM src.branch WHERE updated_at > v_wm - etl.overlap();
    GET DIAGNOSTICS v_read = ROW_COUNT;

    -- (a) Same-day change (version opened today): overwrite in place, so we
    --     never create a zero-length [d, d) version.
    UPDATE core.dim_branch d
    SET branch_code = s.branch_code, branch_name = s.branch_name, area_name = s.area_name,
        region_name = s.region_name, opened_date = s.opened_date,
        row_hash = md5(concat_ws('|', s.branch_code, s.branch_name, s.area_name, s.region_name))
    FROM staging.branch s
    WHERE d.branch_id = s.branch_id AND d.is_current
      AND d.valid_from = s.updated_at::date
      AND d.row_hash <> md5(concat_ws('|', s.branch_code, s.branch_name, s.area_name, s.region_name));
    GET DIAGNOSTICS v_fixed = ROW_COUNT;

    -- (b) Real change: close the current version on the change date.
    UPDATE core.dim_branch d
    SET valid_to = s.updated_at::date, is_current = false
    FROM staging.branch s
    WHERE d.branch_id = s.branch_id AND d.is_current
      AND d.valid_from < s.updated_at::date
      AND d.row_hash <> md5(concat_ws('|', s.branch_code, s.branch_name, s.area_name, s.region_name));
    GET DIAGNOSTICS v_closed = ROW_COUNT;

    -- (c) Upsert against the partial unique index (branch_id WHERE is_current):
    --     * branches just closed in (b) have no current row -> new version inserted
    --     * brand-new branches -> first version, valid from 1900-01-01
    --     * unchanged branches conflict; DO UPDATE runs only if a non-tracked
    --       attribute differs (opened_date), so a rerun touches nothing.
    -- xmax = 0 on the returned row means it was INSERTed, otherwise UPDATEd.
    WITH ups AS (
        INSERT INTO core.dim_branch AS d (branch_id, branch_code, branch_name, area_name, region_name,
                                          opened_date, row_hash, valid_from)
        SELECT s.branch_id, s.branch_code, s.branch_name, s.area_name, s.region_name, s.opened_date,
               md5(concat_ws('|', s.branch_code, s.branch_name, s.area_name, s.region_name)),
               CASE WHEN EXISTS (SELECT 1 FROM core.dim_branch x WHERE x.branch_id = s.branch_id)
                    THEN s.updated_at::date ELSE date '1900-01-01' END
        FROM staging.branch s
        ON CONFLICT (branch_id) WHERE is_current
        DO UPDATE SET opened_date = EXCLUDED.opened_date
        WHERE d.opened_date IS DISTINCT FROM EXCLUDED.opened_date
        RETURNING (xmax = 0) AS inserted
    )
    SELECT count(*) FILTER (WHERE inserted), count(*) FILTER (WHERE NOT inserted) INTO v_ins, v_upd FROM ups;

    SELECT max(updated_at) INTO v_max FROM staging.branch;
    CALL etl.set_watermark('src.branch', v_max);
    CALL etl.log_run(p_batch, 'etl.load_branches', 'SUCCESS', v_start, v_read, v_ins, v_upd + v_closed + v_fixed,
                     format('scd2: %s versions closed, %s same-day overwrites', v_closed, v_fixed));
END $$;

-- ==================================================================
-- etl.load_products - SCD Type 1 on dim_product
-- ==================================================================
CREATE OR REPLACE PROCEDURE etl.load_products(p_batch text)
LANGUAGE plpgsql AS $$
DECLARE
    v_start timestamptz := clock_timestamp();
    v_wm    timestamptz := etl.get_watermark('src.product');
    v_max   timestamptz;
    v_read bigint; v_ins bigint; v_upd bigint;
BEGIN
    TRUNCATE staging.product;
    INSERT INTO staging.product SELECT * FROM src.product WHERE updated_at > v_wm - etl.overlap();
    GET DIAGNOSTICS v_read = ROW_COUNT;

    WITH ups AS (
        INSERT INTO core.dim_product AS d (product_id, product_code, product_name, interest_rate_flat)
        SELECT product_id, product_code, product_name, interest_rate_flat FROM staging.product
        ON CONFLICT (product_id) DO UPDATE
           SET product_code = EXCLUDED.product_code, product_name = EXCLUDED.product_name,
               interest_rate_flat = EXCLUDED.interest_rate_flat
        WHERE (d.product_code, d.product_name, d.interest_rate_flat)
              IS DISTINCT FROM (EXCLUDED.product_code, EXCLUDED.product_name, EXCLUDED.interest_rate_flat)
        RETURNING (xmax = 0) AS inserted
    )
    SELECT count(*) FILTER (WHERE inserted), count(*) FILTER (WHERE NOT inserted) INTO v_ins, v_upd FROM ups;

    SELECT max(updated_at) INTO v_max FROM staging.product;
    CALL etl.set_watermark('src.product', v_max);
    CALL etl.log_run(p_batch, 'etl.load_products', 'SUCCESS', v_start, v_read, v_ins, v_upd);
END $$;

-- ==================================================================
-- etl.load_members - SCD Type 2 on dim_member
-- Tracked (new version): branch_id, status, phone  -> row_hash
-- Type 1 (overwrite current version): name, NID, gender, DOB, join/dropout dates
-- ==================================================================
CREATE OR REPLACE PROCEDURE etl.load_members(p_batch text)
LANGUAGE plpgsql AS $$
DECLARE
    v_start timestamptz := clock_timestamp();
    v_wm    timestamptz := etl.get_watermark('src.member');
    v_max   timestamptz;
    v_read bigint; v_closed bigint; v_fixed bigint; v_ins bigint; v_upd bigint;
BEGIN
    TRUNCATE staging.member;
    INSERT INTO staging.member SELECT * FROM src.member WHERE updated_at > v_wm - etl.overlap();
    GET DIAGNOSTICS v_read = ROW_COUNT;

    -- (a) same-day change: overwrite the version opened today
    UPDATE core.dim_member d
    SET branch_id = s.branch_id, status = s.status, phone = s.phone,
        row_hash = md5(concat_ws('|', s.branch_id, s.status, coalesce(s.phone, '<null>')))
    FROM staging.member s
    WHERE d.member_id = s.member_id AND d.is_current
      AND d.valid_from = s.updated_at::date
      AND d.row_hash <> md5(concat_ws('|', s.branch_id, s.status, coalesce(s.phone, '<null>')));
    GET DIAGNOSTICS v_fixed = ROW_COUNT;

    -- (b) tracked attribute changed: close current version at the change date
    UPDATE core.dim_member d
    SET valid_to = s.updated_at::date, is_current = false
    FROM staging.member s
    WHERE d.member_id = s.member_id AND d.is_current
      AND d.valid_from < s.updated_at::date
      AND d.row_hash <> md5(concat_ws('|', s.branch_id, s.status, coalesce(s.phone, '<null>')));
    GET DIAGNOSTICS v_closed = ROW_COUNT;

    -- (c) insert new versions / new members; Type 1 overwrite for unchanged ones
    WITH ups AS (
        INSERT INTO core.dim_member AS d (member_id, member_code, full_name, national_id, phone, gender,
                                          date_of_birth, branch_id, join_date, status, dropout_date,
                                          row_hash, valid_from)
        SELECT s.member_id, s.member_code, s.full_name, s.national_id, s.phone, s.gender,
               s.date_of_birth, s.branch_id, s.join_date, s.status, s.dropout_date,
               md5(concat_ws('|', s.branch_id, s.status, coalesce(s.phone, '<null>'))),
               CASE WHEN EXISTS (SELECT 1 FROM core.dim_member x WHERE x.member_id = s.member_id)
                    THEN s.updated_at::date ELSE date '1900-01-01' END
        FROM staging.member s
        ON CONFLICT (member_id) WHERE is_current
        DO UPDATE SET member_code = EXCLUDED.member_code, full_name = EXCLUDED.full_name,
                      national_id = EXCLUDED.national_id, gender = EXCLUDED.gender,
                      date_of_birth = EXCLUDED.date_of_birth, join_date = EXCLUDED.join_date,
                      dropout_date = EXCLUDED.dropout_date
        WHERE (d.member_code, d.full_name, d.national_id, d.gender, d.date_of_birth, d.join_date, d.dropout_date)
              IS DISTINCT FROM
              (EXCLUDED.member_code, EXCLUDED.full_name, EXCLUDED.national_id, EXCLUDED.gender,
               EXCLUDED.date_of_birth, EXCLUDED.join_date, EXCLUDED.dropout_date)
        RETURNING (xmax = 0) AS inserted
    )
    SELECT count(*) FILTER (WHERE inserted), count(*) FILTER (WHERE NOT inserted) INTO v_ins, v_upd FROM ups;

    SELECT max(updated_at) INTO v_max FROM staging.member;
    CALL etl.set_watermark('src.member', v_max);
    CALL etl.log_run(p_batch, 'etl.load_members', 'SUCCESS', v_start, v_read, v_ins, v_upd + v_closed + v_fixed,
                     format('scd2: %s versions closed, %s same-day overwrites', v_closed, v_fixed));
END $$;

-- ==================================================================
-- etl.load_loans - dim_loan (Type 1) + fact_disbursement
-- Dimension keys for the fact are the versions valid on the disbursement
-- date (half-open window), with -1 (Unknown) if no version matches.
-- ==================================================================
CREATE OR REPLACE PROCEDURE etl.load_loans(p_batch text)
LANGUAGE plpgsql AS $$
DECLARE
    v_start timestamptz := clock_timestamp();
    v_wm    timestamptz := etl.get_watermark('src.loan');
    v_max   timestamptz;
    v_read bigint; v_ins1 bigint; v_upd1 bigint; v_ins2 bigint; v_upd2 bigint;
BEGIN
    TRUNCATE staging.loan;
    INSERT INTO staging.loan SELECT * FROM src.loan WHERE updated_at > v_wm - etl.overlap();
    GET DIAGNOSTICS v_read = ROW_COUNT;

    WITH ups AS (
        INSERT INTO core.dim_loan AS d (loan_id, loan_code, loan_cycle, purpose, term_weeks, disbursement_date,
                                        first_due_date, maturity_date, status, closed_date, write_off_date)
        SELECT loan_id, loan_code, loan_cycle, purpose, term_weeks, disbursement_date,
               first_due_date, maturity_date, status, closed_date, write_off_date
        FROM staging.loan
        ON CONFLICT (loan_id) DO UPDATE
           SET loan_code = EXCLUDED.loan_code, loan_cycle = EXCLUDED.loan_cycle, purpose = EXCLUDED.purpose,
               term_weeks = EXCLUDED.term_weeks, disbursement_date = EXCLUDED.disbursement_date,
               first_due_date = EXCLUDED.first_due_date, maturity_date = EXCLUDED.maturity_date,
               status = EXCLUDED.status, closed_date = EXCLUDED.closed_date,
               write_off_date = EXCLUDED.write_off_date
        WHERE (d.loan_code, d.loan_cycle, d.purpose, d.term_weeks, d.disbursement_date, d.first_due_date,
               d.maturity_date, d.status, d.closed_date, d.write_off_date)
              IS DISTINCT FROM
              (EXCLUDED.loan_code, EXCLUDED.loan_cycle, EXCLUDED.purpose, EXCLUDED.term_weeks,
               EXCLUDED.disbursement_date, EXCLUDED.first_due_date, EXCLUDED.maturity_date,
               EXCLUDED.status, EXCLUDED.closed_date, EXCLUDED.write_off_date)
        RETURNING (xmax = 0) AS inserted
    )
    SELECT count(*) FILTER (WHERE inserted), count(*) FILTER (WHERE NOT inserted) INTO v_ins1, v_upd1 FROM ups;

    WITH ups AS (
        INSERT INTO core.fact_disbursement AS f (loan_key, disbursement_date, disbursement_date_key, branch_key,
                                                 member_key, product_key, principal_amount, interest_amount,
                                                 total_repayable, term_weeks)
        SELECT dl.loan_key, s.disbursement_date, core.date_key(s.disbursement_date),
               coalesce(db.branch_key, -1), coalesce(dm.member_key, -1), coalesce(dp.product_key, -1),
               s.principal, s.interest_amount, s.total_repayable, s.term_weeks
        FROM staging.loan s
        JOIN core.dim_loan dl ON dl.loan_id = s.loan_id
        LEFT JOIN core.dim_branch db ON db.branch_id = s.branch_id
             AND s.disbursement_date >= db.valid_from AND s.disbursement_date < db.valid_to
        LEFT JOIN core.dim_member dm ON dm.member_id = s.member_id
             AND s.disbursement_date >= dm.valid_from AND s.disbursement_date < dm.valid_to
        LEFT JOIN core.dim_product dp ON dp.product_id = s.product_id
        ON CONFLICT (loan_key) DO UPDATE
           SET disbursement_date = EXCLUDED.disbursement_date,
               disbursement_date_key = EXCLUDED.disbursement_date_key,
               branch_key = EXCLUDED.branch_key, member_key = EXCLUDED.member_key,
               product_key = EXCLUDED.product_key, principal_amount = EXCLUDED.principal_amount,
               interest_amount = EXCLUDED.interest_amount, total_repayable = EXCLUDED.total_repayable,
               term_weeks = EXCLUDED.term_weeks, loaded_at = now()
        WHERE (f.disbursement_date, f.branch_key, f.member_key, f.product_key, f.principal_amount,
               f.interest_amount, f.total_repayable, f.term_weeks)
              IS DISTINCT FROM
              (EXCLUDED.disbursement_date, EXCLUDED.branch_key, EXCLUDED.member_key, EXCLUDED.product_key,
               EXCLUDED.principal_amount, EXCLUDED.interest_amount, EXCLUDED.total_repayable, EXCLUDED.term_weeks)
        RETURNING (xmax = 0) AS inserted
    )
    SELECT count(*) FILTER (WHERE inserted), count(*) FILTER (WHERE NOT inserted) INTO v_ins2, v_upd2 FROM ups;

    SELECT max(updated_at) INTO v_max FROM staging.loan;
    CALL etl.set_watermark('src.loan', v_max);
    CALL etl.log_run(p_batch, 'etl.load_loans', 'SUCCESS', v_start, v_read, v_ins1 + v_ins2, v_upd1 + v_upd2,
                     format('dim_loan +%s/~%s, fact_disbursement +%s/~%s', v_ins1, v_upd1, v_ins2, v_upd2));
END $$;

-- ==================================================================
-- etl.load_repayments - fact_repayment (partitioned)
-- The ON CONFLICT target is the full PK (loan_key, instalment_no, due_date):
-- on a partitioned table a unique constraint must include the partition
-- key, so the upsert must name it too.
-- p_test_sleep_s: fault-injection hook used ONLY by tests/test_kill_midway.sh.
-- It pauses AFTER the upsert has written rows but BEFORE commit, so the
-- test can kill the session and prove those rows are rolled back.
-- ==================================================================
CREATE OR REPLACE PROCEDURE etl.load_repayments(p_batch text, p_test_sleep_s int DEFAULT 0)
LANGUAGE plpgsql AS $$
DECLARE
    v_start timestamptz := clock_timestamp();
    v_wm    timestamptz := etl.get_watermark('src.repayment');
    v_max   timestamptz;
    v_read bigint; v_aff bigint; v_ins bigint; v_upd bigint; v_orphan bigint;
BEGIN
    TRUNCATE staging.repayment;
    INSERT INTO staging.repayment SELECT * FROM src.repayment WHERE updated_at > v_wm - etl.overlap();
    GET DIAGNOSTICS v_read = ROW_COUNT;

    -- Partitioned tables forbid RETURNING (xmax = 0) in PostgreSQL 16, so count
    -- new keys before the upsert; total affected rows minus new = updated rows.
    SELECT count(*) INTO v_ins
    FROM staging.repayment s
    JOIN core.dim_loan dl          ON dl.loan_id = s.loan_id
    JOIN core.fact_disbursement fd ON fd.loan_key = dl.loan_key
    WHERE NOT EXISTS (
        SELECT 1 FROM core.fact_repayment f
        WHERE f.loan_key = fd.loan_key AND f.instalment_no = s.instalment_no AND f.due_date = s.due_date
    );

    INSERT INTO core.fact_repayment AS f (loan_key, instalment_no, due_date, due_date_key, paid_date,
                                          paid_date_key, branch_key, member_key, product_key,
                                          due_amount, paid_amount, days_late)
    SELECT fd.loan_key, s.instalment_no, s.due_date, core.date_key(s.due_date),
           s.paid_date, core.date_key(s.paid_date),
           fd.branch_key, fd.member_key, fd.product_key,      -- keys as of disbursement
           s.due_amount, s.paid_amount, s.paid_date - s.due_date
    FROM staging.repayment s
    JOIN core.dim_loan dl          ON dl.loan_id = s.loan_id
    JOIN core.fact_disbursement fd ON fd.loan_key = dl.loan_key
    ON CONFLICT (loan_key, instalment_no, due_date) DO UPDATE
       SET paid_date = EXCLUDED.paid_date, paid_date_key = EXCLUDED.paid_date_key,
           due_amount = EXCLUDED.due_amount, paid_amount = EXCLUDED.paid_amount,
           days_late = EXCLUDED.days_late, loaded_at = now()
    WHERE (f.paid_date, f.due_amount, f.paid_amount)
          IS DISTINCT FROM (EXCLUDED.paid_date, EXCLUDED.due_amount, EXCLUDED.paid_amount);
    GET DIAGNOSTICS v_aff = ROW_COUNT;
    v_upd := v_aff - v_ins;

    -- Rows whose loan is not in the warehouse yet cannot get keys; they are
    -- reported (and caught by the DQ row-count reconciliation).
    SELECT count(*) INTO v_orphan
    FROM staging.repayment s
    WHERE NOT EXISTS (SELECT 1 FROM core.dim_loan dl WHERE dl.loan_id = s.loan_id);

    IF p_test_sleep_s > 0 THEN
        PERFORM pg_sleep(p_test_sleep_s);       -- test hook: window to kill the session mid-load
    END IF;

    IF v_orphan = 0 THEN
        SELECT max(updated_at) INTO v_max FROM staging.repayment;
        CALL etl.set_watermark('src.repayment', v_max);
    END IF;
    CALL etl.log_run(p_batch, 'etl.load_repayments', 'SUCCESS', v_start, v_read, v_ins, v_upd,
                     CASE WHEN v_orphan > 0 THEN format('%s rows skipped (watermark held): loan not in warehouse', v_orphan) END);
END $$;

-- ==================================================================
-- etl.load_savings - fact_savings (insert-or-update by txn_id)
-- ==================================================================
CREATE OR REPLACE PROCEDURE etl.load_savings(p_batch text)
LANGUAGE plpgsql AS $$
DECLARE
    v_start timestamptz := clock_timestamp();
    v_wm    timestamptz := etl.get_watermark('src.savings_txn');
    v_max   timestamptz;
    v_read bigint; v_ins bigint; v_upd bigint;
BEGIN
    TRUNCATE staging.savings_txn;
    INSERT INTO staging.savings_txn SELECT * FROM src.savings_txn WHERE updated_at > v_wm - etl.overlap();
    GET DIAGNOSTICS v_read = ROW_COUNT;

    WITH ups AS (
        INSERT INTO core.fact_savings AS f (txn_id, txn_date, txn_date_key, member_key, branch_key,
                                            txn_type, amount, signed_amount)
        SELECT s.txn_id, s.txn_date, core.date_key(s.txn_date),
               coalesce(dm.member_key, -1), coalesce(db.branch_key, -1),
               s.txn_type, s.amount,
               CASE WHEN s.txn_type = 'WITHDRAWAL' THEN -s.amount ELSE s.amount END
        FROM staging.savings_txn s
        LEFT JOIN core.dim_member dm ON dm.member_id = s.member_id
             AND s.txn_date >= dm.valid_from AND s.txn_date < dm.valid_to
        LEFT JOIN core.dim_branch db ON db.branch_id = dm.branch_id
             AND s.txn_date >= db.valid_from AND s.txn_date < db.valid_to
        ON CONFLICT (txn_id) DO UPDATE
           SET txn_date = EXCLUDED.txn_date, txn_date_key = EXCLUDED.txn_date_key,
               member_key = EXCLUDED.member_key, branch_key = EXCLUDED.branch_key,
               txn_type = EXCLUDED.txn_type, amount = EXCLUDED.amount,
               signed_amount = EXCLUDED.signed_amount, loaded_at = now()
        WHERE (f.txn_date, f.member_key, f.branch_key, f.txn_type, f.amount)
              IS DISTINCT FROM (EXCLUDED.txn_date, EXCLUDED.member_key, EXCLUDED.branch_key,
                                EXCLUDED.txn_type, EXCLUDED.amount)
        RETURNING (xmax = 0) AS inserted
    )
    SELECT count(*) FILTER (WHERE inserted), count(*) FILTER (WHERE NOT inserted) INTO v_ins, v_upd FROM ups;

    SELECT max(updated_at) INTO v_max FROM staging.savings_txn;
    CALL etl.set_watermark('src.savings_txn', v_max);
    CALL etl.log_run(p_batch, 'etl.load_savings', 'SUCCESS', v_start, v_read, v_ins, v_upd);
END $$;

-- ==================================================================
-- etl.load_snapshot - fact_loan_snapshot, computed from CORE (not src)
-- Its watermark is the last snapshot date: it catches up every missing
-- day up to p_to (default: today), and always recomputes p_to itself
-- because today's payments may still arrive.
-- For each day: compute into staging, upsert (snapshot_date, loan_key),
-- then delete rows for that day whose loan is no longer active (e.g. it
-- was repaid in full after an earlier run today). Re-running gives the
-- same rows, so 0 inserted / 0 updated / 0 deleted.
-- ==================================================================
CREATE OR REPLACE PROCEDURE etl.load_snapshot(p_batch text, p_to date DEFAULT current_date)
LANGUAGE plpgsql AS $$
DECLARE
    v_start timestamptz := clock_timestamp();
    v_from  date;
    v_day   date;
    v_read bigint := 0; v_ins bigint := 0; v_upd bigint := 0; v_del bigint := 0;
    n_read bigint; n_aff bigint; n_ins bigint; n_upd bigint; n_del bigint;
BEGIN
    SELECT least(coalesce(max(snapshot_date) + 1, p_to), p_to) INTO v_from FROM core.fact_loan_snapshot;

    FOR v_day IN SELECT g::date FROM generate_series(v_from, p_to, interval '1 day') g LOOP
        TRUNCATE staging.loan_snapshot;

        INSERT INTO staging.loan_snapshot (snapshot_date, snapshot_date_key, loan_key, branch_key, member_key,
                                           product_key, principal_outstanding, total_outstanding,
                                           overdue_amount, days_past_due, dpd_bucket, loaded_at)
        WITH active AS (           -- loans active on v_day
            SELECT dl.loan_key, fd.branch_key, fd.member_key, fd.product_key,
                   fd.principal_amount, fd.total_repayable
            FROM core.dim_loan dl
            JOIN core.fact_disbursement fd ON fd.loan_key = dl.loan_key
            WHERE dl.disbursement_date <= v_day
              AND v_day < coalesce(dl.closed_date,    'infinity'::date)
              AND v_day < coalesce(dl.write_off_date, 'infinity'::date)
        ),
        agg AS (
            SELECT a.loan_key,
                   coalesce(sum(r.paid_amount) FILTER (WHERE r.paid_date <= v_day), 0) AS paid_to_date,
                   coalesce(sum(r.due_amount)  FILTER (WHERE r.due_date  <  v_day), 0) AS due_to_date,
                   min(r.due_date) FILTER (WHERE r.due_date < v_day
                                             AND (r.paid_date IS NULL OR r.paid_date > v_day)) AS oldest_unpaid_due
            FROM active a
            JOIN core.fact_repayment r ON r.loan_key = a.loan_key
            GROUP BY a.loan_key
        )
        SELECT v_day, core.date_key(v_day), a.loan_key, a.branch_key, a.member_key, a.product_key,
               round(a.principal_amount * (a.total_repayable - g.paid_to_date) / a.total_repayable, 2),
               a.total_repayable - g.paid_to_date,
               greatest(g.due_to_date - g.paid_to_date, 0),
               coalesce(v_day - g.oldest_unpaid_due, 0),
               CASE WHEN g.oldest_unpaid_due IS NULL       THEN 'current'
                    WHEN v_day - g.oldest_unpaid_due <= 30 THEN '1-30'
                    WHEN v_day - g.oldest_unpaid_due <= 60 THEN '31-60'
                    WHEN v_day - g.oldest_unpaid_due <= 90 THEN '61-90'
                    ELSE '90+' END,
               now()
        FROM active a JOIN agg g ON g.loan_key = a.loan_key;
        GET DIAGNOSTICS n_read = ROW_COUNT;

        -- Partitioned table: count new keys before upsert instead of RETURNING (xmax = 0).
        -- Filtering on snapshot_date = v_day prunes to a single monthly partition.
        SELECT count(*) INTO n_ins
        FROM staging.loan_snapshot s
        WHERE NOT EXISTS (
            SELECT 1 FROM core.fact_loan_snapshot f
            WHERE f.snapshot_date = v_day AND f.loan_key = s.loan_key
        );

        INSERT INTO core.fact_loan_snapshot AS f
        SELECT * FROM staging.loan_snapshot
        ON CONFLICT (snapshot_date, loan_key) DO UPDATE
           SET branch_key = EXCLUDED.branch_key, member_key = EXCLUDED.member_key,
               product_key = EXCLUDED.product_key,
               principal_outstanding = EXCLUDED.principal_outstanding,
               total_outstanding = EXCLUDED.total_outstanding,
               overdue_amount = EXCLUDED.overdue_amount, days_past_due = EXCLUDED.days_past_due,
               dpd_bucket = EXCLUDED.dpd_bucket, loaded_at = now()
        WHERE (f.branch_key, f.member_key, f.product_key, f.principal_outstanding, f.total_outstanding,
               f.overdue_amount, f.days_past_due)
              IS DISTINCT FROM
              (EXCLUDED.branch_key, EXCLUDED.member_key, EXCLUDED.product_key, EXCLUDED.principal_outstanding,
               EXCLUDED.total_outstanding, EXCLUDED.overdue_amount, EXCLUDED.days_past_due);
        GET DIAGNOSTICS n_aff = ROW_COUNT;
        n_upd := n_aff - n_ins;

        -- Loans that were active in an earlier run of this same day but are not anymore
        DELETE FROM core.fact_loan_snapshot f
        WHERE f.snapshot_date = v_day
          AND NOT EXISTS (SELECT 1 FROM staging.loan_snapshot s WHERE s.loan_key = f.loan_key);
        GET DIAGNOSTICS n_del = ROW_COUNT;

        v_read := v_read + n_read; v_ins := v_ins + n_ins; v_upd := v_upd + n_upd; v_del := v_del + n_del;
    END LOOP;

    CALL etl.log_run(p_batch, 'etl.load_snapshot', 'SUCCESS', v_start, v_read, v_ins, v_upd,
                     format('days %s..%s, %s stale rows removed', v_from, p_to, v_del));
END $$;
