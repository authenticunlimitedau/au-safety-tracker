#!/usr/bin/env python3
"""
public_safety_beacon_tracker.py — SQLite WAL telemetry & billing ledger.
Strict SOS non-billable carve-out: billable_flag = 0 whenever status_flag == 'SOS'.
"""
from __future__ import annotations

import argparse
import csv
import io
import json
import sqlite3
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List

DEFAULT_DB = str(Path.home() / "omni_safety_suite" / "data" / "safety_telemetry.db")

PAID_PLANS = [
    ("FIELD_BASIC", 49.0, 1000, 0.02),
    ("FACILITY_PRO", 199.0, 10000, 0.01),
    ("AGENCY_SLA", 599.0, 50000, 0.005),
]


def utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def open_db(db_path: str | Path = DEFAULT_DB) -> sqlite3.Connection:
    p = Path(db_path)
    p.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(p))
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA foreign_keys=ON;")
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS paid_plans (
            plan_id TEXT PRIMARY KEY,
            monthly_usd REAL NOT NULL,
            included_fixes INTEGER NOT NULL,
            overage_per_fix_usd REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS paid_beacons (
            beacon_id TEXT PRIMARY KEY,
            org_id TEXT NOT NULL,
            plan_id TEXT NOT NULL REFERENCES paid_plans(plan_id),
            label TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS telemetry_fixes (
            fix_id INTEGER PRIMARY KEY AUTOINCREMENT,
            beacon_id TEXT NOT NULL REFERENCES paid_beacons(beacon_id),
            lat REAL NOT NULL,
            lon REAL NOT NULL,
            status_flag TEXT NOT NULL,
            billable_flag INTEGER NOT NULL,
            recorded_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS usage_ledger (
            ledger_id INTEGER PRIMARY KEY AUTOINCREMENT,
            org_id TEXT NOT NULL,
            beacon_id TEXT NOT NULL,
            fix_id INTEGER NOT NULL REFERENCES telemetry_fixes(fix_id),
            billable_flag INTEGER NOT NULL,
            unit_cost_usd REAL NOT NULL,
            recorded_at TEXT NOT NULL
        );
        """
    )
    conn.executemany(
        "INSERT OR IGNORE INTO paid_plans(plan_id, monthly_usd, included_fixes, overage_per_fix_usd) VALUES (?, ?, ?, ?)",
        PAID_PLANS,
    )
    conn.commit()
    return conn


def register_beacon(conn: sqlite3.Connection, beacon_id: str, org_id: str, plan_id: str, label: str) -> None:
    conn.execute(
        "INSERT OR REPLACE INTO paid_beacons(beacon_id, org_id, plan_id, label) VALUES (?, ?, ?, ?)",
        (beacon_id, org_id, plan_id, label),
    )
    conn.commit()


def record_fix(conn: sqlite3.Connection, beacon_id: str, lat: float, lon: float, status_flag: str = "OK") -> int:
    if not (-90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
        raise ValueError("Coordinates out of bounds")
    row = conn.execute(
        "SELECT b.org_id, p.overage_per_fix_usd FROM paid_beacons b JOIN paid_plans p ON b.plan_id = p.plan_id WHERE b.beacon_id = ?",
        (beacon_id,),
    ).fetchone()
    if row is None:
        raise ValueError(f"Unknown beacon_id: {beacon_id}")
    status_norm = status_flag.strip().upper()
    # Non-negotiable SOS non-billable carve-out:
    billable_flag = 0 if status_norm == "SOS" else 1
    ts = utc_now()
    cur = conn.execute(
        "INSERT INTO telemetry_fixes(beacon_id, lat, lon, status_flag, billable_flag, recorded_at) VALUES (?, ?, ?, ?, ?, ?)",
        (beacon_id, lat, lon, status_norm, billable_flag, ts),
    )
    fix_id = int(cur.lastrowid)
    unit_cost = 0.0 if billable_flag == 0 else float(row["overage_per_fix_usd"])
    conn.execute(
        "INSERT INTO usage_ledger(org_id, beacon_id, fix_id, billable_flag, unit_cost_usd, recorded_at) VALUES (?, ?, ?, ?, ?, ?)",
        (row["org_id"], beacon_id, fix_id, billable_flag, unit_cost, ts),
    )
    conn.commit()
    return fix_id


def invoice_csv(conn: sqlite3.Connection) -> str:
    rows = conn.execute(
        """
        SELECT b.org_id, b.plan_id, p.monthly_usd, p.included_fixes, p.overage_per_fix_usd,
               COUNT(l.ledger_id) AS total_fixes,
               COALESCE(SUM(l.billable_flag), 0) AS billable_fixes
        FROM paid_beacons b
        JOIN paid_plans p ON b.plan_id = p.plan_id
        LEFT JOIN usage_ledger l ON b.beacon_id = l.beacon_id
        GROUP BY b.org_id, b.plan_id
        """
    ).fetchall()
    buf = io.StringIO()
    w = csv.writer(buf)
    w.writerow(["org_id", "plan_id", "monthly_usd", "total_fixes", "billable_fixes", "sos_exempt_fixes", "overage_usd", "total_usd"])
    for r in rows:
        total_fixes = int(r["total_fixes"])
        billable = int(r["billable_fixes"])
        sos_exempt = total_fixes - billable
        overage_count = max(0, billable - int(r["included_fixes"]))
        overage_usd = round(overage_count * float(r["overage_per_fix_usd"]), 4)
        total_usd = round(float(r["monthly_usd"]) + overage_usd, 2)
        w.writerow([r["org_id"], r["plan_id"], r["monthly_usd"], total_fixes, billable, sos_exempt, overage_usd, total_usd])
    return buf.getvalue()


def export_geojson(conn: sqlite3.Connection) -> Dict[str, Any]:
    rows = conn.execute(
        """
        SELECT f.fix_id, f.beacon_id, b.label, f.lat, f.lon, f.status_flag, f.billable_flag, f.recorded_at
        FROM telemetry_fixes f
        JOIN paid_beacons b ON f.beacon_id = b.beacon_id
        ORDER BY f.fix_id DESC LIMIT 200
        """
    ).fetchall()
    features: List[Dict[str, Any]] = [
        {
            "type": "Feature",
            "geometry": {"type": "Point", "coordinates": [float(r["lon"]), float(r["lat"])]},
            "properties": {
                "fix_id": int(r["fix_id"]),
                "beacon_id": r["beacon_id"],
                "label": r["label"],
                "status_flag": r["status_flag"],
                "billable_flag": int(r["billable_flag"]),
                "recorded_at": r["recorded_at"],
            },
        }
        for r in rows
    ]
    return {"type": "FeatureCollection", "features": features}


def run_self_test() -> int:
    with tempfile.TemporaryDirectory() as td:
        conn = open_db(Path(td) / "test.db")
        mode = conn.execute("PRAGMA journal_mode;").fetchone()[0]
        assert str(mode).lower() == "wal"
        plans = {r["plan_id"]: (r["monthly_usd"], r["included_fixes"], r["overage_per_fix_usd"]) for r in conn.execute("SELECT * FROM paid_plans")}
        assert plans["FIELD_BASIC"] == (49.0, 1000, 0.02)
        assert plans["FACILITY_PRO"] == (199.0, 10000, 0.01)
        assert plans["AGENCY_SLA"] == (599.0, 50000, 0.005)

        register_beacon(conn, "PSB-01", "ORG-AU", "FIELD_BASIC", "Ridgeway Unit 1")
        f1 = record_fix(conn, "PSB-01", 36.6762, -79.8595, "OK")
        f2 = record_fix(conn, "PSB-01", 36.6800, -79.8600, "SOS")
        r1 = conn.execute("SELECT billable_flag FROM telemetry_fixes WHERE fix_id=?", (f1,)).fetchone()
        r2 = conn.execute("SELECT billable_flag FROM telemetry_fixes WHERE fix_id=?", (f2,)).fetchone()
        assert int(r1["billable_flag"]) == 1
        assert int(r2["billable_flag"]) == 0  # SOS non-billable carve-out

        inv = invoice_csv(conn)
        assert "ORG-AU,FIELD_BASIC,49.0,2,1,1," in inv
        gj = export_geojson(conn)
        assert gj["type"] == "FeatureCollection" and len(gj["features"]) == 2
        conn.close()
    print("[PASS] public_safety_beacon_tracker.py self-test (SQLite WAL + SOS carve-out)")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description="Public Safety Beacon Tracker (SQLite WAL)")
    p.add_argument("--db", default=DEFAULT_DB)
    p.add_argument("--self-test", action="store_true")
    sub = p.add_subparsers(dest="cmd")

    reg = sub.add_parser("register")
    reg.add_argument("beacon_id")
    reg.add_argument("org_id")
    reg.add_argument("plan_id", choices=["FIELD_BASIC", "FACILITY_PRO", "AGENCY_SLA"])
    reg.add_argument("label")

    fix = sub.add_parser("fix")
    fix.add_argument("beacon_id")
    fix.add_argument("lat", type=float)
    fix.add_argument("lon", type=float)
    fix.add_argument("--status", default="OK")

    sub.add_parser("invoice-csv")
    sub.add_parser("export-geojson")

    args = p.parse_args()
    if args.self_test:
        return run_self_test()
    conn = open_db(args.db)
    try:
        if args.cmd == "register":
            register_beacon(conn, args.beacon_id, args.org_id, args.plan_id, args.label)
        elif args.cmd == "fix":
            fid = record_fix(conn, args.beacon_id, args.lat, args.lon, args.status)
            print(f"Recorded fix {fid}")
        elif args.cmd == "invoice-csv":
            print(invoice_csv(conn), end="")
        elif args.cmd == "export-geojson":
            print(json.dumps(export_geojson(conn), indent=2))
        else:
            p.print_help()
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
