import { describe, it } from 'vitest';
import assert from 'node:assert/strict';
import {
  buildNwsAlertsUrl,
  compassDirection,
  computeBearingDeg,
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
  haversineMiles,
  markQueueSynced,
  parseCotXml,
} from '../src/lib/safetyTracker';

const NOW = new Date('2026-12-29T18:10:00Z');

describe('safetyTracker', () => {
  it('computes Haversine distance accurately', () => {
    const miles = haversineMiles(36.6762, -79.8595, 36.6981, -79.8742);
    assert.ok(miles > 1.5 && miles < 2.2, `expected ~1.7 mi, got ${miles}`);
  });

  it('sorts beacons by farthest and oldest and flags overdue check-ins', () => {
    const byFarthest = enrichBeacons(DEMO_BEACONS, DEFAULT_BASE_CAMP, NOW, 'farthest');
    assert.equal(byFarthest[0]?.id, 'BCN-01');
    assert.equal(countOverdue(byFarthest), 2);

    const byOldest = enrichBeacons(DEMO_BEACONS, DEFAULT_BASE_CAMP, NOW, 'oldest');
    assert.equal(byOldest[0]?.id, 'BCN-02');
    assert.equal(byOldest[0]?.overdue, true);
  });

  it('exports valid ATAK / CivTAK CoT XML with escaped attributes', () => {
    const xml = exportCotXml(
      [{ ...DEMO_BEACONS[0]!, name: 'Ridge & <North>' }],
      NOW,
    );
    assert.ok(xml.includes('<event version="2.0" uid="AUOS-BCN-01"'));
    assert.ok(xml.includes('callsign="Ridge &amp; &lt;North&gt;"'));
    assert.ok(xml.includes('<point lat="36.698100" lon="-79.874200"'));
  });

  it('exports Markdown and CSV with overdue alert header', () => {
    const enriched = enrichBeacons(DEMO_BEACONS, DEFAULT_BASE_CAMP, NOW, 'farthest');
    const md = exportMarkdown(enriched, DEFAULT_BASE_CAMP);
    assert.ok(md.includes('ALERT: 2 beacon(s) overdue for check-in'));
    const csv = exportCsv(enriched);
    assert.ok(csv.startsWith('id,name,source,lat,lon,distance_miles,age_minutes,overdue,last_seen'));
  });

  it('manages Field Messenger store-and-forward queue', () => {
    const msg = createFieldMessage('AT GATE', 'Brian', 36.68, -79.86, 'Locked', NOW);
    assert.equal(msg.synced, false);
    const q1 = enqueueFieldMessage([], msg);
    assert.equal(q1.length, 1);
    const q2 = markQueueSynced(q1, [msg.id]);
    assert.equal(q2[0]?.synced, true);
  });

  it('enforces SSRF bounds on NWS URL and parses GeoJSON alerts', async () => {
    assert.throws(() => buildNwsAlertsUrl(95, -79), /Invalid latitude/);
    assert.throws(() => buildNwsAlertsUrl(36, -200), /Invalid longitude/);
    const url = buildNwsAlertsUrl(36.6762, -79.8595);
    assert.ok(url.startsWith('https://api.weather.gov/alerts/active?point='));

    const res = await fetchNwsAlerts(36.6762, -79.8595, async () =>
      new Response(
        JSON.stringify({
          features: [
            {
              id: 'alert-1',
              properties: {
                event: 'Wind Advisory',
                severity: 'Moderate',
                headline: 'Gusts up to 45 mph',
                expires: '2026-12-29T22:00:00Z',
              },
            },
          ],
        }),
      ),
    );
    assert.equal(res.alerts.length, 1);
    assert.equal(res.alerts[0]?.event, 'Wind Advisory');
  });

  it('computes compass bearing, proximity radius alerts, and CoT XML round-trip', () => {
    const northDeg = computeBearingDeg(36.0, -79.0, 37.0, -79.0);
    assert.equal(northDeg, 0);
    assert.equal(compassDirection(northDeg), 'N');
    assert.equal(compassDirection(90), 'E');
    assert.equal(compassDirection(225), 'SW');

    const enriched = enrichBeacons(DEMO_BEACONS, DEFAULT_BASE_CAMP, NOW, 'closest', 1.0);
    assert.equal(countNearby(enriched), 2);
    assert.equal(enriched[0]?.withinRadius, true);

    const xml = exportCotXml(DEMO_BEACONS, NOW);
    const parsed = parseCotXml(xml, NOW);
    assert.equal(parsed.length, DEMO_BEACONS.length);
    assert.equal(parsed[0]?.agency, 'state-police');
    assert.equal(parsed[1]?.agency, 'marshal');
    assert.equal(parsed[2]?.agency, 'military');
    assert.equal(parsed[3]?.agency, 'police');
  });
});
