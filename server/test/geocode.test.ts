import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { createApp, type CreatedApp } from '../src/app.js';
import { haversineMeters } from '../src/geo.js';
import { geocodeUK, stripStationSuffix } from '../src/providers/geocode.js';
import type { Coord } from '../src/types.js';

// Fixtures below are trimmed copies of real responses (TfL StopPoint/Search,
// Nominatim jsonv2, postcodes.io) captured on 30 Nov 2026.

const OXFORD_CIRCUS: Coord = [51.5152, -0.1419];
const MANCHESTER: Coord = [53.4808, -2.2426];
const KINGS_CROSS: Coord = [51.5308, -0.1238];

type TflMatch = { id: string; name: string; lat: number; lon: number; modes: string[] };

const TFL_SEARCH: Record<string, TflMatch[]> = {
  'kings cross': [
    { id: 'HUBKGX', name: "King's Cross & St Pancras International", lat: 51.531683, lon: -0.123538, modes: ['international-rail', 'tube', 'national-rail', 'bus'] },
    { id: '490000129D', name: "King's Cross Station", lat: 51.53045, lon: -0.12328, modes: ['bus'] },
    { id: '490G00019931', name: "King's Cross Road", lat: 51.53111, lon: -0.11856, modes: ['bus'] },
  ],
  'oxford circus': [
    { id: '940GZZLUOXC', name: 'Oxford Circus Underground Station', lat: 51.515224, lon: -0.141903, modes: ['tube'] },
    { id: '490G00001034', name: 'Oxford Circus / Cavendish Place', lat: 51.51727, lon: -0.14382, modes: ['bus'] },
  ],
  victoria: [
    { id: 'HUBVIC', name: 'Victoria', lat: 51.495812, lon: -0.143826, modes: ['tube', 'national-rail', 'bus'] },
    { id: 'HUBRVC', name: 'Royal Victoria', lat: 51.50934, lon: 0.018505, modes: ['bus', 'cable-car', 'dlr'] },
    { id: '910GMNCRVIC', name: 'Manchester Victoria Rail Station', lat: 53.487944, lon: -2.242828, modes: ['national-rail'] },
    { id: '910GSTHVIC', name: 'Southend Victoria Rail Station', lat: 51.541513, lon: 0.711501, modes: ['national-rail'] },
    { id: '490000248G', name: 'Victoria Station', lat: 51.49653, lon: -0.1435, modes: ['bus'] },
  ],
  'downing street': [],
  leeds: [{ id: '490G00012345', name: 'Leeds Road', lat: 51.5660, lon: 0.0890, modes: ['bus'] }],
  'abbey road': [],
};

type OsmItem = { name: string; lat: string; lon: string; category?: string };

// Ranked as Nominatim ranks them UK-wide; bounded searches keep only items inside the viewbox.
const NOMINATIM: Record<string, OsmItem[]> = {
  'kings cross': [
    { name: 'Kings Cross', lat: '51.7854071', lon: '-0.9269442' }, // hamlet in Buckinghamshire
    { name: "London King's Cross", lat: '51.5323954', lon: '-0.1230224' },
    { name: "King's Cross St Pancras", lat: '51.5306090', lon: '-0.1239491' },
  ],
  'oxford circus': [{ name: 'Oxford Circus', lat: '51.5154418', lon: '-0.1419563' }],
  victoria: [
    { name: 'Victoria Station', lat: '51.4950525', lon: '-0.1448455' },
    { name: 'Victoria', lat: '53.4876', lon: '-2.2422' },
  ],
  '10 downing street': [{ name: '10 Downing Street', lat: '51.5034', lon: '-0.1276', category: 'building' }],
  leeds: [
    { name: 'Leeds', lat: '53.7965', lon: '-1.5478', category: 'place' },
    { name: 'Leeds Road', lat: '51.5658', lon: '0.08925', category: 'highway' }, // Ilford
  ],
  'abbey road': [{ name: 'Abbey Road', lat: '51.5320', lon: '-0.1780', category: 'highway' }],
};

interface MockFetch {
  fetchImpl: typeof fetch;
  urls: string[];
}

function createGeoFetch(): MockFetch {
  const urls: string[] = [];
  const fetchImpl: typeof fetch = async (input) => {
    const raw = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
    urls.push(raw);
    const url = new URL(raw);

    if (url.hostname === 'api.postcodes.io') {
      const pc = decodeURIComponent(url.pathname.split('/').pop() ?? '');
      if (pc === 'EC2A4EG') {
        return Response.json({
          status: 200,
          result: { postcode: 'EC2A 4EG', latitude: 51.52439, longitude: -0.08227, admin_ward: 'Hoxton East & Shoreditch' },
        });
      }
      return Response.json({ status: 404, error: 'Invalid postcode' }, { status: 404 });
    }

    if (url.hostname === 'api.tfl.gov.uk' && url.pathname.startsWith('/StopPoint/Search/')) {
      const q = decodeURIComponent(url.pathname.slice('/StopPoint/Search/'.length)).toLowerCase();
      const matches = TFL_SEARCH[q] ?? [];
      return Response.json({ query: q, total: matches.length, matches });
    }

    if (url.hostname === 'nominatim.openstreetmap.org') {
      const q = (url.searchParams.get('q') ?? '').toLowerCase();
      let items = NOMINATIM[q] ?? [];
      const viewbox = url.searchParams.get('viewbox');
      if (viewbox && url.searchParams.get('bounded') === '1') {
        const [lon1, lat1, lon2, lat2] = viewbox.split(',').map(Number) as [number, number, number, number];
        items = items.filter((i) => {
          const lat = Number(i.lat);
          const lon = Number(i.lon);
          return lat <= Math.max(lat1, lat2) && lat >= Math.min(lat1, lat2) && lon >= Math.min(lon1, lon2) && lon <= Math.max(lon1, lon2);
        });
      }
      const limit = Number(url.searchParams.get('limit') ?? '10');
      return Response.json(items.slice(0, limit));
    }

    if (url.hostname === 'api.tfl.gov.uk' && url.pathname.startsWith('/Journey/JourneyResults/')) {
      return Response.json({
        journeys: [
          {
            startDateTime: '2026-11-30T13:54:00',
            arrivalDateTime: '2026-11-30T14:09:00',
            duration: 15,
            legs: [
              {
                duration: 15,
                distance: 2900,
                departureTime: '2026-11-30T13:54:00',
                arrivalTime: '2026-11-30T14:09:00',
                mode: { id: 'tube', name: 'tube' },
                departurePoint: { commonName: 'Oxford Circus Underground Station', lat: 51.51522, lon: -0.14185 },
                arrivalPoint: { commonName: "King's Cross St. Pancras Underground Station", lat: 51.5308, lon: -0.1238 },
                routeOptions: [{ name: 'Victoria', directions: ['Walthamstow Central'] }],
                path: { lineString: JSON.stringify([[51.51522, -0.14185], [51.5247, -0.1384], [51.5308, -0.1238]]) },
              },
            ],
          },
        ],
      });
    }

    return new Response('Not Found', { status: 404 });
  };
  return { fetchImpl, urls };
}

function km(a: Coord, b: { lat: number; lon: number }): number {
  return haversineMeters(a, [b.lat, b.lon]) / 1000;
}

describe('geocodeUK near-bias', () => {
  it('resolves "Kings Cross" to the London station near a London position, not the Bucks hamlet', async () => {
    const { fetchImpl } = createGeoFetch();
    const near = await geocodeUK('Kings Cross', fetchImpl, { near: OXFORD_CIRCUS });
    expect(near).not.toBeNull();
    expect(km(KINGS_CROSS, near!)).toBeLessThan(1);
    expect(near!.label).toBe("King's Cross & St Pancras International");

    // The original bug: without a position, the UK-wide top hit is ~60 km away.
    const unbiased = await geocodeUK('Kings Cross', fetchImpl);
    expect(km(KINGS_CROSS, unbiased!)).toBeGreaterThan(50);
  });

  it('resolves "Kings Cross station" to the King\'s Cross hub', async () => {
    const { fetchImpl, urls } = createGeoFetch();
    const place = await geocodeUK('Kings Cross station', fetchImpl, { near: OXFORD_CIRCUS });
    expect(km(KINGS_CROSS, place!)).toBeLessThan(1);
    expect(place!.label).toBe("King's Cross & St Pancras International");
    expect(urls.some((u) => u.includes('/StopPoint/Search/Kings%20Cross?'))).toBe(true);
  });

  it('resolves "Oxford Circus" to the tube station and cleans the TfL name', async () => {
    const { fetchImpl } = createGeoFetch();
    const place = await geocodeUK('Oxford Circus', fetchImpl, { near: KINGS_CROSS });
    expect(km(OXFORD_CIRCUS, place!)).toBeLessThan(0.3);
    expect(place!.label).toBe('Oxford Circus');
  });

  it('resolves "Victoria" to London Victoria from London and Manchester Victoria from Manchester', async () => {
    const { fetchImpl } = createGeoFetch();
    const london = await geocodeUK('Victoria', fetchImpl, { near: OXFORD_CIRCUS });
    expect(london!.label).toBe('Victoria');
    expect(km([51.4958, -0.1438], london!)).toBeLessThan(0.5);

    const manchester = await geocodeUK('Victoria', fetchImpl, { near: MANCHESTER });
    expect(manchester!.label).toBe('Manchester Victoria');
    expect(km(MANCHESTER, manchester!)).toBeLessThan(2);
  });

  it('resolves a postcode through postcodes.io without name searches', async () => {
    const { fetchImpl, urls } = createGeoFetch();
    const place = await geocodeUK('EC2A 4eg', fetchImpl, { near: OXFORD_CIRCUS });
    expect(place).toEqual({ lat: 51.52439, lon: -0.08227, label: 'EC2A 4EG, Hoxton East & Shoreditch' });
    expect(urls.every((u) => u.startsWith('https://api.postcodes.io/'))).toBe(true);
  });

  it('returns null for a nonsense query', async () => {
    const { fetchImpl } = createGeoFetch();
    expect(await geocodeUK('xqzvbnm plorf', fetchImpl, { near: OXFORD_CIRCUS })).toBeNull();
  });

  it('uses a nearby OSM address when TfL has no station for it', async () => {
    const { fetchImpl } = createGeoFetch();
    const place = await geocodeUK('10 Downing Street', fetchImpl, { near: OXFORD_CIRCUS });
    expect(place!.label).toBe('10 Downing Street');
    expect(km(OXFORD_CIRCUS, place!)).toBeLessThan(3);
  });

  it('prefers a UK-wide city over a nearby street or bus stop that only contains the name', async () => {
    const { fetchImpl, urls } = createGeoFetch();
    const place = await geocodeUK('Leeds', fetchImpl, { near: OXFORD_CIRCUS });
    expect(place!.label).toBe('Leeds');
    expect(place!.lat).toBeCloseTo(53.7965, 3);
    const nominatimCalls = urls.filter((u) => u.includes('nominatim'));
    expect(nominatimCalls.length).toBe(2);
    expect(nominatimCalls[0]).toContain('bounded=1');
    expect(nominatimCalls[1]).not.toContain('bounded=1');
  });

  it('keeps a nearby street when the query names a street', async () => {
    const { fetchImpl } = createGeoFetch();
    const place = await geocodeUK('Abbey Road', fetchImpl, { near: OXFORD_CIRCUS });
    expect(place!.label).toBe('Abbey Road');
    expect(place!.lat).toBeCloseTo(51.532, 3);
  });

  it('never sends international-rail as a TfL mode filter (TfL answers 400)', async () => {
    const { fetchImpl, urls } = createGeoFetch();
    await geocodeUK('Victoria', fetchImpl, { near: OXFORD_CIRCUS });
    const search = urls.find((u) => u.includes('/StopPoint/Search/'))!;
    expect(new URL(search).searchParams.get('modes')).not.toContain('international-rail');
  });

  it('strips a trailing "station"/"stn" only for the TfL name search', () => {
    expect(stripStationSuffix('Kings Cross station')).toBe('Kings Cross');
    expect(stripStationSuffix('Victoria Stn')).toBe('Victoria');
    expect(stripStationSuffix('Euston railway station')).toBe('Euston');
    expect(stripStationSuffix('Station')).toBe('Station');
    expect(stripStationSuffix('Station Road')).toBe('Station Road');
  });
});

describe('/api/plan near-bias', () => {
  const cleanup: Array<{ dir: string; app: CreatedApp }> = [];
  afterEach(async () => {
    while (cleanup.length > 0) {
      const item = cleanup.pop()!;
      item.app.store.close();
      await fs.rm(item.dir, { recursive: true, force: true });
    }
  });

  async function setup(mock: MockFetch): Promise<CreatedApp> {
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'uknav-geo-test-'));
    const app = createApp({
      config: {
        dataDir: dir,
        watchApiToken: '',
        tflAppKey: '',
        googleMapsApiKey: '',
        publicBaseUrl: 'https://uknav.example.ts.net',
        upstashRedisRestUrl: '',
        upstashRedisRestToken: '',
      },
      fetchImpl: mock.fetchImpl,
    });
    cleanup.push({ dir, app });
    return app;
  }

  function journeyTo(urls: string[]): Coord {
    const j = urls.find((u) => u.includes('/Journey/JourneyResults/'));
    expect(j).toBeDefined();
    const m = decodeURIComponent(new URL(j!).pathname).match(/\/to\/(-?[\d.]+),(-?[\d.]+)/);
    return [Number(m![1]), Number(m![2])];
  }

  it('plans from the watch position to "Kings Cross" in London', async () => {
    const mock = createGeoFetch();
    const { app } = await setup(mock);
    const res = await app.request('/api/plan?from=51.5152,-0.1419&to=Kings%20Cross&mode=transit');
    expect(res.status).toBe(200);
    const plan = (await res.json()) as { to: string; opts: Array<{ mins: number }> };
    expect(plan.to).toBe("King's Cross & St Pancras International");
    expect(plan.opts[0]!.mins).toBeLessThanOrEqual(25);
    expect(haversineMeters(KINGS_CROSS, journeyTo(mock.urls))).toBeLessThan(1000);
  });

  it('uses ?near= when both ends are text', async () => {
    const mock = createGeoFetch();
    const { app } = await setup(mock);
    const res = await app.request('/api/plan?from=Oxford%20Circus&to=Kings%20Cross&near=51.5152,-0.1419');
    expect(res.status).toBe(200);
    expect(haversineMeters(KINGS_CROSS, journeyTo(mock.urls))).toBeLessThan(1000);
  });

  it('keeps the tapped suggestion name for a lat,lon destination (toName)', async () => {
    const mock = createGeoFetch();
    const { app } = await setup(mock);
    const res = await app.request('/api/plan?from=51.5152,-0.1419&to=51.53168,-0.12354&toName=Kings%20Cross%20St%20Pancras');
    expect(res.status).toBe(200);
    const plan = (await res.json()) as { to: string };
    expect(plan.to).toBe('Kings Cross St Pancras');
  });
});
