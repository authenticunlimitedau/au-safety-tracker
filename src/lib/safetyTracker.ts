/**
 * AU-OS Friendly-Unit & Comms-Down Proximity Tracker Engine
 * - Blue-Force / Friendly Agency classification (Police, State Police, Marshal, Military, EMS/Fire)
 * - Haversine distance, compass bearing (0-359 deg / N-NE-E-SE-S-SW-W-NW), and proximity radius sensing
 * - ATAK / CivTAK Cursor-on-Target (CoT) XML export & import for off-grid interop
 * - Field Messenger store-and-forward queue for comms-down situations
 * - Read-only NWS / NOAA Weather & Hazard feed with SSRF validation & offline cache
 */

export type BeaconSource = 'meshtastic' | 'aprs' | 'ble-lan' | 'inreach-kml' | 'manual-frs';
export type AgencyRole = 'police' | 'state-police' | 'marshal' | 'military' | 'ems-fire';
export type BeaconSortBy = 'farthest' | 'closest' | 'oldest' | 'newest' | 'name';
export type CheckInPreset =
  | 'ALL CLEAR'
  | 'AT GATE'
  | 'DELAYED'
  | 'SOS'
  | 'CODE 4 / ALL CLEAR'
  | 'ON SCENE / NEARBY'
  | 'COMMS DOWN (MESH)'
  | 'BACKUP / SOS';

export const AGENCY_META: Record<
  AgencyRole,
  { label: string; shortLabel: string; colorHex: string; cotType: string }
> = {
  police: { label: 'Local Police', shortLabel: 'POLICE', colorHex: '#38bdf8', cotType: 'a-f-G-U-C-I' },
  'state-police': { label: 'State Police', shortLabel: 'STATE PD', colorHex: '#818cf8', cotType: 'a-f-G-U-C-I' },
  marshal: { label: 'Marshal / Federal', shortLabel: 'MARSHAL', colorHex: '#f5c563', cotType: 'a-f-G-U-C-I' },
  military: { label: 'Military / Guard', shortLabel: 'MILITARY', colorHex: '#34d399', cotType: 'a-f-G-U-C' },
  'ems-fire': { label: 'EMS / Fire / Support', shortLabel: 'EMS/FIRE', colorHex: '#fb7185', cotType: 'a-f-G-U-S' },
};

export const SOURCE_LABELS: Record<BeaconSource, string> = {
  meshtastic: 'Meshtastic LoRa',
  aprs: 'APRS RF',
  'ble-lan': 'BLE / LAN Mesh',
  'inreach-kml': 'Garmin inReach',
  'manual-frs': 'FRS / Visual',
};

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
  agency?: AgencyRole;
  lat: number;
  lon: number;
  lastSeenIso: string;
  note?: string;
}

export interface EnrichedBeacon extends Beacon {
  agency: AgencyRole;
  distanceMiles: number;
  bearingDeg: number;
  compass: string;
  withinRadius: boolean;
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
  name: 'My Unit Position',
  lat: 36.6762,
  lon: -79.8595,
  overdueMinutes: 45,
};

export const DEMO_BEACONS: Beacon[] = [
  {
    id: 'BCN-01',
    name: 'State Trooper 14 (Meshtastic)',
    source: 'meshtastic',
    agency: 'state-police',
    lat: 36.6981,
    lon: -79.8742,
    lastSeenIso: '2026-12-29T17:10:00Z',
    note: 'US-220 North perimeter — LoRa hop 1',
  },
  {
    id: 'BCN-02',
    name: 'US Marshal Unit 7 (APRS)',
    source: 'aprs',
    agency: 'marshal',
    lat: 36.6915,
    lon: -79.8725,
    lastSeenIso: '2026-12-29T16:15:00Z',
    note: 'Mobile relay vehicle — VHF beacon',
  },
  {
    id: 'BCN-03',
    name: 'Guard Patrol Alpha (inReach)',
    source: 'inreach-kml',
    agency: 'military',
    lat: 36.6805,
    lon: -79.8521,
    lastSeenIso: '2026-12-29T17:55:00Z',
    note: 'East sector staging — sat link active',
  },
  {
    id: 'BCN-04',
    name: 'Local PD Unit 22 (BLE/FRS)',
    source: 'manual-frs',
    agency: 'police',
    lat: 36.674,
    lon: -79.8612,
    lastSeenIso: '2026-12-29T18:02:00Z',
    note: 'South corridor — comms-down mesh standby',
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

/** Initial compass bearing in degrees [0, 360) from (lat1, lon1) to (lat2, lon2). */
export function computeBearingDeg(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const toRad = (deg: number) => (deg * Math.PI) / 180;
  const toDeg = (rad: number) => (rad * 180) / Math.PI;
  const phi1 = toRad(lat1);
  const phi2 = toRad(lat2);
  const dLon = toRad(lon2 - lon1);
  const y = Math.sin(dLon) * Math.cos(phi2);
  const x = Math.cos(phi1) * Math.sin(phi2) - Math.sin(phi1) * Math.cos(phi2) * Math.cos(dLon);
  return Math.round((toDeg(Math.atan2(y, x)) + 360) % 360);
}

const COMPASS_8 = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'] as const;

export function compassDirection(bearingDeg: number): string {
  const idx = Math.round((((bearingDeg % 360) + 360) % 360) / 45) % 8;
  return COMPASS_8[idx] ?? 'N';
}

export function enrichBeacons(
  beacons: readonly Beacon[],
  baseCamp: BaseCamp,
  now: Date = new Date(),
  sortBy: BeaconSortBy = 'farthest',
  proximityRadiusMiles = 2,
): EnrichedBeacon[] {
  const nowMs = now.getTime();
  const enriched = beacons.map((b) => {
    const seenMs = Date.parse(b.lastSeenIso);
    const ageMinutes = Number.isFinite(seenMs) ? Math.max(0, Math.round((nowMs - seenMs) / 60_000)) : 9999;
    const distanceMiles = haversineMiles(baseCamp.lat, baseCamp.lon, b.lat, b.lon);
    const bearingDeg = computeBearingDeg(baseCamp.lat, baseCamp.lon, b.lat, b.lon);
    return {
      ...b,
      agency: b.agency ?? 'police',
      distanceMiles,
      bearingDeg,
      compass: compassDirection(bearingDeg),
      withinRadius: distanceMiles <= proximityRadiusMiles,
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

export function countNearby(beacons: readonly EnrichedBeacon[]): number {
  return beacons.filter((b) => b.withinRadius).length;
}

function escapeXml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function unescapeXml(value: string): string {
  return value
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&');
}

/** Standard ATAK / CivTAK Cursor-on-Target (<event>) XML export with friendly agency CoT types. */
export function exportCotXml(beacons: readonly Beacon[], now: Date = new Date()): string {
  const stale = new Date(now.getTime() + 15 * 60_000).toISOString();
  const events = beacons.map((b) => {
    const time = Number.isFinite(Date.parse(b.lastSeenIso)) ? new Date(b.lastSeenIso).toISOString() : now.toISOString();
    const uid = escapeXml(`AUOS-${b.id}`);
    const agency: AgencyRole = b.agency ?? 'police';
    const cotType = AGENCY_META[agency].cotType;
    const callsign = escapeXml(b.name);
    const remarks = escapeXml(`[${AGENCY_META[agency].shortLabel}] ${b.source}${b.note ? ` — ${b.note}` : ''}`);
    return [
      `  <event version="2.0" uid="${uid}" type="${cotType}" how="m-g" time="${time}" start="${time}" stale="${stale}">`,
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

/** Parse ATAK / CivTAK CoT XML (<event>) blocks into friendly unit beacons for off-grid exchange. */
export function parseCotXml(xml: string, fallbackNow: Date = new Date()): Beacon[] {
  const results: Beacon[] = [];
  const eventRegex = /<event\b([^>]*)>([\s\S]*?)<\/event>/gi;
  let match: RegExpExecArray | null;
  let idx = 0;

  while ((match = eventRegex.exec(xml)) !== null) {
    idx += 1;
    const attrs = match[1] ?? '';
    const body = match[2] ?? '';
    const uidMatch = /uid="([^"]+)"/i.exec(attrs);
    const timeMatch = /time="([^"]+)"/i.exec(attrs);
    const pointMatch = /<point\b[^>]*lat="([^"]+)"[^>]*lon="([^"]+)"/i.exec(body);
    if (!pointMatch) continue;
    const lat = Number(pointMatch[1]);
    const lon = Number(pointMatch[2]);
    if (!Number.isFinite(lat) || !Number.isFinite(lon)) continue;

    const callsignMatch = /callsign="([^"]+)"/i.exec(body);
    const remarksMatch = /<remarks>([\s\S]*?)<\/remarks>/i.exec(body);
    const remarksText = remarksMatch ? unescapeXml(remarksMatch[1] ?? '').trim() : '';
    const upperRemarks = remarksText.toUpperCase();

    let agency: AgencyRole = 'police';
    if (upperRemarks.includes('STATE PD') || upperRemarks.includes('TROOPER')) agency = 'state-police';
    else if (upperRemarks.includes('MARSHAL')) agency = 'marshal';
    else if (upperRemarks.includes('MILITARY') || upperRemarks.includes('GUARD')) agency = 'military';
    else if (upperRemarks.includes('EMS') || upperRemarks.includes('FIRE')) agency = 'ems-fire';

    const rawId = uidMatch ? unescapeXml(uidMatch[1] ?? '').replace(/^AUOS-/i, '') : `COT-${idx}`;
    const name = callsignMatch ? unescapeXml(callsignMatch[1] ?? '') : rawId;
    const lastSeenIso =
      timeMatch && Number.isFinite(Date.parse(timeMatch[1] ?? ''))
        ? new Date(timeMatch[1] ?? '').toISOString()
        : fallbackNow.toISOString();

    results.push({
      id: rawId,
      name,
      source: 'ble-lan',
      agency,
      lat,
      lon,
      lastSeenIso,
      note: remarksText || 'Imported via ATAK CoT XML',
    });
  }
  return results;
}

export function exportMarkdown(beacons: readonly EnrichedBeacon[], baseCamp: BaseCamp): string {
  const overdue = countOverdue(beacons);
  const nearby = countNearby(beacons);
  const lines = [
    `# AU-OS Friendly-Unit Proximity Report — ${baseCamp.name}`,
    `Reference Position: ${baseCamp.lat.toFixed(4)}, ${baseCamp.lon.toFixed(4)} | Nearby Units: ${nearby} | Overdue threshold: ${baseCamp.overdueMinutes}m`,
    overdue > 0 ? `> ALERT: ${overdue} beacon(s) overdue for check-in` : '> All beacons within check-in window',
    '',
    '| ID | Unit / Callsign | Agency | Source | Distance (mi) | Bearing | Age (m) | Status |',
    '| --- | --- | --- | --- | ---: | --- | ---: | --- |',
    ...beacons.map(
      (b) =>
        `| ${b.id} | ${b.name} | ${AGENCY_META[b.agency].shortLabel} | ${b.source} | ${b.distanceMiles.toFixed(2)} | ${b.compass} (${b.bearingDeg}°) | ${b.ageMinutes} | ${b.overdue ? 'OVERDUE' : b.withinRadius ? 'NEARBY' : 'OK'} |`,
    ),
  ];
  return lines.join('\n');
}

export function exportCsv(beacons: readonly EnrichedBeacon[]): string {
  const esc = (v: string | number | boolean) => `"${String(v).replace(/"/g, '""')}"`;
  const header = 'id,name,source,lat,lon,distance_miles,age_minutes,overdue,last_seen,agency,bearing_deg,compass';
  const rows = beacons.map((b) =>
    [
      b.id,
      b.name,
      b.source,
      b.lat,
      b.lon,
      b.distanceMiles,
      b.ageMinutes,
      b.overdue,
      b.lastSeenIso,
      b.agency,
      b.bearingDeg,
      b.compass,
    ]
      .map(esc)
      .join(','),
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
    headers: { Accept: 'application/geo+json', 'User-Agent': 'AU-OS-SafetyTracker/4.0 (tuckerstaken@gmail.com)' },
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
