#!/usr/bin/env python3
"""Unified health & diagnostics doctor for Omni Safety Suite v2.0."""
from __future__ import annotations

import argparse
import json
import re
import shutil
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from typing import List, Optional, Tuple

SECRET_RE = re.compile(r"(AIza[0-9A-Za-z_-]{35}|sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}|gsk_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (?:RSA|EC|OPENSSH|PRIVATE) KEY-----)")


def run_checks(root: Path) -> List[Tuple[str, str, str]]:
    checks: List[Tuple[str, str, str]] = []
    py_ok = sys.version_info >= (3, 9)
    checks.append(("Python 3.9+", "PASS" if py_ok else "FAIL", f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}"))

    try:
        with tempfile.TemporaryDirectory() as td:
            db = Path(td) / "probe.db"
            conn = sqlite3.connect(str(db))
            mode = conn.execute("PRAGMA journal_mode=WAL;").fetchone()[0].lower()
            conn.close()
        checks.append(("SQLite WAL", "PASS" if mode == "wal" else "WARN", f"mode={mode}"))
    except sqlite3.Error as exc:
        checks.append(("SQLite WAL", "FAIL", str(exc)))

    store_p = root / "data" / "tracker_positions.json"
    if store_p.exists():
        try:
            data = json.loads(store_p.read_text(encoding="utf-8"))
            n_pos = len(data.get("positions", []))
            checks.append(("JSON Store", "PASS", f"{n_pos} position(s)"))
        except (OSError, json.JSONDecodeError) as exc:
            checks.append(("JSON Store", "FAIL", str(exc)))
    else:
        checks.append(("JSON Store", "WARN", "Not created yet (run --demo)"))

    usage = shutil.disk_usage(str(root if root.exists() else Path.home()))
    free_mb = usage.free // (1024 * 1024)
    checks.append(("Disk Free", "PASS" if free_mb >= 50 else "WARN", f"{free_mb} MB free"))

    termux_ok = shutil.which("termux-location") is not None or shutil.which("termux-wifi-scaninfo") is not None
    checks.append(("Termux:API", "PASS" if termux_ok else "WARN", "installed" if termux_ok else "optional fallback active"))

    hits = 0
    scan_dir = root / "slot_b"
    if scan_dir.exists():
        for p in scan_dir.rglob("*"):
            if p.is_file() and not any(x in p.parts for x in ("node_modules", "dist", "dist-test", ".backups")):
                if p.suffix in (".py", ".ts", ".tsx", ".js", ".sh", ".json", ".md", ".html", ".css"):
                    if SECRET_RE.search(p.read_text(encoding="utf-8", errors="ignore")):
                        hits += 1
    checks.append(("Secret Audit", "PASS" if hits == 0 else "FAIL", f"{hits} hit(s)"))
    return checks


class DoctorSelfTest(unittest.TestCase):
    def test_01_doctor_runs_clean(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            res = run_checks(Path(td))
            names = {r[0] for r in res}
            self.assertIn("Python 3.9+", names)
            self.assertIn("SQLite WAL", names)
            self.assertIn("Secret Audit", names)
            self.assertEqual(dict((r[0], r[1]) for r in res)["Secret Audit"], "PASS")


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="Omni Safety Suite v2.0 Health Doctor")
    ap.add_argument("--root", default=str(Path.home() / "omni_safety_suite"))
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        r = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(DoctorSelfTest))
        passed = r.testsRun - len(r.failures) - len(r.errors)
        print(f"\nSUITE DOCTOR SELF-TEST: {passed}/{r.testsRun} passed")
        return 0 if r.wasSuccessful() else 1
    rows = run_checks(Path(args.root))
    print(f"{'CHECK':<16} {'STATUS':<8} DETAIL")
    print("-" * 52)
    for name, status, detail in rows:
        print(f"{name:<16} {status:<8} {detail}")
    return 1 if any(s == "FAIL" for _, s, _ in rows) else 0


if __name__ == "__main__":
    raise SystemExit(main())
