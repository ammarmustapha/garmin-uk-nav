import { parseLatLon, round5 } from '../geo.js';

export interface GeocodedPlace {
  lat: number;
  lon: number;
  label: string;
}

const UK_POSTCODE_RE = /\b([A-Z]{1,2}\d[A-Z\d]?\s*\d[A-Z]{2})\b/i;

export function isUkPostcode(input: string): boolean {
  return /^\s*[A-Z]{1,2}\d[A-Z\d]?\s*\d[A-Z]{2}\s*$/i.test(input);
}

/**
 * Extracts a usable destination query or lat,lon from Android Chrome Web Share Target params
 * (Google Maps, Citymapper, Apple Maps, or plain text with postcode/address).
 */
export function extractShareQuery(params: {
  title?: string;
  text?: string;
  url?: string;
}): { query: string; label: string } {
  const title = (params.title ?? '').trim();
  const text = (params.text ?? '').trim();
  const url = (params.url ?? '').trim();

  // Check if text itself contains a URL
  const combinedText = [url, text].filter(Boolean).join(' ');
  const urlMatch = combinedText.match(/https?:\/\/\S+/i);
  const candidateUrl = url || urlMatch?.[0] || '';

  if (candidateUrl) {
    try {
      const parsed = new URL(candidateUrl);

      // Citymapper: ?endcoord=51.5308,-0.1238&endname=King's+Cross
      const endCoord = parsed.searchParams.get('endcoord');
      const endName = parsed.searchParams.get('endname');
      if (endCoord && parseLatLon(endCoord)) {
        return {
          query: endCoord.trim(),
          label: endName?.trim() || title || endCoord.trim(),
        };
      }

      // Google Maps / Apple Maps query params: q=, query=, destination=, ll=
      for (const key of ['destination', 'query', 'q', 'll']) {
        const val = parsed.searchParams.get(key)?.trim();
        if (val) {
          const clean = val.replace(/\+/g, ' ');
          return { query: clean, label: title || clean };
        }
      }

      // Google Maps /maps/place/<Place+Name>/@lat,lon,17z
      const placeMatch = parsed.pathname.match(/\/maps\/place\/([^/]+)/i);
      if (placeMatch?.[1]) {
        const decoded = decodeURIComponent(placeMatch[1]).replace(/\+/g, ' ').trim();
        if (decoded) {
          return { query: decoded, label: title || decoded };
        }
      }

      // Google Maps /@lat,lon,zoom
      const atMatch = parsed.href.match(/@(-?\d+\.\d+),(-?\d+\.\d+)/);
      if (atMatch?.[1] && atMatch[2]) {
        const coord = `${round5(Number(atMatch[1]))},${round5(Number(atMatch[2]))}`;
        return { query: coord, label: title || coord };
      }
    } catch {
      // Fall through to text parsing
    }
  }

  // Extract UK postcode if present in text or title
  const pcMatch = `${title} ${text}`.match(UK_POSTCODE_RE);
  if (pcMatch?.[1]) {
    const pc = pcMatch[1].toUpperCase().replace(/\s+/g, ' ').trim();
    return { query: pc, label: title || pc };
  }

  // Strip URLs from text if any
  const strippedText = text.replace(/https?:\/\/\S+/gi, '').trim();
  const fallback = title || strippedText || url;
  return { query: fallback, label: fallback };
}

export async function geocodeUK(
  rawQuery: string,
  fetchImpl: typeof fetch = fetch,
): Promise<GeocodedPlace | null> {
  const query = rawQuery.trim();
  if (!query) return null;

  const directCoord = parseLatLon(query);
  if (directCoord) {
    return {
      lat: directCoord[0],
      lon: directCoord[1],
      label: `${directCoord[0]}, ${directCoord[1]}`,
    };
  }

  // 1. Postcodes.io for exact UK postcodes (fast, free, authoritative)
  if (isUkPostcode(query)) {
    const cleanPc = query.replace(/\s+/g, '').toUpperCase();
    try {
      const res = await fetchImpl(
        `https://api.postcodes.io/postcodes/${encodeURIComponent(cleanPc)}`,
        { signal: AbortSignal.timeout(6000) },
      );
      if (res.ok) {
        const json = (await res.json()) as {
          status?: number;
          result?: {
            postcode?: string;
            latitude?: number;
            longitude?: number;
            admin_ward?: string;
            admin_district?: string;
          };
        };
        if (
          json.result &&
          typeof json.result.latitude === 'number' &&
          typeof json.result.longitude === 'number'
        ) {
          const pc = json.result.postcode ?? query.toUpperCase();
          const area = json.result.admin_ward || json.result.admin_district;
          return {
            lat: round5(json.result.latitude),
            lon: round5(json.result.longitude),
            label: area ? `${pc}, ${area}` : pc,
          };
        }
      }
    } catch {
      // Fall through to Nominatim
    }
  }

  // 2. Nominatim (OpenStreetMap) scoped to Great Britain
  try {
    const url = new URL('https://nominatim.openstreetmap.org/search');
    url.searchParams.set('format', 'jsonv2');
    url.searchParams.set('countrycodes', 'gb');
    url.searchParams.set('limit', '1');
    url.searchParams.set('q', query);

    const res = await fetchImpl(url.toString(), {
      headers: {
        'User-Agent': 'garmin-uk-nav/0.1.0 (self-hosted UK transit watch backend)',
        Accept: 'application/json',
      },
      signal: AbortSignal.timeout(7000),
    });
    if (res.ok) {
      const items = (await res.json()) as Array<{
        lat?: string;
        lon?: string;
        name?: string;
        display_name?: string;
      }>;
      const top = items[0];
      if (top?.lat && top?.lon) {
        const lat = Number.parseFloat(top.lat);
        const lon = Number.parseFloat(top.lon);
        if (Number.isFinite(lat) && Number.isFinite(lon)) {
          const label =
            top.name?.trim() ||
            top.display_name?.split(',').slice(0, 2).join(',').trim() ||
            query;
          return { lat: round5(lat), lon: round5(lon), label };
        }
      }
    }
  } catch {
    return null;
  }

  return null;
}
