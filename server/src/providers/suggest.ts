import { haversineMeters, round5 } from '../geo.js';
import type { Coord } from '../types.js';
import { normalizePlaceName, stripStationSuffix } from './geocode.js';
import { cleanStopName } from './tfl.js';

/**
 * Search-as-you-type suggestions for the watch keyboard (GET /api/suggest).
 *
 * One suggestion is `{ l, q, k }`:
 *   l  label shown on the watch (<= 28 chars)
 *   q  what the watch sends as `to` when it is tapped: "lat,lon" for stations and
 *      places (with `toName=l` so the plan keeps the name), or the postcode itself
 *   k  kind: "t" station, "p" postcode, "o" other place
 *
 * Sources, all keyless:
 *   - postcodes.io autocomplete (+ bulk lookup to sort by distance from `near`)
 *   - TfL StopPoint search, stations only
 *   - Photon (komoot, OSM data), which is built for search-as-you-type. Nominatim's
 *     usage policy forbids autocomplete, so it is not used here.
 */

export type SuggestKind = 't' | 'p' | 'o';

export interface Suggestion {
  l: string;
  q: string;
  k: SuggestKind;
}

export interface SuggestResponse {
  s: Suggestion[];
}

export interface SuggestOptions {
  near?: Coord | null;
  tflAppKey?: string;
}

export const SUGGEST_MAX = 4;
export const SUGGEST_LABEL_MAX = 28;
export const SUGGEST_BUDGET_BYTES = 2 * 1024;
const UPSTREAM_TIMEOUT_MS = 3000;
const CACHE_TTL_MS = 10 * 60 * 1000;
const CACHE_MAX = 300;

const STATION_MODES = 'tube,elizabeth-line,overground,dlr,national-rail,tram';
const PHOTON_UA = 'garmin-uk-nav/0.3 (self-hosted UK transit watch backend)';
/** Great Britain + Northern Ireland, as Photon's bbox (minLon,minLat,maxLon,maxLat). */
const UK_BBOX = '-8.7,49.8,1.8,60.9';

/**
 * A full or partial UK postcode: an outcode ("EC2A", "N1") optionally followed by the
 * start of the incode ("EC2A 4", "SW1A 1A"). Plain words never match because the
 * outcode must contain a digit in the 2nd-4th position.
 */
const POSTCODE_PREFIX_RE = /^[A-Z]{1,2}\d[A-Z\d]?(?:\s*\d[A-Z]{0,2})?$/i;

export function looksLikePostcodePrefix(q: string): boolean {
  return POSTCODE_PREFIX_RE.test(q.trim());
}

function trunc(s: string, max: number): string {
  if (s.length <= max) return s;
  return `${s.slice(0, Math.max(1, max - 1)).trimEnd()}…`;
}

function coordQuery(c: Coord): string {
  return `${round5(c[0]).toFixed(5)},${round5(c[1]).toFixed(5)}`;
}

/** Keeps the response under the watch budget: <= 4 items, short labels, <= 2 KB. */
export function enforceSuggestBudget(res: SuggestResponse): SuggestResponse {
  const out: SuggestResponse = {
    s: res.s.slice(0, SUGGEST_MAX).map((x) => ({
      l: trunc(x.l, SUGGEST_LABEL_MAX),
      q: x.q.slice(0, 40),
      k: x.k,
    })),
  };
  while (Buffer.byteLength(JSON.stringify(out), 'utf8') > SUGGEST_BUDGET_BYTES && out.s.length > 0) {
    out.s.pop();
  }
  return out;
}

async function getJson(fetchImpl: typeof fetch, url: string, init: RequestInit = {}): Promise<unknown> {
  try {
    const res = await fetchImpl(url, { ...init, signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS) });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  }
}

// --- postcodes.io --------------------------------------------------------------------

interface BulkItem {
  query?: string;
  result?: { postcode?: string; latitude?: number; longitude?: number; admin_ward?: string } | null;
}

export async function suggestPostcodes(
  q: string,
  fetchImpl: typeof fetch,
  near: Coord | null,
): Promise<Suggestion[]> {
  const partial = q.trim().toUpperCase().replace(/\s+/g, ' ');
  const auto = (await getJson(
    fetchImpl,
    `https://api.postcodes.io/postcodes/${encodeURIComponent(partial)}/autocomplete?limit=100`,
  )) as { result?: string[] | null } | null;
  let codes = (auto?.result ?? []).filter((x): x is string => typeof x === 'string');
  // postcodes.io ignores the space: "SE1 9" also matches (and alphabetically
  // fills the list with) SE19 1xx. With a space typed, keep only postcodes that
  // really start with it; one more character ("SE1 9A") makes the API exact.
  if (partial.includes(' ')) {
    codes = codes.filter((pc) => pc.toUpperCase().replace(/\s+/g, ' ').startsWith(partial));
  }
  if (codes.length === 0) return [];

  // Without a position the alphabetical order is as good as any.
  if (!near) {
    return codes.slice(0, SUGGEST_MAX).map((pc) => ({ l: pc, q: pc, k: 'p' as const }));
  }

  const bulk = (await getJson(
    fetchImpl,
    'https://api.postcodes.io/postcodes?filter=postcode,latitude,longitude,admin_ward',
    {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ postcodes: codes.slice(0, 100) }),
    },
  )) as { result?: BulkItem[] } | null;

  const located: Array<{ pc: string; ward: string; d: number }> = [];
  for (const item of bulk?.result ?? []) {
    const r = item.result;
    if (!r || typeof r.latitude !== 'number' || typeof r.longitude !== 'number') continue;
    located.push({
      pc: r.postcode ?? item.query ?? '',
      ward: r.admin_ward ?? '',
      d: haversineMeters(near, [r.latitude, r.longitude]),
    });
  }
  if (located.length === 0) {
    return codes.slice(0, SUGGEST_MAX).map((pc) => ({ l: pc, q: pc, k: 'p' as const }));
  }
  located.sort((a, b) => a.d - b.d);
  return located.slice(0, SUGGEST_MAX).map((x) => ({
    l: x.ward ? `${x.pc} ${x.ward}` : x.pc,
    q: x.pc,
    k: 'p' as const,
  }));
}

// --- TfL stations --------------------------------------------------------------------

interface TflMatch {
  id?: string;
  name?: string;
  lat?: number;
  lon?: number;
  modes?: string[];
}

export async function suggestStations(
  q: string,
  fetchImpl: typeof fetch,
  near: Coord | null,
  tflAppKey: string,
): Promise<Suggestion[]> {
  const url = new URL(
    `https://api.tfl.gov.uk/StopPoint/Search/${encodeURIComponent(stripStationSuffix(q.trim()))}`,
  );
  url.searchParams.set('modes', STATION_MODES);
  url.searchParams.set('maxResults', '10');
  if (tflAppKey) url.searchParams.set('app_key', tflAppKey);
  const json = (await getJson(fetchImpl, url.toString())) as { matches?: TflMatch[] } | null;

  const rows: Array<{ s: Suggestion; d: number; i: number }> = [];
  const seen = new Set<string>();
  (json?.matches ?? []).forEach((m, i) => {
    if (typeof m.lat !== 'number' || typeof m.lon !== 'number') return;
    const label = cleanStopName(m.name);
    if (!label) return;
    const key = normalizePlaceName(label);
    if (seen.has(key)) return;
    seen.add(key);
    rows.push({
      s: { l: label, q: coordQuery([m.lat, m.lon]), k: 't' },
      d: near ? haversineMeters(near, [m.lat, m.lon]) : 0,
      i,
    });
  });

  // TfL's relevance order, except that stations within 50 km come first
  // ("vict" near Oxford Circus: Victoria before Manchester Victoria).
  if (near) {
    rows.sort((a, b) => Number(a.d > 50_000) - Number(b.d > 50_000) || a.i - b.i);
  }
  return rows.map((r) => r.s);
}

// --- Photon (OSM places) -------------------------------------------------------------

interface PhotonFeature {
  geometry?: { coordinates?: [number, number] };
  properties?: {
    name?: string;
    street?: string;
    housenumber?: string;
    city?: string;
    district?: string;
    countrycode?: string;
    osm_key?: string;
    type?: string;
  };
}

export function photonLabel(p: NonNullable<PhotonFeature['properties']>): string {
  const base =
    p.name?.trim() ||
    [p.housenumber, p.street].filter(Boolean).join(' ').trim();
  return base;
}

export async function suggestPlaces(
  q: string,
  fetchImpl: typeof fetch,
  near: Coord | null,
): Promise<Suggestion[]> {
  const url = new URL('https://photon.komoot.io/api/');
  url.searchParams.set('q', q.trim());
  url.searchParams.set('limit', '8');
  url.searchParams.set('lang', 'en');
  url.searchParams.set('bbox', UK_BBOX);
  if (near) {
    url.searchParams.set('lat', String(near[0]));
    url.searchParams.set('lon', String(near[1]));
  }
  const json = (await getJson(fetchImpl, url.toString(), {
    headers: { 'User-Agent': PHOTON_UA, Accept: 'application/json' },
  })) as { features?: PhotonFeature[] } | null;

  const out: Suggestion[] = [];
  const seen = new Set<string>();
  for (const f of json?.features ?? []) {
    const p = f.properties ?? {};
    const c = f.geometry?.coordinates;
    if (!c || typeof c[0] !== 'number' || typeof c[1] !== 'number') continue;
    if (p.countrycode && p.countrycode.toUpperCase() !== 'GB') continue;
    if (p.type === 'country' || p.type === 'state') continue;
    const name = photonLabel(p);
    if (!name) continue;
    const key = normalizePlaceName(name);
    if (seen.has(key)) continue;
    seen.add(key);
    // "Tate Modern" is enough; an ambiguous street gets its area ("High Street, Croydon").
    const area = p.district || p.city;
    const label = p.osm_key === 'highway' && area ? `${name}, ${area}` : name;
    out.push({ l: label, q: coordQuery([c[1], c[0]]), k: 'o' });
  }
  return out;
}

// --- merge ---------------------------------------------------------------------------

/**
 * Postcode-looking text: postcodes first (then anything else that matched).
 * Otherwise up to 3 stations, then places fill the rest; a place whose name equals a
 * station already shown is dropped.
 */
export function mergeSuggestions(
  q: string,
  postcodes: Suggestion[],
  stations: Suggestion[],
  places: Suggestion[],
): Suggestion[] {
  const out: Suggestion[] = [];
  const names = new Set<string>();
  const add = (s: Suggestion) => {
    if (out.length >= SUGGEST_MAX) return;
    const key = normalizePlaceName(s.l);
    if (names.has(key)) return;
    names.add(key);
    out.push(s);
  };

  if (looksLikePostcodePrefix(q)) {
    postcodes.forEach(add);
  }
  stations.slice(0, 3).forEach(add);
  places.forEach(add);
  stations.slice(3).forEach(add);
  return out;
}

// --- entry point with a small cache --------------------------------------------------

const cache = new Map<string, { at: number; res: SuggestResponse }>();

export function clearSuggestCache(): void {
  cache.clear();
}

export async function suggestPlacesUK(
  rawQuery: string,
  fetchImpl: typeof fetch = fetch,
  options: SuggestOptions = {},
): Promise<SuggestResponse> {
  const q = rawQuery.trim().replace(/\s+/g, ' ').slice(0, 60);
  if (q.length < 2) return { s: [] };
  const near = options.near ?? null;

  // ~1 km grid for the cache key: typing the same thing nearby reuses the answer.
  const key = `${q.toLowerCase()}|${near ? `${near[0].toFixed(2)},${near[1].toFixed(2)}` : ''}`;
  const hit = cache.get(key);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return hit.res;

  const pcLike = looksLikePostcodePrefix(q);
  const [postcodes, stations, placesFirst] = await Promise.all([
    pcLike ? suggestPostcodes(q, fetchImpl, near) : Promise.resolve([]),
    suggestStations(q, fetchImpl, near, options.tflAppKey ?? ''),
    // A postcode list already fills the screen; only ask Photon if it came back empty.
    pcLike ? Promise.resolve([]) : suggestPlaces(q, fetchImpl, near),
  ]);
  const places =
    pcLike && postcodes.length === 0 ? await suggestPlaces(q, fetchImpl, near) : placesFirst;

  const res = enforceSuggestBudget({ s: mergeSuggestions(q, postcodes, stations, places) });
  // Never cache an empty answer: it may just be an upstream hiccup.
  if (res.s.length === 0) return res;
  if (cache.size >= CACHE_MAX) {
    const oldest = cache.keys().next().value;
    if (oldest !== undefined) cache.delete(oldest);
  }
  cache.set(key, { at: Date.now(), res });
  return res;
}
