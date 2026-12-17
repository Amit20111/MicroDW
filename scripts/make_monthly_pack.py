#!/usr/bin/env python3
"""
make_monthly_pack.py - Generate the MicroDW Monthly MIS Excel Pack (.xlsx).

Connects to PostgreSQL using the read-only `report_reader` role (credentials
read from environment / .env) and builds a formatted workbook containing:
  1. Executive Summary  - Regional rollup powered by live Excel SUMIFS formulas
                          + PAR30 threshold conditional formatting
  2. Portfolio Trend    - Monthly KPIs from mart.portfolio_summary (2022-2026)
  3. PAR by Branch      - Latest snapshot PAR & overdue buckets with conditional
                          formatting highlighting branches above PAR30 threshold
  4. Collection Rate    - 12-month (2026) regional collection performance + SUMIFS
  5. Pivot Data         - Flat Excel Table (branch x month) ready for PivotTables

Personal portfolio project on 100% synthetic data.
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

import openpyxl
from openpyxl.formatting.rule import CellIsRule
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.table import Table, TableStyleInfo
import psycopg

PAR_THRESHOLD = 0.10  # 10.0% PAR30 alert threshold

# Styling palette
NAVY = "1B365D"
SLATE = "E8EEF5"
TOTAL_BG = "D9E2EC"
ALERT_BG = "FADBD8"
ALERT_FG = "922B21"
WARN_BG = "FCF3CF"
WARN_FG = "7D6608"

HEADER_FONT = Font(name="Calibri", size=10, bold=True, color="FFFFFF")
HEADER_FILL = PatternFill("solid", fgColor=NAVY)
TITLE_FONT = Font(name="Calibri", size=14, bold=True, color=NAVY)
SUBTITLE_FONT = Font(name="Calibri", size=10, italic=True, color="4A5568")
BOLD_FONT = Font(name="Calibri", size=10, bold=True)
TOTAL_FILL = PatternFill("solid", fgColor=TOTAL_BG)
THIN_SIDE = Side(style="thin", color="CBD5E0")
CELL_BORDER = Border(left=THIN_SIDE, right=THIN_SIDE, top=THIN_SIDE, bottom=THIN_SIDE)
TOTAL_BORDER = Border(top=Side(style="thin", color=NAVY), bottom=Side(style="double", color=NAVY))

FMT_INT = "#,##0"
FMT_AMT = "#,##0.00"
FMT_PCT = "0.00%"


def load_dotenv(env_path: Path) -> None:
    if not env_path.exists():
        return
    for raw in env_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        os.environ.setdefault(k.strip(), v.strip())


def style_header_row(ws, row_idx: int, col_count: int) -> None:
    ws.row_dimensions[row_idx].height = 24
    for col in range(1, col_count + 1):
        c = ws.cell(row=row_idx, column=col)
        c.font = HEADER_FONT
        c.fill = HEADER_FILL
        c.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
        c.border = CELL_BORDER


def autosize_columns(ws, min_width: int = 10, max_width: int = 34) -> None:
    for col_cells in ws.columns:
        col_letter = get_column_letter(col_cells[0].column)
        longest = min_width
        for cell in col_cells:
            val = cell.value
            if val is None or (isinstance(val, str) and val.startswith("=")):
                continue
            longest = max(longest, min(len(str(val)) + 3, max_width))
        ws.column_dimensions[col_letter].width = longest


def connect_db() -> psycopg.Connection:
    host = os.environ.get("PGHOST", "localhost")
    port = int(os.environ.get("PGPORT", os.environ.get("PG_PORT", "5432")))
    dbname = os.environ.get("PGDATABASE", os.environ.get("POSTGRES_DB", "microdw"))
    user = os.environ.get("REPORT_USER", "report_reader")
    password = os.environ.get("REPORT_READER_PASSWORD", "")
    return psycopg.connect(host=host, port=port, dbname=dbname, user=user, password=password)


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    load_dotenv(repo_root / ".env")

    out_dir = Path(os.environ.get("REPORT_OUT_DIR", str(repo_root / "reports")))
    out_dir.mkdir(parents=True, exist_ok=True)

    with connect_db() as conn, conn.cursor() as cur:
        cur.execute("SELECT max(snapshot_date) FROM mart.par_by_branch")
        latest_snap = cur.fetchone()[0]
        if latest_snap is None:
            print("ERROR: mart.par_by_branch is empty. Run ETL first.", file=sys.stderr)
            return 1

        # 1. Portfolio Trend (mart.portfolio_summary)
        cur.execute(
            """
            SELECT year_month, loans_disbursed, principal_disbursed, avg_loan_size,
                   instalments_due, due_amount, collected_capped,
                   collection_rate_pct / 100.0, on_time_rate_pct / 100.0,
                   active_members_end, dropped_members, dropout_rate_pct / 100.0,
                   net_savings_flow, snapshot_date, active_loans,
                   principal_outstanding, par30_pct / 100.0
            FROM mart.portfolio_summary
            ORDER BY month_start
            """
        )
        portfolio_rows = cur.fetchall()

        # 2. PAR by Branch (latest snapshot date)
        cur.execute(
            """
            SELECT branch_code, branch_name, area_name, region_name,
                   active_loans, principal_outstanding,
                   current_principal, dpd_1_30_principal, dpd_31_60_principal,
                   dpd_61_90_principal, dpd_90_plus_principal,
                   par30_principal, par1_pct / 100.0, par30_pct / 100.0,
                   par60_pct / 100.0, par90_pct / 100.0
            FROM mart.par_by_branch
            WHERE snapshot_date = %s
            ORDER BY par30_pct DESC, principal_outstanding DESC
            """,
            (latest_snap,),
        )
        par_rows = cur.fetchall()

        # 3. Collection Rate (12 months of latest snapshot year, by month x region)
        report_year = latest_snap.year
        cur.execute(
            """
            SELECT year_month, region_name,
                   SUM(instalments_due), SUM(due_amount),
                   SUM(collected_capped), SUM(on_time_collected_capped),
                   SUM(collected_capped) / NULLIF(SUM(due_amount), 0),
                   SUM(on_time_collected_capped) / NULLIF(SUM(due_amount), 0)
            FROM mart.collection_rate
            WHERE year = %s
            GROUP BY year_month, region_name
            ORDER BY year_month, region_name
            """,
            (report_year,),
        )
        coll_rows = cur.fetchall()

        # 4. Pivot-ready branch x month flat table (latest year)
        cur.execute(
            """
            SELECT c.year_month, c.region_name, c.area_name, c.branch_code, c.branch_name,
                   c.instalments_due, c.due_amount, c.collected_capped, c.on_time_collected_capped,
                   COALESCE(p.active_loans, 0), COALESCE(p.principal_outstanding, 0),
                   COALESCE(p.par30_principal, 0), COALESCE(p.dpd_90_plus_principal, 0)
            FROM mart.collection_rate c
            LEFT JOIN mart.par_by_branch p
              ON p.branch_key = c.branch_key
             AND p.snapshot_date = %s
            WHERE c.year = %s
            ORDER BY c.year_month, c.region_name, c.branch_code
            """,
            (latest_snap, report_year),
        )
        pivot_rows = cur.fetchall()

        # Distinct sorted regions
        regions = sorted({r[3] for r in par_rows})

    wb = openpyxl.Workbook()

    # =========================================================================
    # Sheet 1: Executive Summary (SUMIFS totals referencing detail sheets)
    # =========================================================================
    ws_exec = wb.active
    ws_exec.title = "Executive Summary"
    ws_exec.views.sheetView[0].showGridLines = True

    ws_exec["A1"] = f"MicroDW Monthly MIS Pack — {latest_snap.strftime('%B %Y')}"
    ws_exec["A1"].font = TITLE_FONT
    ws_exec["A2"] = "Personal portfolio project on 100% synthetic data. Generated via read-only role report_reader."
    ws_exec["A2"].font = SUBTITLE_FONT
    ws_exec["A4"] = "Snapshot Date:"
    ws_exec["A4"].font = BOLD_FONT
    ws_exec["B4"] = latest_snap
    ws_exec["B4"].number_format = "yyyy-mm-dd"
    ws_exec["A5"] = "PAR30 Alert Threshold:"
    ws_exec["A5"].font = BOLD_FONT
    ws_exec["B5"] = PAR_THRESHOLD
    ws_exec["B5"].number_format = FMT_PCT
    ws_exec["B5"].fill = PatternFill("solid", fgColor=WARN_BG)
    ws_exec["B5"].font = Font(name="Calibri", size=10, bold=True, color=WARN_FG)

    par_end_row = 1 + len(par_rows)      # data rows 2..par_end_row on 'PAR by Branch'
    coll_end_row = 1 + len(coll_rows)    # data rows 2..coll_end_row on 'Collection Rate'

    exec_headers = [
        "Region",
        "Active Branches",
        "Active Loans",
        "Principal Outstanding (BDT)",
        "PAR30 Principal (BDT)",
        "PAR30 %",
        f"{report_year} Due (BDT)",
        f"{report_year} Collected (BDT)",
        f"{report_year} Collection Rate %",
        "Branches Above Threshold",
    ]
    start_row = 7
    for idx, h in enumerate(exec_headers, start=1):
        ws_exec.cell(row=start_row, column=idx, value=h)
    style_header_row(ws_exec, start_row, len(exec_headers))

    for i, region in enumerate(regions, start=start_row + 1):
        ws_exec.cell(row=i, column=1, value=region).font = BOLD_FONT
        ws_exec.cell(row=i, column=2, value=f"=COUNTIF('PAR by Branch'!$D$2:$D${par_end_row}, A{i})")
        ws_exec.cell(row=i, column=3, value=f"=SUMIFS('PAR by Branch'!$E$2:$E${par_end_row}, 'PAR by Branch'!$D$2:$D${par_end_row}, A{i})")
        ws_exec.cell(row=i, column=4, value=f"=SUMIFS('PAR by Branch'!$F$2:$F${par_end_row}, 'PAR by Branch'!$D$2:$D${par_end_row}, A{i})")
        ws_exec.cell(row=i, column=5, value=f"=SUMIFS('PAR by Branch'!$L$2:$L${par_end_row}, 'PAR by Branch'!$D$2:$D${par_end_row}, A{i})")
        ws_exec.cell(row=i, column=6, value=f"=IF(D{i}>0, E{i}/D{i}, 0)")
        ws_exec.cell(row=i, column=7, value=f"=SUMIFS('Collection Rate'!$D$2:$D${coll_end_row}, 'Collection Rate'!$B$2:$B${coll_end_row}, A{i})")
        ws_exec.cell(row=i, column=8, value=f"=SUMIFS('Collection Rate'!$E$2:$E${coll_end_row}, 'Collection Rate'!$B$2:$B${coll_end_row}, A{i})")
        ws_exec.cell(row=i, column=9, value=f"=IF(G{i}>0, H{i}/G{i}, 0)")
        ws_exec.cell(row=i, column=10, value=f'=COUNTIFS(\'PAR by Branch\'!$D$2:$D${par_end_row}, A{i}, \'PAR by Branch\'!$N$2:$N${par_end_row}, ">"&$B$5)')

        for col, fmt in [(2, FMT_INT), (3, FMT_INT), (4, FMT_AMT), (5, FMT_AMT),
                         (6, FMT_PCT), (7, FMT_AMT), (8, FMT_AMT), (9, FMT_PCT), (10, FMT_INT)]:
            c = ws_exec.cell(row=i, column=col)
            c.number_format = fmt
            c.border = CELL_BORDER
        ws_exec.cell(row=i, column=1).border = CELL_BORDER

    tot_row = start_row + 1 + len(regions)
    ws_exec.cell(row=tot_row, column=1, value="Total / Portfolio")
    for col in (2, 3, 4, 5, 7, 8, 10):
        col_l = get_column_letter(col)
        ws_exec.cell(row=tot_row, column=col, value=f"=SUM({col_l}{start_row+1}:{col_l}{tot_row-1})")
    ws_exec.cell(row=tot_row, column=6, value=f"=IF(D{tot_row}>0, E{tot_row}/D{tot_row}, 0)")
    ws_exec.cell(row=tot_row, column=9, value=f"=IF(G{tot_row}>0, H{tot_row}/G{tot_row}, 0)")

    for col in range(1, len(exec_headers) + 1):
        c = ws_exec.cell(row=tot_row, column=col)
        c.font = BOLD_FONT
        c.fill = TOTAL_FILL
        c.border = TOTAL_BORDER
    for col, fmt in [(2, FMT_INT), (3, FMT_INT), (4, FMT_AMT), (5, FMT_AMT),
                     (6, FMT_PCT), (7, FMT_AMT), (8, FMT_AMT), (9, FMT_PCT), (10, FMT_INT)]:
        ws_exec.cell(row=tot_row, column=col).number_format = fmt

    alert_fill = PatternFill("solid", fgColor=ALERT_BG)
    alert_font = Font(name="Calibri", size=10, bold=True, color=ALERT_FG)
    ws_exec.conditional_formatting.add(
        f"F{start_row+1}:F{tot_row}",
        CellIsRule(operator="greaterThan", formula=["$B$5"], fill=alert_fill, font=alert_font),
    )
    ws_exec.freeze_panes = "A8"
    autosize_columns(ws_exec, min_width=14)

    # =========================================================================
    # Sheet 2: Portfolio Trend (mart.portfolio_summary)
    # =========================================================================
    ws_port = wb.create_sheet("Portfolio Trend")
    port_headers = [
        "Year-Month", "Loans Disbursed", "Principal Disbursed", "Avg Loan Size",
        "Instalments Due", "Due Amount", "Collected (Capped)",
        "Collection Rate %", "On-Time Rate %", "Active Members (End)",
        "Dropped Members", "Dropout Rate %", "Net Savings Flow",
        "Snapshot Date", "Active Loans", "Principal Outstanding", "PAR30 %",
    ]
    ws_port.append(port_headers)
    style_header_row(ws_port, 1, len(port_headers))
    for r in portfolio_rows:
        ws_port.append(list(r))
    port_fmts = {
        2: FMT_INT, 3: FMT_AMT, 4: FMT_AMT, 5: FMT_INT, 6: FMT_AMT, 7: FMT_AMT,
        8: FMT_PCT, 9: FMT_PCT, 10: FMT_INT, 11: FMT_INT, 12: FMT_PCT,
        13: FMT_AMT, 14: "yyyy-mm-dd", 15: FMT_INT, 16: FMT_AMT, 17: FMT_PCT,
    }
    for row_idx in range(2, len(portfolio_rows) + 2):
        for col, fmt in port_fmts.items():
            ws_port.cell(row=row_idx, column=col).number_format = fmt
    ws_port.freeze_panes = "B2"
    ws_port.auto_filter.ref = f"A1:{get_column_letter(len(port_headers))}{len(portfolio_rows) + 1}"
    autosize_columns(ws_port, min_width=12)

    # =========================================================================
    # Sheet 3: PAR by Branch (conditional formatting above PAR threshold)
    # =========================================================================
    ws_par = wb.create_sheet("PAR by Branch")
    par_headers = [
        "Branch Code", "Branch Name", "Area", "Region",
        "Active Loans", "Principal Outstanding",
        "Current", "DPD 1-30", "DPD 31-60", "DPD 61-90", "DPD 90+",
        "PAR30 Principal", "PAR1 %", "PAR30 %", "PAR60 %", "PAR90 %", "Alert Flag",
    ]
    ws_par.append(par_headers)
    style_header_row(ws_par, 1, len(par_headers))

    for row_idx, r in enumerate(par_rows, start=2):
        ws_par.append(list(r) + [f'=IF(N{row_idx}>\'Executive Summary\'!$B$5,"ABOVE THRESHOLD","OK")'])
        for col in (5,):
            ws_par.cell(row=row_idx, column=col).number_format = FMT_INT
        for col in (6, 7, 8, 9, 10, 11, 12):
            ws_par.cell(row=row_idx, column=col).number_format = FMT_AMT
        for col in (13, 14, 15, 16):
            ws_par.cell(row=row_idx, column=col).number_format = FMT_PCT

    # Weighted total row
    par_tot = par_end_row + 1
    ws_par.cell(row=par_tot, column=1, value="TOTAL")
    for col in (5, 6, 7, 8, 9, 10, 11, 12):
        cl = get_column_letter(col)
        ws_par.cell(row=par_tot, column=col, value=f"=SUM({cl}2:{cl}{par_end_row})")
    ws_par.cell(row=par_tot, column=14, value=f"=IF(F{par_tot}>0, L{par_tot}/F{par_tot}, 0)")
    ws_par.cell(row=par_tot, column=16, value=f"=IF(F{par_tot}>0, K{par_tot}/F{par_tot}, 0)")
    for col in range(1, len(par_headers) + 1):
        c = ws_par.cell(row=par_tot, column=col)
        c.font = BOLD_FONT
        c.fill = TOTAL_FILL
        c.border = TOTAL_BORDER
    ws_par.cell(row=par_tot, column=5).number_format = FMT_INT
    for col in (6, 7, 8, 9, 10, 11, 12):
        ws_par.cell(row=par_tot, column=col).number_format = FMT_AMT
    ws_par.cell(row=par_tot, column=14).number_format = FMT_PCT
    ws_par.cell(row=par_tot, column=16).number_format = FMT_PCT

    # Conditional formatting: highlight PAR30 % > threshold (col N) and Alert Flag (col Q)
    ws_par.conditional_formatting.add(
        f"N2:N{par_end_row}",
        CellIsRule(operator="greaterThan", formula=["'Executive Summary'!$B$5"], fill=alert_fill, font=alert_font),
    )
    ws_par.conditional_formatting.add(
        f"Q2:Q{par_end_row}",
        CellIsRule(operator="equal", formula=['"ABOVE THRESHOLD"'], fill=alert_fill, font=alert_font),
    )
    ws_par.freeze_panes = "E2"
    ws_par.auto_filter.ref = f"A1:Q{par_end_row}"
    autosize_columns(ws_par, min_width=12)

    # =========================================================================
    # Sheet 4: Collection Rate (12-month regional table + SUMIFS summary)
    # =========================================================================
    ws_coll = wb.create_sheet("Collection Rate")
    coll_headers = [
        "Year-Month", "Region", "Instalments Due", "Due Amount",
        "Collected (Capped)", "On-Time Collected", "Collection Rate %", "On-Time Rate %",
    ]
    ws_coll.append(coll_headers)
    style_header_row(ws_coll, 1, len(coll_headers))
    for row_idx, r in enumerate(coll_rows, start=2):
        ws_coll.append(list(r))
        ws_coll.cell(row=row_idx, column=3).number_format = FMT_INT
        for col in (4, 5, 6):
            ws_coll.cell(row=row_idx, column=col).number_format = FMT_AMT
        for col in (7, 8):
            ws_coll.cell(row=row_idx, column=col).number_format = FMT_PCT

    coll_tot = coll_end_row + 1
    ws_coll.cell(row=coll_tot, column=1, value=f"TOTAL {report_year}")
    for col in (3, 4, 5, 6):
        cl = get_column_letter(col)
        ws_coll.cell(row=coll_tot, column=col, value=f"=SUM({cl}2:{cl}{coll_end_row})")
    ws_coll.cell(row=coll_tot, column=7, value=f"=IF(D{coll_tot}>0, E{coll_tot}/D{coll_tot}, 0)")
    ws_coll.cell(row=coll_tot, column=8, value=f"=IF(D{coll_tot}>0, F{coll_tot}/D{coll_tot}, 0)")
    for col in range(1, len(coll_headers) + 1):
        c = ws_coll.cell(row=coll_tot, column=col)
        c.font = BOLD_FONT
        c.fill = TOTAL_FILL
        c.border = TOTAL_BORDER
    ws_coll.cell(row=coll_tot, column=3).number_format = FMT_INT
    for col in (4, 5, 6):
        ws_coll.cell(row=coll_tot, column=col).number_format = FMT_AMT
    for col in (7, 8):
        ws_coll.cell(row=coll_tot, column=col).number_format = FMT_PCT

    ws_coll.freeze_panes = "C2"
    ws_coll.auto_filter.ref = f"A1:H{coll_end_row}"
    autosize_columns(ws_coll, min_width=13)

    # =========================================================================
    # Sheet 5: Pivot Data (flat Excel Table ready for PivotTables)
    # =========================================================================
    ws_piv = wb.create_sheet("Pivot Data")
    piv_headers = [
        "YearMonth", "Region", "Area", "BranchCode", "BranchName",
        "InstalmentsDue", "DueAmount", "CollectedCapped", "OnTimeCollected",
        "ActiveLoansLatest", "PrincipalOutstandingLatest",
        "PAR30PrincipalLatest", "DPD90PlusLatest",
    ]
    ws_piv.append(piv_headers)
    style_header_row(ws_piv, 1, len(piv_headers))
    for r in pivot_rows:
        ws_piv.append(list(r))
    for row_idx in range(2, len(pivot_rows) + 2):
        for col in (6, 10):
            ws_piv.cell(row=row_idx, column=col).number_format = FMT_INT
        for col in (7, 8, 9, 11, 12, 13):
            ws_piv.cell(row=row_idx, column=col).number_format = FMT_AMT

    piv_ref = f"A1:{get_column_letter(len(piv_headers))}{len(pivot_rows) + 1}"
    tbl = Table(displayName="MicroDW_PivotData", ref=piv_ref)
    tbl.tableStyleInfo = TableStyleInfo(
        name="TableStyleMedium9", showFirstColumn=False, showLastColumn=False,
        showRowStripes=True, showColumnStripes=False,
    )
    ws_piv.add_table(tbl)
    ws_piv.freeze_panes = "A2"
    autosize_columns(ws_piv, min_width=13)

    out_file = out_dir / f"MicroDW_Monthly_MIS_Pack_{latest_snap.strftime('%Y_%m')}.xlsx"
    wb.save(out_file)

    above_cnt = sum(1 for r in par_rows if r[13] is not None and float(r[13]) > PAR_THRESHOLD)
    print(f"Saved: {out_file}")
    print(f"Snapshot date: {latest_snap} | Report year: {report_year}")
    print(
        f"Sheets: {', '.join(wb.sheetnames)} | "
        f"Portfolio rows={len(portfolio_rows)}, PAR branches={len(par_rows)} "
        f"(above {PAR_THRESHOLD*100:.0f}% PAR30: {above_cnt}), "
        f"Collection rows={len(coll_rows)}, Pivot rows={len(pivot_rows)}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
