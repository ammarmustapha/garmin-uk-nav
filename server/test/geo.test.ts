import { describe, expect, it } from 'vitest';
import { getLineColor, normalizeHexColor } from '../src/colors.js';
import {
  computeTileViewport,
  decodeGooglePolyline,
  douglasPeucker,
  invMercY,
  isGreaterLondon,
  mercY,
  projectToTilePixel,
} from '../src/geo.js';
import { extractShareQuery, isUkPostcode } from '../src/providers/geocode.js';

describe('geo & colors', () => {
  it('round-trips Web Mercator mercY / invMercY and tile pixel projection', () => {
    const lat = 51.51522;
    const lon = -0.14185;
    expect(invMercY(mercY(lat))).toBeCloseTo(lat, 6);

    const pts: Array<[number, number]> = [
      [51.5142, -0.1419],
      [51.51522, -0.14185],
      [51.5308, -0.1238],
    ];
    const vp = computeTileViewport(pts, 454, 454);
    const [minLat, minLon, maxLat, maxLon] = vp.bbox;
    expect(maxLat).toBeGreaterThan(minLat);
    expect(maxLon).toBeGreaterThan(minLon);

    // Every route point should project inside the 454x454 tile bounds
    for (const [pLat, pLon] of pts) {
      const [x, y] = projectToTilePixel(pLat, pLon, vp.bbox, 454, 454);
      expect(x).toBeGreaterThan(10);
      expect(x).toBeLessThan(444);
      expect(y).toBeGreaterThan(10);
      expect(y).toBeLessThan(444);
    }
  });

  it('simplifies noisy polylines with Douglas-Peucker while preserving endpoints', () => {
    const raw: Array<[number, number]> = [];
    for (let i = 0; i <= 100; i++) {
      const t = i / 100;
      const jitter = i % 2 === 0 ? 0.00002 : -0.00002;
      raw.push([51.5 + t * 0.03 + jitter, -0.14 + t * 0.02]);
    }
    const simplified = douglasPeucker(raw, 18, 30);
    expect(simplified.length).toBeLessThanOrEqual(30);
    expect(simplified.length).toBeLessThan(raw.length);
    expect(simplified[0]).toEqual([51.50002, -0.14]);
    expect(simplified[simplified.length - 1]).toEqual([51.53002, -0.12]);
  });

  it('decodes Google encoded polylines', () => {
    const pts = decodeGooglePolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@');
    expect(pts.length).toBe(3);
    expect(pts[0]![0]).toBeCloseTo(38.5, 2);
    expect(pts[0]![1]).toBeCloseTo(-120.2, 2);
  });

  it('uses high-contrast AMOLED colours including Northern line #9CA3AF', () => {
    expect(getLineColor('Northern', 'tube')).toBe('9CA3AF');
    expect(getLineColor('Northern Line', 'tube')).toBe('9CA3AF');
    expect(getLineColor('Victoria', 'tube')).toBe('0098D4');
    expect(normalizeHexColor('#000000')).toBe('9CA3AF');
    expect(isGreaterLondon([51.5152, -0.1418])).toBe(true);
    expect(isGreaterLondon([53.4808, -2.2426])).toBe(false); // Manchester
  });

  it('extracts destinations from Google Maps, Citymapper, and UK postcodes', () => {
    expect(isUkPostcode('SW1A 1AA')).toBe(true);
    expect(isUkPostcode('EC1A 1BB')).toBe(true);
    expect(isUkPostcode('not-a-postcode')).toBe(false);

    const gmaps = extractShareQuery({
      title: "King's Cross",
      url: 'https://www.google.com/maps/place/Kings+Cross/@51.5308,-0.1238,16z',
    });
    expect(gmaps.query).toBe('Kings Cross');

    const citymapper = extractShareQuery({
      url: 'https://citymapper.com/directions?endcoord=51.5074,-0.1278&endname=Trafalgar+Square',
    });
    expect(citymapper.query).toBe('51.5074,-0.1278');
    expect(citymapper.label).toBe('Trafalgar Square');

    const postcode = extractShareQuery({
      text: 'Meet me at SW1A 1AA at 3pm',
    });
    expect(postcode.query).toBe('SW1A 1AA');
  });
});
