#!/usr/bin/env python3
"""
public_safety_beacon_tracker.py
SQLite WAL telemetry & metered billing ledger for authorized public-safety
beacons (`~/omni_safety_suite/data/safety_telemetry.db`).

Paid Plans:
  - FIELD_BASIC  : $49.00/mo  |  1,000 included fixes | $0.020 overage/fix
  - FACILITY_PRO : $199.00/mo | 10,000 included fixes | $0.010 overage/fix
  - AGENCY_SLA   : $599.00/mo | 50,000 included fixes | $0.005 overage/fix

Emergency Safety Rule:
  - Any fix with status_flag == 'SOS' (case-insensitive) logs billable_flag = 0
    in `usage_ledger`. SOS alerts are NEVER billed.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import io
import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

DEFAULT_DB = str(Path.home() / "omni_safety_suite" / "data" / "safety_telemetry.db")

SEED_PLANS: Tuple[Tuple[str, float, int, float], ...] = (
    ("FIELD_BASIC", 49.0, 1000, 0.02),
    ("FACILITY_PRO", 199.0, 10000, 0.01),
    ("AGENCY_SLA", 599.0, 50000, 0.005),
)


def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def connect_db(db_path: Path) -> sqlite3.Connection:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path), timeout=15.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA foreign_keys=ON;")
    return conn


def init_db(db_path: Path) -> None:
    with connect_db(db_path) as conn:
        conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS paid_plans (
                plan_code TEXT PRIMARY KEY,
                monthly_base_usd REAL NOT NULL,
                included_fixes INTEGER NOT NULL,
                overage_usd_per_fix REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS paid_beacons (
                beacon_id TEXT PRIMARY KEY,
                plan_code TEXT NOT NULL REFERENCES paid_plans(plan_code),
                org_name TEXT NOT NULL DEFAULT 'Default Facility',
                active INTEGER NOT NULL DEFAULT 1,
                created_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS telemetry_fixes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                beacon_id TEXT NOT NULL,
                lat REAL NOT NULL,
                lon REAL NOT NULL,
                alt_m REAL,
                source TEXT NOT NULL DEFAULT 'meshtastic',
                status_flag TEXT NOT NULL DEFAULT 'OK',
                recorded_at TEXT NOT NULL,
                raw_note TEXT NOT NULL DEFAULT ''
            );

            CREATE TABLE IF NOT EXISTS usage_ledger (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                fix_id INTEGER NOT NULL REFERENCES telemetry_fixes(id),
                beacon_id TEXT NOT NULL,
                billing_month TEXT NOT NULL,
                status_flag TEXT NOT NULL,
                billable_flag INTEGER NOT NULL,
                recorded_at TEXT NOT NULL
            );
            """
        )
        conn.executemany(
            """
            INSERT OR IGNORE INTO paid_plans (plan_code, monthly_base_usd, included_fixes, overage_usd_per_fix)
            VALUES (?, ?, ?, ?);
            """,
            SEED_PLANS,
        )
        conn.commit()


def register_beacon(db_path: Path, beacon_id: str, plan_code: str, org_name: str = "Default Facility") -> None:
    init_db(db_path)
    with connect_db(db_path) as conn:
        conn.execute(
            """
            INSERT INTO paid_beacons (beacon_id, plan_code, org_name, active, created_at)
            VALUES (?, ?, ?, 1, ?)
            ON CONFLICT(beacon_id) DO UPDATE SET
                plan_code = excluded.plan_code,
                org_name = excluded.org_name,
                active = 1;
            """,
            (beacon_id, plan_code.upper(), org_name, utc_now_iso()),
        )
        conn.commit()


def log_fix(
    db_path: Path,
    beacon_id: str,
    lat: float,
    lon: float,
    alt_m: Optional[float] = None,
    source: str = "meshtastic",
    status_flag: str = "OK",
    raw_note: str = "",
    recorded_at: Optional[str] = None,
) -> Dict[str, Any]:
    init_db(db_path)
    ts = recorded_at or utc_now_iso()
    norm_status = status_flag.strip().upper() or "OK"
    billing_month = ts[:7]
    # SOS non-billable carve-out: emergency alerts are NEVER billed.
    billable_flag = 0 if norm_status == "SOS" else 1

    with connect_db(db_path) as conn:
        cur = conn.execute(
            """
            INSERT INTO telemetry_fixes (beacon_id, lat, lon, alt_m, source, status_flag, recorded_at, raw_note)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            (beacon_id, lat, lon, alt_m, source, norm_status, ts, raw_note),
        )
        fix_id = int(cur.lastrowid)
        conn.execute(
            """
            INSERT INTO usage_ledger (fix_id, beacon_id, billing_month, status_flag, billable_flag, recorded_at)
            VALUES (?, ?, ?, ?, ?, ?);
            """,
            (fix_id, beacon_id, billing_month, norm_status, billable_flag, ts),
        )
        conn.commit()

    return {
        "fix_id": fix_id,
        "beacon_id": beacon_id,
        "billing_month": billing_month,
        "status_flag": norm_status,
        "billable_flag": billable_flag,
        "recorded_at": ts,
    }


def generate_invoice_rows(db_path: Path, billing_month: str) -> List[Dict[str, Any]]:
    init_db(db_path)
    rows: List[Dict[str, Any]] = []
    with connect_db(db_path) as conn:
        beacons = conn.execute(
            """
            SELECT b.beacon_id, b.org_name, b.plan_code,
                   p.monthly_base_usd, p.included_fixes, p.overage_usd_per_fix
            FROM paid_beacons b
            JOIN paid_plans p ON p.plan_code = b.plan_code
            ORDER BY b.beacon_id;
            """
        ).fetchall()
        for b in beacons:
            agg = conn.execute(
                """
                SELECT
                    COALESCE(SUM(billable_flag), 0) AS billable_fixes,
                    COALESCE(SUM(CASE WHEN UPPER(status_flag) = 'SOS' THEN 1 ELSE 0 END), 0) AS sos_exempt_fixes,
                    COUNT(*) AS total_fixes
                FROM usage_ledger
                WHERE beacon_id = ? AND billing_month = ?;
                """,
                (b["beacon_id"], billing_month),
            ).fetchone()
            billable = int(agg["billable_fixes"])
            sos_exempt = int(agg["sos_exempt_fixes"])
            total = int(agg["total_fixes"])
            included = int(b["included_fixes"])
            overage_fixes = max(0, billable - included)
            base_usd = float(b["monthly_base_usd"])
            overage_usd = overage_fixes * float(b["overage_usd_per_fix"])
            rows.append({
                "billing_month": billing_month,
                "beacon_id": b["beacon_id"],
                "org_name": b["org_name"],
                "plan_code": b["plan_code"],
                "total_fixes": total,
                "sos_exempt_fixes": sos_exempt,
                "billable_fixes": billable,
                "included_fixes": included,
                "overage_fixes": overage_fixes,
                "base_usd": f"{base_usd:.2f}",
                "overage_usd": f"{overage_usd:.2f}",
                "total_usd": f"{base_usd + overage_usd:.2f}",
            })
    return rows


def render_invoice_csv(rows: List[Dict[str, Any]]) -> str:
    buf = io.StringIO()
    cols = [
        "billing_month", "beacon_id", "org_name", "plan_code",
        "total_fixes", "sos_exempt_fixes", "billable_fixes",
        "included_fixes", "overage_fixes", "base_usd", "overage_usd", "total_usd",
    ]
    w = csv.DictWriter(buf, fieldnames=cols)
    w.writeheader()
    w.writerows(rows)
    return buf.getvalue()


def export_geojson_obj(db_path: Path) -> Dict[str, Any]:
    init_db(db_path)
    features: List[Dict[str, Any]] = []
    with connect_db(db_path) as conn:
        latest = conn.execute(
            """
            SELECT f.*
            FROM telemetry_fixes f
            JOIN (
                SELECT beacon_id, MAX(id) AS max_id
                FROM telemetry_fixes
                GROUP BY beacon_id
            ) m ON f.id = m.max_id
            ORDER BY f.beacon_id;
            """
        ).fetchall()
        for r in latest:
            coords = [r["lon"], r["lat"]]
            if r["alt_m"] is not None:
                coords.append(r["alt_m"])
            features.append({
                "type": "Feature",
                "geometry": {"type": "Point", "coordinates": coords},
                "properties": {
                    "beacon_id": r["beacon_id"],
                    "source": r["source"],
                    "status_flag": r["status_flag"],
                    "recorded_at": r["recorded_at"],
                    "note": r["raw_note"],
                },
            })
    return {"type": "FeatureCollection", "features": features}


class LedgerSelfTest(unittest.TestCase):
    def test_01_wal_and_plans(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            db = Path(td) / "safety_telemetry.db"
            init_db(db)
            with connect_db(db) as conn:
                mode = conn.execute("PRAGMA journal_mode;").fetchone()[0].lower()
                self.assertEqual(mode, "wal")
                plans = {r["plan_code"]: (r["monthly_base_usd"], r["included_fixes"], r["overage_usd_per_fix"]) for r in conn.execute("SELECT * FROM paid_plans;")}
                self.assertEqual(plans["FIELD_BASIC"], (49.0, 1000, 0.02))
                self.assertEqual(plans["FACILITY_PRO"], (199.0, 10000, 0.01))
                self.assertEqual(plans["AGENCY_SLA"], (599.0, 50000, 0.005))

    def test_02_sos_carve_out_and_billing_math(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            db = Path(td) / "safety_telemetry.db"
            register_beacon(db, "UNIT-1", "FIELD_BASIC", "North Ridge")
            # Insert 1002 billable fixes + 3 SOS fixes (case-insensitive)
            with connect_db(db) as conn:
                for i in range(1002):
                    cur = conn.execute(
                        "INSERT INTO telemetry_fixes (beacon_id, lat, lon, alt_m, source, status_flag, recorded_at, raw_note) VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
                        ("UNIT-1", 36.6915, -79.8725, 310.0, "meshtastic", "OK", "2026-12-15T12:00:00Z", f"fix-{i}"),
                    )
                    conn.execute(
                        "INSERT INTO usage_ledger (fix_id, beacon_id, billing_month, status_flag, billable_flag, recorded_at) VALUES (?, ?, ?, ?, ?, ?);",
                        (cur.lastrowid, "UNIT-1", "2026-12", "OK", 1, "2026-12-15T12:00:00Z"),
                    )
                conn.commit()
            for st in ("SOS", "sos", "Sos"):
                res = log_fix(db, "UNIT-1", 36.692, -79.873, 315.0, "meshtastic", st, "emergency", "2026-12-15T12:05:00Z")
                self.assertEqual(res["billable_flag"], 0)

            rows = generate_invoice_rows(db, "2026-12")
            self.assertEqual(len(rows), 1)
            r = rows[0]
            self.assertEqual(r["total_fixes"], 1005)
            self.assertEqual(r["sos_exempt_fixes"], 3)
            self.assertEqual(r["billable_fixes"], 1002)
            self.assertEqual(r["overage_fixes"], 2)
            self.assertEqual(r["overage_usd"], "0.04")
            self.assertEqual(r["total_usd"], "49.04")

            csv_out = render_invoice_csv(rows)
            self.assertIn("UNIT-1", csv_out)
            self.assertIn("49.04", csv_out)

    def test_03_geojson_latest_fixes(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            db = Path(td) / "safety_telemetry.db"
            register_beacon(db, "B-ALPHA", "FACILITY_PRO", "Main Lodge")
            log_fix(db, "B-ALPHA", 36.69, -79.87, 300.0, "aprs", "OK", "old", "2026-12-15T10:00:00Z")
            log_fix(db, "B-ALPHA", 36.70, -79.86, 320.0, "meshtastic", "SOS", "latest", "2026-12-15T10:05:00Z")
            gj = export_geojson_obj(db)
            self.assertEqual(gj["type"], "FeatureCollection")
            self.assertEqual(len(gj["features"]), 1)
            self.assertEqual(gj["features"][0]["geometry"]["coordinates"], [-79.86, 36.70, 320.0])
            self.assertEqual(gj["features"][0]["properties"]["status_flag"], "SOS")


def run_self_test() -> int:
    res = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(LedgerSelfTest))
    passed = res.testsRun - len(res.failures) - len(res.errors)
    print(f"\nLEDGER SELF-TEST RESULT: {passed}/{res.testsRun} passed")
    return 0 if res.wasSuccessful() else 1


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Public Safety Beacon Tracker — SQLite WAL Billing Ledger")
    parser.add_argument("--db", default=DEFAULT_DB)
    parser.add_argument("--self-test", action="store_true")
    sub = parser.add_subparsers(dest="cmd")

    sub.add_parser("init")

    p_reg = sub.add_parser("register-beacon")
    p_reg.add_argument("--beacon-id", required=True)
    p_reg.add_argument("--plan", required=True, choices=["FIELD_BASIC", "FACILITY_PRO", "AGENCY_SLA"])
    p_reg.add_argument("--org", default="Default Facility")

    p_log = sub.add_parser("log-fix")
    p_log.add_argument("--beacon-id", required=True)
    p_log.add_argument("--lat", type=float, required=True)
    p_log.add_argument("--lon", type=float, required=True)
    p_log.add_argument("--alt", type=float, default=None)
    p_log.add_argument("--source", default="meshtastic")
    p_log.add_argument("--status", default="OK")
    p_log.add_argument("--note", default="")
    p_log.add_argument("--timestamp", default=None)

    p_inv = sub.add_parser("invoice-csv")
    p_inv.add_argument("--month", required=True, help="YYYY-MM")
    p_inv.add_argument("--out", default=None)

    p_gj = sub.add_parser("export-geojson")
    p_gj.add_argument("--out", default=None)

    args = parser.parse_args(argv)
    if args.self_test:
        return run_self_test()

    db_path = Path(args.db)
    if args.cmd == "init":
        init_db(db_path)
        print(f"Initialized SQLite WAL ledger: {db_path}")
    elif args.cmd == "register-beacon":
        register_beacon(db_path, args.beacon_id, args.plan, args.org)
        print(f"Registered {args.beacon_id} on {args.plan}")
    elif args.cmd == "log-fix":
        rec = log_fix(db_path, args.beacon_id, args.lat, args.lon, args.alt, args.source, args.status, args.note, args.timestamp)
        print(json.dumps(rec, indent=2))
    elif args.cmd == "invoice-csv":
        out_text = render_invoice_csv(generate_invoice_rows(db_path, args.month))
        if args.out:
            Path(args.out).write_text(out_text, encoding="utf-8")
            print(f"Wrote invoice CSV to {args.out}")
        else:
            print(out_text, end="")
    elif args.cmd == "export-geojson":
        out_text = json.dumps(export_geojson_obj(db_path), indent=2)
        if args.out:
            Path(args.out).write_text(out_text, encoding="utf-8")
            print(f"Wrote GeoJSON to {args.out}")
        else:
            print(out_text)
    else:
        parser.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
