import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Hono } from 'hono';
import { createAuthMiddleware, signNavTile } from './auth.js';
import {
  BYTE_BUDGETS,
  enforceHomeBudget,
  enforceNearbyBudget,
  enforceTripBudget,
  jsonByteLength,
} from './budget.js';
import { loadConfig, type ServerConfig } from './config.js';
import { cellsAlong, corridorCellsForTrip, corridorPage, parseCellKeys } from './corridor.js';
import { createStore, type Store } from './db.js';
import { parseLatLon } from './geo.js';
import {
  applyRerouteToStored,
  clampNavParams,
  computeReroute,
  renderNavTile,
  resolveStopCoords,
  withNavGeometry,
} from './nav.js';
import { geocodeUK } from './providers/geocode.js';
import { planUkJourney } from './providers/planner.js';
import { suggestPlacesUK } from './providers/suggest.js';
import { getTflNearby } from './providers/tfl.js';
import {
  buildTripTileDescriptors,
  clampTileColors,
  clampTileSize,
  renderTripMapTile,
} from './tiles.js';
import type { PlanMode, QueuedTripSummary } from './types.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PUBLIC_DIR = path.resolve(__dirname, '..', 'public');

export interface AppDeps {
  config?: Partial<ServerConfig>;
  store?: Store;
  fetchImpl?: typeof fetch;
}

export interface CreatedApp {
  app: Hono;
  config: ServerConfig;
  store: Store;
}

function readPublicFile(filename: string): string {
  const candidates = [
    path.join(PUBLIC_DIR, filename),
    path.join(process.cwd(), 'public', filename),
    path.join(process.cwd(), 'server', 'public', filename),
  ];
  for (const fullPath of candidates) {
    if (fs.existsSync(fullPath)) {
      return fs.readFileSync(fullPath, 'utf8');
    }
  }
  throw new Error(`Public asset not found: ${filename}`);
}

/**
 * One compact access-log line per API request, so the server log shows whether the
 * watch's requests (e.g. /api/nav-tile images) arrive and what they return. Never
 * logs the query string: image URLs carry the trip signature or the access key there.
 */
export function requestLogLine(
  method: string,
  pathname: string,
  status: number,
  bytes: number | null,
  ms: number,
  userAgent: string | null,
): string {
  const ua = (userAgent ?? '-').replace(/[^\x20-\x7e]/g, '?').slice(0, 48);
  const size = bytes === null ? '-' : `${bytes}B`;
  return `[req] ${method} ${pathname} ${status} ${size} ${Math.round(ms)}ms ua="${ua}"`;
}

function shouldLogRequests(): boolean {
  const flag = process.env.REQUEST_LOG?.trim().toLowerCase();
  if (flag === '0' || flag === 'false') return false;
  return !process.env.VITEST && process.env.NODE_ENV !== 'test';
}

export function createApp(deps: AppDeps = {}): CreatedApp {
  const baseConfig = loadConfig();
  const config: ServerConfig = { ...baseConfig, ...deps.config };
  const fetchImpl = deps.fetchImpl ?? fetch;

  const store =
    deps.store ??
    createStore({
      dataDir: config.dataDir,
      upstashRedisRestUrl: config.upstashRedisRestUrl,
      upstashRedisRestToken: config.upstashRedisRestToken,
      fetchImpl,
    });

  const app = new Hono();

  if (shouldLogRequests()) {
    app.use('/api/*', async (c, next) => {
      const t0 = performance.now();
      await next();
      const path = new URL(c.req.url).pathname;
      if (path === '/api/health') return;
      const res = c.res as unknown as { headers: { get(name: string): string | null }; status: number };
      const len = res.headers.get('content-length');
      console.log(
        requestLogLine(c.req.method, path, res.status, len ? Number(len) : null, performance.now() - t0, c.req.header('user-agent') ?? null),
      );
    });
  }

  // Fail-closed auth middleware for all /api/* routes (exempts /api/health, allows HMAC on /api/map-tile)
  app.use('/api/*', createAuthMiddleware(config.watchApiToken));

  // --- Public health check ---
  app.get('/api/health', (c) => {
    return c.json({ ok: true, service: 'garmin-uk-nav', version: '0.3.3' });
  });

  // --- Watch home screen (Budget <= 3 KB) ---
  app.get('/api/home', async (c) => {
    const [favs, rawQueued] = await Promise.all([
      store.listFavourites(),
      store.getQueuedTrip(),
    ]);
    // Drop expired queued trips so the watch doesn't show a stale entry that 404s on tap.
    let queued = rawQueued;
    if (queued) {
      const existing = await store.getTrip(queued.id);
      if (!existing) {
        queued = null;
        await store.clearQueuedTrip().catch(() => {});
      }
    }
    return c.json(enforceHomeBudget({ favs, queued }));
  });

  // --- Nearby stops & live departures (Budget <= 6 KB) ---
  app.get('/api/nearby', async (c) => {
    const lat = Number.parseFloat(c.req.query('lat') ?? '');
    const lon = Number.parseFloat(c.req.query('lon') ?? '');
    if (!Number.isFinite(lat) || !Number.isFinite(lon) || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
      return c.json({ err: 'invalid_coords' }, 400);
    }

    try {
      const stops = await getTflNearby(lat, lon, config.tflAppKey, fetchImpl);
      return c.json(enforceNearbyBudget({ stops }));
    } catch {
      return c.json({ stops: [] });
    }
  });

  // --- Journey planner (Budget <= 4 KB) ---
  app.get('/api/plan', async (c) => {
    const from = (c.req.query('from') ?? '').trim();
    const to = (c.req.query('to') ?? '').trim();
    const rawMode = (c.req.query('mode') ?? 'transit').toLowerCase();
    const mode: PlanMode =
      rawMode === 'walk' || rawMode === 'cycle' ? rawMode : 'transit';

    if (!from || !to) {
      return c.json({ err: 'missing_params' }, 400);
    }

    const result = await planUkJourney(from, to, mode, {
      store,
      tflAppKey: config.tflAppKey,
      googleMapsApiKey: config.googleMapsApiKey,
      fetchImpl,
      near: parseLatLon(c.req.query('near') ?? ''),
      toName: c.req.query('toName') ?? undefined,
    });

    if (!result) {
      return c.json({ err: 'no_route' }, 404);
    }

    return c.json(result.plan);
  });

  // --- Search-as-you-type for the watch keyboard (Budget <= 2 KB) ---
  app.get('/api/suggest', async (c) => {
    const q = (c.req.query('q') ?? '').trim();
    if (q.length < 2) return c.json({ s: [] });
    const res = await suggestPlacesUK(q, fetchImpl, {
      near: parseLatLon(c.req.query('near') ?? ''),
      tflAppKey: config.tflAppKey,
    });
    return c.json(res);
  });

  // --- Full watch trip itinerary + signed tile descriptors (Budget <= 8 KB) ---
  app.get('/api/trip/:id', async (c) => {
    const id = c.req.param('id');
    const stored = await store.getTrip(id);
    if (!stored) {
      return c.json({ err: 'trip_not_found' }, 404);
    }

    const w = clampTileSize(Number.parseInt(c.req.query('w') ?? '454', 10), 454);
    const h = clampTileSize(Number.parseInt(c.req.query('h') ?? '454', 10), 454);
    const colors = clampTileColors(Number.parseInt(c.req.query('colors') ?? '64', 10), 64);

    const tiles = buildTripTileDescriptors(
      id,
      stored,
      w,
      h,
      colors,
      config.watchApiToken,
    );

    // Stop coordinates let the watch count stops from GPS on the train (once per trip).
    try {
      if (await resolveStopCoords(stored, config.tflAppKey, fetchImpl)) {
        await store.saveTrip(id, stored);
      }
    } catch {
      // Timetable-only stop counting
    }

    const nt = signNavTile(config.watchApiToken, id);
    const payload = enforceTripBudget({
      ...withNavGeometry(stored.trip, stored),
      tiles,
      ...(nt ? { nt } : {}),
    });

    return c.json(payload);
  });

  // --- Dark-mode composited PNG map tile (Budget <= 35 KB) ---
  app.get('/api/map-tile', async (c) => {
    const tripId = (c.req.query('tripId') ?? '').trim();
    const tileId = (c.req.query('tileId') ?? 'ov').trim();
    const w = clampTileSize(Number.parseInt(c.req.query('w') ?? '454', 10), 454);
    const h = clampTileSize(Number.parseInt(c.req.query('h') ?? '454', 10), 454);
    const colors = clampTileColors(Number.parseInt(c.req.query('colors') ?? '64', 10), 64);

    if (!tripId) {
      return c.json({ err: 'missing_trip_id' }, 400);
    }

    const stored = await store.getTrip(tripId);
    if (!stored) {
      return c.json({ err: 'tile_not_found' }, 404);
    }

    const rendered = await renderTripMapTile(stored, tileId, w, h, colors, {
      dataDir: config.dataDir,
      fetchImpl,
    });

    if (!rendered) {
      return c.json({ err: 'tile_not_found' }, 404);
    }

    return new Response(new Uint8Array(rendered.png), {
      status: 200,
      headers: {
        'Content-Type': 'image/png',
        'Content-Length': String(rendered.png.byteLength),
        'Cache-Control': 'public, max-age=1800',
      },
    });
  });

  // --- Navigate: heading-up following map centred on the walker (Budget <= 25 KB) ---
  // /api/nav-tile?lat&lon&hdg&z&w&h&ay[&sw&top]&trip&leg&t=<nt>
  app.get('/api/nav-tile', async (c) => {
    const params = clampNavParams(c.req.query());
    if (!params) {
      return c.json({ err: 'invalid_coords' }, 400);
    }
    const tripId = (c.req.query('trip') ?? '').trim();
    // An expired trip still gets a map (the watch draws the route itself).
    const stored = tripId ? await store.getTrip(tripId) : null;
    const png = await renderNavTile(params, stored, { dataDir: config.dataDir, fetchImpl });
    return new Response(new Uint8Array(png), {
      status: 200,
      headers: {
        'Content-Type': 'image/png',
        'Content-Length': String(png.byteLength),
        'Cache-Control': 'private, max-age=60',
      },
    });
  });

  // --- Navigate: street geometry around the walking legs (Budget <= 14 KB a page) ---
  // /api/nav-corridor?trip=<id>[&leg=<n>][&at=lat,lon][&have=<cell keys>]
  // The watch fetches it at Start (paging while `more` is 1) and never while
  // walking on route. `at` (past the corridor's edge) asks for the cells around
  // that point instead.
  app.get('/api/nav-corridor', async (c) => {
    const tripId = (c.req.query('trip') ?? '').trim();
    const at = parseLatLon(c.req.query('at') ?? '');
    const have = parseCellKeys(c.req.query('have'));
    let want: Array<[number, number]>;
    if (at) {
      want = cellsAlong([at], 250);
    } else {
      const stored = tripId ? await store.getTrip(tripId) : null;
      if (!stored) {
        return c.json({ err: 'trip_not_found' }, 404);
      }
      const fromLeg = Math.max(0, Number.parseInt(c.req.query('leg') ?? '0', 10) || 0);
      want = corridorCellsForTrip(stored, fromLeg);
    }
    const page = await corridorPage(want, have, { dataDir: config.dataDir, fetchImpl });
    return c.json(page);
  });

  // --- Navigate: off-route, new walking path to the end of the current leg (Budget <= 3 KB) ---
  // /api/reroute?from=lat,lon&to=lat,lon[&trip=<id>&leg=<n>&mode=walk|cycle&name=<dest>]
  app.get('/api/reroute', async (c) => {
    const from = parseLatLon(c.req.query('from') ?? '');
    const tripId = (c.req.query('trip') ?? '').trim();
    const parsedLeg = Number.parseInt(c.req.query('leg') ?? '-1', 10);
    const legIndex = Number.isFinite(parsedLeg) ? parsedLeg : -1;
    const stored = tripId ? await store.getTrip(tripId) : null;
    const storedLeg = stored && legIndex >= 0 ? stored.legGeos[legIndex] : undefined;
    const to = parseLatLon(c.req.query('to') ?? '') ?? storedLeg?.end ?? null;
    if (!from || !to) {
      return c.json({ err: 'missing_params' }, 400);
    }
    if (storedLeg && storedLeg.m !== 'walk' && storedLeg.m !== 'cycle') {
      return c.json({ err: 'not_a_walking_leg' }, 400);
    }
    const rawMode = (c.req.query('mode') ?? storedLeg?.m ?? 'walk').toLowerCase();
    const mode: PlanMode = rawMode === 'cycle' ? 'cycle' : 'walk';
    const name = (c.req.query('name') ?? storedLeg?.toName ?? 'Destination').slice(0, 40);

    let result: Awaited<ReturnType<typeof computeReroute>> = null;
    try {
      result = await computeReroute(from, to, mode, name, Math.max(0, legIndex), fetchImpl);
    } catch {
      result = null;
    }
    if (!result) {
      return c.json({ err: 'no_route' }, 502);
    }

    const { res } = result;
    while (jsonByteLength(res) > BYTE_BUDGETS.reroute && res.turns.length > 4) {
      res.turns.splice(res.turns.length - 2, 1);
    }
    if (stored && storedLeg && applyRerouteToStored(stored, legIndex, result.poly, res)) {
      await store.saveTrip(tripId, stored);
    }
    // The new route's streets ride along (only cells the watch doesn't hold), so
    // the map is right the moment the new route shows. `more` = fetch the rest
    // with /api/nav-corridor.
    if (c.req.query('have') !== undefined) {
      try {
        const cor = await corridorPage(
          cellsAlong(result.poly),
          parseCellKeys(c.req.query('have')),
          { dataDir: config.dataDir, fetchImpl },
          BYTE_BUDGETS.rerouteCorridor,
        );
        return c.json({ ...res, cor });
      } catch {
        // route without streets: the watch keeps what it holds
      }
    }
    return c.json(res);
  });

  // --- PWA Favourites CRUD ---
  app.get('/api/favourites', async (c) => {
    const favs = await store.listFavourites();
    return c.json({ favs });
  });

  app.post('/api/favourites', async (c) => {
    let body: { id?: string; n?: string; q?: string; lat?: number; lon?: number; near?: string };
    try {
      body = await c.req.json();
    } catch {
      return c.json({ err: 'invalid_json' }, 400);
    }

    const n = (body.n ?? '').trim();
    const q = (body.q ?? '').trim();
    if (!n || !q) {
      return c.json({ err: 'missing_fields' }, 400);
    }

    let lat = typeof body.lat === 'number' && Number.isFinite(body.lat) ? body.lat : NaN;
    let lon = typeof body.lon === 'number' && Number.isFinite(body.lon) ? body.lon : NaN;

    if (!Number.isFinite(lat) || !Number.isFinite(lon)) {
      const parsed = parseLatLon(q);
      if (parsed) {
        [lat, lon] = parsed;
      } else {
        const geo = await geocodeUK(q, fetchImpl, {
          near: parseLatLon(typeof body.near === 'string' ? body.near : ''),
          tflAppKey: config.tflAppKey,
        });
        if (!geo) {
          return c.json({ err: 'geocode_failed' }, 400);
        }
        lat = geo.lat;
        lon = geo.lon;
      }
    }

    const fav = await store.addFavourite({ id: body.id, n, q, lat, lon });
    return c.json(fav, 201);
  });

  app.delete('/api/favourites/:id', async (c) => {
    const id = c.req.param('id');
    const deleted = await store.deleteFavourite(id);
    if (!deleted) {
      return c.json({ err: 'not_found' }, 404);
    }
    return c.json({ ok: true, id });
  });

  // --- Send-to-Watch Queue ---
  app.post('/api/queue', async (c) => {
    let body: { tripId?: string; from?: string; to?: string; toName?: string; mode?: string; near?: string };
    try {
      body = await c.req.json();
    } catch {
      return c.json({ err: 'invalid_json' }, 400);
    }

    // Queue an already-planned trip by ID
    if (body.tripId) {
      const stored = await store.getTrip(body.tripId.trim());
      if (!stored) {
        return c.json({ err: 'trip_not_found' }, 404);
      }
      const queued: QueuedTripSummary = {
        id: stored.trip.id,
        to: stored.trip.to,
        mins: stored.trip.mins,
        eta: stored.trip.eta,
        sum: stored.summary,
        at: Math.floor(Date.now() / 1000),
      };
      await store.setQueuedTrip(queued);
      return c.json({ ok: true, queued });
    }

    const from = (body.from ?? '').trim();
    const to = (body.to ?? '').trim();
    if (!from || !to) {
      return c.json({ err: 'missing_params' }, 400);
    }

    const rawMode = (body.mode ?? 'transit').toLowerCase();
    const mode: PlanMode =
      rawMode === 'walk' || rawMode === 'cycle' ? rawMode : 'transit';

    const result = await planUkJourney(from, to, mode, {
      store,
      tflAppKey: config.tflAppKey,
      googleMapsApiKey: config.googleMapsApiKey,
      fetchImpl,
      near: parseLatLon(typeof body.near === 'string' ? body.near : ''),
      toName: typeof body.toName === 'string' ? body.toName : undefined,
    });

    if (!result || !result.primarySummary) {
      return c.json({ err: 'no_route' }, 404);
    }

    await store.setQueuedTrip(result.primarySummary);
    return c.json({ ok: true, queued: result.primarySummary, plan: result.plan });
  });

  app.delete('/api/queue', async (c) => {
    await store.clearQueuedTrip();
    return c.json({ ok: true });
  });

  // --- PWA Static Assets (public, no auth) ---
  app.get('/', (c) => {
    return c.html(readPublicFile('index.html'), 200, {
      'Cache-Control': 'no-cache',
    });
  });

  app.get('/share', (c) => {
    return c.html(readPublicFile('index.html'), 200, {
      'Cache-Control': 'no-cache',
    });
  });

  app.get('/manifest.webmanifest', (c) => {
    return c.text(readPublicFile('manifest.webmanifest'), 200, {
      'Content-Type': 'application/manifest+json; charset=utf-8',
      'Cache-Control': 'public, max-age=3600',
    });
  });

  app.get('/sw.js', (c) => {
    return c.text(readPublicFile('sw.js'), 200, {
      'Content-Type': 'application/javascript; charset=utf-8',
      'Cache-Control': 'no-cache, no-store, must-revalidate',
    });
  });

  app.get('/icon.svg', (c) => {
    return c.text(readPublicFile('icon.svg'), 200, {
      'Content-Type': 'image/svg+xml; charset=utf-8',
      'Cache-Control': 'public, max-age=86400',
    });
  });

  return { app, config, store };
}
