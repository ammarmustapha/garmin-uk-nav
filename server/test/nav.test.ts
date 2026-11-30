import fs from 'node:fs';
import fsp from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { createApp, type CreatedApp } from '../src/app.js';
import { BYTE_BUDGETS, enforceTripBudget, jsonByteLength } from '../src/budget.js';
import { _resetCorridorCaches, cellKey } from '../src/corridor.js';
import { _clearStopCoordCache, clampNavParams, gradeOsmPixels, metresPerPixel } from '../src/nav.js';
import {
  collapseStraight,
  decodeDeltaPoly,
  encodeDeltaPoly,
  makeTurn,
  osrmMod,
  osrmType,
  shortStreet,
  tflMod,
} from '../src/turns.js';
import type { PlanResponse, TripResponse, WalkTurn } from '../src/types.js';
import { gridTile } from './mvt-encode.js';

// Fixtures are trimmed copies of real responses (30 Nov 2026):
//  - TfL Journey 51.5152,-0.1419 (Oxford Circus) -> 51.5309,-0.1236 (King's Cross): walk, Victoria line, walk
//  - TfL StopPoint batch for the three Victoria line stops
//  - FOSSGIS OSRM foot route for the same two points
const FIX = path.join(path.dirname(fileURLToPath(import.meta.url)), 'fixtures');
const tflJourney = JSON.parse(fs.readFileSync(path.join(FIX, 'tfl-journey-oxc-kx.json'), 'utf8'));
const tflStops = JSON.parse(fs.readFileSync(path.join(FIX, 'tfl-stoppoints-victoria.json'), 'utf8'));
const osrmFoot = JSON.parse(fs.readFileSync(path.join(FIX, 'osrm-foot-oxc-kx.json'), 'utf8'));

const TOKEN = 'nav-test-token';
const H = { 'X-Api-Key': TOKEN };

let osmTile: Buffer;
const calls: string[] = [];

function mockFetch(): typeof fetch {
  return async (input) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
    calls.push(url);
    if (url.startsWith('https://api.tfl.gov.uk/Journey/JourneyResults/')) return Response.json(tflJourney);
    if (url.startsWith('https://api.tfl.gov.uk/StopPoint/')) return Response.json(tflStops);
    if (url.startsWith('https://routing.openstreetmap.de/routed-foot/')) return Response.json(osrmFoot);
    if (url === 'https://tiles.openfreemap.org/planet') return Response.json({ tiles: ['https://tiles.test/v1/{z}/{x}/{y}.pbf'] });
    if (url.startsWith('https://tiles.test/v1/14/')) return new Response(gridTile());
    if (url.startsWith('https://tile.openstreetmap.org/')) {
      return new Response(new Uint8Array(osmTile), { headers: { 'Content-Type': 'image/png' } });
    }
    return new Response('not mocked', { status: 599 });
  };
}

const cleanup: Array<{ dir: string; app: CreatedApp }> = [];

async function setup(): Promise<CreatedApp> {
  const dir = await fsp.mkdtemp(path.join(os.tmpdir(), 'uknav-nav-test-'));
  const created = createApp({
    config: {
      dataDir: dir,
      watchApiToken: TOKEN,
      tflAppKey: '',
      googleMapsApiKey: '',
      publicBaseUrl: 'https://uknav.example.ts.net',
      upstashRedisRestUrl: '',
      upstashRedisRestToken: '',
    },
    fetchImpl: mockFetch(),
  });
  cleanup.push({ dir, app: created });
  return created;
}

beforeEach(async () => {
  calls.length = 0;
  _clearStopCoordCache();
  _resetCorridorCaches();
  // An OSM-Carto-like tile: land #F2EFE9, a building, white streets and an orange main road.
  osmTile = await sharp({ create: { width: 256, height: 256, channels: 3, background: '#F2EFE9' } })
    .composite([
      {
        input: Buffer.from(
          '<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256">' +
            '<rect x="20" y="20" width="80" height="60" fill="#D9D0C9"/>' +
            '<rect x="0" y="120" width="256" height="14" fill="#FFFFFF"/>' +
            '<rect x="120" y="0" width="12" height="256" fill="#FFFFFF"/>' +
            '<rect x="0" y="200" width="256" height="18" fill="#FCD6A4"/></svg>',
        ),
      },
    ])
    .png()
    .toBuffer();
});

afterEach(async () => {
  while (cleanup.length > 0) {
    const item = cleanup.pop()!;
    item.app.store.close();
    await fsp.rm(item.dir, { recursive: true, force: true });
  }
});

async function planTrip(app: CreatedApp['app']): Promise<{ id: string; trip: TripResponse; bytes: number }> {
  const planRes = await app.request('/api/plan?from=51.5152,-0.1419&to=51.5309,-0.1236', { headers: H });
  expect(planRes.status).toBe(200);
  const plan = (await planRes.json()) as PlanResponse;
  const id = plan.opts[0]!.id;
  const tripRes = await app.request(`/api/trip/${id}?w=454&h=454&colors=64`, { headers: H });
  expect(tripRes.status).toBe(200);
  const text = await tripRes.text();
  return { id, trip: JSON.parse(text) as TripResponse, bytes: Buffer.byteLength(text) };
}

describe('turn data helpers', () => {
  it('maps OSRM and TfL manoeuvres to short arrow codes', () => {
    expect(osrmType('depart')).toBe('dep');
    expect(osrmType('end of road')).toBe('turn');
    expect(osrmType('roundabout')).toBe('rb');
    expect(osrmType('new name')).toBe('cont');
    expect(osrmType('arrive')).toBe('arr');
    expect(osrmMod('slight left')).toBe('sl');
    expect(osrmMod('sharp right')).toBe('shr');
    expect(osrmMod('uturn')).toBe('u');
    expect(tflMod('LEFT')).toBe('l');
    expect(tflMod('SLIGHT_RIGHT')).toBe('sr');
    expect(tflMod('U_TURN')).toBe('u');
    expect(tflMod('STRAIGHT')).toBe('s');
    expect(tflMod('UNKNOWN')).toBe('');
  });

  it('shortens street names and hides TfL station-entrance notes', () => {
    expect(shortStreet('Oxford Street')).toBe('Oxford St');
    expect(shortStreet('Tottenham Court Road')).toBe('Tottenham Court Rd');
    expect(shortStreet('7')).toBe('');
    expect(shortStreet('12a')).toBe('');
    expect(shortStreet('A501')).toBe('A501');
    expect(shortStreet('enter Underground Victoria: step 0 cm')).toBe('Station entrance');
    expect(makeTurn(51.5, -0.1, 'turn', 'l', 'Oxford Street', 20)).toEqual([
      51.5, -0.1, 'Turn left onto Oxford St', 20, 'turn', 'l', 'Oxford St',
    ]);
  });

  it('folds straight-on steps into the previous turn but keeps real turns, the start and the end', () => {
    const turns: WalkTurn[] = [
      makeTurn(51.5, -0.1, 'dep', '', '', 16),
      makeTurn(51.5001, -0.1, 'turn', 'l', 'Oxford Street', 8),
      makeTurn(51.5002, -0.1, 'cont', 's', '', 12),
      makeTurn(51.5003, -0.1, 'turn', 'r', 'Regent Street', 42),
      makeTurn(51.5004, -0.1, 'arr', '', 'Oxford Circus', 0),
    ];
    const out = collapseStraight(turns);
    expect(out.map((t) => t[4])).toEqual(['dep', 'turn', 'turn', 'arr']);
    expect(out[1]![3]).toBe(20); // 8 m + the folded 12 m
  });

  it('round-trips delta-encoded geometry at 1e-5 degree precision', () => {
    const pts: Array<[number, number]> = [
      [51.51526, -0.1418],
      [51.5154, -0.14184],
      [51.51538, -0.14216],
      [51.51575, -0.14232],
    ];
    const enc = encodeDeltaPoly(pts);
    expect(enc.slice(0, 2)).toEqual([5151526, -14180]);
    expect(enc.slice(2, 4)).toEqual([14, -4]);
    expect(decodeDeltaPoly(enc)).toEqual(pts);
  });

  it('grades OSM colours: streets light, land dark, buildings dim', () => {
    const px = Buffer.from([
      255, 255, 255, // street
      242, 239, 233, // land
      217, 208, 201, // building
      252, 214, 164, // major road
      221, 221, 232, // pedestrian street (North End, Croydon)
      237, 236, 236, // living street / service road
    ]);
    const out = gradeOsmPixels(px);
    const street = out[0]!;
    const land = out[3]!;
    const building = out[6]!;
    const major = out[9]!;
    expect(land).toBeLessThan(40);
    expect(building).toBeGreaterThan(land);
    // 0.3.1: streets must read at a glance on the watch.
    expect(street).toBeGreaterThan(building + 80);
    expect(street).toBeGreaterThan(120);
    expect(major).toBeGreaterThan(street);
    expect(out[12]).toBe(street);
    expect(out[15]).toBe(street);
  });

  it('clamps nav tile parameters and computes metres per pixel', () => {
    const p = clampNavParams({ lat: '51.5152', lon: '-0.1419', hdg: '-90', z: '25', w: '9999', h: '10' })!;
    expect(p.hdg).toBe(270);
    expect(p.z).toBe(18);
    expect(p.w).toBe(480);
    expect(p.h).toBe(80);
    expect(clampNavParams({ lat: 'x', lon: '0' })).toBeNull();
    // z17 at London is ~0.74 m per pixel
    expect(metresPerPixel(51.5, 17)).toBeGreaterThan(0.72);
    expect(metresPerPixel(51.5, 17)).toBeLessThan(0.76);
  });
});

describe('trip payload for Navigate', () => {
  it('adds turn types, street names, leg geometry, stop coordinates and a nav-tile signature within 8 KB', async () => {
    const { app } = await setup();
    const { trip, bytes } = await planTrip(app);
    expect(bytes).toBeLessThanOrEqual(BYTE_BUDGETS.trip);
    expect(trip.nt).toMatch(/^[0-9a-f]{16}$/);

    const [walk1, tube, walk2] = trip.legs;
    expect(walk1!.m).toBe('walk');
    expect(tube!.m).toBe('tube');
    expect(walk2!.m).toBe('walk');

    // Real TfL steps: start, left onto Oxford St, right onto Regent St, into the station, arrive
    const typs = walk1!.turns.map((t) => t[4]);
    expect(typs[0]).toBe('dep');
    expect(typs[typs.length - 1]).toBe('arr');
    const left = walk1!.turns.find((t) => t[5] === 'l')!;
    expect(left[6]).toBe('Oxford St');
    const right = walk1!.turns.find((t) => t[5] === 'r')!;
    expect(right[6]).toBe('Regent St');
    // No "Continue along … for 12 metres" filler survives
    expect(walk1!.turns.filter((t) => t[4] === 'cont' && t[5] === 's')).toHaveLength(0);
    // Every turn keeps the 0.2.0 fields
    for (const t of walk1!.turns) {
      expect(typeof t[2]).toBe('string');
      expect(typeof t[3]).toBe('number');
    }

    expect(walk1!.p!.length).toBeGreaterThanOrEqual(4);
    expect(walk2!.p!.length).toBeGreaterThanOrEqual(4);

    // Victoria line: 3 stops with coordinates (Warren St, Euston, King's Cross)
    expect(tube!.stops).toHaveLength(3);
    expect(tube!.ln).toBe('Victoria');
    expect(tube!.dir).toContain('Walthamstow');
    const sp = decodeDeltaPoly(tube!.sp!);
    expect(sp).toHaveLength(3);
    expect(sp[0]![0]).toBeCloseTo(51.52495, 4);
    expect(sp[2]![0]).toBeCloseTo(51.53168, 4);
    expect(calls.filter((u) => u.startsWith('https://api.tfl.gov.uk/StopPoint/'))).toHaveLength(1);
  });

  it('keeps an oversized trip within 8 KB while leaving each walking leg at least 16 points', () => {
    const longPoly = Array.from({ length: 70 }, (_, i) => [51.5 + i * 0.0003, -0.1 + (i % 2) * 0.0004] as [number, number]);
    const turns = Array.from({ length: 14 }, (_, i) =>
      makeTurn(51.5 + i * 0.001, -0.1, 'turn', i % 2 ? 'l' : 'r', `Some Very Long Street Name ${i}`, 120),
    );
    const leg = {
      m: 'walk' as const, ln: 'Walk', c: '8E9AAF', mins: 10, dist: 900, from: 'A', to: 'B', dep: '10:00', arr: '10:10',
      dir: 'Walk to B', plat: '', stops: [] as string[], turns, p: encodeDeltaPoly(longPoly),
    };
    const trip: TripResponse = {
      id: 'trp_x', from: 'A', to: 'B', mins: 40, eta: '10:40', dep: '10:00', disr: null,
      legs: [leg, { ...leg }, { ...leg }, { ...leg }],
      poly: longPoly,
      tiles: [],
      nt: '0123456789abcdef',
    };
    const out = enforceTripBudget(trip);
    expect(jsonByteLength(out)).toBeLessThanOrEqual(BYTE_BUDGETS.trip);
    for (const l of out.legs) {
      expect(decodeDeltaPoly(l.p!).length).toBeGreaterThanOrEqual(16);
      expect(l.turns[l.turns.length - 1]![4]).toBe('turn');
    }
  });
});

describe('/api/nav-tile', () => {
  it('returns a heading-up PNG within 25 KB for a signed trip, and refuses a bad signature', async () => {
    const { app } = await setup();
    const { id, trip } = await planTrip(app);
    const base = `/api/nav-tile?lat=51.5154&lon=-0.14184&z=17&w=454&h=260&ay=200&sw=454&top=130&trip=${id}&leg=0`;

    for (const hdg of [0, 45, 200]) {
      const res = await app.request(`${base}&hdg=${hdg}&t=${trip.nt}`);
      expect(res.status).toBe(200);
      expect(res.headers.get('content-type')).toBe('image/png');
      const buf = Buffer.from(await res.arrayBuffer());
      expect(buf.byteLength).toBeLessThanOrEqual(BYTE_BUDGETS.navTile);
      const meta = await sharp(buf).metadata();
      expect(meta.width).toBe(454);
      expect(meta.height).toBe(260);
    }

    expect((await app.request(`${base}&t=0000000000000000`)).status).toBe(401);
    expect((await app.request(base)).status).toBe(401);
    expect((await app.request(base, { headers: H })).status).toBe(200);
    expect((await app.request('/api/nav-tile?lat=abc&lon=0', { headers: H })).status).toBe(400);
  });

  it('still draws a map when the trip has expired', async () => {
    const { app } = await setup();
    const res = await app.request('/api/nav-tile?lat=51.5152&lon=-0.1419&hdg=90&trip=trp_gone', { headers: H });
    expect(res.status).toBe(200);
    const meta = await sharp(Buffer.from(await res.arrayBuffer())).metadata();
    expect(meta.width).toBe(454);
  });

  it('puts the walker at the anchor row: the route start is drawn under it', async () => {
    const { app } = await setup();
    const { id, trip } = await planTrip(app);
    const start = trip.legs[0]!.turns[0]!;
    // No round mask, north up: the green start marker sits at (w/2, ay).
    const res = await app.request(
      `/api/nav-tile?lat=${start[0]}&lon=${start[1]}&hdg=0&z=17&w=300&h=200&ay=150&trip=${id}&leg=0&t=${trip.nt}`,
    );
    const { data, info } = await sharp(Buffer.from(await res.arrayBuffer())).removeAlpha().raw().toBuffer({ resolveWithObject: true });
    let gx = 0;
    let gy = 0;
    let n = 0;
    for (let y = 0; y < info.height; y++) {
      for (let x = 0; x < info.width; x++) {
        const i = (y * info.width + x) * 3;
        // #22C55E start marker
        if (data[i]! < 80 && data[i + 1]! > 160 && data[i + 2]! < 130) {
          gx += x;
          gy += y;
          n++;
        }
      }
    }
    expect(n).toBeGreaterThan(10);
    // The legGeo starts on the path's first point, a few metres from the first TfL step
    expect(Math.abs(gx / n - 150)).toBeLessThan(25);
    expect(Math.abs(gy / n - 150)).toBeLessThan(25);
  });
});

describe('/api/reroute', () => {
  it('returns a new walking path to the end of the leg and saves it for later nav tiles', async () => {
    const { app } = await setup();
    const { id } = await planTrip(app);
    const res = await app.request(`/api/reroute?from=51.5160,-0.1440&trip=${id}&leg=0`, { headers: H });
    expect(res.status).toBe(200);
    const text = await res.text();
    expect(Buffer.byteLength(text)).toBeLessThanOrEqual(BYTE_BUDGETS.reroute);
    const body = JSON.parse(text) as { leg: number; mins: number; dist: number; turns: WalkTurn[]; p: number[] };
    expect(body.leg).toBe(0);
    expect(body.turns[0]![4]).toBe('dep');
    expect(body.turns[0]![5]).toBe('');
    expect(body.turns[body.turns.length - 1]![4]).toBe('arr');
    expect(body.p.length).toBeGreaterThanOrEqual(4);
    const osrmCall = calls.find((u) => u.startsWith('https://routing.openstreetmap.de/routed-foot/'))!;
    // From the walker to the end of leg 0 (Oxford Circus station entrance)
    expect(osrmCall).toContain('-0.144,51.516;');

    // The stored trip now carries the new path
    const trip = (await (await app.request(`/api/trip/${id}`, { headers: H })).json()) as TripResponse;
    expect(trip.legs[0]!.turns[0]![0]).toBe(body.turns[0]![0]);
  });

  it('accepts an explicit destination without a trip, and refuses transit legs and missing input', async () => {
    const { app } = await setup();
    const ok = await app.request('/api/reroute?from=51.5160,-0.1440&to=51.5309,-0.1236&name=Kings%20Cross', { headers: H });
    expect(ok.status).toBe(200);
    const { id } = await planTrip(app);
    expect((await app.request(`/api/reroute?from=51.516,-0.144&trip=${id}&leg=1`, { headers: H })).status).toBe(400);
    expect((await app.request('/api/reroute?to=51.5,-0.1', { headers: H })).status).toBe(400);
    expect((await app.request('/api/reroute?from=51.516,-0.144&to=51.5,-0.1')).status).toBe(401);
  });
});

describe('/api/nav-corridor', () => {
  type Page = { z: number; c: Array<[number, number, string]>; more: number; miss?: number };

  it('sends the streets around the walking legs once, in pages, and only what the watch lacks', async () => {
    const { app } = await setup();
    const { id } = await planTrip(app);
    const have: string[] = [];
    let pages = 0;
    let more = 1;
    while (more && pages < 10) {
      const res = await app.request(`/api/nav-corridor?trip=${id}&have=${have.join(',')}`, { headers: H });
      expect(res.status).toBe(200);
      const text = await res.text();
      expect(Buffer.byteLength(text)).toBeLessThanOrEqual(BYTE_BUDGETS.corridorPage + 1024);
      const page = JSON.parse(text) as Page;
      expect(page.z).toBe(17);
      for (const [x, y, enc] of page.c) {
        expect(have).not.toContain(cellKey(x, y));
        expect(typeof enc).toBe('string');
        have.push(cellKey(x, y));
      }
      more = page.more;
      pages++;
    }
    expect(more).toBe(0);
    expect(have.length).toBeGreaterThan(5);
    // Holding everything: an empty page
    const done = (await (await app.request(`/api/nav-corridor?trip=${id}&have=${have.join(',')}`, { headers: H })).json()) as Page;
    expect(done.c.length).toBe(0);
    expect(done.more).toBe(0);
    // Past the corridor's edge: the cells around a point
    const at = (await (await app.request('/api/nav-corridor?at=51.52,-0.15', { headers: H })).json()) as Page;
    expect(at.c.length).toBeGreaterThan(3);
    expect((await app.request('/api/nav-corridor?trip=nope', { headers: H })).status).toBe(404);
    expect((await app.request(`/api/nav-corridor?trip=${id}`)).status).toBe(401);
  });

  it('a reroute carries the new route\'s streets the watch lacks', async () => {
    const { app } = await setup();
    const { id } = await planTrip(app);
    const plain = (await (await app.request(`/api/reroute?from=51.5160,-0.1440&trip=${id}&leg=0`, { headers: H })).json()) as { cor?: Page };
    expect(plain.cor).toBeUndefined();
    const first = (await (await app.request(`/api/reroute?from=51.5160,-0.1440&trip=${id}&leg=0&have=`, { headers: H })).json()) as { cor: Page; p: number[] };
    expect(first.cor.c.length).toBeGreaterThan(0);
    expect(first.p.length).toBeGreaterThan(3);
    const held = first.cor.c.map(([x, y]) => cellKey(x, y)).join(',');
    const second = (await (await app.request(`/api/reroute?from=51.5160,-0.1440&trip=${id}&leg=0&have=${held}`, { headers: H })).json()) as { cor: Page };
    expect(second.cor.c.some(([x, y]) => held.includes(cellKey(x, y)))).toBe(false);
  });
});
