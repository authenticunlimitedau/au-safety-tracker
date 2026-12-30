import { useEffect, useMemo, useRef, useState } from 'react';
import {
  AlertTriangle,
  CloudLightning,
  Compass,
  Crosshair,
  Download,
  MapPin,
  MessageSquare,
  Plus,
  Radio,
  RefreshCw,
  Send,
  Shield,
  ShieldAlert,
  Upload,
  WifiOff,
} from 'lucide-react';
import {
  AGENCY_META,
  countNearby,
  countOverdue,
  createFieldMessage,
  DEFAULT_BASE_CAMP,
  DEMO_BEACONS,
  enqueueFieldMessage,
  enrichBeacons,
  exportCotXml,
  exportCsv,
  exportMarkdown,
  fetchNwsAlerts,
  markQueueSynced,
  parseCotXml,
  SOURCE_LABELS,
  type AgencyRole,
  type BaseCamp,
  type Beacon,
  type BeaconSortBy,
  type BeaconSource,
  type CheckInPreset,
  type EnrichedBeacon,
  type FieldMessage,
  type NwsAlert,
} from '../lib/safetyTracker';

const KEYS = {
  beacons: 'au_os_v4_friendly_beacons',
  legacyBeacons: 'au_os_v3_safety_beacons',
  queue: 'au_os_v3_field_messenger_queue',
  nws: 'au_os_v3_nws_cache',
  myPos: 'au_os_v4_my_position',
};

const ALL_AGENCIES: AgencyRole[] = ['police', 'state-police', 'marshal', 'military', 'ems-fire'];
const ALL_SOURCES: BeaconSource[] = ['meshtastic', 'aprs', 'ble-lan', 'inreach-kml', 'manual-frs'];
const RADIUS_OPTIONS = [0.5, 1, 2, 5, 10] as const;

function loadJson<T>(key: string, fallback: T): T {
  try {
    const raw = localStorage.getItem(key);
    return raw ? (JSON.parse(raw) as T) : fallback;
  } catch {
    return fallback;
  }
}

function downloadText(filename: string, content: string, mime = 'text/plain') {
  const blob = new Blob([content], { type: mime });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.click();
  URL.revokeObjectURL(url);
}

function ProximityRadar({
  beacons,
  radiusMiles,
  commsDown,
}: {
  beacons: readonly EnrichedBeacon[];
  radiusMiles: number;
  commsDown: boolean;
}) {
  const size = 240;
  const cx = size / 2;
  const cy = size / 2;
  const maxR = 96;

  return (
    <div className="flex flex-col items-center">
      <svg
        viewBox={`0 0 ${size} ${size}`}
        className="w-56 h-56 select-none"
        role="img"
        aria-label="Friendly Unit Proximity Radar"
      >
        <defs>
          <radialGradient id="auRadarBg" cx="50%" cy="50%" r="50%">
            <stop offset="0%" stopColor={commsDown ? '#f59e0b' : '#00e5ff'} stopOpacity="0.16" />
            <stop offset="100%" stopColor="#06070b" stopOpacity="0.92" />
          </radialGradient>
        </defs>
        <circle cx={cx} cy={cy} r={maxR + 10} fill="url(#auRadarBg)" stroke="rgba(255,255,255,0.12)" />
        {[0.33, 0.66, 1].map((frac) => (
          <circle
            key={frac}
            cx={cx}
            cy={cy}
            r={maxR * frac}
            fill="none"
            stroke={frac === 1 ? (commsDown ? 'rgba(245,158,11,0.55)' : 'rgba(0,229,255,0.45)') : 'rgba(255,255,255,0.12)'}
            strokeDasharray={frac === 1 ? undefined : '3 4'}
          />
        ))}
        <line x1={cx} y1={cy - maxR} x2={cx} y2={cy + maxR} stroke="rgba(255,255,255,0.1)" />
        <line x1={cx - maxR} y1={cy} x2={cx + maxR} y2={cy} stroke="rgba(255,255,255,0.1)" />

        <text x={cx} y={14} textAnchor="middle" fill="#9ca3af" fontSize="10" fontWeight="600">N</text>
        <text x={cx} y={size - 5} textAnchor="middle" fill="#9ca3af" fontSize="10" fontWeight="600">S</text>
        <text x={size - 10} y={cy + 3} textAnchor="middle" fill="#9ca3af" fontSize="10" fontWeight="600">E</text>
        <text x={10} y={cy + 3} textAnchor="middle" fill="#9ca3af" fontSize="10" fontWeight="600">W</text>

        {/* Center = My Unit */}
        <circle cx={cx} cy={cy} r={5} fill="#f5c563" stroke="#06070b" strokeWidth="1.5" />

        {/* Friendly unit blips */}
        {beacons.map((b) => {
          const clampedRatio = Math.min(1, b.distanceMiles / Math.max(0.1, radiusMiles));
          const rad = ((b.bearingDeg - 90) * Math.PI) / 180;
          const x = cx + Math.cos(rad) * (clampedRatio * maxR);
          const y = cy + Math.sin(rad) * (clampedRatio * maxR);
          const color = AGENCY_META[b.agency].colorHex;
          return (
            <g key={b.id}>
              {b.withinRadius && (
                <circle cx={x} cy={y} r={9} fill={color} fillOpacity="0.22" />
              )}
              <circle
                cx={x}
                cy={y}
                r={4.5}
                fill={color}
                stroke={b.overdue ? '#ef4444' : '#06070b'}
                strokeWidth="1.5"
              >
                <title>
                  {`${b.name} (${AGENCY_META[b.agency].label}) — ${b.distanceMiles.toFixed(2)} mi ${b.compass} (${b.bearingDeg}°)`}
                </title>
              </circle>
            </g>
          );
        })}
      </svg>
      <div className="mt-1 text-[11px] text-white/60">
        Outer ring = <span className="font-mono text-amber-300">{radiusMiles} mi</span> · Gold dot = Your Unit
      </div>
    </div>
  );
}

export function SafetyTrackerPanel({ isOnline }: { isOnline: boolean }) {
  const [myPos, setMyPos] = useState<BaseCamp>(() => loadJson(KEYS.myPos, DEFAULT_BASE_CAMP));
  const [beacons, setBeacons] = useState<Beacon[]>(() => {
    const v4 = loadJson<Beacon[] | null>(KEYS.beacons, null);
    if (v4) return v4;
    const legacy = loadJson<Beacon[] | null>(KEYS.legacyBeacons, null);
    return legacy ?? DEMO_BEACONS;
  });

  const [sortBy, setSortBy] = useState<BeaconSortBy>('closest');
  const [agencyFilter, setAgencyFilter] = useState<AgencyRole | 'all'>('all');
  const [radiusMiles, setRadiusMiles] = useState<number>(2);
  const [commsDownOverride, setCommsDownOverride] = useState<boolean>(false);
  const [gpsWatching, setGpsWatching] = useState<boolean>(false);
  const [gpsStatus, setGpsStatus] = useState<string>('Reference coords active (tap Lock My GPS for live fix)');
  const watchIdRef = useRef<number | null>(null);

  const [addOpen, setAddOpen] = useState(false);
  const [newName, setNewName] = useState('');
  const [newAgency, setNewAgency] = useState<AgencyRole>('police');
  const [newSource, setNewSource] = useState<BeaconSource>('meshtastic');
  const [newLat, setNewLat] = useState(myPos.lat.toFixed(5));
  const [newLon, setNewLon] = useState(myPos.lon.toFixed(5));
  const [newNote, setNewNote] = useState('');

  const [messengerOpen, setMessengerOpen] = useState(true);
  const [author, setAuthor] = useState('Unit 01 (My Position)');
  const [msgNote, setMsgNote] = useState('');
  const [queue, setQueue] = useState<FieldMessage[]>(() => loadJson(KEYS.queue, []));
  const [lanEndpoint, setLanEndpoint] = useState('ws://127.0.0.1:8787/ws/field');
  const [syncStatus, setSyncStatus] = useState<string | null>(null);

  const [nwsCache, setNwsCache] = useState<{ alerts: NwsAlert[]; fetchedAtIso: string }>(() =>
    loadJson(KEYS.nws, { alerts: [], fetchedAtIso: '' }),
  );
  const [nwsLoading, setNwsLoading] = useState(false);
  const [nwsError, setNwsError] = useState<string | null>(null);

  const commsDown = !isOnline || commsDownOverride;

  useEffect(() => {
    localStorage.setItem(KEYS.beacons, JSON.stringify(beacons));
  }, [beacons]);

  useEffect(() => {
    localStorage.setItem(KEYS.myPos, JSON.stringify(myPos));
  }, [myPos]);

  useEffect(() => {
    localStorage.setItem(KEYS.queue, JSON.stringify(queue));
    if (typeof navigator !== 'undefined' && navigator.storage?.getDirectory) {
      void navigator.storage
        .getDirectory()
        .then(async (dir) => {
          const fh = await dir.getFileHandle('field_messenger_queue.json', { create: true });
          const w = await fh.createWritable();
          await w.write(JSON.stringify(queue));
          await w.close();
        })
        .catch(() => undefined);
    }
  }, [queue]);

  useEffect(() => {
    return () => {
      if (watchIdRef.current !== null && typeof navigator !== 'undefined' && navigator.geolocation) {
        navigator.geolocation.clearWatch(watchIdRef.current);
      }
    };
  }, []);

  const enrichedAll = useMemo(
    () => enrichBeacons(beacons, myPos, new Date(), sortBy, radiusMiles),
    [beacons, myPos, sortBy, radiusMiles],
  );

  const visibleBeacons = useMemo(
    () => (agencyFilter === 'all' ? enrichedAll : enrichedAll.filter((b) => b.agency === agencyFilter)),
    [enrichedAll, agencyFilter],
  );

  const overdueCount = useMemo(() => countOverdue(enrichedAll), [enrichedAll]);
  const nearbyCount = useMemo(() => countNearby(enrichedAll), [enrichedAll]);

  const lockGpsOnce = () => {
    if (typeof navigator === 'undefined' || !navigator.geolocation) {
      setGpsStatus('Geolocation API unavailable on this browser.');
      return;
    }
    setGpsStatus('Acquiring GPS fix...');
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        setMyPos((prev) => ({ ...prev, lat: pos.coords.latitude, lon: pos.coords.longitude }));
        setNewLat(pos.coords.latitude.toFixed(5));
        setNewLon(pos.coords.longitude.toFixed(5));
        setGpsStatus(`Live GPS locked (±${Math.round(pos.coords.accuracy)}m)`);
      },
      (err) => setGpsStatus(`GPS unavailable: ${err.message}`),
      { enableHighAccuracy: true, timeout: 6000 },
    );
  };

  const toggleGpsWatch = () => {
    if (typeof navigator === 'undefined' || !navigator.geolocation) {
      setGpsStatus('Geolocation API unavailable on this browser.');
      return;
    }
    if (gpsWatching && watchIdRef.current !== null) {
      navigator.geolocation.clearWatch(watchIdRef.current);
      watchIdRef.current = null;
      setGpsWatching(false);
      setGpsStatus('Live GPS watch paused.');
      return;
    }
    watchIdRef.current = navigator.geolocation.watchPosition(
      (pos) => {
        setMyPos((prev) => ({ ...prev, lat: pos.coords.latitude, lon: pos.coords.longitude }));
        setGpsStatus(`Live GPS tracking (±${Math.round(pos.coords.accuracy)}m)`);
      },
      (err) => {
        setGpsStatus(`GPS watch error: ${err.message}`);
        setGpsWatching(false);
      },
      { enableHighAccuracy: true, maximumAge: 5000 },
    );
    setGpsWatching(true);
  };

  const checkInBeacon = (id: string) => {
    const nowIso = new Date().toISOString();
    setBeacons((prev) => prev.map((b) => (b.id === id ? { ...b, lastSeenIso: nowIso } : b)));
  };

  const addFriendlyUnit = () => {
    const lat = Number(newLat);
    const lon = Number(newLon);
    if (!newName.trim() || !Number.isFinite(lat) || !Number.isFinite(lon)) {
      setSyncStatus('Enter a unit callsign and valid lat/lon coordinates.');
      return;
    }
    const id = `UNIT-${Date.now().toString(36).slice(-4).toUpperCase()}`;
    const entry: Beacon = {
      id,
      name: newName.trim(),
      agency: newAgency,
      source: newSource,
      lat,
      lon,
      lastSeenIso: new Date().toISOString(),
      note: newNote.trim() || 'Added manually in off-grid roster',
    };
    setBeacons((prev) => [entry, ...prev]);
    setNewName('');
    setNewNote('');
    setAddOpen(false);
    setSyncStatus(`Added ${entry.name} (${AGENCY_META[newAgency].label}) to local proximity roster.`);
  };

  const importCotFile = async (files: FileList | null) => {
    if (!files || files.length === 0) return;
    const text = await files[0]!.text();
    const parsed = parseCotXml(text);
    if (parsed.length === 0) {
      setSyncStatus('No valid ATAK CoT <event> entries found in file.');
      return;
    }
    setBeacons((prev) => {
      const byId = new Map(prev.map((b) => [b.id, b]));
      for (const b of parsed) byId.set(b.id, b);
      return Array.from(byId.values());
    });
    setSyncStatus(`Imported ${parsed.length} friendly unit(s) from ATAK CoT XML.`);
  };

  const sendPreset = (preset: CheckInPreset) => {
    const pushWithCoords = (lat: number, lon: number) => {
      const msg = createFieldMessage(preset, author, lat, lon, msgNote);
      setQueue((prev) => enqueueFieldMessage(prev, msg));
      setMsgNote('');
      setSyncStatus(`Queued ${preset} (${msg.lat.toFixed(4)}, ${msg.lon.toFixed(4)})`);
    };

    if (typeof navigator !== 'undefined' && navigator.geolocation) {
      navigator.geolocation.getCurrentPosition(
        (pos) => pushWithCoords(pos.coords.latitude, pos.coords.longitude),
        () => pushWithCoords(myPos.lat, myPos.lon),
        { timeout: 1500 },
      );
    } else {
      pushWithCoords(myPos.lat, myPos.lon);
    }
  };

  const flushLanQueue = () => {
    const pending = queue.filter((m) => !m.synced);
    if (pending.length === 0) {
      setSyncStatus('Queue empty — nothing to sync.');
      return;
    }
    try {
      const ws = new WebSocket(lanEndpoint);
      const timer = setTimeout(() => {
        ws.close();
        setSyncStatus('LAN/Mesh bridge unreachable — kept safely in offline queue.');
      }, 1500);
      ws.onopen = () => {
        clearTimeout(timer);
        ws.send(JSON.stringify({ type: 'auos.field_batch', messages: pending }));
        setQueue((prev) => markQueueSynced(prev, pending.map((m) => m.id)));
        setSyncStatus(`Synced ${pending.length} message(s) over local bridge.`);
        ws.close();
      };
      ws.onerror = () => {
        clearTimeout(timer);
        setSyncStatus('Local bridge offline — messages retained safely in OPFS/local queue.');
      };
    } catch {
      setSyncStatus('Invalid WebSocket URL — messages retained in queue.');
    }
  };

  const refreshNws = async () => {
    if (commsDown) {
      setNwsError('Comms-Down / Offline mode active — showing last cached NWS advisories.');
      return;
    }
    setNwsLoading(true);
    setNwsError(null);
    try {
      const result = await fetchNwsAlerts(myPos.lat, myPos.lon);
      setNwsCache(result);
      localStorage.setItem(KEYS.nws, JSON.stringify(result));
    } catch (err) {
      setNwsError(err instanceof Error ? err.message : 'Unable to reach api.weather.gov');
    } finally {
      setNwsLoading(false);
    }
  };

  const unsyncedCount = queue.filter((m) => !m.synced).length;

  return (
    <div className="space-y-6">
      {/* Comms-Down & Friendly Proximity Header */}
      <div
        className={`au-glass rounded-2xl p-5 border ${
          commsDown ? 'border-amber-400/50 bg-amber-950/20' : 'border-cyan-400/25'
        }`}
      >
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="space-y-1.5">
            <div className="flex flex-wrap items-center gap-2">
              <span
                className={`inline-flex items-center gap-1.5 rounded-full px-3 py-1 text-xs font-semibold ${
                  commsDown
                    ? 'bg-amber-500/20 text-amber-200 border border-amber-400/40'
                    : 'bg-cyan-500/15 text-cyan-200 border border-cyan-400/35'
                }`}
              >
                {commsDown ? <WifiOff className="w-3.5 h-3.5" /> : <Shield className="w-3.5 h-3.5" />}
                {commsDown ? 'COMMS DOWN · OFF-GRID MESH MODE' : 'FRIENDLY-UNIT PROXIMITY AWARENESS'}
              </span>
              <span className="rounded-full bg-emerald-500/15 border border-emerald-400/30 px-2.5 py-1 text-xs font-semibold text-emerald-200">
                {nearbyCount} Friendly Unit{nearbyCount === 1 ? '' : 's'} within {radiusMiles} mi
              </span>
              {overdueCount > 0 && (
                <span className="inline-flex items-center gap-1 rounded-full bg-rose-500/20 border border-rose-400/40 px-2.5 py-1 text-xs font-semibold text-rose-200">
                  <ShieldAlert className="w-3.5 h-3.5" />
                  {overdueCount} Overdue
                </span>
              )}
            </div>
            <h2 className="text-lg font-bold text-white">
              Blue-Force / Law Enforcement &amp; Military Proximity Tracker
            </h2>
            <p className="text-xs text-white/70 max-w-3xl">
              Locate nearby fellow Police, State Police, Marshals, Military, and EMS/Fire units by distance and compass
              bearing even when cellular or primary radio comms are down. Works 100% offline with Meshtastic LoRa, APRS,
              local LAN/BLE bridge, and ATAK CoT XML exchange.
            </p>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              onClick={() => setCommsDownOverride((v) => !v)}
              className={`inline-flex items-center gap-1.5 rounded-xl px-3 py-2 text-xs font-semibold border transition ${
                commsDownOverride
                  ? 'bg-amber-500/25 border-amber-400 text-amber-100'
                  : 'bg-white/5 border-white/15 text-white/80 hover:border-amber-400/50'
              }`}
            >
              <WifiOff className="w-3.5 h-3.5" />
              {commsDownOverride ? 'Exit Comms-Down Mode' : 'Force Comms-Down Mode'}
            </button>
            <button
              type="button"
              onClick={lockGpsOnce}
              className="inline-flex items-center gap-1.5 rounded-xl bg-cyan-500/15 border border-cyan-400/35 px-3 py-2 text-xs font-semibold text-cyan-200 hover:bg-cyan-500/25"
            >
              <Crosshair className="w-3.5 h-3.5" />
              Lock My GPS
            </button>
            <button
              type="button"
              onClick={toggleGpsWatch}
              className={`inline-flex items-center gap-1.5 rounded-xl px-3 py-2 text-xs font-semibold border ${
                gpsWatching
                  ? 'bg-emerald-500/20 border-emerald-400/50 text-emerald-200'
                  : 'bg-white/5 border-white/15 text-white/80 hover:border-emerald-400/40'
              }`}
            >
              <Compass className="w-3.5 h-3.5" />
              {gpsWatching ? 'GPS Watch: ON' : 'Live GPS Watch'}
            </button>
          </div>
        </div>

        <div className="mt-3 flex flex-wrap items-center justify-between gap-2 border-t border-white/10 pt-3 text-[11px] text-white/65">
          <div>
            My Position:{' '}
            <span className="font-mono text-amber-300">
              {myPos.lat.toFixed(5)}, {myPos.lon.toFixed(5)}
            </span>{' '}
            · {gpsStatus}
          </div>
          <div className="flex items-center gap-2">
            <span>Alert Radius:</span>
            {RADIUS_OPTIONS.map((r) => (
              <button
                key={r}
                type="button"
                onClick={() => setRadiusMiles(r)}
                className={`rounded-md px-2 py-0.5 font-mono text-[11px] border ${
                  radiusMiles === r
                    ? 'bg-amber-400/20 border-amber-400/60 text-amber-200'
                    : 'bg-white/5 border-white/10 text-white/60 hover:text-white'
                }`}
              >
                {r} mi
              </button>
            ))}
          </div>
        </div>
      </div>

      {/* Tactical Proximity Radar + Agency Filter & Unit Roster */}
      <div className="grid gap-5 lg:grid-cols-[270px_1fr]">
        <div className="au-glass rounded-2xl border border-white/10 p-4 flex flex-col items-center justify-between gap-3">
          <div className="w-full flex items-center justify-between">
            <span className="text-xs font-semibold text-amber-300 uppercase tracking-wider">Proximity Radar</span>
            <span className="text-[11px] font-mono text-cyan-300">{visibleBeacons.length} plotted</span>
          </div>
          <ProximityRadar beacons={visibleBeacons} radiusMiles={radiusMiles} commsDown={commsDown} />
          <div className="w-full grid grid-cols-2 gap-1.5 text-[10px] pt-2 border-t border-white/10">
            {ALL_AGENCIES.map((ag) => (
              <div key={ag} className="flex items-center gap-1.5 text-white/75">
                <span
                  className="inline-block w-2.5 h-2.5 rounded-full shrink-0"
                  style={{ backgroundColor: AGENCY_META[ag].colorHex }}
                />
                <span>{AGENCY_META[ag].shortLabel}</span>
              </div>
            ))}
          </div>
        </div>

        <div className="au-glass rounded-2xl border border-white/10 p-5 space-y-4">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div className="flex flex-wrap items-center gap-1.5">
              <button
                type="button"
                onClick={() => setAgencyFilter('all')}
                className={`rounded-full px-2.5 py-1 text-xs font-semibold border ${
                  agencyFilter === 'all'
                    ? 'bg-amber-400/20 border-amber-400/50 text-amber-200'
                    : 'bg-white/5 border-white/10 text-white/70 hover:text-white'
                }`}
              >
                All ({enrichedAll.length})
              </button>
              {ALL_AGENCIES.map((ag) => {
                const count = enrichedAll.filter((b) => b.agency === ag).length;
                return (
                  <button
                    key={ag}
                    type="button"
                    onClick={() => setAgencyFilter(ag)}
                    className={`rounded-full px-2.5 py-1 text-xs font-semibold border ${
                      agencyFilter === ag
                        ? 'bg-white/15 border-white/40 text-white'
                        : 'bg-white/5 border-white/10 text-white/65 hover:text-white'
                    }`}
                  >
                    {AGENCY_META[ag].shortLabel} ({count})
                  </button>
                );
              })}
            </div>

            <div className="flex flex-wrap items-center gap-2">
              <select
                value={sortBy}
                onChange={(e) => setSortBy(e.target.value as BeaconSortBy)}
                className="rounded-lg bg-black/40 border border-white/15 px-2.5 py-1.5 text-xs text-white"
                aria-label="Sort units"
              >
                <option value="closest">Closest First</option>
                <option value="farthest">Farthest First</option>
                <option value="newest">Most Recent</option>
                <option value="oldest">Oldest / Overdue</option>
                <option value="name">Callsign A–Z</option>
              </select>
              <button
                type="button"
                onClick={() => setAddOpen((v) => !v)}
                className="inline-flex items-center gap-1 rounded-lg bg-amber-400/20 border border-amber-400/40 px-2.5 py-1.5 text-xs font-semibold text-amber-200 hover:bg-amber-400/30"
              >
                <Plus className="w-3.5 h-3.5" />
                Add Unit
              </button>
              <label className="inline-flex cursor-pointer items-center gap-1 rounded-lg bg-cyan-500/15 border border-cyan-400/35 px-2.5 py-1.5 text-xs font-semibold text-cyan-200 hover:bg-cyan-500/25">
                <Upload className="w-3.5 h-3.5" />
                Import CoT
                <input
                  type="file"
                  accept=".xml,.cot,text/xml,application/xml"
                  className="hidden"
                  onChange={(e) => void importCotFile(e.target.files)}
                />
              </label>
            </div>
          </div>

          {addOpen && (
            <div className="rounded-xl border border-amber-400/30 bg-black/40 p-3.5 grid gap-2.5 sm:grid-cols-2 lg:grid-cols-3 text-xs">
              <input
                type="text"
                value={newName}
                onChange={(e) => setNewName(e.target.value)}
                placeholder="Callsign / Unit (e.g. Trooper 21)"
                className="rounded-lg bg-black/50 border border-white/15 px-2.5 py-1.5 text-white"
              />
              <select
                value={newAgency}
                onChange={(e) => setNewAgency(e.target.value as AgencyRole)}
                className="rounded-lg bg-black/50 border border-white/15 px-2.5 py-1.5 text-white"
              >
                {ALL_AGENCIES.map((ag) => (
                  <option key={ag} value={ag}>{AGENCY_META[ag].label}</option>
                ))}
              </select>
              <select
                value={newSource}
                onChange={(e) => setNewSource(e.target.value as BeaconSource)}
                className="rounded-lg bg-black/50 border border-white/15 px-2.5 py-1.5 text-white"
              >
                {ALL_SOURCES.map((s) => (
                  <option key={s} value={s}>{SOURCE_LABELS[s]}</option>
                ))}
              </select>
              <input
                type="text"
                value={newLat}
                onChange={(e) => setNewLat(e.target.value)}
                placeholder="Latitude"
                className="rounded-lg bg-black/50 border border-white/15 px-2.5 py-1.5 font-mono text-white"
              />
              <input
                type="text"
                value={newLon}
                onChange={(e) => setNewLon(e.target.value)}
                placeholder="Longitude"
                className="rounded-lg bg-black/50 border border-white/15 px-2.5 py-1.5 font-mono text-white"
              />
              <input
                type="text"
                value={newNote}
                onChange={(e) => setNewNote(e.target.value)}
                placeholder="Note (sector, mesh channel, status)"
                className="rounded-lg bg-black/50 border border-white/15 px-2.5 py-1.5 text-white"
              />
              <div className="sm:col-span-2 lg:col-span-3 flex justify-end gap-2">
                <button
                  type="button"
                  onClick={() => setAddOpen(false)}
                  className="rounded-lg border border-white/15 px-3 py-1.5 text-white/70 hover:text-white"
                >
                  Cancel
                </button>
                <button
                  type="button"
                  onClick={addFriendlyUnit}
                  className="rounded-lg bg-amber-400 px-3 py-1.5 font-semibold text-black hover:bg-amber-300"
                >
                  Save Unit to Roster
                </button>
              </div>
            </div>
          )}

          {/* Friendly Units List */}
          <div className="space-y-2.5">
            {visibleBeacons.map((b) => {
              const ag = AGENCY_META[b.agency];
              return (
                <div
                  key={b.id}
                  className={`rounded-xl border p-3.5 flex flex-wrap items-center justify-between gap-3 ${
                    b.withinRadius
                      ? 'border-cyan-400/35 bg-cyan-950/15'
                      : b.overdue
                        ? 'border-rose-400/35 bg-rose-950/15'
                        : 'border-white/10 bg-black/30'
                  }`}
                >
                  <div className="space-y-1">
                    <div className="flex flex-wrap items-center gap-2">
                      <span
                        className="rounded-full px-2 py-0.5 text-[10px] font-bold text-black"
                        style={{ backgroundColor: ag.colorHex }}
                      >
                        {ag.shortLabel}
                      </span>
                      <span className="font-semibold text-sm text-white">{b.name}</span>
                      <span className="rounded bg-white/10 px-1.5 py-0.5 font-mono text-[10px] text-white/75">
                        {SOURCE_LABELS[b.source]}
                      </span>
                      {b.withinRadius && (
                        <span className="rounded-full bg-emerald-500/20 border border-emerald-400/40 px-2 py-0.5 text-[10px] font-semibold text-emerald-200">
                          NEARBY
                        </span>
                      )}
                      {b.overdue && (
                        <span className="rounded-full bg-rose-500/20 border border-rose-400/40 px-2 py-0.5 text-[10px] font-semibold text-rose-200">
                          OVERDUE ({b.ageMinutes}m)
                        </span>
                      )}
                    </div>
                    <div className="text-xs text-white/70 flex flex-wrap items-center gap-3">
                      <span className="inline-flex items-center gap-1 font-mono text-amber-200">
                        <MapPin className="w-3.5 h-3.5" />
                        {b.distanceMiles.toFixed(2)} mi {b.compass} ({b.bearingDeg}°)
                      </span>
                      <span className="font-mono text-[11px] text-white/50">
                        {b.lat.toFixed(5)}, {b.lon.toFixed(5)}
                      </span>
                      {b.note && <span className="text-white/65">{b.note}</span>}
                    </div>
                  </div>
                  <button
                    type="button"
                    onClick={() => checkInBeacon(b.id)}
                    className="inline-flex items-center gap-1 rounded-lg border border-white/15 bg-white/5 px-2.5 py-1.5 text-xs text-white/80 hover:border-emerald-400/50 hover:text-emerald-200"
                  >
                    <Radio className="w-3.5 h-3.5" />
                    Ping / Seen Now
                  </button>
                </div>
              );
            })}
          </div>

          {/* Export Row */}
          <div className="flex flex-wrap items-center gap-2 border-t border-white/10 pt-3">
            <button
              type="button"
              onClick={() => downloadText('auos_friendly_units.cot.xml', exportCotXml(beacons), 'application/xml')}
              className="inline-flex items-center gap-1.5 rounded-lg border border-white/15 bg-white/5 px-3 py-1.5 text-xs text-white/80 hover:border-cyan-400/50"
            >
              <Download className="w-3.5 h-3.5" />
              Export ATAK CoT XML
            </button>
            <button
              type="button"
              onClick={() => downloadText('auos_friendly_units.csv', exportCsv(enrichedAll), 'text/csv')}
              className="inline-flex items-center gap-1.5 rounded-lg border border-white/15 bg-white/5 px-3 py-1.5 text-xs text-white/80 hover:border-cyan-400/50"
            >
              <Download className="w-3.5 h-3.5" />
              Export CSV
            </button>
            <button
              type="button"
              onClick={() =>
                downloadText('auos_friendly_units.md', exportMarkdown(enrichedAll, myPos), 'text/markdown')
              }
              className="inline-flex items-center gap-1.5 rounded-lg border border-white/15 bg-white/5 px-3 py-1.5 text-xs text-white/80 hover:border-cyan-400/50"
            >
              <Download className="w-3.5 h-3.5" />
              Export Sitrep (.md)
            </button>
          </div>
        </div>
      </div>

      {/* Offline Store-and-Forward Field Messenger */}
      <div className="au-glass rounded-2xl border border-white/10 p-5 space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex items-center gap-2">
            <MessageSquare className="w-4 h-4 text-amber-300" />
            <h3 className="text-sm font-bold text-white">
              Comms-Down Store-and-Forward Check-In Queue ({unsyncedCount} queued)
            </h3>
          </div>
          <button
            type="button"
            onClick={() => setMessengerOpen((v) => !v)}
            className="text-xs text-white/60 hover:text-white"
          >
            {messengerOpen ? 'Collapse' : 'Expand'}
          </button>
        </div>

        {messengerOpen && (
          <div className="space-y-3">
            <div className="grid gap-2.5 sm:grid-cols-2">
              <input
                type="text"
                value={author}
                onChange={(e) => setAuthor(e.target.value)}
                placeholder="Callsign / Unit"
                className="rounded-lg bg-black/40 border border-white/15 px-3 py-2 text-xs text-white"
              />
              <input
                type="text"
                value={msgNote}
                onChange={(e) => setMsgNote(e.target.value)}
                placeholder="Optional tactical note (e.g. Radio dead, on LoRa Ch 0)..."
                className="rounded-lg bg-black/40 border border-white/15 px-3 py-2 text-xs text-white"
              />
            </div>

            <div className="flex flex-wrap gap-2">
              {(
                [
                  { preset: 'CODE 4 / ALL CLEAR', cls: 'border-emerald-400/40 bg-emerald-500/15 text-emerald-200' },
                  { preset: 'ON SCENE / NEARBY', cls: 'border-cyan-400/40 bg-cyan-500/15 text-cyan-200' },
                  { preset: 'COMMS DOWN (MESH)', cls: 'border-amber-400/40 bg-amber-500/15 text-amber-200' },
                  { preset: 'BACKUP / SOS', cls: 'border-rose-400/50 bg-rose-500/20 text-rose-100' },
                ] as { preset: CheckInPreset; cls: string }[]
              ).map((item) => (
                <button
                  key={item.preset}
                  type="button"
                  onClick={() => sendPreset(item.preset)}
                  className={`inline-flex items-center gap-1.5 rounded-lg border px-3 py-1.5 text-xs font-semibold ${item.cls}`}
                >
                  <Send className="w-3 h-3" />
                  {item.preset}
                </button>
              ))}
            </div>

            <div className="flex flex-wrap items-center gap-2">
              <input
                type="text"
                value={lanEndpoint}
                onChange={(e) => setLanEndpoint(e.target.value)}
                className="flex-1 min-w-[220px] rounded-lg bg-black/40 border border-white/15 px-3 py-1.5 font-mono text-xs text-white/80"
                aria-label="Local LAN/Mesh Bridge WebSocket URL"
              />
              <button
                type="button"
                onClick={flushLanQueue}
                className="inline-flex items-center gap-1.5 rounded-lg bg-amber-400/20 border border-amber-400/40 px-3 py-1.5 text-xs font-semibold text-amber-200 hover:bg-amber-400/30"
              >
                <RefreshCw className="w-3.5 h-3.5" />
                Flush Queue to Local Mesh Bridge
              </button>
            </div>

            {syncStatus && <p className="text-xs text-cyan-200">{syncStatus}</p>}

            {queue.length > 0 && (
              <div className="space-y-1.5 max-h-48 overflow-y-auto pr-1">
                {queue.slice(0, 12).map((m) => (
                  <div
                    key={m.id}
                    className="rounded-lg border border-white/10 bg-black/30 px-3 py-2 text-xs flex flex-wrap items-center justify-between gap-2"
                  >
                    <div>
                      <span className="font-semibold text-amber-200">[{m.preset}]</span>{' '}
                      <span className="text-white">{m.author}</span>
                      {m.note ? <span className="text-white/70"> — {m.note}</span> : null}
                      <span className="ml-2 font-mono text-[10px] text-white/50">
                        ({m.lat.toFixed(4)}, {m.lon.toFixed(4)})
                      </span>
                    </div>
                    <span
                      className={`rounded-full px-2 py-0.5 text-[10px] font-semibold ${
                        m.synced ? 'bg-emerald-500/20 text-emerald-300' : 'bg-amber-500/20 text-amber-200'
                      }`}
                    >
                      {m.synced ? 'Synced' : 'Queued Offline'}
                    </span>
                  </div>
                ))}
              </div>
            )}
          </div>
        )}
      </div>

      {/* Cached NWS Hazard Feed + Honest Off-Grid Hardware Note */}
      <div className="grid gap-4 md:grid-cols-2">
        <div className="au-glass rounded-2xl border border-white/10 p-4 space-y-2.5">
          <div className="flex items-center justify-between gap-2">
            <div className="flex items-center gap-2">
              <CloudLightning className="w-4 h-4 text-cyan-300" />
              <h3 className="text-xs font-bold text-white uppercase tracking-wider">
                NWS Weather &amp; Hazard Advisories (Cached Offline)
              </h3>
            </div>
            <button
              type="button"
              onClick={() => void refreshNws()}
              disabled={nwsLoading}
              className="rounded-lg border border-white/15 bg-white/5 px-2.5 py-1 text-[11px] text-white/80 hover:border-cyan-400/50 disabled:opacity-50"
            >
              {nwsLoading ? 'Checking...' : 'Refresh NWS'}
            </button>
          </div>
          {nwsError && <p className="text-xs text-amber-300">{nwsError}</p>}
          {nwsCache.alerts.length === 0 ? (
            <p className="text-xs text-white/60">
              No active advisories cached{nwsCache.fetchedAtIso ? ` (checked ${nwsCache.fetchedAtIso})` : ''}.
            </p>
          ) : (
            <ul className="space-y-1.5 text-xs">
              {nwsCache.alerts.slice(0, 4).map((a) => (
                <li key={a.id} className="rounded-lg border border-amber-400/25 bg-amber-950/20 p-2">
                  <div className="font-semibold text-amber-200">
                    {a.event} ({a.severity})
                  </div>
                  <div className="text-white/75">{a.headline}</div>
                </li>
              ))}
            </ul>
          )}
        </div>

        <div className="au-glass rounded-2xl border border-white/10 p-4 space-y-2 text-xs text-white/75">
          <div className="flex items-center gap-2 text-amber-300 font-semibold">
            <AlertTriangle className="w-4 h-4" />
            <span>Off-Grid Comms-Down Hardware Truthfulness</span>
          </div>
          <p>
            A web browser alone cannot transmit RF radio waves when cell towers and Wi-Fi are down. For true zero-cell
            friendly-unit sensing, pair each officer/marshal/military device with a low-cost{' '}
            <strong>Meshtastic LoRa node</strong> (BLE/USB), <strong>APRS VHF</strong>,{' '}
            <strong>local ad-hoc Wi-Fi / au_bridge.py</strong>, or exchange <strong>ATAK CoT XML</strong> files. All
            positions and check-ins persist locally in OPFS/localStorage with zero cloud dependency.
          </p>
        </div>
      </div>
    </div>
  );
}
