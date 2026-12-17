#!/usr/bin/env python3
"""
generate_powerbi_pbip.py - Build the MicroDW Power BI Project (.pbip).

Generates an editable, Git-friendly Power BI Desktop Project under powerbi/:
  - powerbi/MicroDW_MIS.pbip
  - powerbi/MicroDW_MIS.SemanticModel/ (TMSL model.bim: 7 Postgres tables +
      _Measures with 26 DAX measures + Star Schema relationships + Region
      Hierarchy + Padma_Analyst / Meghna_Analyst RLS roles)
  - powerbi/MicroDW_MIS.Report/ (4 pages: Portfolio Overview, PAR Trend by
      Region, Collection Performance, Branch Drill-Down)

Connects to PostgreSQL 16 (localhost:5433, database microdw) using the
least-privilege read-only role `report_reader`.
"""

from __future__ import annotations

import json
import shutil
from pathlib import Path


def pg_partition(schema: str, table: str) -> dict:
    return {
        "name": f"{schema}_{table}",
        "mode": "import",
        "source": {
            "type": "m",
            "expression": [
                "let",
                '    Source = PostgreSQL.Database("localhost:5433", "microdw", [CreateNavigationProperties=false]),',
                f'    Data = Source{{[Schema="{schema}", Item="{table}"]}}[Data]',
                "in",
                "    Data",
            ],
        },
    }


def col(name: str, dtype: str, **extra) -> dict:
    c = {"name": name, "dataType": dtype, "sourceColumn": name, "summarizeBy": "none"}
    if dtype == "dateTime":
        c["annotations"] = [{"name": "UnderlyingDateTimeDataType", "value": "Date"}]
    c.update(extra)
    return c


def measure(name: str, expr: str, fmt: str, folder: str) -> dict:
    return {"name": name, "expression": expr, "formatString": fmt, "displayFolder": folder}


def make_visual(vid: str, vtype: str, x: int, y: int, w: int, h: int, title: str,
                projections: dict, selects: list, froms: list, tab_order: int = 0) -> dict:
    cfg = {
        "name": vid,
        "layouts": [{"id": 0, "position": {"x": x, "y": y, "z": tab_order, "width": w, "height": h, "tabOrder": tab_order}}],
        "singleVisual": {
            "visualType": vtype,
            "projections": projections,
            "prototypeQuery": {"Version": 2, "From": froms, "Select": selects},
            "drillFilterOtherVisuals": True,
            "vcObjects": {
                "title": [
                    {
                        "properties": {
                            "show": {"expr": {"Literal": {"Value": "true"}}},
                            "text": {"expr": {"Literal": {"Value": f"'{title}'"}}},
                        }
                    }
                ]
            },
        },
    }
    return {"x": x, "y": y, "z": tab_order, "width": w, "height": h, "config": json.dumps(cfg), "filters": "[]"}


def card_visual(vid: str, x: int, y: int, w: int, h: int, title: str, m_name: str) -> dict:
    return make_visual(
        vid, "card", x, y, w, h, title,
        {"Values": [{"queryRef": f"_Measures.{m_name}"}]},
        [{"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m_name}, "Name": f"_Measures.{m_name}"}],
        [{"Name": "m", "Entity": "_Measures", "Type": 0}],
    )


def slicer_visual(vid: str, x: int, y: int, w: int, h: int, title: str, entity: str, prop: str) -> dict:
    return make_visual(
        vid, "slicer", x, y, w, h, title,
        {"Values": [{"queryRef": f"{entity}.{prop}"}]},
        [{"Column": {"Expression": {"SourceRef": {"Source": "s"}}, "Property": prop}, "Name": f"{entity}.{prop}"}],
        [{"Name": "s", "Entity": entity, "Type": 0}],
    )


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    root = repo_root / "powerbi"
    sm_dir = root / "MicroDW_MIS.SemanticModel"
    rp_dir = root / "MicroDW_MIS.Report"
    sm_dir.mkdir(parents=True, exist_ok=True)
    rp_dir.mkdir(parents=True, exist_ok=True)

    (root / "MicroDW_MIS.pbip").write_text(
        json.dumps(
            {
                "$schema": "https://developer.microsoft.com/json-schemas/fabric/pbip/pbipProperties/1.0.0/schema.json",
                "version": "1.0",
                "artifacts": [{"report": {"path": "MicroDW_MIS.Report"}}],
                "settings": {"enableAutoRecovery": True},
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    (sm_dir / "definition.pbism").write_text(
        json.dumps(
            {
                "$schema": "https://developer.microsoft.com/json-schemas/fabric/item/semanticModel/definitionProperties/1.0.0/schema.json",
                "version": "1.0",
                "settings": {},
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    (rp_dir / "definition.pbir").write_text(
        json.dumps(
            {
                "$schema": "https://developer.microsoft.com/json-schemas/fabric/item/report/definitionProperties/1.0.0/schema.json",
                "version": "1.0",
                "datasetReference": {"byPath": {"path": "../MicroDW_MIS.SemanticModel"}, "byConnection": None},
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    tables = [
        {
            "name": "dim_date",
            "dataCategory": "Time",
            "columns": [
                col("date_key", "int64"),
                col("full_date", "dateTime", isKey=True, formatString="yyyy-mm-dd"),
                col("year", "int64"),
                col("quarter", "int64"),
                col("month", "int64"),
                col("month_name", "string", sortByColumn="month"),
                col("year_month", "string"),
                col("iso_week", "int64"),
                col("day_of_month", "int64"),
                col("day_of_week", "int64"),
                col("day_name", "string", sortByColumn="day_of_week"),
                col("is_weekend", "boolean"),
                col("fiscal_year", "string"),
            ],
            "partitions": [pg_partition("core", "dim_date")],
        },
        {
            "name": "dim_branch",
            "columns": [
                col("branch_key", "int64", isKey=True),
                col("branch_id", "int64"),
                col("branch_code", "string"),
                col("branch_name", "string"),
                col("area_name", "string"),
                col("region_name", "string"),
                col("opened_date", "dateTime", formatString="yyyy-mm-dd"),
                col("valid_from", "dateTime", formatString="yyyy-mm-dd"),
                col("valid_to", "dateTime", formatString="yyyy-mm-dd"),
                col("is_current", "boolean"),
            ],
            "hierarchies": [
                {
                    "name": "Region Hierarchy",
                    "levels": [
                        {"name": "Region", "ordinal": 0, "column": "region_name"},
                        {"name": "Area", "ordinal": 1, "column": "area_name"},
                        {"name": "Branch", "ordinal": 2, "column": "branch_name"},
                    ],
                }
            ],
            "partitions": [pg_partition("core", "dim_branch")],
        },
        {
            "name": "dim_product",
            "columns": [
                col("product_key", "int64", isKey=True),
                col("product_id", "int64"),
                col("product_code", "string"),
                col("product_name", "string"),
                col("interest_rate_flat", "double", formatString="0.00%"),
            ],
            "partitions": [pg_partition("core", "dim_product")],
        },
        {
            "name": "v_dim_member_masked",
            "columns": [
                col("member_key", "int64", isKey=True),
                col("member_id", "int64"),
                col("member_code", "string"),
                col("full_name_masked", "string"),
                col("national_id_masked", "string"),
                col("phone_masked", "string"),
                col("gender", "string"),
                col("birth_year", "int64"),
                col("branch_id", "int64"),
                col("join_date", "dateTime", formatString="yyyy-mm-dd"),
                col("status", "string"),
                col("dropout_date", "dateTime", formatString="yyyy-mm-dd"),
                col("is_current", "boolean"),
            ],
            "partitions": [pg_partition("core", "v_dim_member_masked")],
        },
        {
            "name": "mart_par_by_branch",
            "columns": [
                col("snapshot_date", "dateTime", formatString="yyyy-mm-dd"),
                col("branch_key", "int64"),
                col("branch_id", "int64"),
                col("branch_code", "string"),
                col("branch_name", "string"),
                col("area_name", "string"),
                col("region_name", "string"),
                col("active_loans", "int64", summarizeBy="sum"),
                col("negative_balance_loans", "int64", summarizeBy="sum"),
                col("principal_outstanding", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("total_outstanding", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("overdue_amount", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("current_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("dpd_1_30_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("dpd_31_60_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("dpd_61_90_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("dpd_90_plus_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("par1_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("par30_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("par60_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("par90_principal", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("par1_pct", "double"),
                col("par30_pct", "double"),
                col("par60_pct", "double"),
                col("par90_pct", "double"),
            ],
            "partitions": [pg_partition("mart", "v_par_by_branch")],
        },
        {
            "name": "mart_collection_rate",
            "columns": [
                col("month_start", "dateTime", formatString="yyyy-mm-dd"),
                col("year_month", "string"),
                col("year", "int64"),
                col("month", "int64"),
                col("branch_key", "int64"),
                col("branch_id", "int64"),
                col("branch_code", "string"),
                col("branch_name", "string"),
                col("area_name", "string"),
                col("region_name", "string"),
                col("instalments_due", "int64", summarizeBy="sum"),
                col("instalments_paid", "int64", summarizeBy="sum"),
                col("instalments_on_time", "int64", summarizeBy="sum"),
                col("due_amount", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("collected_capped", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("raw_paid_amount", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("on_time_collected_capped", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("collection_rate_pct", "double"),
                col("on_time_rate_pct", "double"),
            ],
            "partitions": [pg_partition("mart", "v_collection_rate")],
        },
        {
            "name": "mart_portfolio_summary",
            "columns": [
                col("month_start", "dateTime", formatString="yyyy-mm-dd"),
                col("year_month", "string"),
                col("year", "int64"),
                col("month", "int64"),
                col("loans_disbursed", "int64", summarizeBy="sum"),
                col("principal_disbursed", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("total_repayable_disbursed", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("avg_loan_size", "double", formatString="#,##0.00"),
                col("instalments_due", "int64", summarizeBy="sum"),
                col("due_amount", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("collected_capped", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("collection_rate_pct", "double"),
                col("on_time_rate_pct", "double"),
                col("active_members_start", "int64"),
                col("active_members_end", "int64"),
                col("new_members", "int64", summarizeBy="sum"),
                col("dropped_members", "int64", summarizeBy="sum"),
                col("dropout_rate_pct", "double"),
                col("savings_deposits", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("savings_withdrawals", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("net_savings_flow", "double", summarizeBy="sum", formatString="#,##0.00"),
                col("snapshot_date", "dateTime", formatString="yyyy-mm-dd"),
                col("active_loans", "int64"),
                col("principal_outstanding", "double", formatString="#,##0.00"),
                col("par30_principal", "double", formatString="#,##0.00"),
                col("par30_pct", "double"),
                col("dpd_1_30_principal", "double", formatString="#,##0.00"),
                col("dpd_31_60_principal", "double", formatString="#,##0.00"),
                col("dpd_61_90_principal", "double", formatString="#,##0.00"),
                col("dpd_90_plus_principal", "double", formatString="#,##0.00"),
            ],
            "partitions": [pg_partition("mart", "v_portfolio_summary")],
        },
        {
            "name": "_Measures",
            "columns": [
                {
                    "type": "calculatedTableColumn",
                    "name": "Placeholder",
                    "dataType": "int64",
                    "isHidden": True,
                    "sourceColumn": "[Placeholder]",
                    "summarizeBy": "none",
                }
            ],
            "partitions": [
                {
                    "name": "_Measures",
                    "mode": "import",
                    "source": {"type": "calculated", "expression": 'DATATABLE("Placeholder", INTEGER, {{1}})'},
                }
            ],
            "measures": [
                measure("Latest Snapshot Date", "MAX('mart_par_by_branch'[snapshot_date])", "yyyy-mm-dd", "01 Portfolio & Risk"),
                measure(
                    "Active Portfolio (BDT)",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[principal_outstanding]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "01 Portfolio & Risk",
                ),
                measure(
                    "Active Loans",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[active_loans]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0", "01 Portfolio & Risk",
                ),
                measure(
                    "PAR1 Principal",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[par1_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "01 Portfolio & Risk",
                ),
                measure(
                    "PAR30 Principal",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[par30_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "01 Portfolio & Risk",
                ),
                measure(
                    "PAR90 Principal",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[par90_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "01 Portfolio & Risk",
                ),
                measure("PAR1 %", "DIVIDE([PAR1 Principal], [Active Portfolio (BDT)], 0)", "0.00%", "01 Portfolio & Risk"),
                measure("PAR30 %", "DIVIDE([PAR30 Principal], [Active Portfolio (BDT)], 0)", "0.00%", "01 Portfolio & Risk"),
                measure("PAR90 %", "DIVIDE([PAR90 Principal], [Active Portfolio (BDT)], 0)", "0.00%", "01 Portfolio & Risk"),
                measure(
                    "DPD Current (BDT)",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[current_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "02 Overdue Buckets",
                ),
                measure(
                    "DPD 1-30 (BDT)",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[dpd_1_30_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "02 Overdue Buckets",
                ),
                measure(
                    "DPD 31-60 (BDT)",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[dpd_31_60_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "02 Overdue Buckets",
                ),
                measure(
                    "DPD 61-90 (BDT)",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[dpd_61_90_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "02 Overdue Buckets",
                ),
                measure(
                    "DPD 90+ (BDT)",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(SUM('mart_par_by_branch'[dpd_90_plus_principal]), 'mart_par_by_branch'[snapshot_date] = MaxDate)",
                    "#,##0.00", "02 Overdue Buckets",
                ),
                measure("Total Due (BDT)", "SUM('mart_collection_rate'[due_amount])", "#,##0.00", "03 Collections"),
                measure("Collected Capped (BDT)", "SUM('mart_collection_rate'[collected_capped])", "#,##0.00", "03 Collections"),
                measure("Collection Rate %", "DIVIDE([Collected Capped (BDT)], [Total Due (BDT)], 0)", "0.00%", "03 Collections"),
                measure(
                    "On-Time Rate %",
                    "DIVIDE(SUM('mart_collection_rate'[on_time_collected_capped]), [Total Due (BDT)], 0)",
                    "0.00%", "03 Collections",
                ),
                measure("Principal Disbursed (BDT)", "SUM('mart_portfolio_summary'[principal_disbursed])", "#,##0.00", "04 Disbursements & Members"),
                measure("Loans Disbursed", "SUM('mart_portfolio_summary'[loans_disbursed])", "#,##0", "04 Disbursements & Members"),
                measure(
                    "Dropout Rate %",
                    "DIVIDE(SUM('mart_portfolio_summary'[dropped_members]), AVERAGEX('mart_portfolio_summary', ('mart_portfolio_summary'[active_members_start] + 'mart_portfolio_summary'[active_members_end]) / 2), 0)",
                    "0.00%", "04 Disbursements & Members",
                ),
                measure("Net Savings Flow (BDT)", "SUM('mart_portfolio_summary'[net_savings_flow])", "#,##0.00", "04 Disbursements & Members"),
                measure(
                    "PAR30 % 7d Ago",
                    "VAR TargetDate = [Latest Snapshot Date] - 7 RETURN CALCULATE([PAR30 %], REMOVEFILTERS('dim_date'), 'dim_date'[full_date] = TargetDate)",
                    "0.00%", "05 Alerts & Deltas",
                ),
                measure("PAR30 WoW (bps)", "([PAR30 %] - [PAR30 % 7d Ago]) * 10000", "+#,##0.0;-#,##0.0;0.0", "05 Alerts & Deltas"),
                measure("PAR30 Alert Flag", 'IF([PAR30 %] > 0.10, "ABOVE 10% THRESHOLD", "OK")', "@", "05 Alerts & Deltas"),
                measure(
                    "Branches Above 10% PAR30",
                    "VAR MaxDate = [Latest Snapshot Date] RETURN CALCULATE(COUNTROWS(FILTER('mart_par_by_branch', 'mart_par_by_branch'[snapshot_date] = MaxDate && 'mart_par_by_branch'[par30_pct] > 10)))",
                    "#,##0", "05 Alerts & Deltas",
                ),
            ],
        },
    ]

    relationships = [
        {"name": "rel_par_date", "fromTable": "mart_par_by_branch", "fromColumn": "snapshot_date", "toTable": "dim_date", "toColumn": "full_date"},
        {"name": "rel_coll_date", "fromTable": "mart_collection_rate", "fromColumn": "month_start", "toTable": "dim_date", "toColumn": "full_date"},
        {"name": "rel_port_date", "fromTable": "mart_portfolio_summary", "fromColumn": "month_start", "toTable": "dim_date", "toColumn": "full_date"},
        {"name": "rel_par_branch", "fromTable": "mart_par_by_branch", "fromColumn": "branch_key", "toTable": "dim_branch", "toColumn": "branch_key"},
        {"name": "rel_coll_branch", "fromTable": "mart_collection_rate", "fromColumn": "branch_key", "toTable": "dim_branch", "toColumn": "branch_key"},
    ]

    roles = [
        {
            "name": "Padma_Analyst",
            "modelPermission": "read",
            "tablePermissions": [{"name": "dim_branch", "filterExpression": '[region_name] = "Padma"'}],
        },
        {
            "name": "Meghna_Analyst",
            "modelPermission": "read",
            "tablePermissions": [{"name": "dim_branch", "filterExpression": '[region_name] = "Meghna"'}],
        },
    ]

    model_bim = {
        "name": "MicroDW_MIS",
        "compatibilityLevel": 1567,
        "model": {
            "culture": "en-US",
            "sourceQueryCulture": "en-US",
            "dataAccessOptions": {"legacyRedirects": True, "returnErrorValuesAsNull": True},
            "defaultPowerBIDataSourceVersion": "powerBI_V3",
            "tables": tables,
            "relationships": relationships,
            "roles": roles,
            "annotations": [
                {"name": "PBI_QueryOrder", "value": json.dumps([t["name"] for t in tables if t["name"] != "_Measures"])}
            ],
        },
    }
    (sm_dir / "model.bim").write_text(json.dumps(model_bim, indent=2), encoding="utf-8")

    pages = [
        {
            "name": "ReportSection1",
            "displayName": "1. Portfolio Overview",
            "ordinal": 0,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": [
                card_visual("p1c1", 20,   20, 240, 120, "Active Portfolio (BDT)", "Active Portfolio (BDT)"),
                card_visual("p1c2", 275,  20, 220, 120, "Active Loans", "Active Loans"),
                card_visual("p1c3", 510,  20, 220, 120, "PAR30 %", "PAR30 %"),
                card_visual("p1c4", 745,  20, 240, 120, "Collection Rate %", "Collection Rate %"),
                card_visual("p1c5", 1000, 20, 260, 120, "Branches > 10% PAR30", "Branches Above 10% PAR30"),
                make_visual(
                    "p1disb", "clusteredColumnChart", 20, 160, 740, 270,
                    "Monthly Principal Disbursed (2022–2026)",
                    {"Category": [{"queryRef": "dim_date.year_month", "active": True}], "Y": [{"queryRef": "_Measures.Principal Disbursed (BDT)"}]},
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Principal Disbursed (BDT)"}, "Name": "_Measures.Principal Disbursed (BDT)"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=1000,
                ),
                make_visual(
                    "p1dpd", "clusteredBarChart", 780, 160, 480, 270,
                    "Latest Overdue Buckets (Principal BDT)",
                    {"Y": [
                        {"queryRef": f"_Measures.{m}"}
                        for m in ["DPD Current (BDT)", "DPD 1-30 (BDT)", "DPD 31-60 (BDT)", "DPD 61-90 (BDT)", "DPD 90+ (BDT)"]
                    ]},
                    [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in ["DPD Current (BDT)", "DPD 1-30 (BDT)", "DPD 31-60 (BDT)", "DPD 61-90 (BDT)", "DPD 90+ (BDT)"]
                    ],
                    [{"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                ),
                make_visual(
                    "p1drop", "lineChart", 20, 450, 1240, 250,
                    "Monthly Dropout Rate %",
                    {"Category": [{"queryRef": "dim_date.year_month", "active": True}], "Y": [{"queryRef": "_Measures.Dropout Rate %"}]},
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Dropout Rate %"}, "Name": "_Measures.Dropout Rate %"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=3000,
                ),
            ],
        },
        {
            "name": "ReportSection2",
            "displayName": "2. PAR Trend by Region",
            "ordinal": 1,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": [
                slicer_visual("p2s1", 20,   20, 260, 120, "Filter by Region", "dim_branch", "region_name"),
                card_visual("p2c1",   300,  20, 220, 120, "PAR30 %", "PAR30 %"),
                card_visual("p2c2",   540,  20, 220, 120, "PAR90 %", "PAR90 %"),
                card_visual("p2c3",   780,  20, 230, 120, "PAR30 WoW (bps)", "PAR30 WoW (bps)"),
                card_visual("p2c4",   1030, 20, 230, 120, "Active Portfolio (BDT)", "Active Portfolio (BDT)"),
                make_visual(
                    "p2trend", "lineChart", 20, 155, 1240, 275,
                    "Daily PAR30 % Trend by Region (90-Day Snapshot Window)",
                    {
                        "Category": [{"queryRef": "dim_date.full_date", "active": True}],
                        "Series": [{"queryRef": "dim_branch.region_name", "active": True}],
                        "Y": [{"queryRef": "_Measures.PAR30 %"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "full_date"}, "Name": "dim_date.full_date"},
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": "region_name"}, "Name": "dim_branch.region_name"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "PAR30 %"}, "Name": "_Measures.PAR30 %"},
                    ],
                    [
                        {"Name": "d", "Entity": "dim_date", "Type": 0},
                        {"Name": "b", "Entity": "dim_branch", "Type": 0},
                        {"Name": "m", "Entity": "_Measures", "Type": 0},
                    ],
                    tab_order=1000,
                ),
                make_visual(
                    "p2tbl", "pivotTable", 20, 445, 1240, 255,
                    "Regional PAR & Overdue Matrix (Region -> Area -> Branch)",
                    {
                        "Rows": [
                            {"queryRef": "dim_branch.region_name", "active": True},
                            {"queryRef": "dim_branch.area_name", "active": True},
                            {"queryRef": "dim_branch.branch_name", "active": True},
                        ],
                        "Values": [
                            {"queryRef": "_Measures.Active Loans"},
                            {"queryRef": "_Measures.Active Portfolio (BDT)"},
                            {"queryRef": "_Measures.PAR30 Principal"},
                            {"queryRef": "_Measures.PAR30 %"},
                            {"queryRef": "_Measures.PAR90 %"},
                        ],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": c}, "Name": f"dim_branch.{c}"}
                        for c in ["region_name", "area_name", "branch_name"]
                    ] + [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in ["Active Loans", "Active Portfolio (BDT)", "PAR30 Principal", "PAR30 %", "PAR90 %"]
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                ),
            ],
        },
        {
            "name": "ReportSection3",
            "displayName": "3. Collection Performance",
            "ordinal": 2,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": [
                slicer_visual("p3s1", 20,   20, 220, 120, "Year", "dim_date", "year"),
                slicer_visual("p3s2", 255,  20, 240, 120, "Region", "dim_branch", "region_name"),
                card_visual("p3c1",   510,  20, 240, 120, "Total Due (BDT)", "Total Due (BDT)"),
                card_visual("p3c2",   765,  20, 240, 120, "Collection Rate %", "Collection Rate %"),
                card_visual("p3c3",   1020, 20, 240, 120, "On-Time Rate %", "On-Time Rate %"),
                make_visual(
                    "p3line", "lineChart", 20, 155, 760, 275,
                    "Monthly Collection Rate % vs On-Time Rate %",
                    {
                        "Category": [{"queryRef": "dim_date.year_month", "active": True}],
                        "Y": [{"queryRef": "_Measures.Collection Rate %"}, {"queryRef": "_Measures.On-Time Rate %"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Collection Rate %"}, "Name": "_Measures.Collection Rate %"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "On-Time Rate %"}, "Name": "_Measures.On-Time Rate %"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=1000,
                ),
                make_visual(
                    "p3bar", "clusteredBarChart", 800, 155, 460, 275,
                    "Collection Rate % by Region",
                    {"Category": [{"queryRef": "dim_branch.region_name", "active": True}], "Y": [{"queryRef": "_Measures.Collection Rate %"}]},
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": "region_name"}, "Name": "dim_branch.region_name"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Collection Rate %"}, "Name": "_Measures.Collection Rate %"},
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                ),
                make_visual(
                    "p3tbl", "tableEx", 20, 445, 1240, 255,
                    "Branch Collection & Portfolio Leaderboard",
                    {"Values": [
                        {"queryRef": "dim_branch.region_name"},
                        {"queryRef": "dim_branch.branch_code"},
                        {"queryRef": "dim_branch.branch_name"},
                        {"queryRef": "_Measures.Collected Capped (BDT)"},
                        {"queryRef": "_Measures.Collection Rate %"},
                        {"queryRef": "_Measures.Active Portfolio (BDT)"},
                        {"queryRef": "_Measures.PAR30 %"},
                    ]},
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": c}, "Name": f"dim_branch.{c}"}
                        for c in ["region_name", "branch_code", "branch_name"]
                    ] + [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in ["Collected Capped (BDT)", "Collection Rate %", "Active Portfolio (BDT)", "PAR30 %"]
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=3000,
                ),
            ],
        },
        {
            "name": "ReportSection4",
            "displayName": "4. Branch Drill-Down",
            "ordinal": 3,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": [
                slicer_visual("p4s1", 20,   20, 200, 120, "Region", "dim_branch", "region_name"),
                slicer_visual("p4s2", 230,  20, 200, 120, "Area", "dim_branch", "area_name"),
                slicer_visual("p4s3", 440,  20, 200, 120, "Branch Code", "dim_branch", "branch_code"),
                card_visual("p4c1",   655,  20, 195, 120, "Active Portfolio", "Active Portfolio (BDT)"),
                card_visual("p4c2",   860,  20, 195, 120, "PAR30 %", "PAR30 %"),
                card_visual("p4c3",   1065, 20, 195, 120, "Alert Flag", "PAR30 Alert Flag"),
                make_visual(
                    "p4par", "lineChart", 20, 155, 610, 265,
                    "Selected Branch — Daily PAR30 % Trend",
                    {"Category": [{"queryRef": "dim_date.full_date", "active": True}], "Y": [{"queryRef": "_Measures.PAR30 %"}]},
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "full_date"}, "Name": "dim_date.full_date"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "PAR30 %"}, "Name": "_Measures.PAR30 %"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=1000,
                ),
                make_visual(
                    "p4coll", "clusteredColumnChart", 650, 155, 610, 265,
                    "Selected Branch — Monthly Collection Rate %",
                    {"Category": [{"queryRef": "dim_date.year_month", "active": True}], "Y": [{"queryRef": "_Measures.Collection Rate %"}]},
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Collection Rate %"}, "Name": "_Measures.Collection Rate %"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                ),
                make_visual(
                    "p4tbl", "tableEx", 20, 435, 1240, 265,
                    "Branch Risk & Overdue Breakdown",
                    {"Values": [
                        {"queryRef": "dim_branch.region_name"},
                        {"queryRef": "dim_branch.area_name"},
                        {"queryRef": "dim_branch.branch_code"},
                        {"queryRef": "dim_branch.branch_name"},
                        {"queryRef": "_Measures.Active Loans"},
                        {"queryRef": "_Measures.Active Portfolio (BDT)"},
                        {"queryRef": "_Measures.PAR30 %"},
                        {"queryRef": "_Measures.DPD 90+ (BDT)"},
                        {"queryRef": "_Measures.PAR30 Alert Flag"},
                    ]},
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": c}, "Name": f"dim_branch.{c}"}
                        for c in ["region_name", "area_name", "branch_code", "branch_name"]
                    ] + [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in ["Active Loans", "Active Portfolio (BDT)", "PAR30 %", "DPD 90+ (BDT)", "PAR30 Alert Flag"]
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=3000,
                ),
            ],
        },
    ]

    # Copy official BaseTheme JSON so Power BI Desktop resolves SharedResources cleanly
    theme_name = "CY26SU12"
    src_theme = Path(r"C:\Program Files\Microsoft Power BI Desktop\bin\WebView2Resources\minerva\sharedresources\BaseThemes") / f"{theme_name}.json"
    dst_theme_dir = rp_dir / "StaticResources" / "SharedResources" / "BaseThemes"
    dst_theme_dir.mkdir(parents=True, exist_ok=True)
    dst_theme = dst_theme_dir / f"{theme_name}.json"
    if src_theme.exists():
        shutil.copyfile(src_theme, dst_theme)

    report_json = {
        "config": json.dumps(
            {
                "version": "5.59",
                "themeCollection": {"baseTheme": {"name": theme_name, "version": "5.59", "type": 2}},
                "activeSectionIndex": 0,
                "defaultDrillFilterOtherVisuals": True,
                "settings": {
                    "useNewFilterPaneExperience": True,
                    "allowChangeFilterTypes": True,
                    "useStylableVisualContainerHeader": True,
                },
            }
        ),
        "filters": "[]",
        "layoutOptimization": 0,
        "resourcePackages": [
            {
                "resourcePackage": {
                    "disabled": False,
                    "items": [{"name": theme_name, "path": f"BaseThemes/{theme_name}.json", "type": 202}],
                    "name": "SharedResources",
                    "type": 2,
                }
            }
        ],
        "sections": pages,
    }
    (rp_dir / "report.json").write_text(json.dumps(report_json, indent=2), encoding="utf-8")

    for p in [
        root / "MicroDW_MIS.pbip",
        sm_dir / "definition.pbism",
        sm_dir / "model.bim",
        rp_dir / "definition.pbir",
        rp_dir / "report.json",
    ]:
        json.loads(p.read_text(encoding="utf-8"))
        print("OK", p.relative_to(repo_root), f"({p.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
