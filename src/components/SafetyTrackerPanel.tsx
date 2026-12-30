import { useEffect, useMemo, useState } from 'react';
import {
  AlertTriangle,
  CloudLightning,
  Download,
  MapPin,
  MessageSquare,
  Radio,
  RefreshCw,
  Send,
  ShieldAlert,
} from 'lucide-react';
import {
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
  type BaseCamp,
  type Beacon,
  type BeaconSortBy,
  type CheckInPreset,
  type FieldMessage,
  type NwsAlert,
} from '../lib/safetyTracker';

const KEYS = {
  beacons: 'au_os_v3_safety_beacons',
  queue: 'au_os_v3_field_messenger_queue',
  nws: 'au_os_v3_nws_cache',
};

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

export function SafetyTrackerPanel({ isOnline }: { isOnline: boolean }) {
  const [baseCamp] = useState<BaseCamp>(DEFAULT_BASE_CAMP);
  const [beacons, setBeacons] = useState<Beacon[]>(() => loadJson(KEYS.beacons, DEMO_BEACONS));
  const [sortBy, setSortBy] = useState<BeaconSortBy>('farthest');
  const [messengerOpen, setMessengerOpen] = useState(true);
  const [author, setAuthor] = useState('Brian (Base)');
  const [msgNote, setMsgNote] = useState('');
  const [queue, setQueue] = useState<FieldMessage[]>(() => loadJson(KEYS.queue, []));
  const [lanEndpoint, setLanEndpoint] = useState('ws://127.0.0.1:8787/ws/field');
  const [syncStatus, setSyncStatus] = useState<string | null>(null);

  const [nwsCache, setNwsCache] = useState<{ alerts: NwsAlert[]; fetchedAtIso: string }>(() =>
    loadJson(KEYS.nws, { alerts: [], fetchedAtIso: '' }),
  );
  const [nwsLoading, setNwsLoading] = useState(false);
  const [nwsError, setNwsError] = useState<string | null>(null);

  useEffect(() => {
    localStorage.setItem(KEYS.beacons, JSON.stringify(beacons));
  }, [beacons]);

  useEffect(() => {
    localStorage.setItem(KEYS.queue, JSON.stringify(queue));
    // Best-effort OPFS mirror for offline resilience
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

  const enriched = useMemo(
    () => enrichBeacons(beacons, baseCamp, new Date(), sortBy),
    [beacons, baseCamp, sortBy],
  );
  const overdueCount = useMemo(() => countOverdue(enriched), [enriched]);

  const checkInBeacon = (id: string) => {
    const nowIso = new Date().toISOString();
    setBeacons((prev) => prev.map((b) => (b.id === id ? { ...b, lastSeenIso: nowIso } : b)));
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
        () => pushWithCoords(baseCamp.lat, baseCamp.lon),
        { timeout: 1500 },
      );
    } else {
      pushWithCoords(baseCamp.lat, baseCamp.lon);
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
        setSyncStatus('LAN WebSocket unreachable — kept in offline queue.');
      }, 1500);
      ws.onopen = () => {
        clearTimeout(timer);
        ws.send(JSON.stringify({ type: 'auos.field_batch', messages: pending }));
        setQueue((prev) => markQueueSynced(prev, pending.map((m) => m.id)));
        setSyncStatus(`Synced ${pending.length} message(s) over LAN.`);
        ws.close();
      };
      ws.onerror = () => {
        clearTimeout(timer);
        setSyncStatus('LAN WebSocket offline — messages retained safely in queue.');
      };
    } catch {
      setSyncStatus('Invalid WebSocket URL — messages retained in queue.');
    }
  };

  const refreshNws = async () => {
    if (!isOnline) {
      setNwsError('Offline — showing last cached NWS advisories.');
      return;
    }
    setNwsLoading(true);
    setNwsError(null);
    try {
      const data = await fetchNwsAlerts(baseCamp.lat, baseCamp.lon);
      setNwsCache(data);
      localStorage.setItem(KEYS.nws, JSON.stringify(data));
    } catch (e) {
      setNwsError((e as Error).message);
    } finally {
      setNwsLoading(false);
    }
  };

  return (
    <div className="space-y-4">
      {/* Overdue Alert Banner */}
      {overdueCount > 0 && (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-rose-400/50 bg-rose-500/15 px-4 py-3 text-sm text-rose-100"
        >
          <div className="flex items-center gap-2 font-semibold">
            <ShieldAlert className="h-5 w-5 text-rose-300" />
            ALERT: {overdueCount} beacon(s) overdue for check-in (&gt;{baseCamp.overdueMinutes}m)
          </div>
          <span className="text-xs opacity-85">Base Camp: {baseCamp.name}</span>
        </div>
      )}

      {/* Active Beacons + Sort + Exports */}
      <section className="rounded-2xl border border-amber-400/25 bg-black/40 p-4 backdrop-blur-xl">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 className="flex items-center gap-2 text-lg font-semibold text-amber-100">
              <Radio className="h-5 w-5 text-amber-400" />
              Property Safety Tracker — {baseCamp.name}
            </h2>
            <p className="text-xs text-amber-200/70">
              {baseCamp.lat.toFixed(4)}, {baseCamp.lon.toFixed(4)} • Meshtastic, APRS, Garmin inReach KML, Manual FRS
            </p>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <label className="flex items-center gap-1.5 text-xs text-amber-200/80">
              Sort:
              <select
                value={sortBy}
                onChange={(e) => setSortBy(e.target.value as BeaconSortBy)}
                className="min-h-[44px] rounded-xl border border-amber-400/30 bg-black/60 px-3 text-xs text-amber-100"
                aria-label="Sort Beacons"
              >
                <option value="farthest">Farthest</option>
                <option value="closest">Closest</option>
                <option value="oldest">Oldest Check-In</option>
                <option value="newest">Newest Check-In</option>
                <option value="name">Name</option>
              </select>
            </label>
            <button
              type="button"
              onClick={() => setMessengerOpen((v) => !v)}
              className="flex min-h-[44px] items-center gap-1.5 rounded-xl border border-amber-400/35 bg-amber-400/15 px-3 text-xs font-semibold text-amber-200"
            >
              <MessageSquare className="h-4 w-4" />
              Field Messenger ({queue.filter((m) => !m.synced).length})
            </button>
          </div>
        </div>

        <div className="mt-3 flex flex-wrap gap-2">
          <button
            type="button"
            onClick={() => downloadText('auos-safety.md', exportMarkdown(enriched, baseCamp), 'text/markdown')}
            className="flex min-h-[44px] items-center gap-1.5 rounded-xl border border-white/15 bg-white/5 px-3 text-xs text-amber-100 hover:bg-white/10"
          >
            <Download className="h-3.5 w-3.5" /> Export .MD
          </button>
          <button
            type="button"
            onClick={() => downloadText('auos-safety.json', JSON.stringify({ baseCamp, beacons: enriched }, null, 2), 'application/json')}
            className="flex min-h-[44px] items-center gap-1.5 rounded-xl border border-white/15 bg-white/5 px-3 text-xs text-amber-100 hover:bg-white/10"
          >
            <Download className="h-3.5 w-3.5" /> Export .JSON
          </button>
          <button
            type="button"
            onClick={() => downloadText('auos-safety.csv', exportCsv(enriched), 'text/csv')}
            className="flex min-h-[44px] items-center gap-1.5 rounded-xl border border-white/15 bg-white/5 px-3 text-xs text-amber-100 hover:bg-white/10"
          >
            <Download className="h-3.5 w-3.5" /> Export .CSV
          </button>
          <button
            type="button"
            onClick={() => downloadText('auos-beacons.cot.xml', exportCotXml(beacons), 'application/xml')}
            className="flex min-h-[44px] items-center gap-1.5 rounded-xl border border-amber-400/45 bg-amber-400/20 px-3 text-xs font-semibold text-amber-200 hover:bg-amber-400/30"
          >
            <Download className="h-3.5 w-3.5" /> Export CoT XML (ATAK)
          </button>
        </div>

        <div className="mt-4 grid gap-2.5 md:grid-cols-2">
          {enriched.map((b) => (
            <div
              key={b.id}
              className={`rounded-xl border p-3 ${
                b.overdue ? 'border-rose-400/45 bg-rose-950/25' : 'border-white/10 bg-black/35'
              }`}
            >
              <div className="flex items-start justify-between gap-2">
                <div>
                  <div className="flex flex-wrap items-center gap-2">
                    <span className="font-mono text-[11px] text-amber-300/80">{b.id}</span>
                    <span className="font-semibold text-amber-50">{b.name}</span>
                  </div>
                  <div className="mt-1 flex flex-wrap items-center gap-2 text-xs text-amber-100/70">
                    <span className="flex items-center gap-1">
                      <MapPin className="h-3.5 w-3.5 text-amber-400" /> {b.distanceMiles.toFixed(2)} mi
                    </span>
                    <span>• {b.ageMinutes}m ago</span>
                    <span className={b.overdue ? 'font-semibold text-rose-300' : 'text-emerald-300'}>
                      {b.overdue ? 'OVERDUE' : 'OK'}
                    </span>
                  </div>
                </div>
                <button
                  type="button"
                  onClick={() => checkInBeacon(b.id)}
                  className="min-h-[44px] rounded-xl border border-amber-400/35 bg-amber-400/15 px-3 text-xs font-medium text-amber-200 hover:bg-amber-400/25"
                >
                  Check In
                </button>
              </div>
              {b.note && <p className="mt-1.5 text-[11px] text-amber-100/60">{b.note}</p>}
            </div>
          ))}
        </div>
      </section>

      {/* Field Messenger Drawer */}
      {messengerOpen && (
        <section className="rounded-2xl border border-amber-400/30 bg-black/45 p-4 backdrop-blur-xl">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h3 className="flex items-center gap-2 text-base font-semibold text-amber-100">
              <MessageSquare className="h-4 w-4 text-amber-400" />
              Field Messenger (Offline Store-and-Forward Queue)
            </h3>
            <span className="text-xs text-amber-200/70">{queue.length} stored (localStorage + OPFS)</span>
          </div>

          <div className="mt-3 grid gap-2 sm:grid-cols-2">
            <input
              type="text"
              value={author}
              onChange={(e) => setAuthor(e.target.value)}
              placeholder="Callsign / Unit"
              className="min-h-[44px] rounded-xl border border-white/15 bg-black/50 px-3 text-xs text-amber-50"
              aria-label="Field Messenger Callsign"
            />
            <input
              type="text"
              value={msgNote}
              onChange={(e) => setMsgNote(e.target.value)}
              placeholder="Optional note (e.g. Gate 2 locked)..."
              className="min-h-[44px] rounded-xl border border-white/15 bg-black/50 px-3 text-xs text-amber-50"
              aria-label="Field Messenger Note"
            />
          </div>

          <div className="mt-2.5 flex flex-wrap gap-2">
            {(['ALL CLEAR', 'AT GATE', 'DELAYED', 'SOS'] as CheckInPreset[]).map((preset) => (
              <button
                key={preset}
                type="button"
                onClick={() => sendPreset(preset)}
                className={`min-h-[44px] rounded-xl border px-3.5 text-xs font-semibold ${
                  preset === 'SOS'
                    ? 'border-rose-400/60 bg-rose-500/25 text-rose-100'
                    : 'border-amber-400/35 bg-amber-400/15 text-amber-100 hover:bg-amber-400/25'
                }`}
              >
                {preset}
              </button>
            ))}
          </div>

          <div className="mt-3 flex flex-col gap-2 sm:flex-row">
            <input
              type="text"
              value={lanEndpoint}
              onChange={(e) => setLanEndpoint(e.target.value)}
              className="min-h-[44px] w-full rounded-xl border border-white/15 bg-black/50 px-3 font-mono text-xs text-amber-100"
              aria-label="LAN WebSocket Sync URL"
            />
            <button
              type="button"
              onClick={flushLanQueue}
              className="flex min-h-[44px] shrink-0 items-center gap-1.5 rounded-xl border border-white/20 bg-white/10 px-4 text-xs font-medium text-amber-100"
            >
              <Send className="h-3.5 w-3.5" /> Sync LAN Queue
            </button>
          </div>
          {syncStatus && <p className="mt-2 text-xs text-amber-300">{syncStatus}</p>}

          {queue.length > 0 && (
            <ul className="mt-3 space-y-1.5 text-xs">
              {queue.slice(0, 6).map((m) => (
                <li key={m.id} className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-white/10 bg-black/30 px-3 py-2">
                  <div>
                    <span className="font-semibold text-amber-300">[{m.preset}]</span>{' '}
                    <span className="text-amber-50">{m.author}</span>{' '}
                    <span className="text-amber-100/60">
                      @ {m.lat.toFixed(4)}, {m.lon.toFixed(4)} • {m.timestampIso}
                    </span>
                    {m.note && <span className="ml-1 text-amber-100/80">— {m.note}</span>}
                  </div>
                  <span className={m.synced ? 'text-emerald-300' : 'text-amber-300/80'}>
                    {m.synced ? 'Synced' : 'Queued'}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </section>
      )}

      {/* NWS / NOAA Weather & Hazard Feed */}
      <section className="rounded-2xl border border-amber-400/25 bg-black/40 p-4 backdrop-blur-xl">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h3 className="flex items-center gap-2 text-base font-semibold text-amber-100">
              <CloudLightning className="h-4 w-4 text-amber-400" />
              NWS / NOAA Weather &amp; Hazard Feed (Read-Only)
            </h3>
            <p className="text-xs text-amber-200/70">
              api.weather.gov/alerts/active?point={baseCamp.lat.toFixed(4)},{baseCamp.lon.toFixed(4)}
              {nwsCache.fetchedAtIso ? ` • Cached: ${nwsCache.fetchedAtIso}` : ''}
            </p>
          </div>
          <button
            type="button"
            disabled={nwsLoading}
            onClick={() => void refreshNws()}
            className="flex min-h-[44px] items-center gap-1.5 rounded-xl border border-amber-400/35 bg-amber-400/15 px-3.5 text-xs font-semibold text-amber-200"
          >
            <RefreshCw className={`h-3.5 w-3.5 ${nwsLoading ? 'animate-spin' : ''}`} />
            {nwsLoading ? 'Checking NWS...' : 'Refresh NWS'}
          </button>
        </div>

        {nwsError && (
          <p className="mt-2 flex items-center gap-1.5 text-xs text-amber-300">
            <AlertTriangle className="h-3.5 w-3.5" /> {nwsError}
          </p>
        )}

        {nwsCache.alerts.length === 0 ? (
          <p className="mt-2 text-xs text-amber-100/70">No active NWS weather advisories cached for Base Camp.</p>
        ) : (
          <ul className="mt-2.5 space-y-2 text-xs">
            {nwsCache.alerts.map((a) => (
              <li key={a.id} className="rounded-xl border border-amber-400/30 bg-amber-500/10 p-2.5">
                <div className="font-semibold text-amber-200">
                  {a.event} ({a.severity})
                </div>
                <div className="mt-0.5 text-amber-100/85">{a.headline}</div>
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}
