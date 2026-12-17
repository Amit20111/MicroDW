# M1 design notes: why it is built this way

**Star schema, not a normalised warehouse.** Reporting questions such as "PAR30 by region on a date" become a single fact table joined to a few small dimensions. Joins stay shallow, BI tools understand the model, and every fact table has one written grain.

**Surrogate keys and Unknown (-1) rows.** Surrogate keys allow SCD2: one member can have several versions. The -1 rows mean a fact with a missing reference still loads and gets counted by DQ, instead of disappearing through an INNER JOIN, which would make warehouse totals disagree with the source.

**SCD Type 2 on branch and member, Type 1 on product and loan.**
- A branch moving to another region, or a member transferring branch, must not rewrite history. Last year's PAR by region should use last year's structure.
- Product and loan attribute changes are corrections, so overwriting is right.
- Validity is half-open (`valid_from <= d < valid_to`). Consecutive versions then never overlap and leave no gaps.
- `row_hash` lets the ETL detect a change with one comparison.

**Repayments roll up to the disbursing branch.** The fact row takes branch and member keys from the dimension versions valid on the disbursement date. All instalments of a loan therefore report under the branch that issued it, even if the member transfers later.

**Partitioning `fact_repayment` monthly on `due_date`.**
- It is the largest table and grows every week.
- Collection reports filter by due month, so the planner can skip (prune) every other month's partition.
- Old months can be detached for archiving instead of running a huge DELETE.
- PostgreSQL requires any PK or unique constraint on a partitioned table to include the partition key. The PK is therefore `(loan_key, instalment_no, due_date)`, and the M2 `ON CONFLICT` target must use the same three columns.

**Default partition.** A row with an unexpected date lands there instead of failing the whole load. A non-empty default partition is a DQ signal.

**`fact_loan_snapshot` is a periodic snapshot over a 90-day window.** PAR is a stock measure as of a date, so it needs one row per active loan per day. A full daily history from 2022 would be hundreds of millions of rows on a laptop, so the window is bounded (`SNAPSHOT_DAYS`). Measures are semi-additive: sum across loans, never across days. The table is partitioned monthly so a one-day PAR query reads one partition.

**`dim_date` extended to 2027.** The kit says 2022–2026, but loans disbursed in late 2026 have instalments due in 2027, and every `due_date_key` must resolve. Friday is the weekend flag and the fiscal year runs July to June, as in Bangladesh.

**Foreign keys on facts.** They guarantee integrity, and with Unknown rows they never block a load. The insert overhead is acceptable at this scale.

**Only primary keys in M1.** Secondary indexes are added in M3, so the before/after performance study measures their real effect.

**Generator in pure SQL rather than Python.**
- `generate_series` inside the server avoids moving millions of rows over the network and needs no host packages.
- Randomness comes from `hashint8extended(id, salt)`, so the dataset is identical on every run (reproducible numbers). It is also safe under parallel query, where `random()` would not be.
- `as_of` is fixed at 2026-12-15, so a rebuild next month produces the same data.

**Realism choices.**
- Loan terms of 8, 12 and 24 weekly instalments (about 13 on average) keep the kit's ratio of 800k loans to about 10M repayment rows.
- Members and loans scale with `REPAY_TARGET` (default 3M).
- Behaviour mix: 90% pay on time, 7% pay late, 3% default. That gives 10% late payers, and the defaulters create the 90+ day tail.
- Seasonality: monthly factors for planting and harvest seasons, a ×1.6 uplift before each Eid, a 15%/year growth trend, and no disbursements on Fridays.
- Flat interest (principal × rate × weeks ÷ 52), the usual way microfinance loans are quoted. The last instalment absorbs rounding, so each schedule sums exactly to the total.

**Loose source constraints.** `src` mimics an operational system: no unique NID, nullable phone, no CHECK on the balance. That is how bad data gets into real warehouses, and it gives M2 something to catch.

**Generator and initial load refuse to run twice.** Each script checks its target is empty and aborts otherwise, so nothing is ever overwritten or truncated (per the project rules). The initial load runs in one transaction: all or nothing.

**Postgres settings in compose** (`shared_buffers=512MB`, `work_mem=64MB`, `maintenance_work_mem=512MB`, `max_wal_size=4GB`). These are modest laptop values. The larger `max_wal_size` avoids checkpoint storms during multi-million-row inserts. `shm_size: 1g` because parallel hash joins use `/dev/shm`.
