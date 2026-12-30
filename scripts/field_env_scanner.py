#!/usr/bin/env python3
"""
field_env_scanner.py
Standalone pure-Python 3 stdlib Termux Park / Field Environmental Posture Helper.
Strictly authorized, defensive, read-only situational awareness ONLY:
  - NO covert tracking, NO cracking/exploiting, NO sniffing encrypted/private traffic.
  - Zero hardcoded API keys, zero paid APIs, zero root required.

Features:
  1. Wi-Fi Security Posture Analyzer (termux-wifi-scaninfo JSON or file)
     - SSID, optional masked BSSID, band (2.4 / 5 / 6 GHz), channel, RSSI (dBm)
     - Rough free-space range class (Immediate <5m / Near 5-20m / Mid 20-60m / Far >60m)
     - Security rating (OPEN=High Risk, WEP=Legacy/Weak, WPA2=Standard, WPA3=Strong)
     - Duplicate-SSID / Evil-Twin advisory (mixed security or multiple BSSIDs)
  2. BLE Broadcast Classifier & Unknown Tracker Persistence Check
     - Groups headphones/wearables, vehicles, smart tags/trackers, sensor beacons
     - Flags any persistent unknown ID seen across >= 2 distinct checkpoints
  3. Own-Device App & Permission Hygiene Audit (exported JSON snapshot)
     - Flags high-risk combinations (e.g. FINE_LOCATION + RECORD_AUDIO + READ_SMS)
     - Flags sideloaded vs. store-installed packages
  4. Exports clean JSON snapshot for the Omni Safety Suite Android/Chromebook PWA.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import subprocess
import sys
import tempfile
import unittest
from collections import defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple


def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def mask_bssid(bssid: str) -> str:
    parts = bssid.split(":")
    if len(parts) == 6:
        return ":".join(parts[:3] + ["XX", "XX", "XX"])
    return "XX:XX:XX:XX:XX:XX"


def rssi_range_class(rssi_dbm: int) -> str:
    """Rough free-space estimate only — walls, terrain, and foliage distort RSSI."""
    if rssi_dbm >= -50:
        return "Immediate (<5m, rough est.)"
    if rssi_dbm >= -65:
        return "Near (5-20m, rough est.)"
    if rssi_dbm >= -80:
        return "Mid (20-60m, rough est.)"
    return "Far (>60m, rough est.)"


def freq_to_band_channel(freq_mhz: int) -> Tuple[str, Optional[int]]:
    if 2412 <= freq_mhz <= 2484:
        ch = 14 if freq_mhz == 2484 else (freq_mhz - 2407) // 5
        return "2.4 GHz", ch
    if 5170 <= freq_mhz <= 5895:
        return "5 GHz", (freq_mhz - 5000) // 5
    if 5955 <= freq_mhz <= 7115:
        return "6 GHz", (freq_mhz - 5950) // 5
    return "Unknown", None


def rate_wifi_security(capabilities: str) -> Tuple[str, str]:
    cap = (capabilities or "").upper()
    if "WPA3" in cap or "SAE" in cap:
        return "WPA3", "Strong"
    if "WPA2" in cap or "RSN" in cap:
        return "WPA2", "Standard"
    if "WEP" in cap:
        return "WEP", "Legacy/Weak"
    if "WPA" in cap:
        return "WPA", "Legacy/Weak"
    return "OPEN", "High Risk (Unencrypted)"


def analyze_wifi_scan(aps: List[Dict[str, Any]], hide_bssid: bool = False) -> Dict[str, Any]:
    analyzed: List[Dict[str, Any]] = []
    by_ssid: Dict[str, List[Dict[str, Any]]] = defaultdict(list)

    for ap in aps:
        ssid = str(ap.get("ssid") or "<hidden>")
        bssid_raw = str(ap.get("bssid") or "00:00:00:00:00:00")
        freq = int(ap.get("frequency_mhz") or ap.get("frequency") or 0)
        rssi = int(ap.get("rssi") or ap.get("level") or -99)
        caps = str(ap.get("capabilities") or "")
        band, ch = freq_to_band_channel(freq)
        sec_proto, sec_rating = rate_wifi_security(caps)
        rec = {
            "ssid": ssid,
            "bssid": mask_bssid(bssid_raw) if hide_bssid else bssid_raw,
            "band": band,
            "channel": ch,
            "rssi_dbm": rssi,
            "range_class": rssi_range_class(rssi),
            "security": sec_proto,
            "security_rating": sec_rating,
        }
        analyzed.append(rec)
        if ssid != "<hidden>":
            by_ssid[ssid].append({"bssid": bssid_raw, "security": sec_proto})

    advisories: List[Dict[str, Any]] = []
    for ssid, entries in by_ssid.items():
        unique_bssids = {e["bssid"] for e in entries}
        unique_secs = {e["security"] for e in entries}
        if len(unique_secs) > 1:
            advisories.append({
                "ssid": ssid,
                "severity": "HIGH",
                "reason": f"Mixed security modes detected ({', '.join(sorted(unique_secs))}) — possible Evil-Twin / downgrade risk.",
            })
        elif len(unique_bssids) > 1:
            advisories.append({
                "ssid": ssid,
                "severity": "INFO",
                "reason": f"Multiple BSSIDs ({len(unique_bssids)}) share SSID (normal for mesh/campus; verify on public Wi-Fi).",
            })

    analyzed.sort(key=lambda x: x["rssi_dbm"], reverse=True)
    return {"networks": analyzed, "advisories": advisories}


def classify_ble_device(entry: Dict[str, Any]) -> str:
    hint = f"{entry.get('name', '')} {entry.get('service_hint', '')}".lower()
    if any(k in hint for k in ("airtag", "smarttag", "tile", "tracker", "find my")):
        return "Smart Tag / Tracker"
    if any(k in hint for k in ("buds", "headphone", "watch", "band", "garmin", "fitbit", "airpods")):
        return "Headphones / Wearables"
    if any(k in hint for k in ("car", "ford", "gmc", "tesla", "vehicle", "obd", "audio-bt")):
        return "Vehicle"
    if any(k in hint for k in ("sensor", "ibeacon", "eddystone", "meshtastic", "therm", "beacon")):
        return "Industrial / Sensor Beacon"
    return "Other BLE Broadcast"


def analyze_ble_checkpoints(checkpoints: List[Dict[str, Any]], min_persist: int = 2) -> Dict[str, Any]:
    seen_in: Dict[str, Set[str]] = defaultdict(set)
    grouped: Dict[str, int] = defaultdict(int)
    devices: List[Dict[str, Any]] = []

    for cp in checkpoints:
        cp_id = str(cp.get("checkpoint") or "CP-0")
        for d in cp.get("devices", []):
            dev_id = str(d.get("id") or d.get("mac") or "unknown")
            rssi = int(d.get("rssi") or -95)
            cls = classify_ble_device(d)
            seen_in[dev_id].add(cp_id)
            grouped[cls] += 1
            devices.append({
                "checkpoint": cp_id,
                "id": dev_id,
                "name": str(d.get("name") or "Unnamed"),
                "category": cls,
                "rssi_dbm": rssi,
                "range_class": rssi_range_class(rssi),
                "known": bool(d.get("known", False)),
            })

    alerts: List[Dict[str, Any]] = []
    for dev_id, cps in seen_in.items():
        if len(cps) >= min_persist:
            is_known = any(d["id"] == dev_id and d["known"] for d in devices)
            if not is_known:
                alerts.append({
                    "id": dev_id,
                    "checkpoints": sorted(cps),
                    "severity": "WARN",
                    "reason": f"Unknown BLE broadcast persisted across {len(cps)} checkpoints — review surroundings.",
                })

    return {"category_counts": dict(grouped), "devices": devices, "tracker_alerts": alerts}


def audit_app_permissions(apps: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    findings: List[Dict[str, Any]] = []
    for app in apps:
        pkg = str(app.get("package") or "unknown.pkg")
        perms = {str(p).upper() for p in app.get("permissions", [])}
        source = str(app.get("installer") or "unknown").lower()
        flags: List[str] = []

        if {"ACCESS_FINE_LOCATION", "RECORD_AUDIO", "READ_SMS"}.issubset(perms):
            flags.append("HIGH: Holds FINE_LOCATION + RECORD_AUDIO + READ_SMS simultaneously")
        if "ACCESS_BACKGROUND_LOCATION" in perms:
            flags.append("REVIEW: Holds ACCESS_BACKGROUND_LOCATION")
        if source not in ("com.android.vending", "play_store", "system", "f-droid"):
            flags.append(f"INFO: Sideloaded / non-store installer ({source})")

        if flags:
            findings.append({"package": pkg, "installer": source, "flags": flags})
    return findings


def try_termux_wifi_scan() -> Optional[List[Dict[str, Any]]]:
    try:
        proc = subprocess.run(["termux-wifi-scaninfo"], capture_output=True, text=True, timeout=10, check=False)
        if proc.returncode == 0 and proc.stdout.strip():
            data = json.loads(proc.stdout)
            return data if isinstance(data, list) else None
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError):
        return None
    return None


def build_demo_snapshot(mask: bool = False) -> Dict[str, Any]:
    demo_wifi = [
        {"ssid": "Park-Guest-Free", "bssid": "AA:11:22:33:44:55", "frequency_mhz": 2437, "rssi": -48, "capabilities": "[ESS]"},
        {"ssid": "Park-Guest-Free", "bssid": "AA:11:22:33:44:99", "frequency_mhz": 2462, "rssi": -54, "capabilities": "[WPA2-PSK-CCMP][ESS]"},
        {"ssid": "Ranger-HQ-Mesh", "bssid": "BB:22:33:44:55:66", "frequency_mhz": 5180, "rssi": -62, "capabilities": "[WPA3-SAE-CCMP][ESS]"},
        {"ssid": "Legacy-Cam-01", "bssid": "CC:33:44:55:66:77", "frequency_mhz": 2412, "rssi": -78, "capabilities": "[WEP][ESS]"},
    ]
    demo_ble = [
        {
            "checkpoint": "CP-Trailhead",
            "devices": [
                {"id": "TAG-9F2A", "name": "Unknown Tag", "service_hint": "smarttag tracker", "rssi": -58, "known": False},
                {"id": "MY-BUDS", "name": "Galaxy Buds", "service_hint": "headphones", "rssi": -42, "known": True},
                {"id": "WX-NODE-1", "name": "Meshtastic Sensor", "service_hint": "sensor beacon", "rssi": -74, "known": True},
            ],
        },
        {
            "checkpoint": "CP-Overlook",
            "devices": [
                {"id": "TAG-9F2A", "name": "Unknown Tag", "service_hint": "smarttag tracker", "rssi": -55, "known": False},
                {"id": "CAR-77", "name": "SUV Audio", "service_hint": "vehicle", "rssi": -82, "known": False},
            ],
        },
    ]
    demo_apps = [
        {"package": "com.example.flashyapp", "installer": "sideload", "permissions": ["ACCESS_FINE_LOCATION", "RECORD_AUDIO", "READ_SMS", "ACCESS_BACKGROUND_LOCATION"]},
        {"package": "com.example.trailmap", "installer": "com.android.vending", "permissions": ["ACCESS_FINE_LOCATION"]},
    ]
    return {
        "schema": "field_env_snapshot/1.0",
        "generated_at": utc_now_iso(),
        "boundary_note": "Read-only own-device snapshot. RSSI distances are rough free-space estimates.",
        "wifi": analyze_wifi_scan(demo_wifi, hide_bssid=mask),
        "ble": analyze_ble_checkpoints(demo_ble, min_persist=2),
        "app_hygiene": audit_app_permissions(demo_apps),
    }


class ScannerSelfTest(unittest.TestCase):
    def test_01_wifi_security_and_range(self) -> None:
        self.assertEqual(rate_wifi_security("[WPA3-SAE-CCMP][ESS]"), ("WPA3", "Strong"))
        self.assertEqual(rate_wifi_security("[WPA2-PSK-CCMP][ESS]"), ("WPA2", "Standard"))
        self.assertEqual(rate_wifi_security("[WEP][ESS]"), ("WEP", "Legacy/Weak"))
        self.assertEqual(rate_wifi_security("[ESS]")[0], "OPEN")
        self.assertIn("Immediate", rssi_range_class(-45))
        self.assertIn("Near", rssi_range_class(-60))
        self.assertIn("Mid", rssi_range_class(-75))
        self.assertIn("Far", rssi_range_class(-88))

    def test_02_evil_twin_advisory(self) -> None:
        snap = build_demo_snapshot(mask=True)
        adv = [a for a in snap["wifi"]["advisories"] if a["ssid"] == "Park-Guest-Free"]
        self.assertEqual(len(adv), 1)
        self.assertEqual(adv[0]["severity"], "HIGH")
        self.assertTrue(snap["wifi"]["networks"][0]["bssid"].endswith("XX:XX:XX"))

    def test_03_ble_tracker_persistence(self) -> None:
        snap = build_demo_snapshot()
        alerts = snap["ble"]["tracker_alerts"]
        self.assertEqual(len(alerts), 1)
        self.assertEqual(alerts[0]["id"], "TAG-9F2A")

    def test_04_app_hygiene_and_json_export(self) -> None:
        snap = build_demo_snapshot()
        self.assertEqual(len(snap["app_hygiene"]), 1)
        self.assertEqual(snap["app_hygiene"][0]["package"], "com.example.flashyapp")
        with tempfile.TemporaryDirectory() as td:
            out = Path(td) / "env_snapshot.json"
            out.write_text(json.dumps(snap, indent=2), encoding="utf-8")
            loaded = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(loaded["schema"], "field_env_snapshot/1.0")


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Defensive read-only Termux Park/Field Environmental Scanner")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--demo", action="store_true")
    parser.add_argument("--termux-wifi", action="store_true", help="Pull live scan via termux-wifi-scaninfo")
    parser.add_argument("--mask-bssid", action="store_true")
    parser.add_argument("--out", default=None, help="Write JSON snapshot for Omni Safety Suite PWA import")
    args = parser.parse_args(argv)

    if args.self_test:
        res = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(ScannerSelfTest))
        passed = res.testsRun - len(res.failures) - len(res.errors)
        print(f"\nFIELD SCANNER SELF-TEST: {passed}/{res.testsRun} passed")
        return 0 if res.wasSuccessful() else 1

    if args.termux_wifi:
        aps = try_termux_wifi_scan()
        if aps is None:
            print("termux-wifi-scaninfo unavailable (requires Termux:API + Android Wi-Fi location permission).")
            return 1
        snap = {"schema": "field_env_snapshot/1.0", "generated_at": utc_now_iso(), "wifi": analyze_wifi_scan(aps, args.mask_bssid)}
    elif args.demo:
        snap = build_demo_snapshot(mask=args.mask_bssid)
    else:
        parser.print_help()
        return 0

    rendered = json.dumps(snap, indent=2)
    if args.out:
        Path(args.out).write_text(rendered, encoding="utf-8")
        print(f"Wrote snapshot to {args.out}")
    else:
        print(rendered)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
