#!/usr/bin/env python3
"""
generate_powerbi_pbip.py - Build the MicroDW Power BI Project (.pbip).

Generates an editable, Git-friendly, executive-styled Power BI Desktop Project
under powerbi/:
  - powerbi/MicroDW_MIS.pbip
  - powerbi/MicroDW_MIS.SemanticModel/ (TMSL model.bim: 7 Postgres tables +
      _Measures with 29 DAX measures + Star Schema relationships + Region
      Hierarchy + Padma_Analyst / Meghna_Analyst RLS roles)
  - powerbi/MicroDW_MIS.Report/ (Custom Executive FinTech Theme + 4 rich
      multi-colored pages: Portfolio Overview, PAR Trend by Region,
      Collection Performance, Branch Drill-Down)

Connects to PostgreSQL 16 (localhost:5433, database microdw) using the
least-privilege read-only role `report_reader`.
"""

from __future__ import annotations

import json
import os
import shutil
from pathlib import Path


def load_pg_target(repo_root: Path) -> tuple[str, str]:
    """Read host:port and database from environment / .env (defaults: localhost:5433, microdw)."""
    env_vals: dict[str, str] = {}
    env_path = repo_root / ".env"
    if env_path.exists():
        for raw in env_path.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            env_vals[k.strip()] = v.strip().strip('"').strip("'")
    host = os.environ.get("PGHOST", env_vals.get("PGHOST", "localhost"))
    port = os.environ.get("PGPORT", os.environ.get("PG_PORT", env_vals.get("PG_PORT", "5433")))
    db = os.environ.get("PGDATABASE", os.environ.get("POSTGRES_DB", env_vals.get("POSTGRES_DB", "microdw")))
    return f"{host}:{port}", db


def pg_partition(schema: str, table: str, server: str = "localhost:5433", database: str = "microdw") -> dict:
    return {
        "name": f"{schema}_{table}",
        "mode": "import",
        "source": {
            "type": "m",
            "expression": [
                "let",
                f'    Source = PostgreSQL.Database("{server}", "{database}", [CreateNavigationProperties=false]),',
                f'    Data = Source{{[Schema="{schema}", Item="{table}"]}}[Data]',
                "in",
                "    Data",
            ],
        },
    }


# ---------------------------------------------------------------------------
# Semantic Palette (Executive FinTech — Light Slate Canvas + Vivid Accents)
# ---------------------------------------------------------------------------
PALETTE = {
    "navy": "#0F172A",
    "slate_hdr": "#1E293B",
    "slate_slicer": "#334155",
    "canvas": "#EEF2F6",
    "outspace": "#E2E8F0",
    "card_bg": "#FFFFFF",
    "border": "#CBD5E1",
    "text_dark": "#0F172A",
    "text_muted": "#64748B",
    "blue": "#1D4ED8",
    "blue_dark": "#1E3A8A",
    "blue_bright": "#2563EB",
    "cyan": "#0284C7",
    "cyan_dark": "#0369A1",
    "teal": "#0891B2",
    "emerald": "#059669",
    "emerald_dark": "#047857",
    "emerald_bright": "#10B981",
    "amber": "#D97706",
    "amber_dark": "#B45309",
    "amber_bright": "#F59E0B",
    "orange": "#EA580C",
    "crimson": "#DC2626",
    "crimson_dark": "#B91C1C",
    "rose": "#E11D48",
    "rose_dark": "#9F1239",
    "violet": "#7C3AED",
    "violet_dark": "#6D28D9",
    "white": "#FFFFFF",
}


# ---------------------------------------------------------------------------
# Power BI Report JSON Helpers (strict report.json Literal syntax)
# ---------------------------------------------------------------------------
def lit_str(val: str) -> dict:
    escaped = val.replace("'", "''")
    return {"expr": {"Literal": {"Value": f"'{escaped}'"}}}


def lit_bool(val: bool) -> dict:
    return {"expr": {"Literal": {"Value": "true" if val else "false"}}}


def lit_num(val: int | float) -> dict:
    return {"expr": {"Literal": {"Value": f"{val}D"}}}


def lit_color(hex_color: str) -> dict:
    return {"solid": {"color": lit_str(hex_color)}}


def col(name: str, dtype: str, **extra) -> dict:
    c = {"name": name, "dataType": dtype, "sourceColumn": name, "summarizeBy": "none"}
    if dtype == "dateTime":
        c["annotations"] = [{"name": "UnderlyingDateTimeDataType", "value": "Date"}]
    c.update(extra)
    return c


def measure(name: str, expr: str, fmt: str, folder: str, hidden: bool = False) -> dict:
    m = {"name": name, "expression": expr, "formatString": fmt, "displayFolder": folder}
    if hidden:
        m["isHidden"] = True
    return m


def card_vc_objects(
    title: str,
    title_bg: str | None = None,
    title_fg: str = PALETTE["text_dark"],
    border_color: str = PALETTE["border"],
    title_align: str = "left",
    title_size: int = 11,
) -> dict:
    title_props: dict = {
        "show": lit_bool(True),
        "text": lit_str(title),
        "fontColor": lit_color(title_fg),
        "alignment": lit_str(title_align),
        "bold": lit_bool(True),
        "fontSize": lit_num(title_size),
        "fontFamily": lit_str("Segoe UI Semibold"),
    }
    if title_bg:
        title_props["background"] = lit_color(title_bg)

    return {
        "title": [{"properties": title_props}],
        "background": [
            {
                "properties": {
                    "show": lit_bool(True),
                    "color": lit_color(PALETTE["card_bg"]),
                    "transparency": lit_num(0),
                }
            }
        ],
        "border": [
            {
                "properties": {
                    "show": lit_bool(True),
                    "color": lit_color(border_color),
                    "radius": lit_num(10),
                    "width": lit_num(1),
                }
            }
        ],
        "dropShadow": [
            {
                "properties": {
                    "show": lit_bool(True),
                    "color": lit_color(PALETTE["navy"]),
                    "transparency": lit_num(88),
                    "blur": lit_num(10),
                    "angle": lit_num(90),
                    "distance": lit_num(3),
                    "position": lit_str("Outer"),
                }
            }
        ],
    }


def make_visual(
    vid: str,
    vtype: str,
    x: int,
    y: int,
    w: int,
    h: int,
    title: str,
    projections: dict,
    selects: list,
    froms: list,
    tab_order: int = 0,
    objects: dict | None = None,
    vc_objects: dict | None = None,
) -> dict:
    sv: dict = {
        "visualType": vtype,
        "projections": projections,
        "prototypeQuery": {"Version": 2, "From": froms, "Select": selects},
        "drillFilterOtherVisuals": True,
        "vcObjects": vc_objects if vc_objects is not None else card_vc_objects(title),
    }
    if objects:
        sv["objects"] = objects
    cfg = {
        "name": vid,
        "layouts": [
            {
                "id": 0,
                "position": {"x": x, "y": y, "z": tab_order, "width": w, "height": h, "tabOrder": tab_order},
            }
        ],
        "singleVisual": sv,
    }
    return {
        "x": x,
        "y": y,
        "z": tab_order,
        "width": w,
        "height": h,
        "config": json.dumps(cfg),
        "filters": "[]",
    }


def header_banner(vid: str, page_title: str, subtitle: str, accent_hex: str) -> list[dict]:
    """Executive navy top banner + thin vibrant color stripe across the full 1280px width."""
    banner_cfg = {
        "name": f"{vid}_hdr",
        "layouts": [{"id": 0, "position": {"x": 0, "y": 0, "z": 100, "width": 1280, "height": 52, "tabOrder": 100}}],
        "singleVisual": {
            "visualType": "textbox",
            "drillFilterOtherVisuals": True,
            "objects": {
                "general": [
                    {
                        "properties": {
                            "paragraphs": [
                                {
                                    "textRuns": [
                                        {
                                            "value": "MICRODW",
                                            "textStyle": {
                                                "fontWeight": "bold",
                                                "fontSize": "16pt",
                                                "color": accent_hex,
                                                "fontFamily": "Segoe UI Semibold",
                                            },
                                        },
                                        {
                                            "value": f"   |   {page_title}",
                                            "textStyle": {
                                                "fontWeight": "bold",
                                                "fontSize": "15pt",
                                                "color": PALETTE["white"],
                                                "fontFamily": "Segoe UI Semibold",
                                            },
                                        },
                                        {
                                            "value": f"      {subtitle}",
                                            "textStyle": {
                                                "fontSize": "10pt",
                                                "color": "#94A3B8",
                                                "fontFamily": "Segoe UI",
                                            },
                                        },
                                    ]
                                }
                            ]
                        }
                    }
                ]
            },
            "vcObjects": {
                "background": [
                    {"properties": {"show": lit_bool(True), "color": lit_color(PALETTE["navy"]), "transparency": lit_num(0)}}
                ],
                "border": [{"properties": {"show": lit_bool(False)}}],
                "dropShadow": [{"properties": {"show": lit_bool(False)}}],
                "title": [{"properties": {"show": lit_bool(False)}}],
            },
        },
    }

    stripe_cfg = {
        "name": f"{vid}_bar",
        "layouts": [{"id": 0, "position": {"x": 0, "y": 52, "z": 101, "width": 1280, "height": 5, "tabOrder": 101}}],
        "singleVisual": {
            "visualType": "textbox",
            "drillFilterOtherVisuals": True,
            "objects": {"general": [{"properties": {"paragraphs": [{"textRuns": [{"value": ""}]}]}}]},
            "vcObjects": {
                "background": [
                    {"properties": {"show": lit_bool(True), "color": lit_color(accent_hex), "transparency": lit_num(0)}}
                ],
                "border": [{"properties": {"show": lit_bool(False)}}],
                "dropShadow": [{"properties": {"show": lit_bool(False)}}],
                "title": [{"properties": {"show": lit_bool(False)}}],
            },
        },
    }

    return [
        {"x": 0, "y": 0, "z": 100, "width": 1280, "height": 52, "config": json.dumps(banner_cfg), "filters": "[]"},
        {"x": 0, "y": 52, "z": 101, "width": 1280, "height": 5, "config": json.dumps(stripe_cfg), "filters": "[]"},
    ]


def card_visual(
    vid: str,
    x: int,
    y: int,
    w: int,
    h: int,
    title: str,
    m_name: str,
    header_hex: str,
    value_hex: str,
    font_size: int = 22,
    tab_order: int = 200,
) -> dict:
    return make_visual(
        vid,
        "card",
        x,
        y,
        w,
        h,
        title,
        {"Values": [{"queryRef": f"_Measures.{m_name}"}]},
        [{"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m_name}, "Name": f"_Measures.{m_name}"}],
        [{"Name": "m", "Entity": "_Measures", "Type": 0}],
        tab_order=tab_order,
        objects={
            "labels": [
                {
                    "properties": {
                        "color": lit_color(value_hex),
                        "fontSize": lit_num(font_size),
                        "bold": lit_bool(True),
                        "fontFamily": lit_str("Segoe UI Semibold"),
                    }
                }
            ],
            "categoryLabels": [{"properties": {"show": lit_bool(False)}}],
        },
        vc_objects=card_vc_objects(
            title,
            title_bg=header_hex,
            title_fg=PALETTE["white"],
            border_color=header_hex,
            title_align="center",
            title_size=10,
        ),
    )


def slicer_visual(
    vid: str,
    x: int,
    y: int,
    w: int,
    h: int,
    title: str,
    entity: str,
    prop: str,
    tab_order: int = 150,
) -> dict:
    return make_visual(
        vid,
        "slicer",
        x,
        y,
        w,
        h,
        title,
        {"Values": [{"queryRef": f"{entity}.{prop}"}]},
        [{"Column": {"Expression": {"SourceRef": {"Source": "s"}}, "Property": prop}, "Name": f"{entity}.{prop}"}],
        [{"Name": "s", "Entity": entity, "Type": 0}],
        tab_order=tab_order,
        objects={
            "data": [{"properties": {"mode": lit_str("Dropdown")}}],
            "header": [{"properties": {"show": lit_bool(False)}}],
            "items": [
                {
                    "properties": {
                        "fontColor": lit_color(PALETTE["text_dark"]),
                        "background": lit_color("#F8FAFC"),
                        "textSize": lit_num(10),
                    }
                }
            ],
        },
        vc_objects=card_vc_objects(
            title,
            title_bg=PALETTE["slate_slicer"],
            title_fg=PALETTE["white"],
            border_color=PALETTE["slate_slicer"],
            title_align="center",
            title_size=10,
        ),
    )


def series_color_entries(measure_colors: list[tuple[str, str]]) -> list[dict]:
    """Bind explicit semantic hex colors to individual measure series in charts."""
    entries = []
    for m_name, hex_color in measure_colors:
        entries.append(
            {
                "properties": {"fill": lit_color(hex_color)},
                "selector": {"metadata": f"_Measures.{m_name}"},
            }
        )
    return entries


def build_executive_theme() -> dict:
    """Custom Power BI executive multi-color theme (RegisteredResources)."""
    return {
        "name": "MicroDW_Executive_Theme",
        "dataColors": [
            "#2563EB",  # Royal Blue
            "#10B981",  # Emerald Green
            "#F59E0B",  # Amber Gold
            "#EF4444",  # Crimson Red
            "#8B5CF6",  # Royal Violet
            "#06B6D4",  # Bright Cyan
            "#EC4899",  # Vivid Rose
            "#F97316",  # Sunset Orange
            "#14B8A6",  # Teal
            "#1E3A8A",  # Deep Navy
        ],
        "foreground": "#0F172A",
        "foregroundNeutralSecondary": "#475569",
        "foregroundNeutralTertiary": "#94A3B8",
        "background": "#FFFFFF",
        "backgroundLight": "#F8FAFC",
        "backgroundNeutral": "#E2E8F0",
        "tableAccent": "#1D4ED8",
        "good": "#10B981",
        "neutral": "#F59E0B",
        "bad": "#EF4444",
        "maximum": "#2563EB",
        "center": "#F59E0B",
        "minimum": "#DBEAFE",
        "textClasses": {
            "callout": {"fontSize": 22, "fontFace": "Segoe UI Semibold", "color": "#0F172A"},
            "title": {"fontSize": 11, "fontFace": "Segoe UI Semibold", "color": "#0F172A"},
            "largeTitle": {"fontSize": 14, "fontFace": "Segoe UI Semibold", "color": "#0F172A"},
            "header": {"fontSize": 10, "fontFace": "Segoe UI Semibold", "color": "#0F172A"},
            "label": {"fontSize": 9, "fontFace": "Segoe UI", "color": "#334155"},
        },
        "visualStyles": {
            "page": {
                "*": {
                    "background": [{"color": {"solid": {"color": "#EEF2F6"}}, "transparency": 0}],
                    "outspace": [{"color": {"solid": {"color": "#E2E8F0"}}, "transparency": 0}],
                }
            },
            "*": {
                "*": {
                    "background": [{"show": True, "color": {"solid": {"color": "#FFFFFF"}}, "transparency": 0}],
                    "border": [{"show": True, "color": {"solid": {"color": "#CBD5E1"}}, "radius": 10, "width": 1}],
                    "title": [
                        {
                            "show": True,
                            "fontColor": {"solid": {"color": "#0F172A"}},
                            "fontFamily": "Segoe UI Semibold",
                            "fontSize": 11,
                            "titleWrap": True,
                        }
                    ],
                    "categoryAxis": [
                        {
                            "showAxisTitle": False,
                            "labelColor": {"solid": {"color": "#475569"}},
                            "fontSize": 9,
                            "gridlineShow": False,
                        }
                    ],
                    "valueAxis": [
                        {
                            "showAxisTitle": False,
                            "labelColor": {"solid": {"color": "#475569"}},
                            "fontSize": 9,
                            "gridlineShow": True,
                            "gridlineColor": {"solid": {"color": "#E2E8F0"}},
                            "gridlineStyle": "dashed",
                        }
                    ],
                    "legend": [
                        {
                            "show": True,
                            "position": "Top",
                            "showTitle": False,
                            "labelColor": {"solid": {"color": "#334155"}},
                            "fontSize": 9,
                        }
                    ],
                }
            },
            "tableEx": {
                "*": {
                    "columnHeaders": [
                        {
                            "fontColor": {"solid": {"color": "#FFFFFF"}},
                            "backColor": {"solid": {"color": "#1E293B"}},
                            "bold": True,
                            "fontSize": 10,
                            "fontFamily": "Segoe UI Semibold",
                        }
                    ],
                    "values": [
                        {
                            "fontColorPrimary": {"solid": {"color": "#0F172A"}},
                            "backColorPrimary": {"solid": {"color": "#FFFFFF"}},
                            "fontColorSecondary": {"solid": {"color": "#0F172A"}},
                            "backColorSecondary": {"solid": {"color": "#F8FAFC"}},
                            "fontSize": 9,
                        }
                    ],
                    "total": [
                        {
                            "totals": True,
                            "fontColor": {"solid": {"color": "#1E3A8A"}},
                            "backColor": {"solid": {"color": "#EFF6FF"}},
                            "bold": True,
                            "fontSize": 10,
                        }
                    ],
                    "grid": [
                        {
                            "gridHorizontal": True,
                            "gridHorizontalColor": {"solid": {"color": "#E2E8F0"}},
                            "gridVertical": False,
                            "outlineColor": {"solid": {"color": "#CBD5E1"}},
                        }
                    ],
                }
            },
            "pivotTable": {
                "*": {
                    "columnHeaders": [
                        {
                            "fontColor": {"solid": {"color": "#FFFFFF"}},
                            "backColor": {"solid": {"color": "#1E293B"}},
                            "bold": True,
                            "fontSize": 10,
                            "fontFamily": "Segoe UI Semibold",
                            "showExpandCollapseButtons": True,
                        }
                    ],
                    "rowHeaders": [
                        {
                            "fontColor": {"solid": {"color": "#0F172A"}},
                            "backColor": {"solid": {"color": "#F8FAFC"}},
                            "bold": True,
                            "fontSize": 9,
                        }
                    ],
                    "values": [
                        {
                            "fontColorPrimary": {"solid": {"color": "#0F172A"}},
                            "backColorPrimary": {"solid": {"color": "#FFFFFF"}},
                            "fontColorSecondary": {"solid": {"color": "#0F172A"}},
                            "backColorSecondary": {"solid": {"color": "#F8FAFC"}},
                            "fontSize": 9,
                        }
                    ],
                    "subTotals": [
                        {
                            "rowSubtotals": True,
                            "fontColor": {"solid": {"color": "#1E3A8A"}},
                            "backColor": {"solid": {"color": "#EFF6FF"}},
                            "bold": True,
                        }
                    ],
                    "grid": [
                        {
                            "gridHorizontal": True,
                            "gridHorizontalColor": {"solid": {"color": "#E2E8F0"}},
                            "gridVertical": False,
                            "outlineColor": {"solid": {"color": "#CBD5E1"}},
                        }
                    ],
                }
            },
            "donutChart": {
                "*": {
                    "legend": [{"show": True, "position": "RightCenter", "fontSize": 9}],
                    "labels": [{"show": True, "labelStyle": "Percent of total", "fontSize": 9, "color": {"solid": {"color": "#0F172A"}}}],
                    "slices": [{"innerRadiusRatio": 62}],
                }
            },
            "treemap": {
                "*": {
                    "labels": [{"show": True, "color": {"solid": {"color": "#FFFFFF"}}, "fontSize": 10}],
                    "categoryLabels": [{"show": True, "color": {"solid": {"color": "#FFFFFF"}}, "fontSize": 10}],
                }
            },
            "gauge": {
                "*": {
                    "dataPoint": [
                        {
                            "fill": {"solid": {"color": "#10B981"}},
                            "target": {"solid": {"color": "#0F172A"}},
                        }
                    ],
                    "calloutValue": [{"show": True, "color": {"solid": {"color": "#047857"}}, "fontSize": 22}],
                    "target": [{"show": True, "color": {"solid": {"color": "#475569"}}, "fontSize": 9}],
                    "dataLabels": [{"show": True, "color": {"solid": {"color": "#64748B"}}, "fontSize": 9}],
                }
            },
        },
    }


def main() -> int:
    repo_root = Path(__file__).resolve().parents[2]
    pg_server, pg_db = load_pg_target(repo_root)
    part = lambda s, t: pg_partition(s, t, pg_server, pg_db)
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
            "partitions": [part("core", "dim_date")],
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
            "partitions": [part("core", "dim_branch")],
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
            "partitions": [part("core", "dim_product")],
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
            "partitions": [part("core", "v_dim_member_masked")],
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
            "partitions": [part("mart", "v_par_by_branch")],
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
            "partitions": [part("mart", "v_collection_rate")],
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
            "partitions": [part("mart", "v_portfolio_summary")],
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
                measure("Collection Target %", "0.95", "0.0%", "03 Collections"),
                measure("Gauge Min %", "0.0", "0.0%", "03 Collections", hidden=True),
                measure("Gauge Max %", "1.0", "0.0%", "03 Collections", hidden=True),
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
                    "VAR TargetDate = [Latest Snapshot Date] - 7 RETURN CALCULATE(DIVIDE(SUM('mart_par_by_branch'[par30_principal]), SUM('mart_par_by_branch'[principal_outstanding])), REMOVEFILTERS('dim_date'), 'dim_date'[full_date] = TargetDate)",
                    "0.00%", "05 Alerts & Deltas",
                ),
                measure(
                    "PAR30 WoW (bps)",
                    "VAR Prev = [PAR30 % 7d Ago] RETURN IF(NOT ISBLANK(Prev), ([PAR30 %] - Prev) * 10000)",
                    "+#,##0.0;-#,##0.0;0.0", "05 Alerts & Deltas",
                ),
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

    # -----------------------------------------------------------------------
    # 4 Executive Multi-Colored Report Pages (1280 x 720 Widescreen Grid)
    # -----------------------------------------------------------------------
    pages = [
        # ===================================================================
        # PAGE 1 — PORTFOLIO OVERVIEW (11 Visuals + Executive Banner)
        # ===================================================================
        {
            "name": "ReportSection1",
            "displayName": "1. Portfolio Overview",
            "ordinal": 0,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": header_banner(
                "p1",
                "Executive Portfolio Overview",
                "400 Branches · 6 Regions · PostgreSQL 16 Live Warehouse",
                PALETTE["blue_bright"],
            ) + [
                # Row 1: 6 Color-Coded KPI Cards
                card_visual("p1c1", 14,   68, 198, 92, "ACTIVE PORTFOLIO (BDT)", "Active Portfolio (BDT)", PALETTE["blue"],    PALETTE["blue_dark"],    20, 200),
                card_visual("p1c2", 224,  68, 198, 92, "ACTIVE LOANS",           "Active Loans",           PALETTE["cyan"],    PALETTE["cyan_dark"],    22, 210),
                card_visual("p1c3", 434,  68, 198, 92, "PAR30 %",                "PAR30 %",                PALETTE["crimson"], PALETTE["crimson_dark"], 22, 220),
                card_visual("p1c4", 644,  68, 198, 92, "COLLECTION RATE %",      "Collection Rate %",      PALETTE["emerald"], PALETTE["emerald_dark"], 22, 230),
                card_visual("p1c5", 854,  68, 198, 92, "NET SAVINGS FLOW (BDT)", "Net Savings Flow (BDT)", PALETTE["violet"],  PALETTE["violet_dark"],  20, 240),
                card_visual("p1c6", 1064, 68, 202, 92, "BRANCHES > 10% PAR30",   "Branches Above 10% PAR30", PALETTE["amber"], PALETTE["amber_dark"],   22, 250),

                # Row 2 Left: Combo Chart — Principal Disbursed (Columns) vs Loans Disbursed (Line)
                make_visual(
                    "p1disb", "lineClusteredColumnComboChart", 14, 172, 516, 264,
                    "Monthly Principal Disbursed (BDT) vs Loans Disbursed",
                    {
                        "Category": [{"queryRef": "dim_date.year_month", "active": True}],
                        "Y": [{"queryRef": "_Measures.Principal Disbursed (BDT)"}],
                        "Y2": [{"queryRef": "_Measures.Loans Disbursed"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Principal Disbursed (BDT)"}, "Name": "_Measures.Principal Disbursed (BDT)"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Loans Disbursed"}, "Name": "_Measures.Loans Disbursed"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=1000,
                    objects={
                        "dataPoint": series_color_entries([
                            ("Principal Disbursed (BDT)", PALETTE["blue_bright"]),
                            ("Loans Disbursed", PALETTE["amber_bright"]),
                        ]),
                        "legend": [{"properties": {"show": lit_bool(True), "position": lit_str("Top")}}],
                    },
                ),

                # Row 2 Middle: Donut Chart — Active Portfolio Share by Region
                make_visual(
                    "p1donut", "donutChart", 542, 172, 340, 264,
                    "Active Portfolio Share by Region",
                    {
                        "Category": [{"queryRef": "dim_branch.region_name", "active": True}],
                        "Y": [{"queryRef": "_Measures.Active Portfolio (BDT)"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": "region_name"}, "Name": "dim_branch.region_name"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Active Portfolio (BDT)"}, "Name": "_Measures.Active Portfolio (BDT)"},
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=1500,
                    objects={
                        "legend": [{"properties": {"show": lit_bool(True), "position": lit_str("RightCenter")}}],
                        "labels": [{"properties": {"show": lit_bool(True), "labelStyle": lit_str("Percent of total")}}],
                    },
                ),

                # Row 2 Right: Semantic Traffic-Light Bar Chart — Overdue Aging Buckets
                make_visual(
                    "p1dpd", "clusteredBarChart", 894, 172, 372, 264,
                    "Portfolio Aging by Overdue Bucket (BDT)",
                    {
                        "Y": [
                            {"queryRef": f"_Measures.{m}"}
                            for m in ["DPD Current (BDT)", "DPD 1-30 (BDT)", "DPD 31-60 (BDT)", "DPD 61-90 (BDT)", "DPD 90+ (BDT)"]
                        ]
                    },
                    [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in ["DPD Current (BDT)", "DPD 1-30 (BDT)", "DPD 31-60 (BDT)", "DPD 61-90 (BDT)", "DPD 90+ (BDT)"]
                    ],
                    [{"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                    objects={
                        "dataPoint": series_color_entries([
                            ("DPD Current (BDT)", PALETTE["emerald_bright"]),
                            ("DPD 1-30 (BDT)", PALETTE["cyan"]),
                            ("DPD 31-60 (BDT)", PALETTE["amber_bright"]),
                            ("DPD 61-90 (BDT)", PALETTE["orange"]),
                            ("DPD 90+ (BDT)", PALETTE["crimson"]),
                        ]),
                        "labels": [{"properties": {"show": lit_bool(True)}}],
                        "legend": [{"properties": {"show": lit_bool(True), "position": lit_str("Top")}}],
                    },
                ),

                # Row 3 Left: Shaded Area Chart — Monthly Dropout Rate %
                make_visual(
                    "p1drop", "areaChart", 14, 448, 620, 258,
                    "Monthly Member Dropout Rate % Trend",
                    {
                        "Category": [{"queryRef": "dim_date.year_month", "active": True}],
                        "Y": [{"queryRef": "_Measures.Dropout Rate %"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Dropout Rate %"}, "Name": "_Measures.Dropout Rate %"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=3000,
                    objects={
                        "dataPoint": series_color_entries([("Dropout Rate %", PALETTE["rose"])]),
                        "legend": [{"properties": {"show": lit_bool(False)}}],
                    },
                ),

                # Row 3 Right: Shaded Area Chart — Monthly Net Savings Flow
                make_visual(
                    "p1sav", "areaChart", 646, 448, 620, 258,
                    "Monthly Net Savings Flow (BDT)",
                    {
                        "Category": [{"queryRef": "dim_date.year_month", "active": True}],
                        "Y": [{"queryRef": "_Measures.Net Savings Flow (BDT)"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Net Savings Flow (BDT)"}, "Name": "_Measures.Net Savings Flow (BDT)"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=3500,
                    objects={
                        "dataPoint": series_color_entries([("Net Savings Flow (BDT)", PALETTE["violet"])]),
                        "legend": [{"properties": {"show": lit_bool(False)}}],
                    },
                ),
            ],
        },

        # ===================================================================
        # PAGE 2 — PAR TREND BY REGION (9 Visuals + Executive Banner)
        # ===================================================================
        {
            "name": "ReportSection2",
            "displayName": "2. PAR Trend by Region",
            "ordinal": 1,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": header_banner(
                "p2",
                "Portfolio at Risk (PAR) & Delinquency Trends",
                "90-Day Daily Snapshot · Weighted Risk Rollups · Regional Drill-Down",
                PALETTE["crimson"],
            ) + [
                # Row 1: Region Slicer + 5 Risk KPI Cards
                slicer_visual("p2s1", 14,   68, 198, 92, "FILTER BY REGION",      "dim_branch", "region_name", 150),
                card_visual("p2c0",   224,  68, 198, 92, "PAR1 %",                "PAR1 %",                PALETTE["amber"],     PALETTE["amber_dark"],   22, 200),
                card_visual("p2c1",   434,  68, 198, 92, "PAR30 %",               "PAR30 %",               PALETTE["crimson"],   PALETTE["crimson_dark"], 22, 210),
                card_visual("p2c2",   644,  68, 198, 92, "PAR90 %",               "PAR90 %",               PALETTE["rose_dark"], PALETTE["rose_dark"],    22, 220),
                card_visual("p2c3",   854,  68, 198, 92, "PAR30 WoW (bps)",       "PAR30 WoW (bps)",       PALETTE["violet"],    PALETTE["violet_dark"],  22, 230),
                card_visual("p2c4",   1064, 68, 202, 92, "ACTIVE PORTFOLIO (BDT)", "Active Portfolio (BDT)", PALETTE["blue"],    PALETTE["blue_dark"],    20, 240),

                # Row 2 Left: Multi-Series Regional PAR30 Trend
                make_visual(
                    "p2trend", "lineChart", 14, 172, 786, 264,
                    "Daily PAR30 % Trajectory by Region (90-Day Snapshot Window)",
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
                    objects={
                        "legend": [{"properties": {"show": lit_bool(True), "position": lit_str("Top")}}],
                    },
                ),

                # Row 2 Right: Colorful Treemap — PAR30 Concentration by Region & Area
                make_visual(
                    "p2tree", "treemap", 812, 172, 454, 264,
                    "PAR30 Principal Concentration (Region → Area)",
                    {
                        "Group": [{"queryRef": "dim_branch.region_name", "active": True}],
                        "Details": [{"queryRef": "dim_branch.area_name", "active": True}],
                        "Values": [{"queryRef": "_Measures.PAR30 Principal"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": "region_name"}, "Name": "dim_branch.region_name"},
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": "area_name"}, "Name": "dim_branch.area_name"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "PAR30 Principal"}, "Name": "_Measures.PAR30 Principal"},
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=1500,
                    objects={
                        "labels": [{"properties": {"show": lit_bool(True)}}],
                    },
                ),

                # Row 3: Full-Width Drillable Matrix
                make_visual(
                    "p2tbl", "pivotTable", 14, 448, 1252, 258,
                    "Regional PAR & Delinquency Matrix (Expand Region → Area → Branch)",
                    {
                        "Rows": [
                            {"queryRef": "dim_branch.region_name", "active": True},
                            {"queryRef": "dim_branch.area_name", "active": True},
                            {"queryRef": "dim_branch.branch_name", "active": True},
                        ],
                        "Values": [
                            {"queryRef": "_Measures.Active Loans"},
                            {"queryRef": "_Measures.Active Portfolio (BDT)"},
                            {"queryRef": "_Measures.PAR1 %"},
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
                        for m in ["Active Loans", "Active Portfolio (BDT)", "PAR1 %", "PAR30 Principal", "PAR30 %", "PAR90 %"]
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                ),
            ],
        },

        # ===================================================================
        # PAGE 3 — COLLECTION PERFORMANCE (10 Visuals + Executive Banner)
        # ===================================================================
        {
            "name": "ReportSection3",
            "displayName": "3. Collection Performance",
            "ordinal": 2,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": header_banner(
                "p3",
                "Repayment & Collection Performance",
                "Capped Collection Rate · On-Time Discipline · 3.12M Weekly Instalments",
                PALETTE["emerald_bright"],
            ) + [
                # Row 1: 2 Dropdown Slicers + 4 Collection KPI Cards
                slicer_visual("p3s1", 14,   68, 180, 92, "FILTER BY YEAR",        "dim_date",   "year",        150),
                slicer_visual("p3s2", 206,  68, 200, 92, "FILTER BY REGION",      "dim_branch", "region_name", 160),
                card_visual("p3c1",   418,  68, 203, 92, "TOTAL DUE (BDT)",       "Total Due (BDT)",        PALETTE["blue"],    PALETTE["blue_dark"],    20, 200),
                card_visual("p3c4",   633,  68, 203, 92, "COLLECTED CAPPED (BDT)", "Collected Capped (BDT)", PALETTE["teal"],    PALETTE["cyan_dark"],    20, 210),
                card_visual("p3c2",   848,  68, 203, 92, "COLLECTION RATE %",     "Collection Rate %",      PALETTE["emerald"], PALETTE["emerald_dark"], 22, 220),
                card_visual("p3c3",   1063, 68, 203, 92, "ON-TIME RATE %",        "On-Time Rate %",         PALETTE["violet"],  PALETTE["violet_dark"],  22, 230),

                # Row 2 Left: Dual-Line Chart — Collection vs On-Time Rate
                make_visual(
                    "p3line", "lineChart", 14, 172, 548, 264,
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
                    objects={
                        "dataPoint": series_color_entries([
                            ("Collection Rate %", PALETTE["emerald_bright"]),
                            ("On-Time Rate %", PALETTE["blue_bright"]),
                        ]),
                        "legend": [{"properties": {"show": lit_bool(True), "position": lit_str("Top")}}],
                    },
                ),

                # Row 2 Middle: Grouped Regional Bar Chart — Collection vs On-Time
                make_visual(
                    "p3bar", "clusteredBarChart", 574, 172, 388, 264,
                    "Collection vs On-Time Rate % by Region",
                    {
                        "Category": [{"queryRef": "dim_branch.region_name", "active": True}],
                        "Y": [{"queryRef": "_Measures.Collection Rate %"}, {"queryRef": "_Measures.On-Time Rate %"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": "region_name"}, "Name": "dim_branch.region_name"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Collection Rate %"}, "Name": "_Measures.Collection Rate %"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "On-Time Rate %"}, "Name": "_Measures.On-Time Rate %"},
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                    objects={
                        "dataPoint": series_color_entries([
                            ("Collection Rate %", PALETTE["emerald_bright"]),
                            ("On-Time Rate %", PALETTE["cyan"]),
                        ]),
                        "labels": [{"properties": {"show": lit_bool(True)}}],
                        "legend": [{"properties": {"show": lit_bool(True), "position": lit_str("Top")}}],
                    },
                ),

                # Row 2 Right: Executive KPI Gauge — Collection Rate vs 95% Target
                make_visual(
                    "p3gauge", "gauge", 974, 172, 292, 264,
                    "Collection Rate vs 95% Target",
                    {
                        "Y": [{"queryRef": "_Measures.Collection Rate %"}],
                        "MinValue": [{"queryRef": "_Measures.Gauge Min %"}],
                        "MaxValue": [{"queryRef": "_Measures.Gauge Max %"}],
                        "TargetValue": [{"queryRef": "_Measures.Collection Target %"}],
                    },
                    [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Collection Rate %"}, "Name": "_Measures.Collection Rate %"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Gauge Min %"}, "Name": "_Measures.Gauge Min %"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Gauge Max %"}, "Name": "_Measures.Gauge Max %"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Collection Target %"}, "Name": "_Measures.Collection Target %"},
                    ],
                    [{"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2500,
                    objects={
                        "dataPoint": [{"properties": {"fill": lit_color(PALETTE["emerald_bright"]), "target": lit_color(PALETTE["navy"])}}],
                    },
                ),

                # Row 3: Full-Width Branch Leaderboard Table
                make_visual(
                    "p3tbl", "tableEx", 14, 448, 1252, 258,
                    "Branch Collection & Portfolio Leaderboard",
                    {
                        "Values": [
                            {"queryRef": "dim_branch.region_name"},
                            {"queryRef": "dim_branch.branch_code"},
                            {"queryRef": "dim_branch.branch_name"},
                            {"queryRef": "_Measures.Total Due (BDT)"},
                            {"queryRef": "_Measures.Collected Capped (BDT)"},
                            {"queryRef": "_Measures.Collection Rate %"},
                            {"queryRef": "_Measures.On-Time Rate %"},
                            {"queryRef": "_Measures.Active Portfolio (BDT)"},
                            {"queryRef": "_Measures.PAR30 %"},
                        ]
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": c}, "Name": f"dim_branch.{c}"}
                        for c in ["region_name", "branch_code", "branch_name"]
                    ] + [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in [
                            "Total Due (BDT)",
                            "Collected Capped (BDT)",
                            "Collection Rate %",
                            "On-Time Rate %",
                            "Active Portfolio (BDT)",
                            "PAR30 %",
                        ]
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=3000,
                ),
            ],
        },

        # ===================================================================
        # PAGE 4 — BRANCH DRILL-DOWN (11 Visuals + Executive Banner)
        # ===================================================================
        {
            "name": "ReportSection4",
            "displayName": "4. Branch Drill-Down",
            "ordinal": 3,
            "width": 1280, "height": 720, "displayOption": 1, "config": "{}", "filters": "[]",
            "visualContainers": header_banner(
                "p4",
                "Branch Operational Drill-Down & Risk Diagnostics",
                "Region → Area → Branch Cascade · Alert Threshold Monitoring (PAR30 > 10%)",
                PALETTE["violet"],
            ) + [
                # Row 1: 3 Cascading Dropdown Slicers + 4 Branch KPI Cards
                slicer_visual("p4s1", 14,   68, 164, 92, "REGION",           "dim_branch", "region_name", 150),
                slicer_visual("p4s2", 190,  68, 164, 92, "AREA",             "dim_branch", "area_name",   160),
                slicer_visual("p4s3", 366,  68, 164, 92, "BRANCH CODE",      "dim_branch", "branch_code", 170),
                card_visual("p4c1",   542,  68, 172, 92, "ACTIVE PORTFOLIO", "Active Portfolio (BDT)", PALETTE["blue"],    PALETTE["blue_dark"],    19, 200),
                card_visual("p4c2",   726,  68, 172, 92, "PAR30 %",          "PAR30 %",                PALETTE["crimson"], PALETTE["crimson_dark"], 22, 210),
                card_visual("p4c4",   910,  68, 172, 92, "COLLECTION RATE %", "Collection Rate %",     PALETTE["emerald"], PALETTE["emerald_dark"], 22, 220),
                card_visual("p4c3",   1094, 68, 172, 92, "PAR30 ALERT FLAG", "PAR30 Alert Flag",       PALETTE["amber"],   PALETTE["amber_dark"],   15, 230),

                # Row 2 Left: Crimson Area Chart — Daily PAR30 Trajectory
                make_visual(
                    "p4par", "areaChart", 14, 172, 452, 264,
                    "Branch Daily PAR30 % Trajectory (90d)",
                    {
                        "Category": [{"queryRef": "dim_date.full_date", "active": True}],
                        "Y": [{"queryRef": "_Measures.PAR30 %"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "full_date"}, "Name": "dim_date.full_date"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "PAR30 %"}, "Name": "_Measures.PAR30 %"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=1000,
                    objects={
                        "dataPoint": series_color_entries([("PAR30 %", PALETTE["crimson"])]),
                        "legend": [{"properties": {"show": lit_bool(False)}}],
                    },
                ),

                # Row 2 Middle: Emerald Column Chart — Monthly Collection Rate
                make_visual(
                    "p4coll", "clusteredColumnChart", 478, 172, 432, 264,
                    "Branch Monthly Collection Rate %",
                    {
                        "Category": [{"queryRef": "dim_date.year_month", "active": True}],
                        "Y": [{"queryRef": "_Measures.Collection Rate %"}],
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "d"}}, "Property": "year_month"}, "Name": "dim_date.year_month"},
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": "Collection Rate %"}, "Name": "_Measures.Collection Rate %"},
                    ],
                    [{"Name": "d", "Entity": "dim_date", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2000,
                    objects={
                        "dataPoint": series_color_entries([("Collection Rate %", PALETTE["emerald_bright"])]),
                        "legend": [{"properties": {"show": lit_bool(False)}}],
                    },
                ),

                # Row 2 Right: Semantic Overdue Tail Bar Chart (Excludes Current)
                make_visual(
                    "p4tail", "clusteredBarChart", 922, 172, 344, 264,
                    "Overdue Risk Exposure (DPD 1–90+)",
                    {
                        "Y": [
                            {"queryRef": f"_Measures.{m}"}
                            for m in ["DPD 1-30 (BDT)", "DPD 31-60 (BDT)", "DPD 61-90 (BDT)", "DPD 90+ (BDT)"]
                        ]
                    },
                    [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in ["DPD 1-30 (BDT)", "DPD 31-60 (BDT)", "DPD 61-90 (BDT)", "DPD 90+ (BDT)"]
                    ],
                    [{"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=2500,
                    objects={
                        "dataPoint": series_color_entries([
                            ("DPD 1-30 (BDT)", PALETTE["cyan"]),
                            ("DPD 31-60 (BDT)", PALETTE["amber_bright"]),
                            ("DPD 61-90 (BDT)", PALETTE["orange"]),
                            ("DPD 90+ (BDT)", PALETTE["crimson"]),
                        ]),
                        "labels": [{"properties": {"show": lit_bool(True)}}],
                        "legend": [{"properties": {"show": lit_bool(True), "position": lit_str("Top")}}],
                    },
                ),

                # Row 3: Full-Width Branch Risk Breakdown Table
                make_visual(
                    "p4tbl", "tableEx", 14, 448, 1252, 258,
                    "Branch Risk & Overdue Aging Breakdown",
                    {
                        "Values": [
                            {"queryRef": "dim_branch.region_name"},
                            {"queryRef": "dim_branch.area_name"},
                            {"queryRef": "dim_branch.branch_code"},
                            {"queryRef": "dim_branch.branch_name"},
                            {"queryRef": "_Measures.Active Loans"},
                            {"queryRef": "_Measures.Active Portfolio (BDT)"},
                            {"queryRef": "_Measures.PAR30 %"},
                            {"queryRef": "_Measures.DPD 31-60 (BDT)"},
                            {"queryRef": "_Measures.DPD 61-90 (BDT)"},
                            {"queryRef": "_Measures.DPD 90+ (BDT)"},
                            {"queryRef": "_Measures.PAR30 Alert Flag"},
                        ]
                    },
                    [
                        {"Column": {"Expression": {"SourceRef": {"Source": "b"}}, "Property": c}, "Name": f"dim_branch.{c}"}
                        for c in ["region_name", "area_name", "branch_code", "branch_name"]
                    ] + [
                        {"Measure": {"Expression": {"SourceRef": {"Source": "m"}}, "Property": m}, "Name": f"_Measures.{m}"}
                        for m in [
                            "Active Loans",
                            "Active Portfolio (BDT)",
                            "PAR30 %",
                            "DPD 31-60 (BDT)",
                            "DPD 61-90 (BDT)",
                            "DPD 90+ (BDT)",
                            "PAR30 Alert Flag",
                        ]
                    ],
                    [{"Name": "b", "Entity": "dim_branch", "Type": 0}, {"Name": "m", "Entity": "_Measures", "Type": 0}],
                    tab_order=3000,
                ),
            ],
        },
    ]

    # Copy official BaseTheme JSON so Power BI Desktop resolves SharedResources cleanly
    theme_name = "CY26SU12"
    src_theme = (
        Path(r"C:\Program Files\Microsoft Power BI Desktop\bin\WebView2Resources\minerva\sharedresources\BaseThemes")
        / f"{theme_name}.json"
    )
    dst_theme_dir = rp_dir / "StaticResources" / "SharedResources" / "BaseThemes"
    dst_theme_dir.mkdir(parents=True, exist_ok=True)
    dst_theme = dst_theme_dir / f"{theme_name}.json"
    if src_theme.exists():
        shutil.copyfile(src_theme, dst_theme)

    # Write custom Executive Theme JSON into RegisteredResources
    custom_theme_file = "MicroDW_Executive_Theme.json"
    reg_dir = rp_dir / "StaticResources" / "RegisteredResources"
    reg_dir.mkdir(parents=True, exist_ok=True)
    custom_theme_path = reg_dir / custom_theme_file
    custom_theme_path.write_text(json.dumps(build_executive_theme(), indent=2), encoding="utf-8")

    report_json = {
        "config": json.dumps(
            {
                "version": "5.59",
                "themeCollection": {
                    "baseTheme": {"name": theme_name, "version": "5.59", "type": 2},
                    "customTheme": {"name": custom_theme_file, "version": "5.59", "type": 1},
                },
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
            },
            {
                "resourcePackage": {
                    "disabled": False,
                    "items": [{"name": custom_theme_file, "path": custom_theme_file, "type": 201}],
                    "name": "RegisteredResources",
                    "type": 1,
                }
            },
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
        custom_theme_path,
    ]:
        json.loads(p.read_text(encoding="utf-8"))
        print("OK", p.relative_to(repo_root), f"({p.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
