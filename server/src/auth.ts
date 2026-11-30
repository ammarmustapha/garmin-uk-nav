import crypto from 'node:crypto';
import type { MiddlewareHandler } from 'hono';

function safeEqual(a: string, b: string): boolean {
  const ab = Buffer.from(a, 'utf8');
  const bb = Buffer.from(b, 'utf8');
  if (ab.length !== bb.length) return false;
  return crypto.timingSafeEqual(ab, bb);
}

/**
 * Generates a 16-char hex HMAC-SHA256 signature over `tripId:tileId:w:h:colors`
 * using `WATCH_API_TOKEN` so watch map tile URLs do not leak the raw API token.
 */
export function signMapTile(
  token: string,
  tripId: string,
  tileId: string,
  w: number,
  h: number,
  colors: number,
): string {
  if (!token) return '';
  const payload = `${tripId}:${tileId}:${w}:${h}:${colors}`;
  return crypto.createHmac('sha256', token).update(payload).digest('hex').slice(0, 16);
}

/** Trip-scoped signature for /api/nav-tile (positions change every request, so sign the trip id). */
export function signNavTile(token: string, tripId: string): string {
  if (!token || !tripId) return '';
  return crypto.createHmac('sha256', token).update(`nav:${tripId}`).digest('hex').slice(0, 16);
}

export function verifyMapTileSignature(
  token: string,
  sig: string | undefined,
  tripId: string,
  tileId: string,
  w: number,
  h: number,
  colors: number,
): boolean {
  if (!token) return true;
  if (!sig) return false;
  const expected = signMapTile(token, tripId, tileId, w, h, colors);
  return safeEqual(sig.trim().toLowerCase(), expected);
}

export function hasValidApiToken(
  expectedToken: string,
  headerValue: string | undefined,
  queryValue: string | undefined,
): boolean {
  if (!expectedToken) return true;
  if (headerValue && safeEqual(headerValue.trim(), expectedToken)) return true;
  if (queryValue && safeEqual(queryValue.trim(), expectedToken)) return true;
  return false;
}

/**
 * Fail-closed auth middleware for `/api/*` endpoints.
 * Public exemptions: `/api/health`.
 * `/api/map-tile` accepts either valid `?t=<hmac>` OR `X-Api-Key` / `?k=<token>`.
 * `/api/nav-tile` accepts `?trip=<id>&t=<signNavTile>` OR the key.
 */
export function createAuthMiddleware(watchApiToken: string): MiddlewareHandler {
  return async (c, next) => {
    const path = c.req.path;
    if (path === '/api/health') {
      return next();
    }
    if (!watchApiToken) {
      return next();
    }

    const headerKey = c.req.header('x-api-key');
    const queryKey = c.req.query('k');
    if (hasValidApiToken(watchApiToken, headerKey, queryKey)) {
      return next();
    }

    if (path === '/api/map-tile') {
      const tripId = c.req.query('tripId') ?? '';
      const tileId = c.req.query('tileId') ?? '';
      const w = Number.parseInt(c.req.query('w') ?? '454', 10);
      const h = Number.parseInt(c.req.query('h') ?? '454', 10);
      const colors = Number.parseInt(c.req.query('colors') ?? '64', 10);
      const sig = c.req.query('t');
      if (
        tripId &&
        tileId &&
        Number.isFinite(w) &&
        Number.isFinite(h) &&
        Number.isFinite(colors) &&
        verifyMapTileSignature(watchApiToken, sig, tripId, tileId, w, h, colors)
      ) {
        return next();
      }
    }

    if (path === '/api/nav-tile') {
      const trip = c.req.query('trip') ?? '';
      const sig = (c.req.query('t') ?? '').trim().toLowerCase();
      const expected = signNavTile(watchApiToken, trip);
      if (trip && sig && expected && safeEqual(sig, expected)) {
        return next();
      }
    }

    return c.json({ err: 'unauthorized' }, 401);
  };
}
