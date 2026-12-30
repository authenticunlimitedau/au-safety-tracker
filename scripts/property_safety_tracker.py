#!/usr/bin/env python3
"""
property_safety_tracker.py
Pure Python 3 stdlib companion CLI (Termux-ready) for authorized, read-only
Property Safety Location Tracking. Zero API keys, zero paid services.

Supported authorized read-only sources:
  1. Meshtastic 915 MHz LoRa JSON/JSONL packet dumps (optional live TCP note)
  2. Standard APRS uncompressed position strings (read-only; license req. to TX)
  3. Garmin inReach MapShare KML/GPX/CSV exports (RF is encrypted/proprietary)
  4. Manual FRS/GMRS/MURS voice radio check-ins

Storage: Atomic local JSON (`tracker_positions.json`), capped at 500 history entries.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import math
import os
import re
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

HISTORY_CAP = 500
DEFAULT_STALE_MIN = 15
DEFAULT_DATA_FILE = "tracker_positions.json"
CARDINALS_8 = ("N", "NE", "E", "SE", "S", "SW", "W", "NW")


def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso_utc(ts: Optional[str]) -> Optional[dt.datetime]:
    if not ts:
        return None
    s = str(ts).strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        parsed = dt.datetime.fromisoformat(s)
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=dt.timezone.utc)
        return parsed.astimezone(dt.timezone.utc)
    except ValueError:
        return None


# ------------------------------------------------------------------------------
# Geodesy & Unit Conversions
# ------------------------------------------------------------------------------
def haversine_meters(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    phi1 = math.radians(lat1)
    phi2 = math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlam = math.radians(lon2 - lon1)
    a = math.sin(dphi / 2.0) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlam / 2.0) ** 2
    c = 2.0 * math.atan2(math.sqrt(a), math.sqrt(max(0.0, 1.0 - a)))
    return r * c


def convert_distance(meters: float) -> Dict[str, float]:
    return {
        "m": meters,
        "yd": meters * 1.0936132983,
        "ft": meters * 3.280839895,
        "mi": meters / 1609.344,
    }


def bearing_degrees(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    phi1 = math.radians(lat1)
    phi2 = math.radians(lat2)
    dlam = math.radians(lon2 - lon1)
    y = math.sin(dlam) * math.cos(phi2)
    x = math.cos(phi1) * math.sin(phi2) - math.sin(phi1) * math.cos(phi2) * math.cos(dlam)
    deg = math.degrees(math.atan2(y, x))
    return (deg + 360.0) % 360.0


def degrees_to_cardinal_8(deg: float) -> str:
    idx = int(((deg % 360.0) + 22.5) // 45.0) % 8
    return CARDINALS_8[idx]


def elevation_delta(base_alt_m: Optional[float], target_alt_m: Optional[float]) -> Optional[Dict[str, float]]:
    if base_alt_m is None or target_alt_m is None:
        return None
    dm = float(target_alt_m) - float(base_alt_m)
    return {"m": dm, "ft": dm * 3.280839895}


# ------------------------------------------------------------------------------
# Authorized Read-Only Parsers
# ------------------------------------------------------------------------------
_APRS_RE = re.compile(
    r"^(?P<call>[A-Z0-9-]{3,12})>[^:]+:[!=@/](?:\d{6}[zh/])?"
    r"(?P<lat_deg>\d{2})(?P<lat_min>\d{2}\.\d{2})(?P<lat_hem>[NS])."
    r"(?P<lon_deg>\d{3})(?P<lon_min>\d{2}\.\d{2})(?P<lon_hem>[EW])"
    r"(?P<rest>.*)$",
    re.IGNORECASE,
)
_APRS_ALT_RE = re.compile(r"/A=(-?\d{6})")
_BATT_RE = re.compile(r"(?:bat(?:tery)?[=:\s]*|B)(\d{1,3})\s*%?", re.IGNORECASE)


def parse_aprs_position(line: str) -> Dict[str, Any]:
    m = _APRS_RE.match(line.strip())
    if not m:
        raise ValueError(f"Unrecognized APRS uncompressed position string: {line!r}")
    lat = int(m.group("lat_deg")) + float(m.group("lat_min")) / 60.0
    if m.group("lat_hem").upper() == "S":
        lat = -lat
    lon = int(m.group("lon_deg")) + float(m.group("lon_min")) / 60.0
    if m.group("lon_hem").upper() == "W":
        lon = -lon

    rest = m.group("rest") or ""
    alt_m: Optional[float] = None
    am = _APRS_ALT_RE.search(rest)
    if am:
        alt_ft = int(am.group(1))
        alt_m = alt_ft * 0.3048

    batt_pct: Optional[int] = None
    bm = _BATT_RE.search(rest)
    if bm:
        val = int(bm.group(1))
        if 0 <= val <= 100:
            batt_pct = val

    note = _APRS_ALT_RE.sub("", rest).strip(" /")
    return {
        "id": m.group("call").upper(),
        "name": m.group("call").upper(),
        "source": "aprs",
        "lat": round(lat, 6),
        "lon": round(lon, 6),
        "alt_m": round(alt_m, 2) if alt_m is not None else None,
        "battery_pct": batt_pct,
        "timestamp": utc_now_iso(),
        "notes": note[:180] if note else "APRS read-only packet (amateur radio license required to TX)",
    }


def parse_meshtastic_json_text(raw: str) -> List[Dict[str, Any]]:
    raw = raw.strip()
    if not raw:
        return []
    packets: List[Dict[str, Any]] = []
    if raw.startswith("[") or raw.startswith("{"):
        try:
            loaded = json.loads(raw)
            packets = loaded if isinstance(loaded, list) else [loaded]
        except json.JSONDecodeError:
            for line in raw.splitlines():
                line = line.strip()
                if line:
                    packets.append(json.loads(line))
    else:
        for line in raw.splitlines():
            line = line.strip()
            if line:
                packets.append(json.loads(line))

    results: List[Dict[str, Any]] = []
    for pkt in packets:
        if not isinstance(pkt, dict):
            continue
        decoded = pkt.get("decoded") or {}
        pos = decoded.get("position") or pkt.get("position") or pkt
        lat: Optional[float] = None
        lon: Optional[float] = None
        if "latitudeI" in pos and "longitudeI" in pos:
            lat = float(pos["latitudeI"]) / 1e7
            lon = float(pos["longitudeI"]) / 1e7
        elif "latitude" in pos and "longitude" in pos:
            lat = float(pos["latitude"])
            lon = float(pos["longitude"])
        elif "lat" in pos and "lon" in pos:
            lat = float(pos["lat"])
            lon = float(pos["lon"])
        if lat is None or lon is None:
            continue

        alt_val = pos.get("altitude") if pos.get("altitude") is not None else pos.get("alt_m")
        alt_m = float(alt_val) if alt_val is not None else None

        metrics = decoded.get("telemetry", {}).get("deviceMetrics", {}) if isinstance(decoded.get("telemetry"), dict) else {}
        batt = metrics.get("batteryLevel", pkt.get("battery_pct"))
        batt_pct = int(batt) if batt is not None and 0 <= int(batt) <= 100 else None

        node_id = str(pkt.get("name") or pkt.get("fromId") or pkt.get("from") or pkt.get("id") or "MESH-NODE")
        rx_time = pkt.get("timestamp") or pos.get("time") or pkt.get("rxTime")
        if isinstance(rx_time, (int, float)):
            ts = dt.datetime.fromtimestamp(float(rx_time), tz=dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        elif isinstance(rx_time, str) and parse_iso_utc(rx_time):
            ts = rx_time
        else:
            ts = utc_now_iso()

        results.append({
            "id": node_id,
            "name": node_id,
            "source": "meshtastic",
            "lat": round(lat, 6),
            "lon": round(lon, 6),
            "alt_m": round(alt_m, 2) if alt_m is not None else None,
            "battery_pct": batt_pct,
            "timestamp": ts,
            "notes": str(pkt.get("notes") or "Meshtastic 915 MHz LoRa dump"),
        })
    return results


def parse_inreach_text(raw: str, filename_hint: str = "") -> List[Dict[str, Any]]:
    text = raw.strip()
    if not text:
        return []
    hint = filename_hint.lower()
    if hint.endswith(".kml") or "<kml" in text.lower() or "<placemark" in text.lower():
        return _parse_inreach_kml(text)
    if hint.endswith(".gpx") or "<gpx" in text.lower() or "<wpt" in text.lower() or "<trkpt" in text.lower():
        return _parse_inreach_gpx(text)
    return _parse_inreach_csv(text)


def _strip_ns(tag: str) -> str:
    return tag.split("}", 1)[-1] if "}" in tag else tag


def _parse_inreach_kml(xml_text: str) -> List[Dict[str, Any]]:
    root = ET.fromstring(xml_text)
    out: List[Dict[str, Any]] = []
    for elem in root.iter():
        if _strip_ns(elem.tag) != "Placemark":
            continue
        name = "inReach-Unit"
        coords = ""
        when = utc_now_iso()
        desc = ""
        for child in elem.iter():
            tag = _strip_ns(child.tag)
            if tag == "name" and child.text:
                name = child.text.strip()
            elif tag == "coordinates" and child.text:
                coords = child.text.strip().split()[0]
            elif tag == "when" and child.text:
                when = child.text.strip()
            elif tag == "description" and child.text:
                desc = child.text.strip()
        if not coords:
            continue
        parts = [p.strip() for p in coords.split(",")]
        if len(parts) < 2:
            continue
        lon = float(parts[0])
        lat = float(parts[1])
        alt_m = float(parts[2]) if len(parts) >= 3 and parts[2] else None
        out.append({
            "id": name,
            "name": name,
            "source": "inreach",
            "lat": round(lat, 6),
            "lon": round(lon, 6),
            "alt_m": round(alt_m, 2) if alt_m is not None else None,
            "battery_pct": None,
            "timestamp": when if parse_iso_utc(when) else utc_now_iso(),
            "notes": desc[:180] if desc else "Garmin inReach MapShare KML import",
        })
    return out


def _parse_inreach_gpx(xml_text: str) -> List[Dict[str, Any]]:
    root = ET.fromstring(xml_text)
    out: List[Dict[str, Any]] = []
    for elem in root.iter():
        tag = _strip_ns(elem.tag)
        if tag not in ("wpt", "trkpt"):
            continue
        lat_s = elem.attrib.get("lat")
        lon_s = elem.attrib.get("lon")
        if lat_s is None or lon_s is None:
            continue
        name = "inReach-GPX"
        alt_m: Optional[float] = None
        when = utc_now_iso()
        desc = ""
        for child in elem:
            ctag = _strip_ns(child.tag)
            if ctag == "name" and child.text:
                name = child.text.strip()
            elif ctag == "ele" and child.text:
                alt_m = float(child.text.strip())
            elif ctag == "time" and child.text:
                when = child.text.strip()
            elif ctag == "desc" and child.text:
                desc = child.text.strip()
        out.append({
            "id": name,
            "name": name,
            "source": "inreach",
            "lat": round(float(lat_s), 6),
            "lon": round(float(lon_s), 6),
            "alt_m": round(alt_m, 2) if alt_m is not None else None,
            "battery_pct": None,
            "timestamp": when if parse_iso_utc(when) else utc_now_iso(),
            "notes": desc[:180] if desc else "Garmin inReach MapShare GPX import",
        })
    return out


def _parse_inreach_csv(csv_text: str) -> List[Dict[str, Any]]:
    reader = csv.DictReader(csv_text.splitlines())
    out: List[Dict[str, Any]] = []
    for row in reader:
        lower = {k.strip().lower(): (v.strip() if isinstance(v, str) else "") for k, v in row.items() if k}
        lat_s = lower.get("latitude") or lower.get("lat")
        lon_s = lower.get("longitude") or lower.get("lon") or lower.get("lng")
        if not lat_s or not lon_s:
            continue
        alt_s = lower.get("elevation") or lower.get("altitude") or lower.get("alt_m")
        alt_m = float(alt_s) if alt_s else None
        name = lower.get("name") or lower.get("imei") or lower.get("id") or "inReach-CSV"
        ts = lower.get("time") or lower.get("timestamp") or lower.get("time utc") or utc_now_iso()
        notes = lower.get("text") or lower.get("notes") or "Garmin inReach MapShare CSV import"
        out.append({
            "id": name,
            "name": name,
            "source": "inreach",
            "lat": round(float(lat_s), 6),
            "lon": round(float(lon_s), 6),
            "alt_m": round(alt_m, 2) if alt_m is not None else None,
            "battery_pct": None,
            "timestamp": ts if parse_iso_utc(ts) else utc_now_iso(),
            "notes": notes[:180],
        })
    return out


# ------------------------------------------------------------------------------
# Evaluation, Staleness, Sorting & Atomic Storage
# ------------------------------------------------------------------------------
def default_store() -> Dict[str, Any]:
    return {
        "version": "1.0",
        "base_camp": {"name": "Base Camp", "lat": 36.7000, "lon": -79.8700, "alt_m": 310.0},
        "stale_threshold_min": DEFAULT_STALE_MIN,
        "positions": [],
        "history": [],
    }


def load_store(path: Path) -> Dict[str, Any]:
    if not path.exists():
        return default_store()
    with path.open("r", encoding="utf-8") as fh:
        data = json.load(fh)
    store = default_store()
    store.update(data)
    store["history"] = list(store.get("history", []))[-HISTORY_CAP:]
    return store


def save_store_atomic(path: Path, store: Dict[str, Any]) -> None:
    store["history"] = list(store.get("history", []))[-HISTORY_CAP:]
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".tracker_", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as tmp:
            json.dump(store, tmp, indent=2)
            tmp.flush()
            os.fsync(tmp.fileno())
        os.replace(tmp_name, path)
    finally:
        if os.path.exists(tmp_name):
            try:
                os.unlink(tmp_name)
            except OSError:
                pass


def upsert_beacons(store: Dict[str, Any], beacons: List[Dict[str, Any]]) -> None:
    by_id = {p["id"]: p for p in store.get("positions", []) if "id" in p}
    history = list(store.get("history", []))
    for b in beacons:
        by_id[b["id"]] = b
        history.append(dict(b))
    store["positions"] = list(by_id.values())
    store["history"] = history[-HISTORY_CAP:]


def evaluate_beacon(
    base: Dict[str, Any],
    beacon: Dict[str, Any],
    stale_min: int = DEFAULT_STALE_MIN,
    now: Optional[dt.datetime] = None,
) -> Dict[str, Any]:
    ref_now = now or dt.datetime.now(dt.timezone.utc)
    dist_m = haversine_meters(base["lat"], base["lon"], beacon["lat"], beacon["lon"])
    brg = bearing_degrees(base["lat"], base["lon"], beacon["lat"], beacon["lon"])
    card = degrees_to_cardinal_8(brg)
    elev = elevation_delta(base.get("alt_m"), beacon.get("alt_m"))
    ts = parse_iso_utc(beacon.get("timestamp"))
    age_min = (ref_now - ts).total_seconds() / 60.0 if ts else float("inf")
    is_stale = age_min > stale_min
    return {
        **beacon,
        "dist": convert_distance(dist_m),
        "bearing_deg": brg,
        "cardinal": card,
        "elev_delta": elev,
        "age_min": age_min,
        "is_stale": is_stale,
    }


def sort_evaluated(items: List[Dict[str, Any]], sort_by: str = "farthest") -> List[Dict[str, Any]]:
    if sort_by == "farthest":
        return sorted(items, key=lambda x: x["dist"]["m"], reverse=True)
    if sort_by == "closest":
        return sorted(items, key=lambda x: x["dist"]["m"])
    if sort_by == "oldest":
        return sorted(items, key=lambda x: x["age_min"], reverse=True)
    if sort_by == "newest":
        return sorted(items, key=lambda x: x["age_min"])
    if sort_by == "name":
        return sorted(items, key=lambda x: str(x.get("name", "")).lower())
    raise ValueError(f"Unsupported sort mode: {sort_by}")


def build_demo_beacons(now: Optional[dt.datetime] = None) -> List[Dict[str, Any]]:
    ref = now or dt.datetime.now(dt.timezone.utc)
    fmt = lambda mins_ago: (ref - dt.timedelta(minutes=mins_ago)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return [
        {
            "id": "Guide-Maya",
            "name": "Guide-Maya",
            "source": "meshtastic",
            "lat": 36.7068,
            "lon": -79.8612,
            "alt_m": 348.5,
            "battery_pct": 84,
            "timestamp": fmt(3),
            "notes": "North Ridge trail sweep (915 MHz LoRa)",
        },
        {
            "id": "KN4DEMO-7",
            "name": "KN4DEMO-7",
            "source": "aprs",
            "lat": 36.6884,
            "lon": -79.8925,
            "alt_m": 295.0,
            "battery_pct": 71,
            "timestamp": fmt(7),
            "notes": "West gate patrol (APRS read-only; license req. to TX)",
        },
        {
            "id": "Guest-Sam-inReach",
            "name": "Guest-Sam-inReach",
            "source": "inreach",
            "lat": 36.7215,
            "lon": -79.8450,
            "alt_m": 412.0,
            "battery_pct": 52,
            "timestamp": fmt(28),
            "notes": "Upper overlook KML import (STALE >15m)",
        },
        {
            "id": "Maint-Lee",
            "name": "Maint-Lee",
            "source": "manual",
            "lat": 36.7022,
            "lon": -79.8748,
            "alt_m": 318.0,
            "battery_pct": None,
            "timestamp": fmt(2),
            "notes": "Pump house check-in via FRS Ch 4",
        },
    ]


def export_csv(path: Path, evaluated: List[Dict[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.writer(fh)
        writer.writerow([
            "id", "name", "source", "lat", "lon", "alt_m", "battery_pct",
            "dist_m", "dist_yd", "dist_ft", "dist_mi",
            "bearing_deg", "cardinal", "elev_delta_m", "age_min", "status", "timestamp", "notes",
        ])
        for item in evaluated:
            ed = item["elev_delta"]["m"] if item["elev_delta"] is not None else ""
            writer.writerow([
                item["id"], item["name"], item["source"], item["lat"], item["lon"],
                item.get("alt_m") if item.get("alt_m") is not None else "",
                item.get("battery_pct") if item.get("battery_pct") is not None else "",
                f"{item['dist']['m']:.1f}", f"{item['dist']['yd']:.1f}",
                f"{item['dist']['ft']:.1f}", f"{item['dist']['mi']:.3f}",
                f"{item['bearing_deg']:.1f}", item["cardinal"],
                f"{ed:.1f}" if isinstance(ed, float) else "",
                f"{item['age_min']:.1f}",
                "STALE" if item["is_stale"] else "OK",
                item.get("timestamp", ""), item.get("notes", ""),
            ])


# ------------------------------------------------------------------------------
# Self-Test Suite (7/7)
# ------------------------------------------------------------------------------
class PropertySafetyTrackerSelfTest(unittest.TestCase):
    def test_01_haversine_and_units(self) -> None:
        # ~1 degree of latitude is ~111,195 m
        d = haversine_meters(36.0, -79.0, 37.0, -79.0)
        self.assertAlmostEqual(d, 111194.9, delta=50.0)
        u = convert_distance(1609.344)
        self.assertAlmostEqual(u["mi"], 1.0, places=5)
        self.assertAlmostEqual(u["ft"], 5280.0, delta=0.5)
        self.assertAlmostEqual(u["yd"], 1760.0, delta=0.5)

    def test_02_bearing_and_cardinal(self) -> None:
        self.assertAlmostEqual(bearing_degrees(36.0, -79.0, 37.0, -79.0), 0.0, delta=0.5)
        self.assertEqual(degrees_to_cardinal_8(0.0), "N")
        self.assertEqual(degrees_to_cardinal_8(45.0), "NE")
        self.assertEqual(degrees_to_cardinal_8(90.0), "E")
        self.assertEqual(degrees_to_cardinal_8(225.0), "SW")
        self.assertEqual(degrees_to_cardinal_8(355.0), "N")

    def test_03_elevation_delta(self) -> None:
        delta = elevation_delta(300.0, 330.48)
        self.assertIsNotNone(delta)
        assert delta is not None
        self.assertAlmostEqual(delta["m"], 30.48, places=2)
        self.assertAlmostEqual(delta["ft"], 100.0, delta=0.2)
        self.assertIsNone(elevation_delta(300.0, None))

    def test_04_aprs_parser(self) -> None:
        pkt = "KN4DEMO-7>APRS,WIDE1-1:!3641.50N/07952.35W>/A=001050 bat=77% West ridge"
        parsed = parse_aprs_position(pkt)
        self.assertEqual(parsed["id"], "KN4DEMO-7")
        self.assertEqual(parsed["source"], "aprs")
        self.assertAlmostEqual(parsed["lat"], 36.691667, places=4)
        self.assertAlmostEqual(parsed["lon"], -79.8725, places=4)
        self.assertAlmostEqual(parsed["alt_m"], 320.04, delta=0.2)
        self.assertEqual(parsed["battery_pct"], 77)

    def test_05_meshtastic_parser(self) -> None:
        sample = json.dumps({
            "fromId": "Guide-Maya",
            "rxTime": 1735490000,
            "decoded": {
                "position": {"latitudeI": 367068000, "longitudeI": -798612000, "altitude": 348},
                "telemetry": {"deviceMetrics": {"batteryLevel": 84}},
            },
        })
        res = parse_meshtastic_json_text(sample)
        self.assertEqual(len(res), 1)
        self.assertEqual(res[0]["id"], "Guide-Maya")
        self.assertAlmostEqual(res[0]["lat"], 36.7068, places=4)
        self.assertAlmostEqual(res[0]["lon"], -79.8612, places=4)
        self.assertEqual(res[0]["battery_pct"], 84)

    def test_06_inreach_kml_gpx_csv(self) -> None:
        kml = """<kml><Document><Placemark><name>Sam-KML</name>
        <Point><coordinates>-79.845,36.721,412</coordinates></Point></Placemark></Document></kml>"""
        gpx = """<gpx><wpt lat="36.721" lon="-79.845"><name>Sam-GPX</name><ele>412</ele></wpt></gpx>"""
        csv_s = "Name,Latitude,Longitude,Elevation,Time\nSam-CSV,36.721,-79.845,412,2026-12-29T12:00:00Z\n"
        self.assertEqual(parse_inreach_text(kml, "x.kml")[0]["id"], "Sam-KML")
        self.assertEqual(parse_inreach_text(gpx, "x.gpx")[0]["id"], "Sam-GPX")
        self.assertEqual(parse_inreach_text(csv_s, "x.csv")[0]["id"], "Sam-CSV")

    def test_07_staleness_sorting_and_atomic_cap(self) -> None:
        now = dt.datetime(2026, 12, 29, 17, 0, 0, tzinfo=dt.timezone.utc)
        base = {"name": "Base", "lat": 36.7000, "lon": -79.8700, "alt_m": 310.0}
        demos = build_demo_beacons(now)
        ev = [evaluate_beacon(base, b, stale_min=15, now=now) for b in demos]
        stale_ids = [x["id"] for x in ev if x["is_stale"]]
        self.assertEqual(stale_ids, ["Guest-Sam-inReach"])
        by_far = sort_evaluated(ev, "farthest")
        self.assertGreaterEqual(by_far[0]["dist"]["m"], by_far[-1]["dist"]["m"])
        by_name = sort_evaluated(ev, "name")
        self.assertEqual(by_name[0]["name"], "Guest-Sam-inReach")
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "tracker_positions.json"
            store = default_store()
            many = [{"id": f"N-{i}", "name": f"N-{i}", "source": "manual", "lat": 36.7, "lon": -79.87, "timestamp": utc_now_iso()} for i in range(520)]
            upsert_beacons(store, many)
            save_store_atomic(p, store)
            loaded = load_store(p)
            self.assertEqual(len(loaded["history"]), HISTORY_CAP)


def run_self_test() -> int:
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(PropertySafetyTrackerSelfTest)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    total = result.testsRun
    passed = total - len(result.failures) - len(result.errors)
    print(f"\nSELF-TEST RESULT: {passed}/{total} passed")
    return 0 if result.wasSuccessful() else 1


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Property Safety Location Tracker (Termux pure-Python CLI)")
    parser.add_argument("--data", default=DEFAULT_DATA_FILE, help="Path to tracker_positions.json")
    parser.add_argument("--self-test", action="store_true", help="Run built-in 7/7 unit self-test")
    sub = parser.add_subparsers(dest="cmd")

    p_base = sub.add_parser("base", help="Configure Base Camp coordinates")
    p_base.add_argument("--lat", type=float, required=True)
    p_base.add_argument("--lon", type=float, required=True)
    p_base.add_argument("--alt", type=float, default=None)
    p_base.add_argument("--name", default="Base Camp")

    p_chk = sub.add_parser("checkin", help="Manual FRS/GMRS/MURS check-in")
    p_chk.add_argument("--id", required=True)
    p_chk.add_argument("--lat", type=float, required=True)
    p_chk.add_argument("--lon", type=float, required=True)
    p_chk.add_argument("--alt", type=float, default=None)
    p_chk.add_argument("--notes", default="FRS/GMRS/MURS voice check-in")

    p_mesh = sub.add_parser("import-meshtastic", help="Import Meshtastic JSON/JSONL packet dump")
    p_mesh.add_argument("file")

    p_aprs = sub.add_parser("import-aprs", help="Import APRS uncompressed position string or file")
    p_aprs.add_argument("target")

    p_inr = sub.add_parser("import-inreach", help="Import Garmin inReach MapShare KML/GPX/CSV file")
    p_inr.add_argument("file")

    p_stat = sub.add_parser("status", help="Show evaluated distance/bearing/staleness table")
    p_stat.add_argument("--sort", default="farthest", choices=["farthest", "closest", "oldest", "newest", "name"])
    p_stat.add_argument("--stale-min", type=int, default=DEFAULT_STALE_MIN)

    sub.add_parser("demo", help="Load realistic sample beacons")

    p_csv = sub.add_parser("export-csv", help="Export current status table to CSV")
    p_csv.add_argument("file")

    args = parser.parse_args(argv)
    if args.self_test:
        return run_self_test()

    data_path = Path(args.data)
    store = load_store(data_path)

    if args.cmd == "base":
        store["base_camp"] = {"name": args.name, "lat": args.lat, "lon": args.lon, "alt_m": args.alt}
        save_store_atomic(data_path, store)
        print(f"Updated Base Camp: {args.name} ({args.lat}, {args.lon})")
    elif args.cmd == "checkin":
        upsert_beacons(store, [{
            "id": args.id, "name": args.id, "source": "manual",
            "lat": args.lat, "lon": args.lon, "alt_m": args.alt,
            "battery_pct": None, "timestamp": utc_now_iso(), "notes": args.notes,
        }])
        save_store_atomic(data_path, store)
        print(f"Logged manual check-in for {args.id}")
    elif args.cmd == "import-meshtastic":
        raw = Path(args.file).read_text(encoding="utf-8")
        beacons = parse_meshtastic_json_text(raw)
        upsert_beacons(store, beacons)
        save_store_atomic(data_path, store)
        print(f"Imported {len(beacons)} Meshtastic packet(s).")
    elif args.cmd == "import-aprs":
        p = Path(args.target)
        lines = p.read_text(encoding="utf-8").splitlines() if p.exists() else [args.target]
        beacons = [parse_aprs_position(l) for l in lines if l.strip()]
        upsert_beacons(store, beacons)
        save_store_atomic(data_path, store)
        print(f"Imported {len(beacons)} APRS position(s). Note: amateur radio license required to TX.")
    elif args.cmd == "import-inreach":
        p = Path(args.file)
        beacons = parse_inreach_text(p.read_text(encoding="utf-8"), p.name)
        upsert_beacons(store, beacons)
        save_store_atomic(data_path, store)
        print(f"Imported {len(beacons)} Garmin inReach MapShare point(s).")
    elif args.cmd == "demo":
        upsert_beacons(store, build_demo_beacons())
        save_store_atomic(data_path, store)
        print("Loaded 4 demo beacons into", data_path)
    elif args.cmd == "export-csv":
        ev = [evaluate_beacon(store["base_camp"], b, store.get("stale_threshold_min", DEFAULT_STALE_MIN)) for b in store["positions"]]
        export_csv(Path(args.file), sort_evaluated(ev, "farthest"))
        print(f"Exported {len(ev)} row(s) to {args.file}")
    elif args.cmd == "status":
        ev = sort_evaluated(
            [evaluate_beacon(store["base_camp"], b, args.stale_min) for b in store["positions"]],
            args.sort,
        )
        print(f"Base Camp: {store['base_camp']['name']} ({store['base_camp']['lat']:.5f}, {store['base_camp']['lon']:.5f})")
        print(f"{'ID':<20} {'SRC':<11} {'DIST (m / mi)':<18} {'BRG':<9} {'AGE(m)':<8} {'STATUS'}")
        for x in ev:
            status = "STALE!" if x["is_stale"] else "OK"
            dist_s = f"{x['dist']['m']:6.0f}m / {x['dist']['mi']:.2f}mi"
            brg_s = f"{x['bearing_deg']:5.1f}° {x['cardinal']}"
            print(f"{x['id']:<20} {x['source']:<11} {dist_s:<18} {brg_s:<9} {x['age_min']:<8.1f} {status}")
    else:
        parser.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
