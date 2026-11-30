import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { createApp, type CreatedApp } from '../src/app.js';
import {
  clearSuggestCache,
  enforceSuggestBudget,
  looksLikePostcodePrefix,
  mergeSuggestions,
  suggestPlacesUK,
  type Suggestion,
} from '../src/providers/suggest.js';
import type { Coord } from '../src/types.js';

// Fixtures are trimmed copies of real responses captured on 30 Nov 2026
// (postcodes.io autocomplete + bulk, TfL StopPoint/Search stations, Photon).

const OXFORD_CIRCUS: Coord = [51.5152, -0.1419];
const SHOREDITCH: Coord = [51.5243, -0.0823];

const PC_AUTOCOMPLETE: Record<string, string[]> = {
  'EC2A 4': ['EC2A 4AA', 'EC2A 4AD', 'EC2A 4BQ', 'EC2A 4EG', 'EC2A 4HJ'],
  // Real answer for "SE1 9" (30 Nov 2026): postcodes.io ignores the space
  'SE1 9': ['SE19 1AA', 'SE19 1AB', 'SE19 1AD', 'SE19 1AE'],
  'SE1 9A': ['SE1 9AA', 'SE1 9AB', 'SE1 9AD'],
};

const PC_LOOKUP: Record<string, { latitude: number; longitude: number; admin_ward: string }> = {
  'EC2A 4AA': { latitude: 51.524117, longitude: -0.0859, admin_ward: 'Bunhill' },
  'EC2A 4AD': { latitude: 51.525078, longitude: -0.083639, admin_ward: 'Hoxton East & Shoreditch' },
  'EC2A 4BQ': { latitude: 51.52262, longitude: -0.08442, admin_ward: 'Bunhill' },
  'EC2A 4EG': { latitude: 51.52439, longitude: -0.08227, admin_ward: 'Hoxton East & Shoreditch' },
  'EC2A 4HJ': { latitude: 51.52371, longitude: -0.08066, admin_ward: 'Hoxton East & Shoreditch' },
};

const TFL: Record<string, Array<{ name: string; lat: number; lon: number; modes: string[] }>> = {
  vict: [
    { name: 'Manchester Victoria Rail Station', lat: 53.487944, lon: -2.242828, modes: ['national-rail'] },
    { name: 'Victoria', lat: 51.495812, lon: -0.143826, modes: ['tube', 'national-rail', 'bus'] },
    { name: 'Royal Victoria', lat: 51.50934, lon: 0.018505, modes: ['bus', 'cable-car', 'dlr'] },
    { name: 'Southend Victoria Rail Station', lat: 51.541513, lon: 0.711501, modes: ['national-rail'] },
  ],
  'tate mod': [],
  wat: [
    { name: 'Canada Water', lat: 51.49799, lon: -0.04972, modes: ['tube', 'overground'] },
    { name: 'Waterloo', lat: 51.50322, lon: -0.11328, modes: ['tube', 'national-rail'] },
    { name: 'Waterloo Underground Station', lat: 51.50322, lon: -0.11328, modes: ['tube'] },
    { name: 'Watford Junction', lat: 51.66385, lon: -0.39673, modes: ['national-rail', 'overground'] },
    { name: 'Bayswater Underground Station', lat: 51.51224, lon: -0.18784, modes: ['tube'] },
  ],
};

type PhotonProps = { name?: string; street?: string; city?: string; district?: string; osm_key?: string; type?: string; countrycode?: string };
const PHOTON: Record<string, Array<{ c: [number, number]; p: PhotonProps }>> = {
  'tate mod': [
    { c: [-0.0993416, 51.5074293], p: { name: 'Tate Modern', street: 'Bankside', city: 'London', district: 'Southwark', osm_key: 'tourism', type: 'house', countrycode: 'GB' } },
    { c: [-0.0993416, 51.5074293], p: { name: 'Tate Modern', street: 'Bankside', city: 'London', osm_key: 'amenity', type: 'house', countrycode: 'GB' } },
    { c: [-0.0977659, 51.507993], p: { name: 'Tate Modern Community Garden', city: 'London', osm_key: 'leisure', type: 'other', countrycode: 'GB' } },
  ],
  vict: [
    { c: [-0.1448455, 51.4950525], p: { name: 'Victoria Station', city: 'London', osm_key: 'railway', type: 'house', countrycode: 'GB' } },
    { c: [-0.0410, 51.5362], p: { name: 'Victoria Park', city: 'London', district: 'Tower Hamlets', osm_key: 'leisure', type: 'other', countrycode: 'GB' } },
    { c: [-0.1431, 51.4964], p: { name: 'Victoria Street', city: 'London', district: 'Westminster', osm_key: 'highway', type: 'street', countrycode: 'GB' } },
  ],
  wat: [],
};

interface Mock {
  fetchImpl: typeof fetch;
  urls: string[];
  fail: Set<string>;
}

function createSuggestFetch(): Mock {
  const urls: string[] = [];
  const fail = new Set<string>();
  const fetchImpl: typeof fetch = async (input, init) => {
    const raw = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
    urls.push(raw);
    const url = new URL(raw);
    if (fail.has(url.hostname)) return new Response('upstream down', { status: 503 });

    if (url.hostname === 'api.postcodes.io' && url.pathname.endsWith('/autocomplete')) {
      const partial = decodeURIComponent(url.pathname.split('/')[2] ?? '');
      return Response.json({ status: 200, result: PC_AUTOCOMPLETE[partial] ?? null });
    }
    if (url.hostname === 'api.postcodes.io' && url.pathname === '/postcodes' && init?.method === 'POST') {
      const body = JSON.parse(String(init.body)) as { postcodes: string[] };
      return Response.json({
        status: 200,
        result: body.postcodes.map((pc) => ({
          query: pc,
          result: PC_LOOKUP[pc] ? { postcode: pc, ...PC_LOOKUP[pc] } : null,
        })),
      });
    }
    if (url.hostname === 'api.tfl.gov.uk' && url.pathname.startsWith('/StopPoint/Search/')) {
      const q = decodeURIComponent(url.pathname.slice('/StopPoint/Search/'.length)).toLowerCase();
      const matches = TFL[q] ?? [];
      return Response.json({ query: q, total: matches.length, matches });
    }
    if (url.hostname === 'photon.komoot.io') {
      const q = (url.searchParams.get('q') ?? '').toLowerCase();
      return Response.json({
        type: 'FeatureCollection',
        features: (PHOTON[q] ?? []).map((f) => ({ type: 'Feature', geometry: { type: 'Point', coordinates: f.c }, properties: f.p })),
      });
    }
    return new Response('not mocked', { status: 404 });
  };
  return { fetchImpl, urls, fail };
}

beforeEach(() => clearSuggestCache());

describe('suggestPlacesUK', () => {
  it('"EC2A 4" lists the nearest full postcodes first', async () => {
    const mock = createSuggestFetch();
    const res = await suggestPlacesUK('EC2A 4', mock.fetchImpl, { near: SHOREDITCH });
    expect(res.s.length).toBe(4);
    expect(res.s[0]).toEqual({ l: 'EC2A 4EG Hoxton East & Shor…', q: 'EC2A 4EG', k: 'p' });
    expect(res.s.every((s) => s.k === 'p')).toBe(true);
    // Photon is not asked when postcodes already answer.
    expect(mock.urls.some((u) => u.includes('photon'))).toBe(false);
  });

  it('"se1 9" never suggests SE19 postcodes (postcodes.io ignores the space)', async () => {
    const mock = createSuggestFetch();
    const res = await suggestPlacesUK('se1 9', mock.fetchImpl, { near: OXFORD_CIRCUS });
    expect(res.s.some((s) => s.q.startsWith('SE19'))).toBe(false);
    const next = await suggestPlacesUK('se1 9a', mock.fetchImpl, {});
    expect(next.s.map((s) => s.q)).toEqual(['SE1 9AA', 'SE1 9AB', 'SE1 9AD']);
  });

  it('postcodes without a position come back in postcodes.io order', async () => {
    const mock = createSuggestFetch();
    const res = await suggestPlacesUK('ec2a 4', mock.fetchImpl);
    expect(res.s.map((s) => s.q)).toEqual(['EC2A 4AA', 'EC2A 4AD', 'EC2A 4BQ', 'EC2A 4EG']);
    expect(mock.urls.some((u) => u.includes('/postcodes?'))).toBe(false);
  });

  it('"vict" near Oxford Circus: London Victoria first, then places, no duplicate names', async () => {
    const mock = createSuggestFetch();
    const res = await suggestPlacesUK('vict', mock.fetchImpl, { near: OXFORD_CIRCUS });
    expect(res.s[0]).toEqual({ l: 'Victoria', q: '51.49581,-0.14383', k: 't' });
    expect(res.s[1]!.l).toBe('Royal Victoria');
    // 3 stations max, then the places fill the 4th slot.
    expect(res.s.map((s) => s.k)).toEqual(['t', 't', 't', 'o']);
    expect(res.s[3]!.l).toBe('Victoria Station');
    const photon = new URL(mock.urls.find((u) => u.includes('photon'))!);
    expect(photon.searchParams.get('lat')).toBe('51.5152');
    expect(photon.searchParams.get('bbox')).toBe('-8.7,49.8,1.8,60.9');
  });

  it('a place name with no station match uses Photon, deduplicated', async () => {
    const mock = createSuggestFetch();
    const res = await suggestPlacesUK('Tate mod', mock.fetchImpl, { near: OXFORD_CIRCUS });
    expect(res.s).toEqual([
      { l: 'Tate Modern', q: '51.50743,-0.09934', k: 'o' },
      { l: 'Tate Modern Community Garden', q: '51.50799,-0.09777', k: 'o' },
    ]);
  });

  it('station names are cleaned and deduplicated ("Waterloo Underground Station" = "Waterloo")', async () => {
    const mock = createSuggestFetch();
    const res = await suggestPlacesUK('wat', mock.fetchImpl, { near: OXFORD_CIRCUS });
    expect(res.s.map((s) => s.l)).toEqual(['Canada Water', 'Waterloo', 'Watford Junction', 'Bayswater']);
  });

  it('under 2 characters asks nobody', async () => {
    const mock = createSuggestFetch();
    expect(await suggestPlacesUK(' v ', mock.fetchImpl)).toEqual({ s: [] });
    expect(mock.urls).toEqual([]);
  });

  it('caches answers but not empty ones', async () => {
    const mock = createSuggestFetch();
    await suggestPlacesUK('vict', mock.fetchImpl, { near: OXFORD_CIRCUS });
    const n = mock.urls.length;
    await suggestPlacesUK('VICT', mock.fetchImpl, { near: [51.5151, -0.1421] });
    expect(mock.urls.length).toBe(n);

    mock.fail.add('api.tfl.gov.uk');
    mock.fail.add('photon.komoot.io');
    expect((await suggestPlacesUK('wat', mock.fetchImpl)).s).toEqual([]);
    mock.fail.clear();
    expect((await suggestPlacesUK('wat', mock.fetchImpl)).s.length).toBe(4);
  });

  it('survives every upstream failing', async () => {
    const mock = createSuggestFetch();
    mock.fail.add('api.postcodes.io');
    mock.fail.add('api.tfl.gov.uk');
    mock.fail.add('photon.komoot.io');
    expect(await suggestPlacesUK('EC2A 4', mock.fetchImpl, { near: SHOREDITCH })).toEqual({ s: [] });
  });
});

describe('suggest helpers', () => {
  it('recognises postcode prefixes only', () => {
    for (const q of ['EC2A', 'ec2a 4', 'N1', 'SW1A 1A', 'EC2A4EG', 'M1 1AE']) {
      expect(looksLikePostcodePrefix(q)).toBe(true);
    }
    for (const q of ['vict', 'Kings Cross', 'N', '10 Downing', 'EC2A 4EGX']) {
      expect(looksLikePostcodePrefix(q)).toBe(false);
    }
  });

  it('merge keeps at most 4 and skips a place named like a station', () => {
    const t = (l: string): Suggestion => ({ l, q: '1,1', k: 't' });
    const o = (l: string): Suggestion => ({ l, q: '2,2', k: 'o' });
    const out = mergeSuggestions('vic', [], [t('Victoria')], [o('victoria'), o('Victoria Park'), o('A'), o('B'), o('C')]);
    expect(out.map((s) => s.l)).toEqual(['Victoria', 'Victoria Park', 'A', 'B']);
  });

  it('budget: <= 4 items, labels <= 28 chars, under 2 KB', () => {
    const many = Array.from({ length: 9 }, (_, i) => ({ l: `${'Very long place name '.repeat(5)}${i}`, q: '51.50000,-0.10000', k: 'o' as const }));
    const out = enforceSuggestBudget({ s: many });
    expect(out.s.length).toBe(4);
    expect(out.s.every((s) => s.l.length <= 28)).toBe(true);
    expect(Buffer.byteLength(JSON.stringify(out))).toBeLessThan(2048);
  });
});

describe('/api/suggest', () => {
  const cleanup: Array<{ dir: string; app: CreatedApp }> = [];
  afterEach(async () => {
    while (cleanup.length > 0) {
      const item = cleanup.pop()!;
      item.app.store.close();
      await fs.rm(item.dir, { recursive: true, force: true });
    }
  });

  async function setup(mock: Mock, token = 'sekrit'): Promise<CreatedApp> {
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'uknav-suggest-test-'));
    const app = createApp({
      config: {
        dataDir: dir,
        watchApiToken: token,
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

  it('needs the access key', async () => {
    const { app } = await setup(createSuggestFetch());
    expect((await app.request('/api/suggest?q=vict')).status).toBe(401);
  });

  it('answers with compact suggestions under 2 KB', async () => {
    const { app } = await setup(createSuggestFetch());
    const res = await app.request('/api/suggest?q=vict&near=51.5152,-0.1419', { headers: { 'X-Api-Key': 'sekrit' } });
    expect(res.status).toBe(200);
    const text = await res.text();
    expect(Buffer.byteLength(text)).toBeLessThan(2048);
    const body = JSON.parse(text) as { s: Suggestion[] };
    expect(body.s[0]!.l).toBe('Victoria');
  });

  it('short query is an empty list, not an error', async () => {
    const mock = createSuggestFetch();
    const { app } = await setup(mock);
    const res = await app.request('/api/suggest?q=v', { headers: { 'X-Api-Key': 'sekrit' } });
    expect(await res.json()).toEqual({ s: [] });
    expect(mock.urls).toEqual([]);
  });
});
