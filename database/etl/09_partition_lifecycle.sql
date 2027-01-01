-- =====================================================================
-- 09_partition_lifecycle.sql - Automated Monthly Partition Lifecycle
--
-- Pre-creates future monthly RANGE partitions for core.fact_repayment
-- and core.fact_loan_snapshot so rows never spill into *_default, and
-- safely detaches expired snapshot partitions beyond the retention
-- window (without dropping data, preserving cold-archive tables).
-- =====================================================================

CREATE OR REPLACE PROCEDURE etl.maintain_partitions(
    p_batch                     text,
    p_ref_date                  date    DEFAULT current_date,
    p_months_ahead              int     DEFAULT 3,
    p_snapshot_retention_months int     DEFAULT 4,
    p_dry_run                   boolean DEFAULT false
)
LANGUAGE plpgsql AS $$
DECLARE
    v_start        timestamptz := clock_timestamp();
    v_from_month   date := date_trunc('month', p_ref_date)::date;
    v_to_month     date := (date_trunc('month', p_ref_date) + make_interval(months => p_months_ahead))::date;
    v_cutoff_month date := (date_trunc('month', p_ref_date) - make_interval(months => p_snapshot_retention_months))::date;
    v_before_cnt   int;
    v_after_cnt    int;
    v_created      int := 0;
    v_detached     int := 0;
    v_rec          record;
    v_part_month   date;
BEGIN
    SELECT count(*) INTO v_before_cnt
    FROM pg_inherits
    WHERE inhparent IN ('core.fact_repayment'::regclass, 'core.fact_loan_snapshot'::regclass);

    -- 1. Pre-create future partitions (+p_months_ahead) idempotently
    CALL etl.create_monthly_partitions('core.fact_repayment',    v_from_month, v_to_month);
    CALL etl.create_monthly_partitions('core.fact_loan_snapshot', v_from_month, v_to_month);

    SELECT count(*) INTO v_after_cnt
    FROM pg_inherits
    WHERE inhparent IN ('core.fact_repayment'::regclass, 'core.fact_loan_snapshot'::regclass);
    v_created := GREATEST(v_after_cnt - v_before_cnt, 0);

    -- 2. Identify & detach expired snapshot partitions (never DROP data)
    FOR v_rec IN
        SELECT c.relname
        FROM pg_inherits i
        JOIN pg_class c ON c.oid = i.inhrelid
        WHERE i.inhparent = 'core.fact_loan_snapshot'::regclass
          AND c.relname ~ '^fact_loan_snapshot_[0-9]{6}$'
        ORDER BY c.relname
    LOOP
        v_part_month := to_date(right(v_rec.relname, 6) || '01', 'YYYYMMDD');
        IF v_part_month < v_cutoff_month THEN
            IF NOT p_dry_run THEN
                EXECUTE format('ALTER TABLE core.fact_loan_snapshot DETACH PARTITION core.%I', v_rec.relname);
            END IF;
            v_detached := v_detached + 1;
        END IF;
    END LOOP;

    CALL etl.log_run(
        p_batch,
        'etl.maintain_partitions',
        'SUCCESS',
        v_start,
        0,
        v_created,
        v_detached,
        format('window=%s..%s, cutoff=%s, created=%s, %s=%s',
               v_from_month, v_to_month, v_cutoff_month, v_created,
               CASE WHEN p_dry_run THEN 'detach_candidates' ELSE 'detached' END,
               v_detached)
    );
END $$;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'etl_runner') THEN
        GRANT EXECUTE ON PROCEDURE etl.maintain_partitions(text, date, int, int, boolean) TO etl_runner;
    END IF;
END $$;
