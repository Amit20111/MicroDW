"""Integration tests for the MicroDW Read-Only FastAPI Analytics API."""

from __future__ import annotations

import sys
from pathlib import Path

from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend" / "api"))
from main import app  # noqa: E402

client = TestClient(app)


def test_health_endpoint() -> None:
    r = client.get("/health")
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["status"] == "ok"
    assert body["role"] == "report_reader"
    assert body["latest_snapshot_date"] is not None


def test_portfolio_summary() -> None:
    r = client.get("/api/v1/portfolio/summary?months=6")
    assert r.status_code == 200, r.text
    rows = r.json()
    assert 1 <= len(rows) <= 6
    assert "year_month" in rows[0]


def test_par_regions_and_branches() -> None:
    r_reg = client.get("/api/v1/par/regions")
    assert r_reg.status_code == 200, r_reg.text
    regions = r_reg.json()
    assert len(regions) >= 1

    r_br = client.get("/api/v1/par/branches?region=Padma&min_par30=0&limit=10")
    assert r_br.status_code == 200, r_br.text
    branches = r_br.json()
    assert len(branches) >= 1
    assert all(b["region_name"] == "Padma" for b in branches)


def test_collections_and_masked_members() -> None:
    r_coll = client.get("/api/v1/collections")
    assert r_coll.status_code == 200, r_coll.text
    assert len(r_coll.json()) >= 1

    r_mem = client.get("/api/v1/members/summary")
    assert r_mem.status_code == 200, r_mem.text
    assert sum(row["member_count"] for row in r_mem.json()) > 0


def test_early_warning_risk_endpoint() -> None:
    r = client.get("/api/v1/risk/early-warning?limit=10")
    assert r.status_code == 200, r.text
    rows = r.json()
    assert len(rows) >= 1
    assert rows[0]["risk_tier"] in {"HIGH", "MEDIUM", "LOW"}
    assert 0 <= rows[0]["risk_score"] <= 100
