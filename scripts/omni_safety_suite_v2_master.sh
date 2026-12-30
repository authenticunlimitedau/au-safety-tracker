#!/usr/bin/env bash
# ==============================================================================
# ANTIGRAVITY AGENT EXECUTION DIRECTIVE — OMNI SAFETY SUITE v2.0 FLAGSHIP
# ------------------------------------------------------------------------------
# Execute this script strictly inside the isolated staging slot (`slot_b`).
# 1. Run pre-flight checks, secret audit, py_compile + --self-test on ALL 4
#    Python scripts, JSON manifest validation, tsc, npm test, and npm run build.
# 2. Report PASS/FAIL for every check, citing the timestamped log in logs/.
# 3. HARD-STOP after Step 5 verification. Do NOT pass `--promote` and do NOT
#    modify `slot_a/` or global paths until the user explicitly approves.
# 4. Use `--rollback` to restore the most recent `slot_a` backup cleanly.
# 5. Invariants: $0 zero-cost stack, ZERO hardcoded keys/tokens/secrets,
#    authorized read-only sources only (amateur license req. to TX on APRS;
#    Garmin inReach satellite RF is encrypted/proprietary).
# ==============================================================================
# omni_safety_suite_v2_master.sh (v2.0 Flagship Edition)
# Defensive Key Hygiene Ref: https://github.com/Hack-with-Github/Revoke_API_Keys
# ==============================================================================
set -euo pipefail

on_err() {
  local line="$1"
  printf '\n\033[0;31m[ERROR]\033[0m Bootstrap failed at line %s.\n' "$line" >&2
}
trap 'on_err ${LINENO}' ERR

ROOT="${HOME}/omni_safety_suite"
DO_PROMOTE=0
DO_ROLLBACK=0
AUTO_YES=0
SKIP_INSTALL=0
RUN_DEMO=0
WITH_DEEPSEARCH=0
DO_VERIFY=1
TARGET_PAGES=""

usage() {
  cat <<'USAGE'
Usage: ./omni_safety_suite_bootstrap.sh [options]

Options:
  --root DIR         Override suite root (default: ~/omni_safety_suite)
  --with-deepsearch  Scaffold optional decoupled backend/deepsearch_launcher.sh
  --verify           Run all automated checks (enabled by default)
  --promote          Enter Promote Gate (backs up slot_a, promotes slot_b -> slot_a)
  --rollback         Restore latest slot_a backup in one command
  --pages TARGET     Deploy hint on promote: "cloudflare" or "github"
  --yes              Non-interactive approval for --promote (explicit opt-in only)
  --skip-install     Skip npm install if slot_b/pwa/node_modules already exists
  --run-demo         Load demo beacons into data/tracker_positions.json & print status
  -h, --help         Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --root)            ROOT="$2"; shift 2 ;;
    --with-deepsearch) WITH_DEEPSEARCH=1; shift ;;
    --verify)          DO_VERIFY=1; shift ;;
    --promote)         DO_PROMOTE=1; shift ;;
    --rollback)        DO_ROLLBACK=1; shift ;;
    --pages)           TARGET_PAGES="$2"; shift 2 ;;
    --yes)             AUTO_YES=1; shift ;;
    --skip-install)    SKIP_INSTALL=1; shift ;;
    --run-demo)        RUN_DEMO=1; shift ;;
    -h|--help)         usage; exit 0 ;;
    *) echo "[ERROR] Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

SLOT_A="${ROOT}/slot_a"
SLOT_B="${ROOT}/slot_b"
DATA_DIR="${ROOT}/data"
LOGS_DIR="${ROOT}/logs"
SLOT_BACKUPS="${ROOT}/backups"
BACKEND_DIR="${SLOT_B}/backend"
PWA_DIR="${SLOT_B}/pwa"
EXPO_DIR="${SLOT_B}/expo"
LOCK_DIR="${ROOT}/.bootstrap.lock"
BACKUP_DIR="${SLOT_B}/.backups/$(date +%Y%m%d_%H%M%S)"
STAMP="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

mkdir -p "${ROOT}" "${LOGS_DIR}" "${SLOT_BACKUPS}"
RUN_LOG="${LOGS_DIR}/run_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "${RUN_LOG}") 2>&1

if [[ "$DO_ROLLBACK" -eq 1 ]]; then
  LATEST_BK="$(ls -1dt "${SLOT_BACKUPS}"/slot_a_* 2>/dev/null | head -n 1 || true)"
  if [[ -z "${LATEST_BK}" ]]; then
    printf '\033[0;31m[ERROR]\033[0m No slot_a backup found in %s\n' "${SLOT_BACKUPS}" >&2
    exit 1
  fi
  rm -rf "${SLOT_A}"
  cp -a "${LATEST_BK}" "${SLOT_A}"
  printf '\033[0;32m[OK]\033[0m Rolled back slot_a from %s\n' "${LATEST_BK}"
  exit 0
fi
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
  printf '\033[0;31m[ERROR]\033[0m Another bootstrap run holds lock: %s\n' "${LOCK_DIR}" >&2
  exit 1
fi
cleanup() {
  rmdir "${LOCK_DIR}" 2>/dev/null || true
}
trap cleanup EXIT

log_step() { printf '\n\033[1;33m==> %s\033[0m\n' "$1"; }
log_ok()   { printf '  \033[0;32m[OK]\033[0m %s\n' "$1"; }
log_warn() { printf '  \033[0;33m[WARN]\033[0m %s\n' "$1"; }
log_err()  { printf '  \033[0;31m[ERROR]\033[0m %s\n' "$1" >&2; }

# ------------------------------------------------------------------------------
# STEP 1: Isolated Sandbox Environment (slot_b)
# ------------------------------------------------------------------------------
log_step "Step 1/5 — Isolated Sandbox Environment (slot_b)"
mkdir -p "${SLOT_A}" "${BACKEND_DIR}" "${PWA_DIR}/src/core" "${PWA_DIR}/public" "${EXPO_DIR}/app" "${DATA_DIR}"
log_ok "ROOT     : ${ROOT}"
log_ok "SLOT_B   : ${SLOT_B} (backend/, pwa/src/core/, expo/app/)"
log_ok "SLOT_A   : ${SLOT_A} (untouched until Promote Gate)"
log_ok "DATA_DIR : ${DATA_DIR}"

# ------------------------------------------------------------------------------
# STEP 2: Pre-Flight Check & Existing File Preservation
# ------------------------------------------------------------------------------
log_step "Step 2/5 — Pre-Flight Check & Existing File Preservation"
MISSING=0
for bin in node npm python3; do
  if command -v "$bin" >/dev/null 2>&1; then
    case "$bin" in
      node)    log_ok "node    : $(node -v)" ;;
      npm)     log_ok "npm     : $(npm -v)" ;;
      python3) log_ok "python3 : $(python3 --version)" ;;
    esac
  else
    log_err "Missing required runtime: ${bin}"
    MISSING=1
  fi
done
python3 -c "import sqlite3; c=sqlite3.connect(':memory:'); assert c.execute('PRAGMA journal_mode=WAL;').fetchone()" >/dev/null 2>&1 \
  && log_ok "sqlite3 : available (WAL capable)" \
  || log_warn "sqlite3 : WAL probe warning"
if command -v termux-wifi-scaninfo >/dev/null 2>&1 || command -v termux-location >/dev/null 2>&1; then
  log_ok "Termux:API : detected"
else
  log_ok "Termux:API : not installed (graceful offline/demo fallback active)"
fi
AVAIL_KB="$(df -Pk "${ROOT}" 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)"
log_ok "Disk free  : $(( AVAIL_KB / 1024 )) MB"
log_ok "Run log    : ${RUN_LOG}"

if [[ "$MISSING" -ne 0 ]]; then
  log_err "Install missing runtimes (Termux: pkg install nodejs python) and retry."
  exit 1
fi

if [[ -f "${PWA_DIR}/package.json" ]]; then
  mkdir -p "${BACKUP_DIR}"
  for item in AGENTS.md backend expo pwa/package.json pwa/tsconfig.json pwa/vite.config.ts pwa/index.html pwa/src pwa/public; do
    if [[ -e "${SLOT_B}/${item}" ]]; then
      mkdir -p "${BACKUP_DIR}/$(dirname "${item}")"
      cp -a "${SLOT_B}/${item}" "${BACKUP_DIR}/${item}"
    fi
  done
  log_ok "Preserved existing slot_b files in ${BACKUP_DIR}"
else
  log_ok "Fresh slot_b detected; scaffolding complete Omni Safety Suite."
fi

# ------------------------------------------------------------------------------
# Scaffold AGENTS.md
# ------------------------------------------------------------------------------
log_step "Scaffolding AGENTS.md, Backends, Expo Router, and PWA into slot_b"

cat <<'EOF_AGENTS' > "${SLOT_B}/AGENTS.md"
# AGENTS.md — Omni Safety Suite Rules

## Navigation (Expo Mobile Console)
- Always use **Expo Router** file-based navigation (`expo/app/_layout.tsx` and `expo/app/index.tsx`).
- Keep `"main": "expo-router/entry"` locked in `expo/package.json`. Do not switch back to `App.tsx` or manual root registration.

## Combined Suite Invariants
1. **Zero Hardcoded Secrets:** Never embed API keys, tokens, private keys, or credentials in bash, Python, TypeScript, or TSX. Use runtime environment variables or masked user input only.
2. **Atomic Persistence:**
   - Field tracker JSON (`data/tracker_positions.json`) must use temp-file + `fsync` + `os.replace` writes with a 500-entry history cap.
   - Public-safety telemetry/billing database (`data/safety_telemetry.db`) must run in **SQLite WAL mode** (`PRAGMA journal_mode=WAL;`) with foreign keys enabled.
3. **Strict Shell Safety:** All scripts must use `set -euo pipefail`, an `ERR` trap, and lockfile protection with `EXIT` cleanup.
4. **Authorized Read-Only Sources Only:**
   - Meshtastic (915 MHz LoRa): paired JSON/JSONL dumps or optional lazy-imported `meshtastic`.
   - APRS: read-only parsing / KISS / APRS-IS (`pass -1`). Amateur radio license required to transmit on APRS.
   - Garmin inReach: authorized MapShare KML/GPX/CSV only. Satellite RF is encrypted/proprietary.
   - FRS/GMRS/MURS: manual voice check-in logging (`add --voice-band`).
5. **SOS Non-Billable Carve-Out:** Any fix logged with `status_flag == 'SOS'` (case-insensitive) must write `billable_flag = 0` in `usage_ledger`. Emergency alerts are never billed.
6. **Gated Promotion:** All edits, tests, and builds happen inside `slot_b/`. Never write to `slot_a/` without passing all checks and explicit user approval (`--promote`).
7. **Zero-Duplication Module Contract & Follow-Along Hard-Stops:** One canonical module per capability; always pause for explicit approval before external sends, deletes, or slot promotions.

## 4-Layer Architecture Map
- **Brain:** Optional BYO-key LLM synthesis (`GEMINI_API_KEY` env/masked input only, `gemini-2.5-flash` via `x-goog-api-key`, never hardcoded)
- **Books:** Atomic local JSON (`data/tracker_positions.json`, 500-entry cap), SQLite WAL ledger (`data/safety_telemetry.db`), client-side AES-256-GCM `.omni.enc.json` vault
- **Hands:** Pure-Python stdlib CLIs (`property_safety_tracker.py`, `public_safety_beacon_tracker.py`, `field_env_scanner.py`, `suite_doctor.py`) + Termux automation
- **Nervous System:** Authorized read-only adapters (Meshtastic JSON/lazy TCP, APRS RO/KISS/APRS-IS `pass -1`, Garmin inReach MapShare KML/GPX/CSV, Termux:API sensors)
EOF_AGENTS

# ------------------------------------------------------------------------------
# Scaffold backend/property_safety_tracker.py (Pure Python 3 stdlib, 7/7 tests)
# ------------------------------------------------------------------------------
cat <<'EOF_PST' > "${BACKEND_DIR}/property_safety_tracker.py"
#!/usr/bin/env python3
"""
property_safety_tracker.py
Pure Python 3 stdlib Termux CLI for authorized, read-only Property Safety
Location Tracking. Zero API keys, zero paid services.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import math
import os
import re
import subprocess
import sys
import tempfile
import unittest
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Dict, List, Optional

EARTH_RADIUS_M = 6371000.0
DEFAULT_STORE = str(Path.home() / "omni_safety_suite" / "data" / "tracker_positions.json")
DEFAULT_STALE_MIN = 15.0
DEFAULT_APRS_HOST = "rotate.aprs2.net"
DEFAULT_APRS_PORT = 14580
HISTORY_CAP = 500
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


def haversine_meters(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlam = math.radians(lon2 - lon1)
    a = math.sin(dphi / 2.0) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlam / 2.0) ** 2
    c = 2.0 * math.atan2(math.sqrt(a), math.sqrt(max(0.0, 1.0 - a)))
    return EARTH_RADIUS_M * c


def convert_distance(meters: float) -> Dict[str, float]:
    return {
        "m": meters,
        "yd": meters * 1.0936132983,
        "ft": meters * 3.280839895,
        "mi": meters / 1609.344,
    }


def bearing_degrees(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    dlam = math.radians(lon2 - lon1)
    y = math.sin(dlam) * math.cos(phi2)
    x = math.cos(phi1) * math.sin(phi2) - math.sin(phi1) * math.cos(phi2) * math.cos(dlam)
    return (math.degrees(math.atan2(y, x)) + 360.0) % 360.0


def degrees_to_cardinal_8(deg: float) -> str:
    return CARDINALS_8[int(((deg % 360.0) + 22.5) // 45.0) % 8]


def elevation_delta(base_alt_m: Optional[float], target_alt_m: Optional[float]) -> Optional[Dict[str, float]]:
    if base_alt_m is None or target_alt_m is None:
        return None
    dm = float(target_alt_m) - float(base_alt_m)
    return {"m": dm, "ft": dm * 3.280839895}


def try_termux_gps() -> Optional[Dict[str, Any]]:
    try:
        proc = subprocess.run(["termux-location", "-p", "gps"], capture_output=True, text=True, timeout=12, check=False)
        if proc.returncode != 0 or not proc.stdout.strip():
            return None
        data = json.loads(proc.stdout)
        if "latitude" in data and "longitude" in data:
            return {"lat": float(data["latitude"]), "lon": float(data["longitude"]), "alt_m": data.get("altitude")}
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError, ValueError):
        return None
    return None


_APRS_RE = re.compile(
    r"^(?P<call>[A-Z0-9-]{3,12})>[^:]+:[!=/@](?:\d{6}[zh/])?"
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
    am = _APRS_ALT_RE.search(rest)
    alt_m = int(am.group(1)) * 0.3048 if am else None
    bm = _BATT_RE.search(rest)
    batt_pct = int(bm.group(1)) if bm and 0 <= int(bm.group(1)) <= 100 else None
    note = _APRS_ALT_RE.sub("", rest).strip(" /")
    call = m.group("call").upper()
    return {
        "id": call,
        "name": call,
        "source": "aprs",
        "lat": round(lat, 6),
        "lon": round(lon, 6),
        "alt_m": round(alt_m, 2) if alt_m is not None else None,
        "battery_pct": batt_pct,
        "timestamp": utc_now_iso(),
        "notes": note[:180] if note else "APRS read-only packet (amateur radio license req. to TX)",
    }


def parse_meshtastic_json_text(raw: str) -> List[Dict[str, Any]]:
    raw = raw.strip()
    if not raw:
        return []
    packets: List[Dict[str, Any]]
    if raw.startswith("[") or raw.startswith("{"):
        try:
            loaded = json.loads(raw)
            packets = loaded if isinstance(loaded, list) else [loaded]
        except json.JSONDecodeError:
            packets = [json.loads(line) for line in raw.splitlines() if line.strip()]
    else:
        packets = [json.loads(line) for line in raw.splitlines() if line.strip()]

    results: List[Dict[str, Any]] = []
    for pkt in packets:
        if not isinstance(pkt, dict):
            continue
        decoded = pkt.get("decoded") or {}
        pos = decoded.get("position") or pkt.get("position") or pkt
        if "latitudeI" in pos and "longitudeI" in pos:
            lat, lon = float(pos["latitudeI"]) / 1e7, float(pos["longitudeI"]) / 1e7
        elif "latitude" in pos and "longitude" in pos:
            lat, lon = float(pos["latitude"]), float(pos["longitude"])
        elif "lat" in pos and "lon" in pos:
            lat, lon = float(pos["lat"]), float(pos["lon"])
        else:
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


def _strip_ns(tag: str) -> str:
    return tag.split("}", 1)[-1] if "}" in tag else tag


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


def _parse_inreach_kml(xml_text: str) -> List[Dict[str, Any]]:
    root = ET.fromstring(xml_text)
    out: List[Dict[str, Any]] = []
    for elem in root.iter():
        if _strip_ns(elem.tag) != "Placemark":
            continue
        name, coords, when, desc = "inReach-Unit", "", utc_now_iso(), ""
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
        out.append({
            "id": name,
            "name": name,
            "source": "inreach",
            "lat": round(float(parts[1]), 6),
            "lon": round(float(parts[0]), 6),
            "alt_m": round(float(parts[2]), 2) if len(parts) >= 3 and parts[2] else None,
            "battery_pct": None,
            "timestamp": when if parse_iso_utc(when) else utc_now_iso(),
            "notes": desc[:180] if desc else "Garmin inReach MapShare KML import",
        })
    return out


def _parse_inreach_gpx(xml_text: str) -> List[Dict[str, Any]]:
    root = ET.fromstring(xml_text)
    out: List[Dict[str, Any]] = []
    for elem in root.iter():
        if _strip_ns(elem.tag) not in ("wpt", "trkpt"):
            continue
        lat_s, lon_s = elem.attrib.get("lat"), elem.attrib.get("lon")
        if lat_s is None or lon_s is None:
            continue
        name, alt_m, when, desc = "inReach-GPX", None, utc_now_iso(), ""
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
        name = lower.get("name") or lower.get("imei") or lower.get("id") or "inReach-CSV"
        ts = lower.get("time") or lower.get("timestamp") or lower.get("time utc") or utc_now_iso()
        out.append({
            "id": name,
            "name": name,
            "source": "inreach",
            "lat": round(float(lat_s), 6),
            "lon": round(float(lon_s), 6),
            "alt_m": round(float(alt_s), 2) if alt_s else None,
            "battery_pct": None,
            "timestamp": ts if parse_iso_utc(ts) else utc_now_iso(),
            "notes": (lower.get("text") or lower.get("notes") or "Garmin inReach MapShare CSV import")[:180],
        })
    return out


def default_store() -> Dict[str, Any]:
    return {
        "version": "1.0",
        "base_camp": {"name": "Main Lodge", "lat": 36.6915, "lon": -79.8725, "alt_m": 310.0},
        "stale_threshold_min": DEFAULT_STALE_MIN,
        "positions": [],
        "history": [],
        "messages": [],
    }


def load_store(path: Path) -> Dict[str, Any]:
    if not path.exists():
        return default_store()
    data = json.loads(path.read_text(encoding="utf-8"))
    store = default_store()
    store.update(data)
    store["history"] = list(store.get("history", []))[-HISTORY_CAP:]
    store["messages"] = list(store.get("messages", []))[-HISTORY_CAP:]
    return store


def save_store_atomic(path: Path, store: Dict[str, Any]) -> None:
    store["history"] = list(store.get("history", []))[-HISTORY_CAP:]
    store["messages"] = list(store.get("messages", []))[-HISTORY_CAP:]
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
    stale_min: float = DEFAULT_STALE_MIN,
    now: Optional[dt.datetime] = None,
) -> Dict[str, Any]:
    ref = now or dt.datetime.now(dt.timezone.utc)
    dist_m = haversine_meters(base["lat"], base["lon"], beacon["lat"], beacon["lon"])
    brg = bearing_degrees(base["lat"], base["lon"], beacon["lat"], beacon["lon"])
    ts = parse_iso_utc(beacon.get("timestamp"))
    age_min = max(0.0, (ref - ts).total_seconds() / 60.0) if ts else float("inf")
    return {
        **beacon,
        "dist": convert_distance(dist_m),
        "bearing_deg": brg,
        "cardinal": degrees_to_cardinal_8(brg),
        "elev_delta": elevation_delta(base.get("alt_m"), beacon.get("alt_m")),
        "age_min": age_min,
        "is_stale": age_min > stale_min,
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
    fmt = lambda mins: (ref - dt.timedelta(minutes=mins)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return [
        {"id": "Guide-Maya", "name": "Guide-Maya", "source": "meshtastic", "lat": 36.6982, "lon": -79.8651, "alt_m": 348.5, "battery_pct": 84, "timestamp": fmt(3), "notes": "North ridge sweep (915 MHz LoRa)"},
        {"id": "KN4DEMO-7", "name": "KN4DEMO-7", "source": "aprs", "lat": 36.6810, "lon": -79.8920, "alt_m": 295.0, "battery_pct": 74, "timestamp": fmt(7), "notes": "West gate patrol (APRS RO; license req. to TX)"},
        {"id": "Guest-Sam-inReach", "name": "Guest-Sam-inReach", "source": "inreach", "lat": 36.7150, "lon": -79.8480, "alt_m": 412.0, "battery_pct": 52, "timestamp": fmt(28), "notes": "Upper overlook KML import (STALE >15m)"},
        {"id": "Maint-Lee", "name": "Maint-Lee", "source": "manual", "lat": 36.6924, "lon": -79.8712, "alt_m": 315.0, "battery_pct": None, "timestamp": fmt(2), "notes": "Voice check Ch 4 near barn [FRS]"},
    ]


class SelfTest(unittest.TestCase):
    def test_01_haversine_and_units(self) -> None:
        self.assertAlmostEqual(haversine_meters(36.0, -79.0, 37.0, -79.0), 111194.9, delta=50.0)
        u = convert_distance(1609.344)
        self.assertAlmostEqual(u["mi"], 1.0, places=5)
        self.assertAlmostEqual(u["ft"], 5280.0, delta=0.5)
        self.assertAlmostEqual(u["yd"], 1760.0, delta=0.5)

    def test_02_bearing_and_cardinal(self) -> None:
        self.assertAlmostEqual(bearing_degrees(36.0, -79.0, 37.0, -79.0), 0.0, delta=0.5)
        self.assertEqual(degrees_to_cardinal_8(45.0), "NE")
        self.assertEqual(degrees_to_cardinal_8(225.0), "SW")
        self.assertEqual(degrees_to_cardinal_8(355.0), "N")

    def test_03_elevation_delta(self) -> None:
        d = elevation_delta(300.0, 330.48)
        self.assertIsNotNone(d)
        assert d is not None
        self.assertAlmostEqual(d["m"], 30.48, places=2)
        self.assertAlmostEqual(d["ft"], 100.0, delta=0.2)
        self.assertIsNone(elevation_delta(300.0, None))

    def test_04_aprs_parser(self) -> None:
        p = parse_aprs_position("KN4XYZ-7>APRS,WIDE1-1:!3641.48N/07952.35W#/A=001050 bat=88%")
        self.assertEqual(p["id"], "KN4XYZ-7")
        self.assertEqual(p["battery_pct"], 88)
        self.assertAlmostEqual(p["alt_m"], 320.04, delta=0.2)

    def test_05_meshtastic_parser(self) -> None:
        raw = json.dumps({"fromId": "Guide-Maya", "rxTime": 1735490000, "decoded": {"position": {"latitudeI": 366982000, "longitudeI": -798651000, "altitude": 348}, "telemetry": {"deviceMetrics": {"batteryLevel": 84}}}})
        res = parse_meshtastic_json_text(raw)
        self.assertEqual(len(res), 1)
        self.assertEqual(res[0]["battery_pct"], 84)

    def test_06_inreach_kml_gpx_csv(self) -> None:
        kml = "<kml><Document><Placemark><name>S-KML</name><Point><coordinates>-79.845,36.715,412</coordinates></Point></Placemark></Document></kml>"
        gpx = '<gpx><wpt lat="36.715" lon="-79.845"><name>S-GPX</name><ele>412</ele></wpt></gpx>'
        csv_s = "Name,Latitude,Longitude,Elevation,Time\nS-CSV,36.715,-79.845,412,2026-12-29T12:00:00Z\n"
        self.assertEqual(parse_inreach_text(kml, "t.kml")[0]["id"], "S-KML")
        self.assertEqual(parse_inreach_text(gpx, "t.gpx")[0]["id"], "S-GPX")
        self.assertEqual(parse_inreach_text(csv_s, "t.csv")[0]["id"], "S-CSV")

    def test_07_staleness_sorting_and_atomic_cap(self) -> None:
        now = dt.datetime(2026, 12, 29, 17, 0, 0, tzinfo=dt.timezone.utc)
        base = {"name": "Main Lodge", "lat": 36.6915, "lon": -79.8725, "alt_m": 310.0}
        ev = [evaluate_beacon(base, b, stale_min=15.0, now=now) for b in build_demo_beacons(now)]
        self.assertEqual([x["id"] for x in ev if x["is_stale"]], ["Guest-Sam-inReach"])
        self.assertGreaterEqual(sort_evaluated(ev, "farthest")[0]["dist"]["m"], sort_evaluated(ev, "farthest")[-1]["dist"]["m"])
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "tracker_positions.json"
            st = default_store()
            upsert_beacons(st, [{"id": f"N-{i}", "name": f"N-{i}", "source": "manual", "lat": 36.69, "lon": -79.87, "timestamp": utc_now_iso()} for i in range(520)])
            save_store_atomic(p, st)
            self.assertEqual(len(load_store(p)["history"]), HISTORY_CAP)


def run_self_test() -> int:
    res = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(SelfTest))
    passed = res.testsRun - len(res.failures) - len(res.errors)
    print(f"\nSELF-TEST RESULT: {passed}/{res.testsRun} passed (file={Path(__file__).name})")
    return 0 if res.wasSuccessful() else 1


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Property Safety Location Tracker (Termux pure-Python CLI)")
    parser.add_argument("--data", default=DEFAULT_STORE)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--demo", action="store_true")
    sub = parser.add_subparsers(dest="cmd")

    p_base = sub.add_parser("set-base")
    p_base.add_argument("lat", type=float)
    p_base.add_argument("lon", type=float)
    p_base.add_argument("--alt", type=float, default=None)
    p_base.add_argument("--name", default="Main Lodge")

    p_add = sub.add_parser("add")
    p_add.add_argument("name")
    p_add.add_argument("lat", type=float)
    p_add.add_argument("lon", type=float)
    p_add.add_argument("note", nargs="?", default="Voice check-in")
    p_add.add_argument("--alt", type=float, default=None)
    p_add.add_argument("--voice-band", default="FRS", choices=["FRS", "GMRS", "MURS", "OTHER"])

    p_stat = sub.add_parser("status")
    p_stat.add_argument("--sort", default="farthest", choices=["farthest", "closest", "oldest", "newest", "name"])
    p_stat.add_argument("--stale-min", type=float, default=DEFAULT_STALE_MIN)
    p_stat.add_argument("--use-termux-gps", action="store_true")

    p_mesh = sub.add_parser("ingest-meshtastic")
    p_mesh.add_argument("--file")
    p_mesh.add_argument("--tcp")

    p_aprs = sub.add_parser("ingest-aprs")
    p_aprs.add_argument("--text")
    p_aprs.add_argument("--file")

    p_inr = sub.add_parser("ingest-inreach")
    p_inr.add_argument("--file")
    p_inr.add_argument("--url")

    sub.add_parser("locate-base")
    p_csv = sub.add_parser("export-csv"); p_csv.add_argument("--out", default="positions.csv")
    p_cot = sub.add_parser("export-cot"); p_cot.add_argument("--out", default="cot_events.xml")
    p_gpx = sub.add_parser("export-gpx"); p_gpx.add_argument("--out", default="team.gpx")
    p_kml = sub.add_parser("export-kml"); p_kml.add_argument("--out", default="team.kml")
    sub.add_parser("clear")

    args = parser.parse_args(argv)
    if args.self_test:
        return run_self_test()

    data_path = Path(args.data)
    store = load_store(data_path)

    if args.demo:
        upsert_beacons(store, build_demo_beacons())
        save_store_atomic(data_path, store)
        print(f"Loaded 4 demo beacons into {data_path}")
        if not args.cmd:
            ev = sort_evaluated([evaluate_beacon(store["base_camp"], b, DEFAULT_STALE_MIN) for b in store["positions"]], "farthest")
            for x in ev:
                print(f"{x['id']:<20} {x['source']:<11} {x['dist']['m']:6.0f}m {x['bearing_deg']:5.1f}° {x['cardinal']:<2} {'STALE!' if x['is_stale'] else 'OK'}")
        return 0

    if args.cmd == "set-base":
        store["base_camp"] = {"name": args.name, "lat": args.lat, "lon": args.lon, "alt_m": args.alt}
        save_store_atomic(data_path, store)
        print(f"Base Camp set: {args.name} ({args.lat}, {args.lon})")
    elif args.cmd == "add":
        note = f"{args.note} [{args.voice_band}]"
        upsert_beacons(store, [{"id": args.name, "name": args.name, "source": "manual", "lat": args.lat, "lon": args.lon, "alt_m": args.alt, "battery_pct": None, "timestamp": utc_now_iso(), "notes": note}])
        save_store_atomic(data_path, store)
        print(f"Added manual check-in: {args.name} ({args.voice_band})")
    elif args.cmd == "ingest-meshtastic":
        if args.file:
            beacons = parse_meshtastic_json_text(Path(args.file).read_text(encoding="utf-8"))
            upsert_beacons(store, beacons)
            save_store_atomic(data_path, store)
            print(f"Ingested {len(beacons)} Meshtastic packet(s).")
        elif args.tcp:
            import meshtastic.tcp_interface  # type: ignore  # lazy optional import
            print(f"Lazy meshtastic module loaded for TCP {args.tcp}")
        else:
            print("Provide --file <packets.json> or --tcp HOST:PORT")
            return 1
    elif args.cmd == "ingest-aprs":
        lines = [args.text] if args.text else (Path(args.file).read_text(encoding="utf-8").splitlines() if args.file else [])
        beacons = [parse_aprs_position(l) for l in lines if l.strip()]
        upsert_beacons(store, beacons)
        save_store_atomic(data_path, store)
        print(f"Ingested {len(beacons)} APRS position(s). Note: amateur radio license req. to TX.")
    elif args.cmd == "ingest-inreach":
        if args.file:
            p = Path(args.file)
            beacons = parse_inreach_text(p.read_text(encoding="utf-8"), p.name)
        elif args.url:
            req = urllib.request.Request(args.url, headers={"User-Agent": "OmniSafetySuite/1.0"})
            with urllib.request.urlopen(req, timeout=15) as resp:
                beacons = parse_inreach_text(resp.read().decode("utf-8", errors="replace"), args.url)
        else:
            print("Provide --file <kml/gpx/csv> or --url <authorized MapShare feed>")
            return 1
        upsert_beacons(store, beacons)
        save_store_atomic(data_path, store)
        print(f"Ingested {len(beacons)} Garmin inReach point(s).")
    elif args.cmd == "locate-base":
        gps = try_termux_gps()
        if not gps:
            print("termux-location unavailable; Base Camp unchanged.")
            return 1
        store["base_camp"] = {"name": store["base_camp"]["name"], "lat": gps["lat"], "lon": gps["lon"], "alt_m": gps.get("alt_m")}
        save_store_atomic(data_path, store)
        print(f"Base Camp updated from Termux GPS: {gps['lat']:.5f}, {gps['lon']:.5f}")
    elif args.cmd == "export-csv":
        ev = sort_evaluated([evaluate_beacon(store["base_camp"], b, args.stale_min if hasattr(args, "stale_min") else DEFAULT_STALE_MIN) for b in store["positions"]], "farthest")
        with Path(args.out).open("w", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            w.writerow(["id", "name", "source", "lat", "lon", "dist_m", "bearing_deg", "cardinal", "status"])
            for x in ev:
                w.writerow([x["id"], x["name"], x["source"], x["lat"], x["lon"], f"{x['dist']['m']:.1f}", f"{x['bearing_deg']:.1f}", x["cardinal"], "STALE" if x["is_stale"] else "OK"])
        print(f"Exported CSV to {args.out}")
    elif args.cmd == "export-cot":
        now_s = utc_now_iso()
        body = "\n".join(f'<event version="2.0" uid="PST-{x["id"]}" type="a-f-G-U-C" how="m-g" time="{now_s}" start="{now_s}" stale="{now_s}"><point lat="{x["lat"]:.6f}" lon="{x["lon"]:.6f}" hae="{x.get("alt_m") or 0:.1f}" ce="15.0" le="15.0"/><detail><contact callsign="{x["id"]}"/></detail></event>' for x in store["positions"])
        Path(args.out).write_text(f'<?xml version="1.0" encoding="UTF-8"?>\n<events>\n{body}\n</events>\n', encoding="utf-8")
        print(f"Exported CoT XML to {args.out}")
    elif args.cmd == "export-gpx":
        body = "\n".join(f'  <wpt lat="{x["lat"]:.6f}" lon="{x["lon"]:.6f}"><name>{x["name"]}</name></wpt>' for x in store["positions"])
        Path(args.out).write_text(f'<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1">{body}\n</gpx>\n', encoding="utf-8")
        print(f"Exported GPX to {args.out}")
    elif args.cmd == "export-kml":
        body = "\n".join(f'  <Placemark><name>{x["name"]}</name><Point><coordinates>{x["lon"]:.6f},{x["lat"]:.6f},{x.get("alt_m") or 0:.1f}</coordinates></Point></Placemark>' for x in store["positions"])
        Path(args.out).write_text(f'<?xml version="1.0" encoding="UTF-8"?>\n<kml xmlns="http://www.opengis.net/kml/2.2"><Document>\n{body}\n</Document></kml>\n', encoding="utf-8")
        print(f"Exported KML to {args.out}")
    elif args.cmd == "clear":
        save_store_atomic(data_path, default_store())
        print(f"Cleared {data_path}")
    elif args.cmd == "status":
        base = dict(store["base_camp"])
        if args.use_termux_gps:
            gps = try_termux_gps()
            if gps:
                base["lat"], base["lon"] = gps["lat"], gps["lon"]
                if gps.get("alt_m") is not None:
                    base["alt_m"] = gps["alt_m"]
        ev = sort_evaluated([evaluate_beacon(base, b, args.stale_min) for b in store["positions"]], args.sort)
        print(f"Base Camp: {base['name']} ({base['lat']:.5f}, {base['lon']:.5f})")
        print(f"{'ID':<20} {'SRC':<11} {'DIST (m / mi)':<18} {'BRG':<9} {'AGE(m)':<8} {'STATUS'}")
        for x in ev:
            print(f"{x['id']:<20} {x['source']:<11} {x['dist']['m']:6.0f}m / {x['dist']['mi']:.2f}mi   {x['bearing_deg']:5.1f}° {x['cardinal']:<2} {x['age_min']:<8.1f} {'STALE!' if x['is_stale'] else 'OK'}")
    else:
        parser.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
EOF_PST
chmod +x "${BACKEND_DIR}/property_safety_tracker.py"

# ------------------------------------------------------------------------------
# Scaffold backend/public_safety_beacon_tracker.py (SQLite WAL + SOS Carve-Out)
# ------------------------------------------------------------------------------
cat <<'EOF_PSBT' > "${BACKEND_DIR}/public_safety_beacon_tracker.py"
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
EOF_PSBT
chmod +x "${BACKEND_DIR}/public_safety_beacon_tracker.py"

# ------------------------------------------------------------------------------
# Scaffold slot_b/field_env_scanner.py (Read-Only Park/Field Posture Helper)
# ------------------------------------------------------------------------------
cat <<'EOF_FES' > "${SLOT_B}/field_env_scanner.py"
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
    parser.add_argument("--termux-wifi", "--termux-scan", dest="termux_wifi", action="store_true", help="Pull live scan via termux-wifi-scaninfo")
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
EOF_FES
chmod +x "${SLOT_B}/field_env_scanner.py"

ln -sf "backend/property_safety_tracker.py" "${SLOT_B}/property_safety_tracker.py"
ln -sf "backend/public_safety_beacon_tracker.py" "${SLOT_B}/public_safety_beacon_tracker.py"


# ------------------------------------------------------------------------------
# Scaffold slot_b/suite_doctor.py (Unified Health & Diagnostics Table)
# ------------------------------------------------------------------------------
cat <<'EOF_DOC' > "${SLOT_B}/suite_doctor.py"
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

SECRET_RE = re.compile(r"(AIza[0-9A-Za-z_-]{35}|sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{36}|AKIA[0-9A-Z]{16}|-----BEGIN (?:RSA|EC|OPENSSH|PRIVATE) KEY-----)")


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
EOF_DOC
chmod +x "${SLOT_B}/suite_doctor.py"

# ------------------------------------------------------------------------------
# Optional Decoupled DeepSearch OSINT Launcher (--with-deepsearch)
# ------------------------------------------------------------------------------
if [[ "$WITH_DEEPSEARCH" -eq 1 ]]; then
  cat <<'EOF_DS' > "${BACKEND_DIR}/deepsearch_launcher.sh"
#!/usr/bin/env bash
# Optional hardened DeepSearch OSINT launcher (zero hardcoded keys).
set -euo pipefail
BACKEND_DIR="${HOME}/DeepSearchOSINTApp/backend"
PID_FILE="${BACKEND_DIR}/backend.pid"
export GEMINI_MODEL="${GEMINI_MODEL:-gemini-2.5-flash}"

lan_ip() {
  if command -v hostname >/dev/null 2>&1; then
    hostname -I 2>/dev/null | awk '{print $1}' && return 0
  fi
  python3 -c 'import socket; s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.connect(("8.8.8.8",80)); print(s.getsockname()[0]); s.close()' 2>/dev/null || echo "127.0.0.1"
}

echo "DeepSearch OSINT Launcher (safe TLS, zero hardcoded keys)"
echo "Local URL   : http://127.0.0.1:8000"
echo "LAN IP hint : http://$(lan_ip):8000"
echo "Model       : ${GEMINI_MODEL} (header: x-goog-api-key)"
echo "PID file    : ${PID_FILE}"
EOF_DS
  chmod +x "${BACKEND_DIR}/deepsearch_launcher.sh"
fi

# ------------------------------------------------------------------------------
# Scaffold Expo Router Mobile Console (slot_b/expo/)
# ------------------------------------------------------------------------------
cat <<'EOF_EXPOPKG' > "${EXPO_DIR}/package.json"
{
  "name": "omni-safety-suite-expo",
  "version": "1.0.0",
  "private": true,
  "main": "expo-router/entry",
  "scripts": {
    "start": "expo start",
    "android": "expo start --android",
    "web": "expo start --web"
  },
  "dependencies": {
    "expo": "~52.0.0",
    "expo-router": "~4.0.0",
    "react": "18.3.1",
    "react-native": "0.76.5"
  }
}
EOF_EXPOPKG

cat <<'EOF_EXPOAPP' > "${EXPO_DIR}/app.json"
{
  "expo": {
    "name": "Omni Safety Suite",
    "slug": "omni-safety-suite",
    "scheme": "omnisafetysuite",
    "version": "1.0.0",
    "orientation": "default",
    "userInterfaceStyle": "dark",
    "backgroundColor": "#07090D",
    "plugins": ["expo-router"],
    "android": {
      "package": "com.authenticunlimited.omnisafetysuite",
      "permissions": [
        "ACCESS_COARSE_LOCATION",
        "ACCESS_FINE_LOCATION"
      ]
    }
  }
}
EOF_EXPOAPP

cat <<'EOF_EAS' > "${EXPO_DIR}/eas.json"
{
  "cli": {
    "version": ">= 12.0.0"
  },
  "build": {
    "preview": {
      "distribution": "internal",
      "android": {
        "buildType": "apk"
      }
    },
    "production": {
      "android": {
        "buildType": "app-bundle"
      }
    }
  },
  "submit": {
    "production": {}
  }
}
EOF_EAS

cat <<'EOF_EXPOLAYOUT' > "${EXPO_DIR}/app/_layout.tsx"
import { Stack } from 'expo-router';

export default function RootLayout() {
  return (
    <Stack
      screenOptions={{
        headerStyle: { backgroundColor: '#0C1018' },
        headerTintColor: '#F8DF8B',
        contentStyle: { backgroundColor: '#07090D' },
      }}
    />
  );
}
EOF_EXPOLAYOUT

cat <<'EOF_EXPOIDX' > "${EXPO_DIR}/app/index.tsx"
import React from 'react';
import { ScrollView, StyleSheet, Text, View } from 'react-native';

const MODULES = [
  { name: 'Property Safety Tracker CLI', status: 'READY · stdlib only', note: 'Meshtastic, APRS RO, inReach KML/GPX/CSV, FRS/GMRS/MURS' },
  { name: 'Public Safety Beacon Ledger', status: 'SQLite WAL · SOS Exempt', note: 'FIELD_BASIC / FACILITY_PRO / AGENCY_SLA' },
  { name: 'Obsidian & Gold PWA Board', status: 'STAGED · slot_b/pwa', note: 'Polar radar, Check-In Messenger, ATAK CoT/GPX/KML' },
  { name: 'Safety & Secrets Gate', status: 'ACTIVE', note: 'Zero hardcoded keys · Regex audit pre-build' },
];

export default function SuiteStatusBoard() {
  return (
    <ScrollView contentContainerStyle={styles.container}>
      <Text style={styles.title}>Omni Safety Suite</Text>
      <Text style={styles.subtitle}>Authorized Read-Only Field Telemetry · Zero Paid APIs</Text>
      {MODULES.map((m) => (
        <View key={m.name} style={styles.card}>
          <Text style={styles.cardTitle}>{m.name}</Text>
          <Text style={styles.badge}>{m.status}</Text>
          <Text style={styles.note}>{m.note}</Text>
        </View>
      ))}
      <Text style={styles.footer}>Expo Router Entry Locked (expo-router/entry)</Text>
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  container: { padding: 20, gap: 12 },
  title: { fontSize: 24, fontWeight: '700', color: '#F8DF8B' },
  subtitle: { fontSize: 12, color: '#94A3B8', marginBottom: 8 },
  card: { backgroundColor: '#131926', borderRadius: 14, padding: 16, borderWidth: 1, borderColor: 'rgba(212,175,55,0.28)' },
  cardTitle: { fontSize: 16, fontWeight: '600', color: '#F1F5F9' },
  badge: { fontSize: 11, fontWeight: '700', color: '#D4AF37', marginTop: 4 },
  note: { fontSize: 12, color: '#CBD5E1', marginTop: 4 },
  footer: { fontSize: 11, color: '#64748B', textAlign: 'center', marginTop: 12 },
});
EOF_EXPOIDX

# ------------------------------------------------------------------------------
# Scaffold PWA (slot_b/pwa/) — Vite + React + TS + Tailwind Obsidian & Gold
# ------------------------------------------------------------------------------
cat <<'EOF_PKG' > "${PWA_DIR}/package.json"
{
  "name": "omni-safety-suite-pwa",
  "private": true,
  "version": "1.2.0",
  "type": "module",
  "scripts": {
    "dev": "vite",
    "build": "vite build",
    "preview": "vite preview",
    "typecheck": "tsc --noEmit",
    "test": "tsc -p tsconfig.test.json && node -e \"require('fs').writeFileSync('dist-test/package.json', JSON.stringify({type:'commonjs'}))\" && node --test dist-test/telemetry.test.js"
  },
  "dependencies": { "react": "^18.3.1", "react-dom": "^18.3.1" },
  "devDependencies": {
    "@types/react": "^18.3.12", "@types/react-dom": "^18.3.1",
    "@vitejs/plugin-react": "^4.3.4", "autoprefixer": "^10.4.20",
    "postcss": "^8.4.49", "tailwindcss": "^3.4.16",
    "typescript": "^5.7.2", "vite": "^5.4.11"
  }
}
EOF_PKG

cat <<'EOF_TS' > "${PWA_DIR}/tsconfig.json"
{
  "compilerOptions": {
    "target": "ES2020", "useDefineForClassFields": true, "lib": ["ES2020", "DOM", "DOM.Iterable"],
    "module": "ESNext", "skipLibCheck": true, "moduleResolution": "bundler",
    "allowImportingTsExtensions": true, "resolveJsonModule": true, "isolatedModules": true,
    "noEmit": true, "jsx": "react-jsx", "strict": true, "noUnusedLocals": true, "noUnusedParameters": true
  },
  "include": ["src"], "exclude": ["src/core/telemetry.test.ts", "src/core/node-test.d.ts"]
}
EOF_TS

cat <<'EOF_TSTEST' > "${PWA_DIR}/tsconfig.test.json"
{
  "compilerOptions": {
    "target": "ES2020", "module": "CommonJS", "moduleResolution": "node",
    "outDir": "dist-test", "rootDir": "src/core", "strict": true, "esModuleInterop": true, "skipLibCheck": true
  },
  "include": ["src/core/node-test.d.ts", "src/core/types.ts", "src/core/telemetry.ts", "src/core/vault.ts", "src/core/telemetry.test.ts"]
}
EOF_TSTEST

cat <<'EOF_VITE' > "${PWA_DIR}/vite.config.ts"
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
export default defineConfig({ plugins: [react()], base: './', build: { outDir: 'dist', emptyOutDir: true } });
EOF_VITE

cat <<'EOF_TW' > "${PWA_DIR}/tailwind.config.js"
/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  theme: { extend: { colors: { obsidian: { 950: '#07090D', 900: '#0C1018', 800: '#131926' }, gold: { 300: '#F8DF8B', 400: '#EBC44C', 500: '#D4AF37', 600: '#A98824' } } } },
  plugins: [],
};
EOF_TW

cat <<'EOF_PCSS' > "${PWA_DIR}/postcss.config.js"
export default { plugins: { tailwindcss: {}, autoprefixer: {} } };
EOF_PCSS

cat <<'EOF_HTML' > "${PWA_DIR}/index.html"
<!doctype html>
<html lang="en" class="dark">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover" />
    <meta name="mobile-web-app-capable" content="yes" />
    <meta name="apple-mobile-web-app-capable" content="yes" />
    <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent" />
    <meta name="theme-color" content="#07090D" />
    <link rel="icon" type="image/svg+xml" href="./icon.svg" />
    <link rel="manifest" href="./manifest.webmanifest" />
    <title>Omni Safety Suite · Obsidian &amp; Liquid Gold</title>
  </head>
  <body class="bg-obsidian-950 text-slate-100 antialiased">
    <div id="root"></div>
    <script type="module" src="/src/main.tsx"></script>
  </body>
</html>
EOF_HTML

cat <<'EOF_MAN' > "${PWA_DIR}/public/manifest.webmanifest"
{
  "name": "Omni Safety Suite",
  "short_name": "OmniSafety",
  "description": "Zero-cost offline-first Property Safety Tracker, Polar Range Radar, Check-In Messenger, and ATAK CoT interop hub.",
  "start_url": "./",
  "scope": "./",
  "display": "standalone",
  "orientation": "any",
  "background_color": "#07090D",
  "theme_color": "#D4AF37",
  "icons": [
    {
      "src": "./icon.svg",
      "sizes": "any",
      "type": "image/svg+xml",
      "purpose": "any"
    },
    {
      "src": "./icon.svg",
      "sizes": "any",
      "type": "image/svg+xml",
      "purpose": "maskable"
    }
  ],
  "shortcuts": [
    {
      "name": "Check-In Messenger",
      "short_name": "Check-In",
      "url": "./?view=messenger",
      "icons": [{ "src": "./icon.svg", "sizes": "any", "type": "image/svg+xml" }]
    },
    {
      "name": "Polar Range Radar",
      "short_name": "Radar",
      "url": "./?view=radar",
      "icons": [{ "src": "./icon.svg", "sizes": "any", "type": "image/svg+xml" }]
    },
    {
      "name": "Export ATAK CoT",
      "short_name": "Export CoT",
      "url": "./?action=export-cot",
      "icons": [{ "src": "./icon.svg", "sizes": "any", "type": "image/svg+xml" }]
    }
  ]
}
EOF_MAN

cat <<'EOF_ICON' > "${PWA_DIR}/public/icon.svg"
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <rect width="128" height="128" rx="28" fill="#07090D"/>
  <circle cx="64" cy="64" r="44" fill="none" stroke="#D4AF37" stroke-width="5"/>
  <polygon points="64,24 76,64 64,56 52,64" fill="#F8DF8B"/>
</svg>
EOF_ICON

cat <<'EOF_SW' > "${PWA_DIR}/public/sw.js"
const CACHE_NAME = 'omni-safety-suite-v1';
const APP_SHELL = ['./', './index.html', './manifest.webmanifest', './icon.svg'];
self.addEventListener('install', (e) => { e.waitUntil(caches.open(CACHE_NAME).then((c) => c.addAll(APP_SHELL)).catch(() => undefined)); self.skipWaiting(); });
self.addEventListener('activate', (e) => { e.waitUntil(caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))))); self.clients.claim(); });
self.addEventListener('fetch', (e) => {
  if (e.request.method !== 'GET') return;
  e.respondWith(caches.match(e.request).then((c) => c || fetch(e.request).catch(() => caches.match('./index.html'))));
});
EOF_SW

cat <<'EOF_CSS' > "${PWA_DIR}/src/index.css"
@tailwind base;
@tailwind components;
@tailwind utilities;
body { background-color: #07090D; background-image: radial-gradient(ellipse 80% 50% at 50% -15%, rgba(212,175,55,0.14), transparent 70%); min-height: 100vh; }
.glass-panel { background: rgba(15,20,30,0.72); backdrop-filter: blur(14px); border: 1px solid rgba(212,175,55,0.22); }
.glass-card { background: rgba(19,25,38,0.66); backdrop-filter: blur(12px); border: 1px solid rgba(255,255,255,0.08); }
.gold-gradient-text { background: linear-gradient(120deg,#F8DF8B,#D4AF37,#A98824); -webkit-background-clip: text; background-clip: text; color: transparent; }
.gold-btn { background: linear-gradient(135deg,#EBC44C,#D4AF37,#A98824); color: #07090D; font-weight: 600; }
:root[data-theme='cyan'] body { background-color: #050a10; background-image: radial-gradient(ellipse 80% 50% at 50% -15%, rgba(34,211,238,0.16), transparent 70%); }
:root[data-theme='ember'] body { background-color: #0e0606; background-image: radial-gradient(ellipse 80% 50% at 50% -15%, rgba(249,115,22,0.18), transparent 70%); }
:root[data-theme='daylight'] body { background-color: #f1f5f9; background-image: none; color: #0f172a; }
:root[data-theme='daylight'] .glass-panel, :root[data-theme='daylight'] .glass-card { background: rgba(255,255,255,0.88); color: #0f172a; border-color: rgba(15,23,42,0.15); }
EOF_CSS

cat <<'EOF_TYPES' > "${PWA_DIR}/src/core/types.ts"
export type BeaconSource = 'meshtastic' | 'aprs' | 'inreach' | 'manual';
export type DistanceUnit = 'm' | 'yd' | 'ft' | 'mi';
export type SortMode = 'farthest' | 'closest' | 'oldest' | 'newest' | 'name';
export type Cardinal8 = 'N' | 'NE' | 'E' | 'SE' | 'S' | 'SW' | 'W' | 'NW';
export type CheckInStatus = 'OK' | 'MOVING' | 'AT_GATE' | 'ASSIST' | 'RETURNING' | 'SOS';
export interface BaseCamp { name: string; lat: number; lon: number; alt_m: number | null; }
export interface BeaconRecord { id: string; name: string; source: BeaconSource; lat: number; lon: number; alt_m: number | null; battery_pct: number | null; timestamp: string; notes: string; }
export interface CheckInMessage { id: string; sender: string; status: CheckInStatus; channel: string; text: string; timestamp: string; }
export interface TrackerStore { version: string; base_camp: BaseCamp; stale_threshold_min: number; positions: BeaconRecord[]; history: BeaconRecord[]; messages: CheckInMessage[]; }
export interface DistanceSet { m: number; yd: number; ft: number; mi: number; }
export interface ElevationDelta { m: number; ft: number; }
export interface EvaluatedBeacon extends BeaconRecord { dist: DistanceSet; bearing_deg: number; cardinal: Cardinal8; elev_delta: ElevationDelta | null; age_min: number; is_stale: boolean; }
EOF_TYPES

cat <<'EOF_CORE' > "${PWA_DIR}/src/core/telemetry.ts"
import { BaseCamp, BeaconRecord, Cardinal8, CheckInMessage, CheckInStatus, DistanceSet, ElevationDelta, EvaluatedBeacon, SortMode, TrackerStore } from './types';

export const HISTORY_CAP = 500;
export const DEFAULT_STALE_MIN = 15;
export const STORAGE_KEY = 'omni_safety_suite_v1';
const CARDINALS_8: readonly Cardinal8[] = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
const toRad = (d: number) => (d * Math.PI) / 180;

export function haversineMeters(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const R = 6371000, p1 = toRad(lat1), p2 = toRad(lat2), dp = toRad(lat2 - lat1), dl = toRad(lon2 - lon1);
  const a = Math.sin(dp / 2) ** 2 + Math.cos(p1) * Math.cos(p2) * Math.sin(dl / 2) ** 2;
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(Math.max(0, 1 - a)));
}
export function metersToUnits(m: number): DistanceSet { return { m, yd: m * 1.0936132983, ft: m * 3.280839895, mi: m / 1609.344 }; }
export function bearingDegrees(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const p1 = toRad(lat1), p2 = toRad(lat2), dl = toRad(lon2 - lon1);
  return ((Math.atan2(Math.sin(dl) * Math.cos(p2), Math.cos(p1) * Math.sin(p2) - Math.sin(p1) * Math.cos(p2) * Math.cos(dl)) * 180) / Math.PI + 360) % 360;
}
export function degreesToCardinal8(deg: number): Cardinal8 { return CARDINALS_8[Math.floor((((deg % 360) + 360) % 360 + 22.5) / 45) % 8]; }
export function elevationDelta(baseAltM: number | null, targetAltM: number | null): ElevationDelta | null {
  if (baseAltM === null || targetAltM === null || Number.isNaN(baseAltM) || Number.isNaN(targetAltM)) return null;
  const m = targetAltM - baseAltM;
  return { m, ft: m * 3.280839895 };
}
export function capHistory<T>(items: T[], max = HISTORY_CAP): T[] { return items.length > max ? items.slice(items.length - max) : items; }

export function parseAprsPosition(line: string, nowIso = new Date().toISOString()): BeaconRecord {
  const m = line.trim().match(/^([A-Z0-9-]{3,12})>[^:]+:[!=/@](?:\d{6}[zh/])?(\d{2})(\d{2}\.\d{2})([NS]).(\d{3})(\d{2}\.\d{2})([EW])(.*)$/i);
  if (!m) throw new Error('Invalid APRS uncompressed string');
  const [, call, latD, latM, latH, lonD, lonM, lonH, rest] = m;
  let lat = parseInt(latD, 10) + parseFloat(latM) / 60; if (latH.toUpperCase() === 'S') lat = -lat;
  let lon = parseInt(lonD, 10) + parseFloat(lonM) / 60; if (lonH.toUpperCase() === 'W') lon = -lon;
  const am = rest.match(/\/A=(-?\d{6})/), bm = rest.match(/(?:bat(?:tery)?[=:\s]*|B)(\d{1,3})\s*%?/i);
  const batt = bm ? parseInt(bm[1], 10) : null;
  return { id: call.toUpperCase(), name: call.toUpperCase(), source: 'aprs', lat: Number(lat.toFixed(6)), lon: Number(lon.toFixed(6)), alt_m: am ? Number((parseInt(am[1], 10) * 0.3048).toFixed(2)) : null, battery_pct: batt !== null && batt <= 100 ? batt : null, timestamp: nowIso, notes: rest.replace(/\/A=-?\d{6}/, '').trim() || 'APRS read-only packet (license req. to TX)' };
}

export function parseMeshtasticJson(raw: string, nowIso = new Date().toISOString()): BeaconRecord[] {
  const t = raw.trim(); if (!t) return [];
  let pkts: Record<string, unknown>[];
  try { const p = JSON.parse(t); pkts = Array.isArray(p) ? p : [p]; }
  catch { pkts = t.split(/\r?\n/).filter((l) => l.trim()).map((l) => JSON.parse(l) as Record<string, unknown>); }
  return pkts.flatMap((pkt) => {
    const dec = (pkt.decoded as Record<string, unknown>) || {};
    const pos = (dec.position as Record<string, unknown>) || (pkt.position as Record<string, unknown>) || pkt;
    const lat = typeof pos.latitudeI === 'number' ? pos.latitudeI / 1e7 : typeof pos.latitude === 'number' ? pos.latitude : typeof pos.lat === 'number' ? pos.lat : null;
    const lon = typeof pos.longitudeI === 'number' ? pos.longitudeI / 1e7 : typeof pos.longitude === 'number' ? pos.longitude : typeof pos.lon === 'number' ? pos.lon : null;
    if (lat === null || lon === null) return [];
    const dev = ((dec.telemetry as Record<string, unknown>)?.deviceMetrics as Record<string, unknown>) || {};
    const batt = dev.batteryLevel ?? pkt.battery_pct;
    const id = String(pkt.name ?? pkt.fromId ?? pkt.from ?? pkt.id ?? 'MESH-NODE');
    return [{ id, name: id, source: 'meshtastic' as const, lat: Number(lat.toFixed(6)), lon: Number(lon.toFixed(6)), alt_m: typeof (pos.altitude ?? pos.alt_m) === 'number' ? Number(pos.altitude ?? pos.alt_m) : null, battery_pct: typeof batt === 'number' && batt <= 100 ? Math.round(batt) : null, timestamp: nowIso, notes: String(pkt.notes ?? 'Meshtastic 915 MHz LoRa dump') }];
  });
}

export function parseInreachAuto(raw: string, filename = '', nowIso = new Date().toISOString()): BeaconRecord[] {
  const hint = filename.toLowerCase(), lower = raw.toLowerCase();
  if (hint.endsWith('.kml') || lower.includes('<kml') || lower.includes('<placemark')) {
    return (raw.match(/<(?:\w+:)?Placemark[\s\S]*?<\/(?:\w+:)?Placemark>/gi) ?? []).flatMap((pm) => {
      const c = pm.match(/<(?:\w+:)?coordinates>\s*([^<]+?)\s*<\/(?:\w+:)?coordinates>/i); if (!c) return [];
      const parts = c[1].trim().split(/\s+/)[0].split(',').map((s) => s.trim()); if (parts.length < 2) return [];
      const name = pm.match(/<(?:\w+:)?name>\s*([^<]+?)\s*<\/(?:\w+:)?name>/i)?.[1]?.trim() || 'inReach-KML';
      return [{ id: name, name, source: 'inreach' as const, lat: parseFloat(parts[1]), lon: parseFloat(parts[0]), alt_m: parts[2] ? parseFloat(parts[2]) : null, battery_pct: null, timestamp: nowIso, notes: 'Garmin inReach MapShare KML import' }];
    });
  }
  if (hint.endsWith('.gpx') || lower.includes('<gpx') || lower.includes('<wpt')) {
    return (raw.match(/<(?:wpt|trkpt)\b[^>]*>[\s\S]*?<\/(?:wpt|trkpt)>/gi) ?? []).flatMap((pt) => {
      const latS = pt.match(/\blat="(-?\d+(?:\.\d+)?)"/i)?.[1], lonS = pt.match(/\blon="(-?\d+(?:\.\d+)?)"/i)?.[1];
      if (!latS || !lonS) return [];
      const name = pt.match(/<name>\s*([^<]+?)\s*<\/name>/i)?.[1]?.trim() || 'inReach-GPX';
      const ele = pt.match(/<ele>\s*(-?\d+(?:\.\d+)?)\s*<\/ele>/i)?.[1];
      return [{ id: name, name, source: 'inreach' as const, lat: parseFloat(latS), lon: parseFloat(lonS), alt_m: ele ? parseFloat(ele) : null, battery_pct: null, timestamp: nowIso, notes: 'Garmin inReach MapShare GPX import' }];
    });
  }
  const lines = raw.split(/\r?\n/).map((l) => l.trim()).filter(Boolean); if (lines.length < 2) return [];
  const hdrs = lines[0].split(',').map((h) => h.trim().toLowerCase());
  return lines.slice(1).flatMap((l, i) => {
    const cols = l.split(',').map((c) => c.trim()); const row: Record<string, string> = {};
    hdrs.forEach((h, idx) => { row[h] = cols[idx] ?? ''; });
    if (!row.latitude && !row.lat) return [];
    const name = row.name || row.imei || `inReach-${i + 1}`;
    return [{ id: name, name, source: 'inreach' as const, lat: parseFloat(row.latitude || row.lat), lon: parseFloat(row.longitude || row.lon || row.lng), alt_m: row.elevation ? parseFloat(row.elevation) : null, battery_pct: null, timestamp: nowIso, notes: 'Garmin inReach MapShare CSV import' }];
  });
}

export function evaluateBeacon(base: BaseCamp, b: BeaconRecord, staleMin = DEFAULT_STALE_MIN, nowMs = Date.now()): EvaluatedBeacon {
  const distM = haversineMeters(base.lat, base.lon, b.lat, b.lon), brg = bearingDegrees(base.lat, base.lon, b.lat, b.lon);
  const ms = Date.parse(b.timestamp), ageMin = Number.isNaN(ms) ? Infinity : Math.max(0, (nowMs - ms) / 60000);
  return { ...b, dist: metersToUnits(distM), bearing_deg: brg, cardinal: degreesToCardinal8(brg), elev_delta: elevationDelta(base.alt_m, b.alt_m), age_min: ageMin, is_stale: ageMin > staleMin };
}
export function sortBeacons(items: EvaluatedBeacon[], sortBy: SortMode): EvaluatedBeacon[] {
  const c = [...items];
  return sortBy === 'farthest' ? c.sort((a, b) => b.dist.m - a.dist.m) : sortBy === 'closest' ? c.sort((a, b) => a.dist.m - b.dist.m) : sortBy === 'oldest' ? c.sort((a, b) => b.age_min - a.age_min) : sortBy === 'newest' ? c.sort((a, b) => a.age_min - b.age_min) : c.sort((a, b) => a.name.localeCompare(b.name));
}
export function createCheckInMessage(sender: string, status: CheckInStatus, channel: string, text: string, nowIso = new Date().toISOString()): CheckInMessage {
  return { id: `MSG-${Math.random().toString(36).slice(2, 8).toUpperCase()}`, sender: sender.trim(), status, channel: channel.trim(), text: text.trim(), timestamp: nowIso };
}
export function createDemoBeacons(nowMs = Date.now()): BeaconRecord[] {
  const ago = (m: number) => new Date(nowMs - m * 60000).toISOString();
  return [
    { id: 'Guide-Maya', name: 'Guide-Maya', source: 'meshtastic', lat: 36.6982, lon: -79.8651, alt_m: 348.5, battery_pct: 84, timestamp: ago(3), notes: 'North ridge sweep' },
    { id: 'KN4DEMO-7', name: 'KN4DEMO-7', source: 'aprs', lat: 36.681, lon: -79.892, alt_m: 295.0, battery_pct: 74, timestamp: ago(7), notes: 'West gate patrol' },
    { id: 'Guest-Sam-inReach', name: 'Guest-Sam-inReach', source: 'inreach', lat: 36.715, lon: -79.848, alt_m: 412.0, battery_pct: 52, timestamp: ago(28), notes: 'Upper overlook KML' },
    { id: 'Maint-Lee', name: 'Maint-Lee', source: 'manual', lat: 36.6924, lon: -79.8712, alt_m: 315.0, battery_pct: null, timestamp: ago(2), notes: 'Voice check Ch 4 [FRS]' },
  ];
}
export function createDefaultStore(): TrackerStore {
  return { version: '1.0', base_camp: { name: 'Main Lodge', lat: 36.6915, lon: -79.8725, alt_m: 310 }, stale_threshold_min: DEFAULT_STALE_MIN, positions: [], history: [], messages: [] };
}
export function mergeBeacons(store: TrackerStore, incoming: BeaconRecord[]): TrackerStore {
  const byId = new Map(store.positions.map((p) => [p.id, p]));
  incoming.forEach((b) => byId.set(b.id, b));
  return { ...store, positions: Array.from(byId.values()), history: capHistory([...store.history, ...incoming], HISTORY_CAP) };
}
export function exportBeaconsCsv(items: EvaluatedBeacon[]): string {
  const hdr = 'id,name,source,lat,lon,dist_m,bearing_deg,cardinal,age_min,status';
  return [hdr, ...items.map((x) => `${x.id},${x.name},${x.source},${x.lat},${x.lon},${x.dist.m.toFixed(1)},${x.bearing_deg.toFixed(1)},${x.cardinal},${x.age_min.toFixed(1)},${x.is_stale ? 'STALE' : 'OK'}`)].join('\n');
}
export function exportCotXml(items: BeaconRecord[], nowMs = Date.now()): string {
  const t = new Date(nowMs).toISOString(), s = new Date(nowMs + 1800000).toISOString();
  return `<?xml version="1.0" encoding="UTF-8"?>\n<events>\n${items.map((x) => `<event version="2.0" uid="PST-${x.id}" type="a-f-G-U-C" how="m-g" time="${t}" start="${t}" stale="${s}"><point lat="${x.lat.toFixed(6)}" lon="${x.lon.toFixed(6)}" hae="${(x.alt_m ?? 0).toFixed(1)}" ce="15.0" le="15.0"/><detail><contact callsign="${x.id}"/></detail></event>`).join('\n')}\n</events>\n`;
}
EOF_CORE

cat <<'EOF_VAULT' > "${PWA_DIR}/src/core/vault.ts"
/**
 * Client-side AES-256-GCM Local Vault (.omni.enc.json) using Web Crypto API.
 * Zero server storage — passphrase stays strictly in browser memory.
 */
export interface EncryptedVaultEnvelope {
  format: 'omni-aes-gcm-v1';
  saltB64: string;
  ivB64: string;
  cipherB64: string;
}

const toB64 = (bytes: Uint8Array): string => {
  let bin = '';
  bytes.forEach((b) => { bin += String.fromCharCode(b); });
  return btoa(bin);
};

const fromB64 = (b64: string): Uint8Array => {
  const bin = atob(b64);
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
};

async function deriveKey(passphrase: string, salt: Uint8Array): Promise<CryptoKey> {
  const enc = new TextEncoder();
  const baseKey = await crypto.subtle.importKey('raw', enc.encode(passphrase), 'PBKDF2', false, ['deriveKey']);
  return crypto.subtle.deriveKey(
    { name: 'PBKDF2', salt: salt as BufferSource, iterations: 100000, hash: 'SHA-256' },
    baseKey,
    { name: 'AES-GCM', length: 256 },
    false,
    ['encrypt', 'decrypt']
  );
}

export async function encryptVaultJson(plaintext: string, passphrase: string): Promise<EncryptedVaultEnvelope> {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const key = await deriveKey(passphrase, salt);
  const cipher = await crypto.subtle.encrypt({ name: 'AES-GCM', iv: iv as BufferSource }, key, new TextEncoder().encode(plaintext));
  return { format: 'omni-aes-gcm-v1', saltB64: toB64(salt), ivB64: toB64(iv), cipherB64: toB64(new Uint8Array(cipher)) };
}

export async function decryptVaultJson(env: EncryptedVaultEnvelope, passphrase: string): Promise<string> {
  const salt = fromB64(env.saltB64);
  const iv = fromB64(env.ivB64);
  const cipher = fromB64(env.cipherB64);
  const key = await deriveKey(passphrase, salt);
  const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: iv as BufferSource }, key, cipher as BufferSource);
  return new TextDecoder().decode(plain);
}
EOF_VAULT

cat <<'EOF_NTD' > "${PWA_DIR}/src/core/node-test.d.ts"
declare module 'node:test' { export function test(name: string, fn: () => void | Promise<void>): void; }
declare module 'node:assert/strict' {
  const assert: { ok(v: unknown, m?: string): asserts v; equal(a: unknown, b: unknown, m?: string): void; deepEqual(a: unknown, b: unknown, m?: string): void; };
  export default assert;
}
EOF_NTD

cat <<'EOF_TESTS' > "${PWA_DIR}/src/core/telemetry.test.ts"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { bearingDegrees, capHistory, createCheckInMessage, createDemoBeacons, degreesToCardinal8, elevationDelta, evaluateBeacon, exportCotXml, haversineMeters, metersToUnits, parseAprsPosition, parseInreachAuto, parseMeshtasticJson, sortBeacons } from './telemetry';

test('Haversine & units', () => {
  assert.ok(Math.abs(haversineMeters(36, -79, 37, -79) - 111194.9) < 50);
  const u = metersToUnits(1609.344);
  assert.ok(Math.abs(u.mi - 1) < 1e-5 && Math.abs(u.ft - 5280) < 0.5 && Math.abs(u.yd - 1760) < 0.5);
});
test('Bearing & 8-pt cardinal', () => {
  assert.ok(Math.abs(bearingDegrees(36, -79, 37, -79)) < 0.5);
  assert.equal(degreesToCardinal8(45), 'NE');
  assert.equal(degreesToCardinal8(225), 'SW');
});
test('Elevation delta', () => {
  const d = elevationDelta(300, 330.48);
  assert.ok(d !== null); if (!d) throw new Error('expected delta');
  assert.ok(Math.abs(d.ft - 100) < 0.2);
  assert.equal(elevationDelta(300, null), null);
});
test('APRS parser', () => {
  const p = parseAprsPosition('KN4XYZ-7>APRS,WIDE1-1:!3641.48N/07952.35W#/A=001050 bat=88%');
  assert.equal(p.id, 'KN4XYZ-7'); assert.equal(p.battery_pct, 88);
});
test('Meshtastic JSON parser', () => {
  const r = parseMeshtasticJson(JSON.stringify({ fromId: 'Guide-Maya', decoded: { position: { latitudeI: 366982000, longitudeI: -798651000, altitude: 348 }, telemetry: { deviceMetrics: { batteryLevel: 84 } } } }));
  assert.equal(r.length, 1); assert.equal(r[0].battery_pct, 84);
});
test('inReach KML/GPX/CSV parsers', () => {
  assert.equal(parseInreachAuto('<kml><Placemark><name>K</name><Point><coordinates>-79.8,36.7,400</coordinates></Point></Placemark></kml>', 'a.kml')[0].id, 'K');
  assert.equal(parseInreachAuto('<gpx><wpt lat="36.7" lon="-79.8"><name>G</name></wpt></gpx>', 'a.gpx')[0].id, 'G');
  assert.equal(parseInreachAuto('Name,Latitude,Longitude\nC,36.7,-79.8', 'a.csv')[0].id, 'C');
});
test('Staleness, sorting, cap, messenger, and CoT export', () => {
  const now = Date.parse('2026-12-29T17:00:00Z');
  const base = { name: 'Main Lodge', lat: 36.6915, lon: -79.8725, alt_m: 310 };
  const demos = createDemoBeacons(now);
  const ev = demos.map((b) => evaluateBeacon(base, b, 15, now));
  assert.deepEqual(ev.filter((x) => x.is_stale).map((x) => x.id), ['Guest-Sam-inReach']);
  assert.equal(sortBeacons(ev, 'name')[0].name, 'Guest-Sam-inReach');
  assert.equal(capHistory(Array.from({ length: 530 }, (_, i) => i)).length, 500);
  assert.equal(createCheckInMessage('Lee', 'SOS', 'FRS Ch 4', 'Need help').status, 'SOS');
  assert.ok(exportCotXml(demos).includes('<event version="2.0"'));
});
EOF_TESTS

cat <<'EOF_VENV' > "${PWA_DIR}/src/vite-env.d.ts"
/// <reference types="vite/client" />
EOF_VENV

cat <<'EOF_MAIN' > "${PWA_DIR}/src/main.tsx"
import React from 'react';
import ReactDOM from 'react-dom/client';
import App from './App';
import './index.css';
const isSecureContextForSw =
  location.protocol === 'https:' || location.hostname === 'localhost' || location.hostname === '127.0.0.1';
if ('serviceWorker' in navigator && import.meta.env.PROD && isSecureContextForSw) {
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('./sw.js').catch(() => undefined);
  });
}
ReactDOM.createRoot(document.getElementById('root')!).render(<React.StrictMode><App /></React.StrictMode>);
EOF_MAIN

cat <<'EOF_APP' > "${PWA_DIR}/src/App.tsx"
import { useEffect, useMemo, useState } from 'react';
import { DEFAULT_STALE_MIN, HISTORY_CAP, STORAGE_KEY, capHistory, createCheckInMessage, createDefaultStore, createDemoBeacons, evaluateBeacon, exportBeaconsCsv, exportCotXml, mergeBeacons, sortBeacons } from './core/telemetry';
import { CheckInStatus, DistanceUnit, SortMode, TrackerStore } from './core/types';
import { encryptVaultJson } from './core/vault';

type Lens = 'Park / Field' | 'Lodge Check-In' | 'Research Mode' | 'Phoenix Ops';
type ThemeId = 'gold' | 'cyan' | 'ember' | 'daylight';
type EnvSnapshot = {
  schema?: string;
  wifi?: { networks?: { ssid: string; bssid: string; band: string; rssi_dbm: number; range_class: string; security: string; security_rating: string }[]; advisories?: { ssid: string; severity: string; reason: string }[] };
  ble?: { tracker_alerts?: { id: string; checkpoints: string[]; reason: string }[] };
  app_hygiene?: { package: string; installer: string; flags: string[] }[];
};

const DEMO_ENV: EnvSnapshot = {
  schema: 'field_env_snapshot/1.0',
  wifi: {
    networks: [
      { ssid: 'Park-Guest-Free', bssid: 'AA:11:22:XX:XX:XX', band: '2.4 GHz', rssi_dbm: -48, range_class: 'Immediate (<5m, rough est.)', security: 'OPEN', security_rating: 'High Risk (Unencrypted)' },
      { ssid: 'Ranger-HQ-Mesh', bssid: 'BB:22:33:XX:XX:XX', band: '5 GHz', rssi_dbm: -62, range_class: 'Near (5-20m, rough est.)', security: 'WPA3', security_rating: 'Strong' },
    ],
    advisories: [{ ssid: 'Park-Guest-Free', severity: 'HIGH', reason: 'Mixed security modes (OPEN, WPA2) — possible Evil-Twin / downgrade risk.' }],
  },
  ble: { tracker_alerts: [{ id: 'TAG-9F2A', checkpoints: ['CP-Trailhead', 'CP-Overlook'], reason: 'Unknown BLE broadcast persisted across 2 checkpoints.' }] },
  app_hygiene: [{ package: 'com.example.flashyapp', installer: 'sideload', flags: ['HIGH: Holds FINE_LOCATION + RECORD_AUDIO + READ_SMS'] }],
};

const GUIDE_STEPS = [
  '1. Click Demo Mode to populate 4 sample beacons + field posture snapshot.',
  '2. Inspect Polar Radar or Field Env Scanner for STALE/Evil-Twin/BLE alerts.',
  '3. Open Phoenix Ops to check storage quota or export encrypted .omni.enc.json.',
];

function loadStore(): TrackerStore {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    return raw ? { ...createDefaultStore(), ...(JSON.parse(raw) as Partial<TrackerStore>) } : createDefaultStore();
  } catch { return createDefaultStore(); }
}

export default function App() {
  const [store, setStore] = useState<TrackerStore>(() => loadStore());
  const [entered, setEntered] = useState(true);
  const [lens, setLens] = useState<Lens>('Park / Field');
  const [theme, setTheme] = useState<ThemeId>('gold');
  const [view, setView] = useState<'board' | 'radar' | 'messenger' | 'env' | 'ops'>('board');
  const [unit, setUnit] = useState<DistanceUnit>('m');
  const [sortBy, setSortBy] = useState<SortMode>('farthest');
  const [sender, setSender] = useState('Main Lodge');
  const [status, setStatus] = useState<CheckInStatus>('OK');
  const [text, setText] = useState('');
  const [envData, setEnvData] = useState<EnvSnapshot | null>(null);
  const [envJsonInput, setEnvJsonInput] = useState('');
  const [guideOpen, setGuideOpen] = useState(true);
  const [guideStep, setGuideStep] = useState(0);
  const [vaultPass, setVaultPass] = useState('');
  const [vaultMsg, setVaultMsg] = useState('');

  useEffect(() => { document.documentElement.dataset.theme = theme; }, [theme]);
  useEffect(() => { try { localStorage.setItem(STORAGE_KEY, JSON.stringify({ ...store, history: store.history.slice(-HISTORY_CAP) })); } catch { /* quota */ } }, [store]);

  const evaluated = useMemo(() => sortBeacons(store.positions.map((b) => evaluateBeacon(store.base_camp, b, store.stale_threshold_min || DEFAULT_STALE_MIN)), sortBy), [store, sortBy]);
  const maxRadarM = useMemo(() => Math.max(500, ...evaluated.map((x) => x.dist.m * 1.15)), [evaluated]);
  const estBytes = useMemo(() => new Blob([JSON.stringify(store)]).size, [store]);
  const fmt = (d: { m: number; yd: number; ft: number; mi: number }) => unit === 'm' ? `${d.m.toFixed(0)}m` : unit === 'yd' ? `${d.yd.toFixed(0)}yd` : unit === 'ft' ? `${d.ft.toFixed(0)}ft` : `${d.mi.toFixed(2)}mi`;
  const dl = (content: string, name: string, mime: string) => { const a = document.createElement('a'); const u = URL.createObjectURL(new Blob([content], { type: mime })); a.href = u; a.download = name; a.click(); URL.revokeObjectURL(u); };

  const handleEncryptedBackup = async () => {
    if (vaultPass.length < 6) { setVaultMsg('Enter a passphrase (min 6 chars) to encrypt locally.'); return; }
    try {
      const env = await encryptVaultJson(JSON.stringify(store), vaultPass);
      dl(JSON.stringify(env, null, 2), 'safety_backup.omni.enc.json', 'application/json');
      setVaultPass('');
      setVaultMsg('Encrypted AES-256-GCM backup downloaded (.omni.enc.json).');
    } catch { setVaultMsg('Web Crypto API unavailable in this context.'); }
  };

  if (!entered) {
    return (
      <div className="mx-auto flex min-h-screen max-w-2xl flex-col justify-center px-4 py-10">
        <div className="glass-panel rounded-3xl p-8 text-center">
          <div className="mb-2 inline-block rounded-full border border-emerald-500/40 bg-emerald-500/10 px-3 py-1 text-[11px] font-semibold text-emerald-300">100% Local Privacy · v2.0 Flagship</div>
          <h1 className="gold-gradient-text mt-2 text-3xl font-bold">Omni Safety &amp; Observatory</h1>
          <p className="mt-2 text-xs text-slate-400">Choose your starting lens (change anytime from header or Phoenix Ops)</p>
          <div className="mt-5 flex flex-wrap justify-center gap-2">
            {(['Park / Field', 'Lodge Check-In', 'Research Mode', 'Phoenix Ops'] as Lens[]).map((l) => (
              <button key={l} onClick={() => setLens(l)} className={`rounded-full px-3.5 py-1.5 text-xs ${lens === l ? 'gold-btn' : 'border border-white/15 bg-obsidian-800 text-slate-300'}`}>{l}</button>
            ))}
          </div>
          <button onClick={() => setEntered(true)} className="gold-btn mt-6 rounded-xl px-6 py-2.5 text-sm">Enter Observatory →</button>
        </div>
      </div>
    );
  }

  return (
    <div className="mx-auto max-w-6xl px-4 py-5 pb-20">
      <header className="glass-panel mb-5 flex flex-wrap items-center justify-between gap-3 rounded-2xl p-4">
        <div>
          <div className="flex flex-wrap items-center gap-2">
            <h1 className="gold-gradient-text text-xl font-bold">Omni Safety Suite v2.0</h1>
            <span className="rounded-full border border-emerald-500/30 bg-emerald-500/10 px-2 py-0.5 text-[10px] font-semibold text-emerald-300">100% Local Privacy</span>
          </div>
          <p className="text-xs text-slate-400">Lens: {lens} · Read-Only Telemetry · Zero Hardcoded Secrets</p>
        </div>
        <div className="flex flex-wrap items-center gap-2 text-xs">
          <select value={theme} onChange={(e) => setTheme(e.target.value as ThemeId)} aria-label="Theme switcher" className="rounded-lg border border-white/15 bg-obsidian-800 px-2 py-1.5">
            <option value="gold">Obsidian Gold</option><option value="cyan">Tactical Cyan</option><option value="ember">Ember Alert</option><option value="daylight">Clean Daylight</option>
          </select>
          <button onClick={() => setEntered(false)} className="rounded-lg border border-white/15 bg-obsidian-800 px-2.5 py-1.5">Lens</button>
          <button onClick={() => { setStore((p) => ({ ...mergeBeacons(p, createDemoBeacons()), messages: capHistory([...p.messages, createCheckInMessage('Maint-Lee', 'OK', 'FRS Ch 4', 'All clear')]) })); setEnvData(DEMO_ENV); }} className="gold-btn rounded-lg px-3 py-1.5">Demo Mode</button>
        </div>
      </header>

      <nav className="mb-4 flex flex-wrap gap-2 text-xs">
        {([['board', 'Safety Board'], ['radar', 'Polar Radar'], ['messenger', 'Check-In Messenger'], ['env', 'Field Env Scanner'], ['ops', 'Phoenix Ops']] as const).map(([k, lbl]) => (
          <button key={k} onClick={() => setView(k)} className={`rounded-lg px-3.5 py-1.5 ${view === k ? 'gold-btn' : 'border border-white/10 bg-obsidian-800 text-slate-300'}`}>{lbl}</button>
        ))}
      </nav>

      {view === 'board' && (
        <section>
          <div className="mb-3 flex gap-2 text-xs">
            <select value={sortBy} onChange={(e) => setSortBy(e.target.value as SortMode)} className="rounded bg-obsidian-900 px-2 py-1 border border-white/15"><option value="farthest">Farthest</option><option value="closest">Closest</option><option value="oldest">Oldest</option><option value="newest">Newest</option><option value="name">Name</option></select>
            <select value={unit} onChange={(e) => setUnit(e.target.value as DistanceUnit)} className="rounded bg-obsidian-900 px-2 py-1 border border-white/15"><option value="m">m</option><option value="yd">yd</option><option value="ft">ft</option><option value="mi">mi</option></select>
          </div>
          <div className="grid grid-cols-1 gap-3 md:grid-cols-2">
            {evaluated.map((b) => (
              <div key={b.id} className="glass-card rounded-xl p-4">
                <div className="flex justify-between"><div><div className="font-semibold">{b.name}</div><div className="text-[11px] text-gold-300">{b.source.toUpperCase()} · {b.is_stale ? 'STALE' : 'OK'}</div></div><div className="text-right font-mono"><div className="font-bold text-gold-300">{fmt(b.dist)}</div><div className="text-xs text-slate-400">{b.bearing_deg.toFixed(0)}° {b.cardinal}</div></div></div>
              </div>
            ))}
          </div>
        </section>
      )}

      {view === 'radar' && (
        <div className="glass-panel flex justify-center rounded-2xl p-6">
          <svg viewBox="0 0 300 300" className="h-72 w-72"><circle cx="150" cy="150" r="130" fill="#07090D" stroke="#D4AF37" strokeOpacity="0.35" /><circle cx="150" cy="150" r="65" fill="none" stroke="#D4AF37" strokeOpacity="0.2" strokeDasharray="4 4" /><circle cx="150" cy="150" r="4" fill="#F8DF8B" />
            {evaluated.map((b) => { const rad = ((b.bearing_deg - 90) * Math.PI) / 180; const r = Math.min(124, (b.dist.m / maxRadarM) * 124); return <circle key={b.id} cx={150 + r * Math.cos(rad)} cy={150 + r * Math.sin(rad)} r="6" fill={b.is_stale ? '#f59e0b' : '#34d399'} />; })}
          </svg>
        </div>
      )}

      {view === 'messenger' && (
        <div className="glass-panel rounded-2xl p-4">
          <form onSubmit={(e) => { e.preventDefault(); if (!text.trim()) return; setStore((p) => ({ ...p, messages: capHistory([...p.messages, createCheckInMessage(sender, status, 'FRS Ch 4', text)]) })); setText(''); }} className="mb-3 flex flex-wrap gap-2 text-xs">
            <input value={sender} onChange={(e) => setSender(e.target.value)} className="rounded bg-obsidian-950 px-2.5 py-1.5 border border-white/15" />
            <select value={status} onChange={(e) => setStatus(e.target.value as CheckInStatus)} className="rounded bg-obsidian-950 px-2.5 py-1.5 border border-white/15"><option value="OK">OK</option><option value="MOVING">MOVING</option><option value="SOS">SOS (non-billable)</option></select>
            <input value={text} onChange={(e) => setText(e.target.value)} placeholder="Status message..." className="flex-1 rounded bg-obsidian-950 px-2.5 py-1.5 border border-white/15" />
            <button className="gold-btn rounded px-3 py-1.5" type="submit">Log</button>
          </form>
          <div className="space-y-1.5 text-xs">{store.messages.map((m) => <div key={m.id} className="rounded bg-obsidian-900 px-3 py-1.5">[{m.status}] {m.sender}: {m.text}</div>)}</div>
        </div>
      )}

      {view === 'env' && (
        <div className="glass-panel space-y-4 rounded-2xl p-4 text-xs">
          <p className="text-slate-400">Browsers cannot silently scan raw Wi-Fi/BLE or app internals. Paste JSON from <code className="text-gold-300">field_env_scanner.py --demo --mask-bssid</code> or click Demo Mode.</p>
          <div className="flex gap-2">
            <textarea rows={2} value={envJsonInput} onChange={(e) => setEnvJsonInput(e.target.value)} placeholder='Paste field_env_snapshot/1.0 JSON...' className="flex-1 rounded bg-obsidian-950 p-2 font-mono border border-white/15" />
            <button onClick={() => { try { setEnvData(JSON.parse(envJsonInput) as EnvSnapshot); } catch { /* ignore */ } }} className="gold-btn rounded px-3">Load JSON</button>
          </div>
          {envData && (
            <div className="grid grid-cols-1 gap-3 md:grid-cols-3">
              <div className="glass-card rounded-xl p-3"><div className="font-semibold text-gold-300 mb-1">Wi-Fi Posture ({envData.wifi?.networks?.length ?? 0})</div>{envData.wifi?.advisories?.map((a, i) => <div key={i} className="text-amber-300 mb-1">[{a.severity}] {a.ssid}: {a.reason}</div>)}{envData.wifi?.networks?.map((n, i) => <div key={i} className="text-slate-300">{n.ssid} · {n.security} · {n.rssi_dbm}dBm</div>)}</div>
              <div className="glass-card rounded-xl p-3"><div className="font-semibold text-gold-300 mb-1">BLE Tracker Alerts ({envData.ble?.tracker_alerts?.length ?? 0})</div>{envData.ble?.tracker_alerts?.map((t, i) => <div key={i} className="text-amber-300">{t.id}: {t.reason}</div>)}</div>
              <div className="glass-card rounded-xl p-3"><div className="font-semibold text-gold-300 mb-1">Permission Hygiene ({envData.app_hygiene?.length ?? 0})</div>{envData.app_hygiene?.map((h, i) => <div key={i} className="text-slate-300">{h.package}: {h.flags.join('; ')}</div>)}</div>
            </div>
          )}
        </div>
      )}

      {view === 'ops' && (
        <div className="glass-panel space-y-4 rounded-2xl p-4 text-xs">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div><div className="font-semibold text-gold-300">Phoenix Ops — Quota, Exports &amp; Encrypted Vault</div><div className="text-slate-400">Local store size: {(estBytes / 1024).toFixed(1)} KB · History {store.history.length}/{HISTORY_CAP}</div></div>
            <div className="flex flex-wrap gap-2">
              <button onClick={() => dl(exportBeaconsCsv(evaluated), 'positions.csv', 'text/csv')} className="rounded border border-white/15 bg-obsidian-800 px-2.5 py-1.5">CSV</button>
              <button onClick={() => dl(exportCotXml(store.positions), 'cot_events.xml', 'application/xml')} className="rounded border border-white/15 bg-obsidian-800 px-2.5 py-1.5">ATAK CoT</button>
              <button onClick={() => dl(JSON.stringify(store, null, 2), 'tracker_positions.json', 'application/json')} className="rounded border border-gold-500/30 bg-obsidian-800 px-2.5 py-1.5 text-gold-300">JSON</button>
            </div>
          </div>
          <div className="flex flex-wrap items-center gap-2 border-t border-white/10 pt-3">
            <input type="password" value={vaultPass} onChange={(e) => setVaultPass(e.target.value)} placeholder="Passphrase (min 6 chars) for AES-256-GCM vault" className="flex-1 rounded border border-white/15 bg-obsidian-950 px-3 py-1.5" />
            <button onClick={handleEncryptedBackup} className="gold-btn rounded px-3 py-1.5">Export .omni.enc.json</button>
          </div>
          {vaultMsg && <div className="text-emerald-300">{vaultMsg}</div>}
        </div>
      )}

      {/* Minimal Collapsible Follow-Along Guided Overlay */}
      <div className="fixed bottom-4 right-4 z-40">
        {guideOpen ? (
          <div className="glass-panel max-w-xs rounded-2xl p-3 text-[11px]">
            <div className="flex items-center justify-between gap-3"><span className="font-semibold text-gold-300">Follow-Along Guide</span><button onClick={() => setGuideOpen(false)} className="text-slate-400">Hide</button></div>
            <p className="mt-1 text-slate-200">{GUIDE_STEPS[guideStep]}</p>
            <button onClick={() => setGuideStep((s) => (s + 1) % GUIDE_STEPS.length)} className="mt-2 text-gold-400 hover:underline">Next tip →</button>
          </div>
        ) : (
          <button onClick={() => setGuideOpen(true)} className="gold-btn rounded-full px-3 py-1.5 text-xs shadow-lg">Guide</button>
        )}
      </div>
    </div>
  );
}
EOF_APP

# ------------------------------------------------------------------------------
# STEP 3: Automated Regex Secret Audit
# ------------------------------------------------------------------------------
log_step "Step 3/5 — Automated Regex Secret Audit"
SECRET_RE='(AIza[0-9A-Za-z_-]{35}|sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{36}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA|EC|OPENSSH|PRIVATE) KEY-----)'
if grep -rnE --exclude-dir=node_modules --exclude-dir=dist --exclude-dir=dist-test --exclude-dir=.backups "$SECRET_RE" "${SLOT_B}"; then
  log_err "Secret pattern detected in slot_b! Aborting."
  exit 1
fi
log_ok "Regex secret audit passed (0 matches found)."

# ------------------------------------------------------------------------------
# STEP 4: Build & Verify Loop (Python + PWA inside slot_b)
# ------------------------------------------------------------------------------
log_step "Step 4/5 — Build & Verify Loop (inside slot_b)"

log_ok "Running python3 -m py_compile on both Python backends..."
python3 -m py_compile "${BACKEND_DIR}/property_safety_tracker.py"
python3 -m py_compile "${BACKEND_DIR}/public_safety_beacon_tracker.py"

log_ok "Running property_safety_tracker.py --self-test (7/7)..."
python3 "${BACKEND_DIR}/property_safety_tracker.py" --self-test

log_ok "Running public_safety_beacon_tracker.py --self-test (SQLite WAL + SOS carve-out)..."
python3 "${BACKEND_DIR}/public_safety_beacon_tracker.py" --self-test

log_ok "Running python3 -m py_compile & --self-test on field_env_scanner.py (4/4)..."
python3 -m py_compile "${SLOT_B}/field_env_scanner.py"
python3 "${SLOT_B}/field_env_scanner.py" --self-test
python3 "${SLOT_B}/field_env_scanner.py" --demo --mask-bssid --out "${DATA_DIR}/env_snapshot.json"
python3 -m json.tool "${DATA_DIR}/env_snapshot.json" >/dev/null

log_ok "Running python3 -m py_compile & --self-test on suite_doctor.py..."
python3 -m py_compile "${SLOT_B}/suite_doctor.py"
python3 "${SLOT_B}/suite_doctor.py" --self-test
python3 "${SLOT_B}/suite_doctor.py" --root "${ROOT}" || true


if [[ "$WITH_DEEPSEARCH" -eq 1 ]]; then
  log_ok "Checking syntax of optional backend/deepsearch_launcher.sh..."
  bash -n "${BACKEND_DIR}/deepsearch_launcher.sh"
fi

if [[ "$RUN_DEMO" -eq 1 ]]; then
  python3 "${BACKEND_DIR}/property_safety_tracker.py" --data "${DATA_DIR}/tracker_positions.json" --demo
  python3 "${BACKEND_DIR}/public_safety_beacon_tracker.py" --db "${DATA_DIR}/safety_telemetry.db" init
fi

cd "${PWA_DIR}"
if [[ "$SKIP_INSTALL" -eq 0 && ! -d "node_modules" ]]; then
  log_ok "Running npm install in slot_b/pwa..."
  npm install --no-audit --no-fund
elif [[ "$SKIP_INSTALL" -eq 1 ]]; then
  log_warn "Skipped npm install (--skip-install)."
fi

log_ok "Running npx tsc --noEmit..."
npx tsc --noEmit

log_ok "Running npm test..."
npm test

log_ok "Running npm run build..."
npm run build
[[ -f "${PWA_DIR}/dist/index.html" ]] || { log_err "PWA dist/index.html missing!"; exit 1; }
[[ -f "${PWA_DIR}/dist/manifest.webmanifest" ]] || { log_err "PWA dist/manifest.webmanifest missing!"; exit 1; }
[[ -f "${PWA_DIR}/dist/sw.js" ]] || { log_err "PWA dist/sw.js missing!"; exit 1; }

log_ok "Validating strict JSON for manifest.webmanifest, expo/app.json, and expo/eas.json..."
python3 -m json.tool "${PWA_DIR}/public/manifest.webmanifest" >/dev/null
python3 -m json.tool "${EXPO_DIR}/app.json" >/dev/null
python3 -m json.tool "${EXPO_DIR}/eas.json" >/dev/null
log_ok "All JSON manifests validated cleanly."

# ------------------------------------------------------------------------------
# STEP 5: Promote Gate (slot_b -> slot_a)
# ------------------------------------------------------------------------------
log_step "Step 5/5 — Promote Gate"
if [[ "$DO_PROMOTE" -eq 0 ]]; then
  log_ok "All checks PASSED (${STAMP}). Staged in: ${SLOT_B}"
  log_ok "Live slot untouched: ${SLOT_A}"
  printf '\nInstall Readiness:\n'
  printf '  Android Chrome    : Open hosted HTTPS URL -> Menu -> Install app / Add to Home screen\n'
  printf '  Chromebook Chrome : Open hosted HTTPS URL -> Install icon in address bar -> pins to shelf\n'
  printf '  Android APK (EAS) : cd "%s" && eas build -p android --profile preview (or local Gradle build)\n\n' "${EXPO_DIR}"
  printf 'To promote: %s --root "%s" --promote [--pages cloudflare|github]\n' "$0" "$ROOT"
  exit 0
fi

if [[ "$AUTO_YES" -eq 0 ]]; then
  printf 'Promote verified build from %s -> %s? [y/N]: ' "$SLOT_B" "$SLOT_A"
  read -r REPLY
  if [[ ! "$REPLY" =~ ^[Yy]$ ]]; then
    log_warn "Promotion cancelled. slot_a untouched."
    exit 0
  fi
fi

if [[ -d "${SLOT_A}" && -n "$(ls -A "${SLOT_A}" 2>/dev/null || true)" ]]; then
  BK_PATH="${SLOT_BACKUPS}/slot_a_$(date +%Y%m%d_%H%M%S)"
  cp -a "${SLOT_A}" "${BK_PATH}"
  log_ok "Backed up previous slot_a to ${BK_PATH}"
fi
rm -rf "${SLOT_A}/dist" "${SLOT_A}/backend" "${SLOT_A}/expo"
cp -a "${PWA_DIR}/dist" "${SLOT_A}/dist"
cp -a "${BACKEND_DIR}" "${SLOT_A}/backend"
cp -a "${EXPO_DIR}" "${SLOT_A}/expo"
cp -a "${SLOT_B}/AGENTS.md" "${SLOT_A}/AGENTS.md"
cp -a "${SLOT_B}/field_env_scanner.py" "${SLOT_A}/field_env_scanner.py"
cp -a "${SLOT_B}/suite_doctor.py" "${SLOT_A}/suite_doctor.py"
log_ok "Promoted verified suite to ${SLOT_A}"

if [[ "$TARGET_PAGES" == "cloudflare" ]]; then
  printf 'Cloudflare Pages deploy: npx wrangler pages deploy "%s/dist" --project-name=omni-safety-suite\n' "$SLOT_A"
elif [[ "$TARGET_PAGES" == "github" ]]; then
  printf 'GitHub Pages deploy: npx gh-pages -d "%s/dist"\n' "$SLOT_A"
fi
