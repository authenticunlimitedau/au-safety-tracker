/**
 * AU-OS Property Safety Tracker Engine
 * - Haversine distance & beacon enrichment (sort parity with Python CLI)
 * - ATAK / CivTAK Cursor-on-Target (CoT) XML export
 * - Field Messenger store-and-forward queue (ALL CLEAR / AT GATE / DELAYED / SOS)
 * - Read-only NWS / NOAA Weather & Hazard feed with SSRF validation & offline cache
 */

export type BeaconSource = 'meshtastic' | 'aprs' | 'inreach-kml' | 'manual-frs';
export type BeaconSortBy = 'farthest' | 'closest' | 'oldest' | 'newest' | 'name';
export type CheckInPreset = 'ALL CLEAR' | 'AT GATE' | 'DELAYED' | 'SOS';

export interface BaseCamp {
  name: string;
  lat: number;
  lon: number;
  overdueMinutes: number;
}

export interface Beacon {
  id: string;
  name: string;
  source: BeaconSource;
  lat: number;
  lon: number;
  lastSeenIso: string;
  note?: string;
}

export interface EnrichedBeacon extends Beacon {
  distanceMiles: number;
  ageMinutes: number;
  overdue: boolean;
}

export interface FieldMessage {
  id: string;
  preset: CheckInPreset;
  author: string;
  lat: number;
  lon: number;
  timestampIso: string;
  note: string;
  synced: boolean;
}

export interface NwsAlert {
  id: string;
  event: string;
  severity: string;
  headline: string;
  expiresIso: string;
}

export const DEFAULT_BASE_CAMP: BaseCamp = {
  name: 'Main Lodge',
  lat: 36.6762,
  lon: -79.8595,
  overdueMinutes: 45,
};

export const DEMO_BEACONS: Beacon[] = [
  {
    id: 'BCN-01',
    name: 'Ridgeway North (Meshtastic)',
    source: 'meshtastic',
    lat: 36.6981,
    lon: -79.8742,
    lastSeenIso: '2026-12-29T17:10:00Z',
    note: 'Timberline gate check',
  },
  {
    id: 'BCN-02',
    name: 'Martinsville Trailhead (APRS)',
    source: 'aprs',
    lat: 36.6915,
    lon: -79.8725,
    lastSeenIso: '2026-12-29T16:15:00Z',
    note: 'Mobile relay vehicle',
  },
  {
    id: 'BCN-03',
    name: 'Creek Crossing (Garmin inReach)',
    source: 'inreach-kml',
    lat: 36.6805,
    lon: -79.8521,
    lastSeenIso: '2026-12-29T17:55:00Z',
    note: 'Waterline inspection',
  },
  {
    id: 'BCN-04',
    name: 'South Barn (Manual FRS)',
    source: 'manual-frs',
    lat: 36.674,
    lon: -79.8612,
    lastSeenIso: '2026-12-29T18:02:00Z',
    note: 'Channel 7 quiet',
  },
];

export function haversineMiles(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const R = 3958.7613;
  const toRad = (deg: number) => (deg * Math.PI) / 180;
  const dLat = toRad(lat2 - lat1);
  const dLon = toRad(lon2 - lon1);
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLon / 2) ** 2;
  return Math.round(R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a)) * 100) / 100;
}

export function enrichBeacons(
  beacons: readonly Beacon[],
  baseCamp: BaseCamp,
  now: Date = new Date(),
  sortBy: BeaconSortBy = 'farthest',
): EnrichedBeacon[] {
  const nowMs = now.getTime();
  const enriched = beacons.map((b) => {
    const seenMs = Date.parse(b.lastSeenIso);
    const ageMinutes = Number.isFinite(seenMs) ? Math.max(0, Math.round((nowMs - seenMs) / 60_000)) : 9999;
    const distanceMiles = haversineMiles(baseCamp.lat, baseCamp.lon, b.lat, b.lon);
    return {
      ...b,
      distanceMiles,
      ageMinutes,
      overdue: ageMinutes >= baseCamp.overdueMinutes,
    };
  });

  enriched.sort((a, b) => {
    switch (sortBy) {
      case 'farthest':
        return b.distanceMiles - a.distanceMiles || a.name.localeCompare(b.name);
      case 'closest':
        return a.distanceMiles - b.distanceMiles || a.name.localeCompare(b.name);
      case 'oldest':
        return b.ageMinutes - a.ageMinutes || a.name.localeCompare(b.name);
      case 'newest':
        return a.ageMinutes - b.ageMinutes || a.name.localeCompare(b.name);
      case 'name':
        return a.name.localeCompare(b.name);
    }
  });
  return enriched;
}

export function countOverdue(beacons: readonly EnrichedBeacon[]): number {
  return beacons.filter((b) => b.overdue).length;
}

function escapeXml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

/** Standard ATAK / CivTAK Cursor-on-Target (<event>) XML export. */
export function exportCotXml(beacons: readonly Beacon[], now: Date = new Date()): string {
  const stale = new Date(now.getTime() + 15 * 60_000).toISOString();
  const events = beacons.map((b) => {
    const time = Number.isFinite(Date.parse(b.lastSeenIso)) ? new Date(b.lastSeenIso).toISOString() : now.toISOString();
    const uid = escapeXml(`AUOS-${b.id}`);
    const callsign = escapeXml(b.name);
    const remarks = escapeXml(`${b.source}${b.note ? ` — ${b.note}` : ''}`);
    return [
      `  <event version="2.0" uid="${uid}" type="a-f-G-U-C" how="m-g" time="${time}" start="${time}" stale="${stale}">`,
      `    <point lat="${b.lat.toFixed(6)}" lon="${b.lon.toFixed(6)}" hae="0.0" ce="10.0" le="10.0"/>`,
      `    <detail>`,
      `      <contact callsign="${callsign}"/>`,
      `      <remarks>${remarks}</remarks>`,
      `    </detail>`,
      `  </event>`,
    ].join('\n');
  });
  return `<?xml version="1.0" encoding="UTF-8"?>\n<events>\n${events.join('\n')}\n</events>\n`;
}

export function exportMarkdown(beacons: readonly EnrichedBeacon[], baseCamp: BaseCamp): string {
  const overdue = countOverdue(beacons);
  const lines = [
    `# AU-OS Property Safety Report — ${baseCamp.name}`,
    `Base Camp: ${baseCamp.lat.toFixed(4)}, ${baseCamp.lon.toFixed(4)} | Overdue threshold: ${baseCamp.overdueMinutes}m`,
    overdue > 0 ? `> ALERT: ${overdue} beacon(s) overdue for check-in` : '> All beacons within check-in window',
    '',
    '| ID | Name | Source | Distance (mi) | Age (m) | Status |',
    '| --- | --- | --- | ---: | ---: | --- |',
    ...beacons.map(
      (b) =>
        `| ${b.id} | ${b.name} | ${b.source} | ${b.distanceMiles.toFixed(2)} | ${b.ageMinutes} | ${b.overdue ? 'OVERDUE' : 'OK'} |`,
    ),
  ];
  return lines.join('\n');
}

export function exportCsv(beacons: readonly EnrichedBeacon[]): string {
  const esc = (v: string | number | boolean) => `"${String(v).replace(/"/g, '""')}"`;
  const header = 'id,name,source,lat,lon,distance_miles,age_minutes,overdue,last_seen';
  const rows = beacons.map((b) =>
    [b.id, b.name, b.source, b.lat, b.lon, b.distanceMiles, b.ageMinutes, b.overdue, b.lastSeenIso].map(esc).join(','),
  );
  return [header, ...rows].join('\n');
}

export function createFieldMessage(
  preset: CheckInPreset,
  author: string,
  lat: number,
  lon: number,
  note = '',
  now: Date = new Date(),
): FieldMessage {
  return {
    id: `MSG-${now.getTime()}-${Math.random().toString(36).slice(2, 6)}`,
    preset,
    author: author.trim() || 'Field Unit',
    lat,
    lon,
    timestampIso: now.toISOString(),
    note: note.trim(),
    synced: false,
  };
}

export function enqueueFieldMessage(queue: readonly FieldMessage[], msg: FieldMessage, limit = 100): FieldMessage[] {
  return [msg, ...queue].slice(0, limit);
}

export function markQueueSynced(queue: readonly FieldMessage[], ids: readonly string[]): FieldMessage[] {
  const set = new Set(ids);
  return queue.map((m) => (set.has(m.id) ? { ...m, synced: true } : m));
}

/** SSRF-safe NWS URL builder — strictly enforces api.weather.gov and finite coordinates. */
export function buildNwsAlertsUrl(lat: number, lon: number): string {
  if (!Number.isFinite(lat) || lat < -90 || lat > 90) throw new Error('Invalid latitude for NWS feed.');
  if (!Number.isFinite(lon) || lon < -180 || lon > 180) throw new Error('Invalid longitude for NWS feed.');
  const url = new URL('https://api.weather.gov/alerts/active');
  url.searchParams.set('point', `${lat.toFixed(4)},${lon.toFixed(4)}`);
  if (url.hostname !== 'api.weather.gov' || url.protocol !== 'https:') {
    throw new Error('Blocked non-NWS host.');
  }
  return url.toString();
}

export type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

export async function fetchNwsAlerts(
  lat: number,
  lon: number,
  fetchFn: FetchLike = window.fetch.bind(window),
): Promise<{ alerts: NwsAlert[]; fetchedAtIso: string }> {
  const url = buildNwsAlertsUrl(lat, lon);
  const res = await fetchFn(url, {
    headers: { Accept: 'application/geo+json', 'User-Agent': 'AU-OS-SafetyTracker/3.0 (tuckerstaken@gmail.com)' },
  });
  if (!res.ok) throw new Error(`NWS API returned HTTP ${res.status}`);
  const data = (await res.json()) as {
    features?: {
      id?: string;
      properties?: { event?: string; severity?: string; headline?: string; expires?: string };
    }[];
  };
  const alerts: NwsAlert[] = (data.features ?? []).map((f, idx) => ({
    id: f.id ?? `nws-${idx}`,
    event: f.properties?.event ?? 'Weather Advisory',
    severity: f.properties?.severity ?? 'Unknown',
    headline: f.properties?.headline ?? 'Active NWS alert',
    expiresIso: f.properties?.expires ?? '',
  }));
  return { alerts, fetchedAtIso: new Date().toISOString() };
}
