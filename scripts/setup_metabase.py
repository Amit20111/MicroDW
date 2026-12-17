#!/usr/bin/env python3
"""
setup_metabase.py - Configure Metabase for MicroDW via the Metabase REST API.

Idempotently:
  1. Waits for Metabase /api/health == ok
  2. Completes initial admin setup (or logs in if already set up)
  3. Connects PostgreSQL `microdw` (db:5432) using read-only role `report_reader`
  4. Creates saved SQL questions and the 4-tab "MicroDW MIS Dashboard":
       - Portfolio Overview
       - PAR Trend by Region
       - Collection Performance
       - Branch Drill-Down (Region -> Branch interactive filters)
  5. Exports dashboard & card definitions to docs/metabase/microdw_dashboard_export.json

Personal portfolio project on 100% synthetic data.
"""

from __future__ import annotations

import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path


def load_dotenv(env_path: Path) -> None:
    if not env_path.exists():
        return
    for raw in env_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        os.environ.setdefault(k.strip(), v.strip())


class MetabaseClient:
    def __init__(self, base_url: str) -> None:
        self.base_url = base_url.rstrip("/")
        self.token: str | None = None

    def req(self, method: str, path: str, payload: dict | None = None) -> dict | list:
        headers = {"Content-Type": "application/json"}
        if self.token:
            headers["X-Metabase-Session"] = self.token
        data = json.dumps(payload).encode("utf-8") if payload is not None else None
        r = urllib.request.Request(f"{self.base_url}{path}", data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(r, timeout=30) as resp:
                body = resp.read().decode("utf-8")
                return json.loads(body) if body else {}
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"{method} {path} -> HTTP {e.code}: {err_body}") from e

    def wait_healthy(self, timeout_s: int = 180) -> None:
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            try:
                res = self.req("GET", "/api/health")
                if isinstance(res, dict) and res.get("status") == "ok":
                    return
            except Exception:
                pass
            time.sleep(3)
        raise TimeoutError(f"Metabase at {self.base_url} did not become healthy within {timeout_s}s")


def native_query(db_id: int, sql: str, template_tags: dict | None = None) -> dict:
    return {
        "database": db_id,
        "type": "native",
        "native": {
            "query": sql.strip(),
            "template-tags": template_tags or {},
        },
    }


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    load_dotenv(repo_root / ".env")

    mb_port = os.environ.get("MB_PORT", "3000")
    mb_url = os.environ.get("MB_URL", f"http://localhost:{mb_port}")
    email = os.environ.get("MB_ADMIN_EMAIL", "admin@microdw.local")
    password = os.environ.get("MB_ADMIN_PASSWORD", "MicroDW_MB_2026!")
    reader_pw = os.environ.get("REPORT_READER_PASSWORD", "")
    db_name = os.environ.get("POSTGRES_DB", "microdw")

    mb = MetabaseClient(mb_url)
    print(f"Waiting for Metabase at {mb_url} ...")
    mb.wait_healthy(timeout_s=240)
    print("Metabase is healthy.")

    props = mb.req("GET", "/api/session/properties")
    setup_token = props.get("setup-token") if isinstance(props, dict) else None

    if setup_token:
        print("Completing first-time Metabase setup ...")
        res = mb.req(
            "POST",
            "/api/setup",
            {
                "token": setup_token,
                "user": {
                    "first_name": "MicroDW",
                    "last_name": "Admin",
                    "email": email,
                    "password": password,
                    "site_name": "MicroDW MIS",
                },
                "prefs": {
                    "site_name": "MicroDW MIS",
                    "allow_tracking": False,
                },
            },
        )
        mb.token = res["id"]
    else:
        print("Metabase already initialized; logging in ...")
        res = mb.req("POST", "/api/session", {"username": email, "password": password})
        mb.token = res["id"]

    # Ensure MicroDW PostgreSQL database is connected with report_reader
    dbs = mb.req("GET", "/api/database")
    db_list = dbs.get("data", dbs) if isinstance(dbs, dict) else dbs
    microdw_db = next((d for d in db_list if d.get("name") == "MicroDW (Read-Only)"), None)
    if microdw_db is None:
        print("Adding MicroDW PostgreSQL connection (role: report_reader) ...")
        microdw_db = mb.req(
            "POST",
            "/api/database",
            {
                "engine": "postgres",
                "name": "MicroDW (Read-Only)",
                "details": {
                    "host": "db",
                    "port": 5432,
                    "dbname": db_name,
                    "user": "report_reader",
                    "password": reader_pw,
                    "ssl": False,
                },
                "is_full_sync": True,
                "auto_run_queries": True,
            },
        )
    db_id = microdw_db["id"]
    print(f"Connected database id={db_id} (user=report_reader).")

    # Create or locate collection "MicroDW MIS"
    cols = mb.req("GET", "/api/collection")
    col = next((c for c in cols if isinstance(c, dict) and c.get("name") == "MicroDW MIS"), None)
    if col is None:
        col = mb.req("POST", "/api/collection", {"name": "MicroDW MIS", "color": "#1B365D"})
    col_id = col["id"]

    # Define all questions across the 4 dashboard pages
    region_tag = {
        "region": {
            "id": "tag-region",
            "name": "region",
            "display-name": "Region",
            "type": "text",
            "required": False,
        }
    }
    region_branch_tags = {
        **region_tag,
        "branch": {
            "id": "tag-branch",
            "name": "branch",
            "display-name": "Branch Code",
            "type": "text",
            "required": False,
        },
    }

    card_specs = [
        # --- Page 1: Portfolio Overview ---
        {
            "key": "kpi_portfolio",
            "name": "KPI — Latest Active Portfolio & PAR30",
            "display": "table",
            "sql": """
                SELECT
                    snapshot_date                                                              AS "Snapshot Date",
                    SUM(active_loans)                                                          AS "Active Loans",
                    ROUND(SUM(principal_outstanding), 2)                                       AS "Principal Outstanding (BDT)",
                    ROUND(SUM(par30_principal), 2)                                             AS "PAR30 Principal (BDT)",
                    ROUND(100.0 * SUM(par30_principal) / NULLIF(SUM(principal_outstanding), 0), 2) AS "PAR30 %",
                    ROUND(100.0 * SUM(par90_principal) / NULLIF(SUM(principal_outstanding), 0), 2) AS "PAR90 %"
                FROM mart.par_by_branch
                WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM mart.par_by_branch)
                GROUP BY snapshot_date
            """,
        },
        {
            "key": "monthly_disb_trend",
            "name": "Monthly Disbursements (2022–2026)",
            "display": "bar",
            "viz": {"graph.dimensions": ["month_start"], "graph.metrics": ["principal_disbursed"]},
            "sql": """
                SELECT month_start, loans_disbursed, principal_disbursed, avg_loan_size
                FROM mart.portfolio_summary
                ORDER BY month_start
            """,
        },
        {
            "key": "overdue_buckets",
            "name": "Latest Portfolio Overdue Buckets",
            "display": "bar",
            "viz": {"graph.dimensions": ["bucket"], "graph.metrics": ["principal_outstanding"]},
            "sql": """
                WITH latest AS (
                    SELECT
                        SUM(current_principal)      AS b_current,
                        SUM(dpd_1_30_principal)     AS b_1_30,
                        SUM(dpd_31_60_principal)    AS b_31_60,
                        SUM(dpd_61_90_principal)    AS b_61_90,
                        SUM(dpd_90_plus_principal)  AS b_90_plus
                    FROM mart.par_by_branch
                    WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM mart.par_by_branch)
                )
                SELECT bucket, principal_outstanding
                FROM latest,
                LATERAL (VALUES
                    (1, 'Current', b_current),
                    (2, '1-30 DPD', b_1_30),
                    (3, '31-60 DPD', b_31_60),
                    (4, '61-90 DPD', b_61_90),
                    (5, '90+ DPD', b_90_plus)
                ) AS v(ord, bucket, principal_outstanding)
                ORDER BY ord
            """,
        },
        {
            "key": "member_dropout_trend",
            "name": "Monthly Active Members & Dropout Rate",
            "display": "line",
            "viz": {"graph.dimensions": ["month_start"], "graph.metrics": ["dropout_rate_pct"]},
            "sql": """
                SELECT month_start, active_members_end, dropped_members, dropout_rate_pct
                FROM mart.portfolio_summary
                ORDER BY month_start
            """,
        },
        # --- Page 2: PAR Trend by Region ---
        {
            "key": "par30_trend_region",
            "name": "Daily PAR30 % Trend by Region",
            "display": "line",
            "viz": {"graph.dimensions": ["snapshot_date", "region_name"], "graph.metrics": ["par30_pct"]},
            "tags": region_tag,
            "sql": """
                SELECT snapshot_date, region_name, par30_pct
                FROM mart.v_par_by_region_daily
                WHERE 1=1 [[AND region_name = {{region}}]]
                ORDER BY snapshot_date, region_name
            """,
        },
        {
            "key": "regional_par_table",
            "name": "Regional PAR & Overdue Summary (Latest Day)",
            "display": "table",
            "tags": region_tag,
            "sql": """
                SELECT
                    region_name                                                                    AS "Region",
                    COUNT(*)                                                                       AS "Branches",
                    SUM(active_loans)                                                              AS "Active Loans",
                    ROUND(SUM(principal_outstanding), 2)                                           AS "Principal Outstanding",
                    ROUND(SUM(dpd_1_30_principal), 2)                                              AS "DPD 1-30",
                    ROUND(SUM(dpd_31_60_principal), 2)                                             AS "DPD 31-60",
                    ROUND(SUM(dpd_61_90_principal), 2)                                             AS "DPD 61-90",
                    ROUND(SUM(dpd_90_plus_principal), 2)                                           AS "DPD 90+",
                    ROUND(100.0 * SUM(par30_principal) / NULLIF(SUM(principal_outstanding), 0), 2) AS "PAR30 %"
                FROM mart.par_by_branch
                WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM mart.par_by_branch)
                  [[AND region_name = {{region}}]]
                GROUP BY region_name
                ORDER BY "PAR30 %" DESC
            """,
        },
        # --- Page 3: Collection Performance ---
        {
            "key": "coll_rate_12m",
            "name": "12-Month Collection Rate % vs On-Time Rate % (2026)",
            "display": "line",
            "viz": {
                "graph.dimensions": ["month_start"],
                "graph.metrics": ["collection_rate_pct", "on_time_rate_pct"],
            },
            "tags": region_tag,
            "sql": """
                SELECT
                    month_start,
                    ROUND(100.0 * SUM(collected_capped) / NULLIF(SUM(due_amount), 0), 2)          AS collection_rate_pct,
                    ROUND(100.0 * SUM(on_time_collected_capped) / NULLIF(SUM(due_amount), 0), 2)  AS on_time_rate_pct
                FROM mart.collection_rate
                WHERE year = 2026 [[AND region_name = {{region}}]]
                GROUP BY month_start
                ORDER BY month_start
            """,
        },
        {
            "key": "coll_by_region_2026",
            "name": "2026 Collection Performance by Region",
            "display": "bar",
            "viz": {"graph.dimensions": ["region_name"], "graph.metrics": ["collection_rate_pct"]},
            "sql": """
                SELECT
                    region_name,
                    SUM(due_amount)                                                               AS due_amount,
                    SUM(collected_capped)                                                         AS collected_capped,
                    ROUND(100.0 * SUM(collected_capped) / NULLIF(SUM(due_amount), 0), 2)          AS collection_rate_pct,
                    ROUND(100.0 * SUM(on_time_collected_capped) / NULLIF(SUM(due_amount), 0), 2)  AS on_time_rate_pct
                FROM mart.collection_rate
                WHERE year = 2026
                GROUP BY region_name
                ORDER BY collection_rate_pct DESC
            """,
        },
        {
            "key": "top3_branches_region",
            "name": "Top 3 Branches per Region (2026 Collections + Latest PAR30)",
            "display": "table",
            "tags": region_tag,
            "sql": """
                WITH coll_2026 AS (
                    SELECT branch_key, region_name, branch_code, branch_name,
                           SUM(due_amount) AS due_2026, SUM(collected_capped) AS collected_2026
                    FROM mart.collection_rate
                    WHERE year = 2026 [[AND region_name = {{region}}]]
                    GROUP BY branch_key, region_name, branch_code, branch_name
                ),
                ranked AS (
                    SELECT c.region_name, c.branch_code, c.branch_name,
                           ROUND(c.collected_2026, 2) AS collected_2026,
                           ROUND(100.0 * c.collected_2026 / NULLIF(c.due_2026, 0), 2) AS collection_rate_pct,
                           ROUND(p.principal_outstanding, 2) AS principal_outstanding,
                           p.par30_pct,
                           ROW_NUMBER() OVER (PARTITION BY c.region_name ORDER BY c.collected_2026 DESC) AS rnk
                    FROM coll_2026 c
                    JOIN mart.par_by_branch p
                      ON p.branch_key = c.branch_key
                     AND p.snapshot_date = (SELECT MAX(snapshot_date) FROM mart.par_by_branch)
                )
                SELECT region_name AS "Region", rnk AS "Rank", branch_code AS "Branch Code",
                       branch_name AS "Branch", collected_2026 AS "2026 Collected",
                       collection_rate_pct AS "Collection Rate %",
                       principal_outstanding AS "Principal Outstanding", par30_pct AS "PAR30 %"
                FROM ranked
                WHERE rnk <= 3
                ORDER BY region_name, rnk
            """,
        },
        # --- Page 4: Branch Drill-Down (Region -> Branch) ---
        {
            "key": "branch_drill_par",
            "name": "Branch Drill-Down — Latest PAR & Overdue Buckets",
            "display": "table",
            "tags": region_branch_tags,
            "sql": """
                SELECT
                    region_name           AS "Region",
                    area_name             AS "Area",
                    branch_code           AS "Branch Code",
                    branch_name           AS "Branch Name",
                    active_loans          AS "Active Loans",
                    principal_outstanding AS "Principal Outstanding",
                    par30_principal       AS "PAR30 Principal",
                    par30_pct             AS "PAR30 %",
                    dpd_90_plus_principal AS "DPD 90+ Principal",
                    par90_pct             AS "PAR90 %"
                FROM mart.par_by_branch
                WHERE snapshot_date = (SELECT MAX(snapshot_date) FROM mart.par_by_branch)
                  [[AND region_name = {{region}}]]
                  [[AND branch_code = {{branch}}]]
                ORDER BY par30_pct DESC, principal_outstanding DESC
            """,
        },
        {
            "key": "branch_drill_par_trend",
            "name": "Branch Drill-Down — Daily PAR30 % Trend",
            "display": "line",
            "viz": {"graph.dimensions": ["snapshot_date"], "graph.metrics": ["par30_pct"]},
            "tags": region_branch_tags,
            "sql": """
                SELECT
                    snapshot_date,
                    ROUND(100.0 * SUM(par30_principal) / NULLIF(SUM(principal_outstanding), 0), 2) AS par30_pct
                FROM mart.par_by_branch
                WHERE 1=1
                  [[AND region_name = {{region}}]]
                  [[AND branch_code = {{branch}}]]
                GROUP BY snapshot_date
                ORDER BY snapshot_date
            """,
        },
        {
            "key": "branch_drill_coll_trend",
            "name": "Branch Drill-Down — Monthly Collection Rate % (2026)",
            "display": "bar",
            "viz": {"graph.dimensions": ["month_start"], "graph.metrics": ["collection_rate_pct"]},
            "tags": region_branch_tags,
            "sql": """
                SELECT
                    month_start,
                    ROUND(100.0 * SUM(collected_capped) / NULLIF(SUM(due_amount), 0), 2) AS collection_rate_pct
                FROM mart.collection_rate
                WHERE year = 2026
                  [[AND region_name = {{region}}]]
                  [[AND branch_code = {{branch}}]]
                GROUP BY month_start
                ORDER BY month_start
            """,
        },
    ]

    # Create or update cards in the collection
    existing_items = mb.req("GET", f"/api/collection/{col_id}/items")
    item_list = existing_items.get("data", existing_items) if isinstance(existing_items, dict) else existing_items
    existing_cards = {i["name"]: i["id"] for i in item_list if i.get("model") == "card"}
    existing_dash = next((i["id"] for i in item_list if i.get("model") == "dashboard" and i.get("name") == "MicroDW MIS Dashboard"), None)

    card_ids: dict[str, int] = {}
    for spec in card_specs:
        payload = {
            "name": spec["name"],
            "collection_id": col_id,
            "display": spec["display"],
            "dataset_query": native_query(db_id, spec["sql"], spec.get("tags")),
            "visualization_settings": spec.get("viz", {}),
        }
        if spec["name"] in existing_cards:
            cid = existing_cards[spec["name"]]
            mb.req("PUT", f"/api/card/{cid}", payload)
        else:
            created = mb.req("POST", "/api/card", payload)
            cid = created["id"]
        card_ids[spec["key"]] = cid
    print(f"Created/updated {len(card_ids)} saved SQL questions.")

    # Create or update the 4-tab dashboard
    if existing_dash is None:
        dash = mb.req(
            "POST",
            "/api/dashboard",
            {
                "name": "MicroDW MIS Dashboard",
                "description": "Synthetic microfinance portfolio reporting connected via read-only role report_reader. Tabs: Portfolio Overview, PAR Trend by Region, Collection Performance, Branch Drill-Down.",
                "collection_id": col_id,
            },
        )
        dash_id = dash["id"]
    else:
        dash_id = existing_dash

    tabs = [
        {"id": -1, "name": "Portfolio Overview"},
        {"id": -2, "name": "PAR Trend by Region"},
        {"id": -3, "name": "Collection Performance"},
        {"id": -4, "name": "Branch Drill-Down"},
    ]
    parameters = [
        {"id": "p-region", "name": "Region", "slug": "region", "type": "string/="},
        {"id": "p-branch", "name": "Branch Code", "slug": "branch", "type": "string/="},
    ]

    def region_map(cid: int) -> list[dict]:
        return [{"parameter_id": "p-region", "card_id": cid, "target": ["variable", ["template-tag", "region"]]}]

    def region_branch_map(cid: int) -> list[dict]:
        return [
            {"parameter_id": "p-region", "card_id": cid, "target": ["variable", ["template-tag", "region"]]},
            {"parameter_id": "p-branch", "card_id": cid, "target": ["variable", ["template-tag", "branch"]]},
        ]

    dashcards = [
        # Tab 1: Portfolio Overview
        {"id": -101, "card_id": card_ids["kpi_portfolio"],        "dashboard_tab_id": -1, "row": 0,  "col": 0,  "size_x": 24, "size_y": 4, "parameter_mappings": []},
        {"id": -102, "card_id": card_ids["monthly_disb_trend"],   "dashboard_tab_id": -1, "row": 4,  "col": 0,  "size_x": 14, "size_y": 8, "parameter_mappings": []},
        {"id": -103, "card_id": card_ids["overdue_buckets"],      "dashboard_tab_id": -1, "row": 4,  "col": 14, "size_x": 10, "size_y": 8, "parameter_mappings": []},
        {"id": -104, "card_id": card_ids["member_dropout_trend"], "dashboard_tab_id": -1, "row": 12, "col": 0,  "size_x": 24, "size_y": 7, "parameter_mappings": []},
        # Tab 2: PAR Trend by Region
        {"id": -201, "card_id": card_ids["par30_trend_region"],   "dashboard_tab_id": -2, "row": 0,  "col": 0,  "size_x": 24, "size_y": 9, "parameter_mappings": region_map(card_ids["par30_trend_region"])},
        {"id": -202, "card_id": card_ids["regional_par_table"],   "dashboard_tab_id": -2, "row": 9,  "col": 0,  "size_x": 24, "size_y": 7, "parameter_mappings": region_map(card_ids["regional_par_table"])},
        # Tab 3: Collection Performance
        {"id": -301, "card_id": card_ids["coll_rate_12m"],        "dashboard_tab_id": -3, "row": 0,  "col": 0,  "size_x": 14, "size_y": 8, "parameter_mappings": region_map(card_ids["coll_rate_12m"])},
        {"id": -302, "card_id": card_ids["coll_by_region_2026"],  "dashboard_tab_id": -3, "row": 0,  "col": 14, "size_x": 10, "size_y": 8, "parameter_mappings": []},
        {"id": -303, "card_id": card_ids["top3_branches_region"], "dashboard_tab_id": -3, "row": 8,  "col": 0,  "size_x": 24, "size_y": 9, "parameter_mappings": region_map(card_ids["top3_branches_region"])},
        # Tab 4: Branch Drill-Down
        {"id": -401, "card_id": card_ids["branch_drill_par"],        "dashboard_tab_id": -4, "row": 0, "col": 0,  "size_x": 24, "size_y": 9, "parameter_mappings": region_branch_map(card_ids["branch_drill_par"])},
        {"id": -402, "card_id": card_ids["branch_drill_par_trend"],  "dashboard_tab_id": -4, "row": 9, "col": 0,  "size_x": 12, "size_y": 8, "parameter_mappings": region_branch_map(card_ids["branch_drill_par_trend"])},
        {"id": -403, "card_id": card_ids["branch_drill_coll_trend"], "dashboard_tab_id": -4, "row": 9, "col": 12, "size_x": 12, "size_y": 8, "parameter_mappings": region_branch_map(card_ids["branch_drill_coll_trend"])},
    ]

    updated_dash = mb.req(
        "PUT",
        f"/api/dashboard/{dash_id}",
        {
            "name": "MicroDW MIS Dashboard",
            "tabs": tabs,
            "parameters": parameters,
            "dashcards": dashcards,
        },
    )

    # Export dashboard definition + SQL queries for version control
    export_dir = repo_root / "docs" / "metabase"
    export_dir.mkdir(parents=True, exist_ok=True)
    export_payload = {
        "dashboard_id": dash_id,
        "dashboard_url": f"{mb_url}/dashboard/{dash_id}",
        "database_connection": {
            "name": "MicroDW (Read-Only)",
            "engine": "postgres",
            "host": "db",
            "port": 5432,
            "dbname": db_name,
            "user": "report_reader",
        },
        "tabs": [t["name"] for t in updated_dash.get("tabs", tabs)],
        "parameters": parameters,
        "cards": [
            {
                "id": card_ids[s["key"]],
                "key": s["key"],
                "name": s["name"],
                "display": s["display"],
                "sql": s["sql"].strip(),
            }
            for s in card_specs
        ],
    }
    export_file = export_dir / "microdw_dashboard_export.json"
    export_file.write_text(json.dumps(export_payload, indent=2), encoding="utf-8")

    # Smoke-test one card query via Metabase API to verify report_reader works end-to-end
    probe = mb.req("POST", f"/api/card/{card_ids['kpi_portfolio']}/query")
    rows = probe.get("data", {}).get("rows", [])
    print(f"Dashboard ready: {mb_url}/dashboard/{dash_id}")
    print(f"Exported config: {export_file}")
    print(f"Live Metabase query check (KPI card via report_reader): {rows}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
