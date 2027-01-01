#!/usr/bin/env python3
"""
MicroDW Read-Only Analytics REST API (FastAPI + PostgreSQL 16).

Connects exclusively via the least-privilege `report_reader` role so no
endpoint can mutate warehouse state or access raw PII (`core.dim_member`).
Auto-generates OpenAPI / Swagger UI at `/docs` and ReDoc at `/redoc`.
"""

from __future__ import annotations

import os
from datetime import date
from pathlib import Path
from typing import Optional

from fastapi import FastAPI, HTTPException, Query
from pydantic import BaseModel
import psycopg
from psycopg.rows import dict_row


def _load_dotenv() -> None:
    env_path = Path(__file__).resolve().parents[2] / ".env"
    if not env_path.exists():
        return
    for raw in env_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))


_load_dotenv()


def get_conn() -> psycopg.Connection:
    host = os.environ.get("PGHOST", "localhost")
    port = int(os.environ.get("PGPORT", os.environ.get("PG_PORT", "5433")))
    dbname = os.environ.get("PGDATABASE", os.environ.get("POSTGRES_DB", "microdw"))
    user = os.environ.get("REPORT_USER", "report_reader")
    password = os.environ.get("REPORT_READER_PASSWORD", "")
    return psycopg.connect(
        host=host,
        port=port,
        dbname=dbname,
        user=user,
        password=password,
        row_factory=dict_row,
        connect_timeout=5,
    )


class HealthResponse(BaseModel):
    status: str
    database: str
    role: str
    latest_snapshot_date: Optional[date]


class PortfolioSummaryRow(BaseModel):
    year_month: str
    loans_disbursed: int
    principal_disbursed: float
    due_amount: float
    collected_capped: float
    collection_rate_pct: Optional[float]
    on_time_rate_pct: Optional[float]
    dropout_rate_pct: Optional[float]
    net_savings_flow: float
    active_loans: Optional[int]
    principal_outstanding: Optional[float]
    par30_pct: Optional[float]


class RegionalParRow(BaseModel):
    snapshot_date: date
    region_name: str
    active_loans: int
    principal_outstanding: float
    par30_principal: float
    par90_principal: float
    par30_pct: Optional[float]
    par90_pct: Optional[float]


class BranchParRow(BaseModel):
    snapshot_date: date
    branch_code: str
    branch_name: str
    area_name: str
    region_name: str
    active_loans: int
    principal_outstanding: float
    par30_principal: float
    par30_pct: Optional[float]
    par90_pct: Optional[float]


class CollectionRow(BaseModel):
    year: int
    region_name: str
    instalments_due: int
    due_amount: float
    collected_capped: float
    collection_rate_pct: Optional[float]
    on_time_rate_pct: Optional[float]


class MemberSummaryRow(BaseModel):
    status: str
    gender: Optional[str]
    member_count: int


class EarlyWarningRow(BaseModel):
    snapshot_date: date
    branch_code: str
    branch_name: str
    area_name: str
    region_name: str
    active_loans: int
    principal_outstanding: float
    par30_pct: Optional[float]
    par30_wow_bps: Optional[float]
    chronic_late_borrowers: int
    net_savings_30d: float
    wow_spike_flag: bool
    savings_outflow_flag: bool
    risk_score: int
    risk_tier: str


app = FastAPI(
    title="MicroDW Analytics API",
    version="1.0.0",
    description=(
        "Read-only REST API over MicroDW PostgreSQL 16 reporting marts "
        "(`report_reader` role — zero write access, zero raw PII)."
    ),
)


@app.get("/health", response_model=HealthResponse, tags=["System"])
def health() -> HealthResponse:
    try:
        with get_conn() as conn, conn.cursor() as cur:
            cur.execute(
                "SELECT current_database() AS db, current_user AS role, "
                "(SELECT max(snapshot_date) FROM mart.v_par_by_branch) AS snap"
            )
            row = cur.fetchone()
            return HealthResponse(
                status="ok",
                database=row["db"],
                role=row["role"],
                latest_snapshot_date=row["snap"],
            )
    except Exception as exc:
        raise HTTPException(status_code=503, detail=f"Database unavailable: {exc}") from exc


@app.get("/api/v1/portfolio/summary", response_model=list[PortfolioSummaryRow], tags=["Portfolio"])
def portfolio_summary(months: int = Query(12, ge=1, le=72)) -> list[PortfolioSummaryRow]:
    sql = """
        SELECT year_month, loans_disbursed, principal_disbursed, due_amount,
               collected_capped, collection_rate_pct, on_time_rate_pct,
               dropout_rate_pct, net_savings_flow, active_loans,
               principal_outstanding, par30_pct
        FROM (
            SELECT * FROM mart.v_portfolio_summary
            ORDER BY month_start DESC
            LIMIT %s
        ) t
        ORDER BY month_start ASC
    """
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(sql, (months,))
        return [PortfolioSummaryRow(**r) for r in cur.fetchall()]


@app.get("/api/v1/par/regions", response_model=list[RegionalParRow], tags=["Portfolio at Risk"])
def par_by_region(snapshot_date: Optional[date] = None) -> list[RegionalParRow]:
    sql = """
        SELECT snapshot_date, region_name, active_loans, principal_outstanding,
               par30_principal, par90_principal, par30_pct, par90_pct
        FROM mart.v_par_by_region_daily
        WHERE snapshot_date = COALESCE(%s, (SELECT max(snapshot_date) FROM mart.v_par_by_region_daily))
        ORDER BY par30_pct DESC NULLS LAST, region_name
    """
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(sql, (snapshot_date,))
        return [RegionalParRow(**r) for r in cur.fetchall()]


@app.get("/api/v1/par/branches", response_model=list[BranchParRow], tags=["Portfolio at Risk"])
def par_by_branch(
    region: Optional[str] = Query(None, description="Filter by region name (e.g. Padma)"),
    min_par30: float = Query(0.0, ge=0.0, le=100.0, description="Minimum PAR30 % threshold"),
    limit: int = Query(25, ge=1, le=500),
) -> list[BranchParRow]:
    sql = """
        SELECT snapshot_date, branch_code, branch_name, area_name, region_name,
               active_loans, principal_outstanding, par30_principal, par30_pct, par90_pct
        FROM mart.v_par_by_branch
        WHERE snapshot_date = (SELECT max(snapshot_date) FROM mart.v_par_by_branch)
          AND (%s::text IS NULL OR region_name = %s::text)
          AND COALESCE(par30_pct, 0) >= %s
        ORDER BY par30_pct DESC NULLS LAST, principal_outstanding DESC
        LIMIT %s
    """
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(sql, (region, region, min_par30, limit))
        return [BranchParRow(**r) for r in cur.fetchall()]


@app.get("/api/v1/collections", response_model=list[CollectionRow], tags=["Collections"])
def collection_performance(
    year: Optional[int] = Query(None, ge=2022, le=2030),
    region: Optional[str] = Query(None),
) -> list[CollectionRow]:
    sql = """
        SELECT year, region_name,
               SUM(instalments_due)::bigint AS instalments_due,
               SUM(due_amount)::double precision AS due_amount,
               SUM(collected_capped)::double precision AS collected_capped,
               ROUND(100.0 * SUM(collected_capped) / NULLIF(SUM(due_amount), 0), 2)::double precision AS collection_rate_pct,
               ROUND(100.0 * SUM(on_time_collected_capped) / NULLIF(SUM(due_amount), 0), 2)::double precision AS on_time_rate_pct
        FROM mart.v_collection_rate
        WHERE year = COALESCE(%s, (SELECT max(year) FROM mart.v_collection_rate))
          AND (%s::text IS NULL OR region_name = %s::text)
        GROUP BY year, region_name
        ORDER BY collection_rate_pct DESC NULLS LAST, region_name
    """
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(sql, (year, region, region))
        return [CollectionRow(**r) for r in cur.fetchall()]


@app.get("/api/v1/members/summary", response_model=list[MemberSummaryRow], tags=["Members (Masked)"])
def members_summary() -> list[MemberSummaryRow]:
    sql = """
        SELECT COALESCE(status, 'UNKNOWN') AS status,
               gender,
               COUNT(*)::bigint AS member_count
        FROM core.v_dim_member_masked
        WHERE is_current AND member_key > 0
        GROUP BY COALESCE(status, 'UNKNOWN'), gender
        ORDER BY member_count DESC
    """
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(sql)
        return [MemberSummaryRow(**r) for r in cur.fetchall()]


@app.get("/api/v1/risk/early-warning", response_model=list[EarlyWarningRow], tags=["Early Warning Risk"])
def early_warning_signals(
    risk_tier: Optional[str] = Query(None, pattern="^(HIGH|MEDIUM|LOW)$"),
    region: Optional[str] = Query(None),
    limit: int = Query(25, ge=1, le=500),
) -> list[EarlyWarningRow]:
    sql = """
        SELECT snapshot_date, branch_code, branch_name, area_name, region_name,
               active_loans, principal_outstanding, par30_pct, par30_wow_bps,
               chronic_late_borrowers, net_savings_30d, wow_spike_flag,
               savings_outflow_flag, risk_score, risk_tier
        FROM mart.v_early_warning_signals
        WHERE (%s::text IS NULL OR risk_tier = %s::text)
          AND (%s::text IS NULL OR region_name = %s::text)
        ORDER BY risk_score DESC, par30_pct DESC NULLS LAST
        LIMIT %s
    """
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute(sql, (risk_tier, risk_tier, region, region, limit))
        return [EarlyWarningRow(**r) for r in cur.fetchall()]
