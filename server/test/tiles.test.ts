import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import sharp from 'sharp';
import { afterEach, describe, expect, it } from 'vitest';
import { BYTE_BUDGETS } from '../src/budget.js';
import { renderTripMapTile } from '../src/tiles.js';
import type { StoredTrip } from '../src/types.js';

const tempDirs: string[] = [];

async function makeTempDir(): Promise<string> {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'uknav-tiles-test-'));
  tempDirs.push(dir);
  return dir;
}

afterEach(async () => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    await fs.rm(dir, { recursive: true, force: true });
  }
});

const SAMPLE_STORED_TRIP: StoredTrip = {
  trip: {
    id: 'trp_tiletest',
    from: 'Oxford Circus',
    to: "King's Cross St. Pancras",
    mins: 13,
    eta: '14:18',
    dep: '14:05',
    disr: null,
    legs: [
      {
        m: 'walk',
        ln: 'Walk',
        c: '8E9AAF',
        mins: 4,
        dist: 320,
        from: 'Regent St',
        to: 'Oxford Circus',
        dep: '14:05',
        arr: '14:09',
        dir: 'Head north on Regent St',
        plat: '',
        stops: [],
        turns: [[51.5142, -0.1419, 'Head north on Regent St', 320]],
      },
      {
        m: 'tube',
        ln: 'Victoria',
        c: '0098D4',
        mins: 9,
        dist: 2900,
        from: 'Oxford Circus',
        to: "King's Cross St. Pancras",
        dep: '14:09',
        arr: '14:18',
        dir: 'Walthamstow Central',
        plat: 'NB 6',
        stops: ['Warren Street', 'Euston', "King's Cross St. Pancras"],
        turns: [],
      },
    ],
    poly: [
      [51.5142, -0.1419],
      [51.51522, -0.14185],
      [51.5247, -0.1384],
      [51.5282, -0.1337],
      [51.5308, -0.1238],
    ],
  },
  legGeos: [
    {
      m: 'walk',
      c: '8E9AAF',
      poly: [
        [51.5142, -0.1419],
        [51.51522, -0.14185],
      ],
      start: [51.5142, -0.1419],
      end: [51.51522, -0.14185],
      fromName: 'Regent St',
      toName: 'Oxford Circus',
    },
    {
      m: 'tube',
      c: '0098D4',
      poly: [
        [51.51522, -0.14185],
        [51.5247, -0.1384],
        [51.5282, -0.1337],
        [51.5308, -0.1238],
      ],
      start: [51.51522, -0.14185],
      end: [51.5308, -0.1238],
      fromName: 'Oxford Circus',
      toName: "King's Cross St. Pancras",
    },
  ],
  tileTargets: [
    {
      id: 'ov',
      lbl: 'Overview',
      leg: -1,
      points: [
        [51.5142, -0.1419],
        [51.51522, -0.14185],
        [51.5308, -0.1238],
      ],
    },
  ],
  summary: 'Victoria • 3 stops',
};

async function makeMockCartoTilePng(): Promise<Buffer> {
  return sharp({
    create: {
      width: 256,
      height: 256,
      channels: 4,
      background: { r: 18, g: 24, b: 32, alpha: 1 },
    },
  })
    .composite([
      {
        input: Buffer.from(
          '<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256"><path d="M0 128 H256 M128 0 V256" stroke="#243040" stroke-width="2"/></svg>',
        ),
      },
    ])
    .png()
    .toBuffer();
}


// Dense, street-map-like tile (many thin streets + label-sized specks) that defeats
// plain palette quantization, like central London at overview zoom.
async function makeDenseTilePng(seed: number): Promise<Buffer> {
  let x = seed;
  const rnd = () => {
    x = (x * 1103515245 + 12345) % 2147483648;
    return x / 2147483648;
  };
  const parts: string[] = [];
  for (let i = 0; i < 700; i++) {
    const x1 = Math.round(rnd() * 256);
    const y1 = Math.round(rnd() * 256);
    const x2 = Math.round(x1 + (rnd() - 0.5) * 120);
    const y2 = Math.round(y1 + (rnd() - 0.5) * 120);
    const shade = 150 + Math.round(rnd() * 100);
    parts.push(`<line x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}" stroke="rgb(${shade},${shade},${shade})" stroke-width="${1 + Math.round(rnd() * 2)}"/>`);
  }
  for (let i = 0; i < 4000; i++) {
    const shade = Math.round(rnd() * 120);
    parts.push(`<rect x="${Math.round(rnd() * 254)}" y="${Math.round(rnd() * 254)}" width="2" height="2" fill="rgb(${shade},${shade},${shade})"/>`);
  }
  return sharp({ create: { width: 256, height: 256, channels: 4, background: { r: 242, g: 239, b: 233, alpha: 1 } } })
    .composite([{ input: Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256">${parts.join('')}</svg>`) }])
    .png()
    .toBuffer();
}

describe('sharp dark-mode map tile compositor', () => {
  it('renders 454x454 (Venu 3) and 260x260 (Forerunner) PNGs <= 35KB and uses local disk cache', async () => {
    const dataDir = await makeTempDir();
    const mockTile = await makeMockCartoTilePng();
    let fetchCount = 0;

    const mockFetch: typeof fetch = async () => {
      fetchCount++;
      return new Response(new Uint8Array(mockTile), {
        status: 200,
        headers: { 'Content-Type': 'image/png' },
      });
    };

    // 1. Venu 3 (454x454)
    const venu = await renderTripMapTile(SAMPLE_STORED_TRIP, 'ov', 454, 454, 64, {
      dataDir,
      fetchImpl: mockFetch,
    });
    expect(venu).not.toBeNull();
    const venuMeta = await sharp(venu!.png).metadata();
    expect(venuMeta.format).toBe('png');
    expect(venuMeta.width).toBe(454);
    expect(venuMeta.height).toBe(454);
    expect(venu!.png.byteLength).toBeLessThanOrEqual(BYTE_BUDGETS.mapTile);
    expect(fetchCount).toBeGreaterThan(0);

    // 2. Second render at same viewport should hit local disk cache (0 additional network fetches)
    const fetchesBeforeCacheHit = fetchCount;
    const venuCached = await renderTripMapTile(SAMPLE_STORED_TRIP, 'ov', 454, 454, 64, {
      dataDir,
      fetchImpl: mockFetch,
    });
    expect(venuCached).not.toBeNull();
    expect(fetchCount).toBe(fetchesBeforeCacheHit);

    // Verify tiles directory was populated under DATA_DIR/tiles/
    const tilesDirEntries = await fs.readdir(path.join(dataDir, 'tiles'));
    expect(tilesDirEntries.length).toBeGreaterThan(0);

    // 3. Forerunner (260x260)
    const forerunner = await renderTripMapTile(SAMPLE_STORED_TRIP, 'ov', 260, 260, 64, {
      dataDir,
      fetchImpl: mockFetch,
    });
    expect(forerunner).not.toBeNull();
    const frMeta = await sharp(forerunner!.png).metadata();
    expect(frMeta.format).toBe('png');
    expect(frMeta.width).toBe(260);
    expect(frMeta.height).toBe(260);
    expect(forerunner!.png.byteLength).toBeLessThanOrEqual(BYTE_BUDGETS.mapTile);
  });

  it('renders clean dark fallback canvas when upstream Carto tiles fail', async () => {
    const dataDir = await makeTempDir();
    const failingFetch: typeof fetch = async () => {
      return new Response('Upstream unavailable', { status: 503 });
    };

    const res = await renderTripMapTile(SAMPLE_STORED_TRIP, 'ov', 454, 454, 64, {
      dataDir,
      fetchImpl: failingFetch,
    });
    expect(res).not.toBeNull();
    const meta = await sharp(res!.png).metadata();
    expect(meta.format).toBe('png');
    expect(meta.width).toBe(454);
    expect(meta.height).toBe(454);
    expect(res!.png.byteLength).toBeLessThanOrEqual(BYTE_BUDGETS.mapTile);
  });
  it('keeps dense city tiles within the 35KB budget', async () => {
    const dataDir = await makeTempDir();
    let n = 0;
    const denseFetch: typeof fetch = async () => {
      const png = await makeDenseTilePng(++n);
      return new Response(new Uint8Array(png), { status: 200, headers: { 'Content-Type': 'image/png' } });
    };
    const res = await renderTripMapTile(SAMPLE_STORED_TRIP, 'ov', 454, 454, 64, {
      dataDir,
      fetchImpl: denseFetch,
    });
    expect(res).not.toBeNull();
    const meta = await sharp(res!.png).metadata();
    expect(meta.format).toBe('png');
    expect(meta.width).toBe(454);
    expect(res!.png.byteLength).toBeLessThanOrEqual(BYTE_BUDGETS.mapTile);
  });
});
