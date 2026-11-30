import fsp from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import {
  CELL_PX,
  CELL_Z,
  _resetCorridorCaches,
  cellFromSource,
  cellKey,
  cellsAlong,
  clipLine,
  corridorPage,
  decodeCellLines,
  encodeCellLines,
  latToWorld,
  labelName,
  lineClass,
  linesFromMvt,
  lonToWorld,
  parseCellKeys,
} from '../src/corridor.js';
import { readMvtLayer } from '../src/mvt.js';
import { gridTile } from './mvt-encode.js';

describe('corridor encoding', () => {
  it('round-trips lines through the cell string (zig-zag deltas, ASCII only)', () => {
    const lines = [
      { cls: 0, pts: [[0, 0], [256, 13], [255, 255]] as Array<[number, number]> },
      { cls: 3, pts: [[-2, 300], [40, -1]] as Array<[number, number]> },
    ];
    const s = encodeCellLines(lines);
    expect(/^[\x3f-\x7e]*$/.test(s)).toBe(true);
    expect(decodeCellLines(s)).toEqual(lines);
    // Short deltas cost one char each
    expect(encodeCellLines([{ cls: 1, pts: [[5, 5], [6, 7], [8, 6]] }]).length).toBe(8);
  });

  it('clips lines to the cell square and splits a line that leaves and comes back', () => {
    expect(clipLine([[-10, 5], [20, 5]], 10)).toEqual([[[0, 5], [10, 5]]]);
    expect(clipLine([[-10, -10], [-5, 20]], 10)).toEqual([]);
    const pieces = clipLine([[2, 2], [2, 20], [8, 20], [8, 2]], 10);
    expect(pieces).toEqual([
      [[2, 2], [2, 10]],
      [[8, 10], [8, 2]],
    ]);
  });

  it('keeps roads, paths and surface railways; drops service roads, tunnels and platforms', () => {
    expect(lineClass({ class: 'primary' })).toBe(0);
    expect(lineClass({ class: 'minor' })).toBe(1);
    expect(lineClass({ class: 'path', subclass: 'footway' })).toBe(2);
    expect(lineClass({ class: 'path', subclass: 'steps' })).toBe(2);
    expect(lineClass({ class: 'rail', subclass: 'rail' })).toBe(3);
    expect(lineClass({ class: 'service' })).toBeNull();
    expect(lineClass({ class: 'minor', brunnel: 'tunnel' })).toBeNull();
    expect(lineClass({ class: 'path', subclass: 'platform' })).toBeNull();
    expect(lineClass({ class: 'transit', subclass: 'subway' })).toBeNull();
  });

  it('reads the transportation layer of a vector tile', () => {
    const layer = readMvtLayer(gridTile(), 'transportation', 2)!;
    expect(layer.extent).toBe(4096);
    expect(layer.features.length).toBe(32 + 5);
    expect(layer.features[32]!.props).toEqual({ class: 'primary' });
    expect(layer.features[33]!.lines[0]).toEqual([[100, 3000], [900, 3000], [900, 3800]]);
    const src = linesFromMvt(gridTile());
    // service + tunnel dropped; railway drawn first (under the streets)
    expect(src.lines.length).toBe(32 + 3);
    expect(src.lines[0]!.cls).toBe(3);
  });

  it('cuts a cell out of the source tile in z17 screen pixels', () => {
    expect(CELL_PX).toBe(256 << (17 - CELL_Z));
    const sub = 1 << (CELL_Z - 14);
    const span = 4096 / sub;
    const src = linesFromMvt(gridTile());
    const lines = decodeCellLines(cellFromSource(src, 0, 0).e);
    for (const l of lines) {
      for (const [x, y] of l.pts) {
        expect(x).toBeGreaterThanOrEqual(0);
        expect(x).toBeLessThanOrEqual(CELL_PX);
        expect(y).toBeGreaterThanOrEqual(0);
        expect(y).toBeLessThanOrEqual(CELL_PX);
      }
    }
    // The minor street at y=128 crosses the whole first cell at 128 * CELL_PX / span
    const yPx = Math.round((128 * CELL_PX) / span);
    expect(lines.some((l) => l.cls === 1 && l.pts[0]![1] === yPx && l.pts[l.pts.length - 1]![1] === yPx)).toBe(true);
    // The diagonal primary road runs corner to corner
    expect(lines.some((l) => l.cls === 0 && l.pts[0]![0] === 0 && l.pts[0]![1] === 0)).toBe(true);
  });
});

describe('street names', () => {
  it('labels streets with short names; never railways, tunnels or way refs', () => {
    expect(labelName({ class: 'minor', name: 'Station Road' })).toBe('Station Rd');
    expect(labelName({ class: 'primary', name: 'Park Lane' })).toBe('Park Ln');
    expect(labelName({ class: 'tertiary', name: 'Oxford Street' })).toBe('Oxford St');
    expect(labelName({ class: 'path', subclass: 'footway', name: '590' })).toBeNull();
    expect(labelName({ class: 'rail', name: 'Brighton Main Line' })).toBeNull();
    expect(labelName({ class: 'minor', name: 'Strand', brunnel: 'tunnel' })).toBeNull();
    expect(labelName({ class: 'minor' })).toBeNull();
  });

  it('cuts named lines into each cell; the page sends each name once', async () => {
    const src = linesFromMvt(gridTile());
    expect(src.labels.map((l) => l.name).sort()).toEqual(['Park Ln', 'Station Rd', 'Station Rd']);
    const cell = cellFromSource(src, 0, 0);
    expect(cell.l.map((l) => l.n).sort()).toEqual(['Park Ln', 'Station Rd', 'Station Rd']);
    for (const l of cell.l) {
      for (const [x, y] of l.p) {
        expect(x).toBeGreaterThanOrEqual(0);
        expect(x).toBeLessThanOrEqual(CELL_PX);
        expect(y).toBeGreaterThanOrEqual(0);
        expect(y).toBeLessThanOrEqual(CELL_PX);
      }
    }
  });
});

describe('corridor cells', () => {
  it('covers a walk with the cells within the buffer, nearest first', () => {
    const start: [number, number] = [51.5152, -0.1419];
    const end: [number, number] = [51.5152, -0.1275]; // ~1 km east
    const cells = cellsAlong([start, end], 150);
    const first = cells[0]!;
    expect(first[0]).toBe(Math.floor(lonToWorld(start[1], CELL_Z)));
    expect(first[1]).toBe(Math.floor(latToWorld(start[0], CELL_Z)));
    // 1 km of ~190 m cells, 150 m each side: a band of about 6 x 3 cells
    expect(cells.length).toBeGreaterThan(10);
    expect(cells.length).toBeLessThan(40);
    const keys = new Set(cells.map(([x, y]) => cellKey(x, y)));
    expect(keys.size).toBe(cells.length);
    // the end point's cell is in
    expect(keys.has(cellKey(Math.floor(lonToWorld(end[1], CELL_Z)), Math.floor(latToWorld(end[0], CELL_Z))))).toBe(true);
  });

  it('parses the watch\'s list of held cells and ignores junk', () => {
    const k = parseCellKeys('pya.gtk, PYB.GTK,,bad key,1.2.3');
    expect([...k]).toEqual(['pya.gtk', 'pyb.gtk']);
  });
});

describe('corridorPage', () => {
  let dir: string;
  let fetched: string[];
  let tileOk: boolean;
  const fetchImpl: typeof fetch = async (input) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
    fetched.push(url);
    if (url === 'https://tiles.openfreemap.org/planet') {
      return Response.json({ tiles: ['https://tiles.test/v1/{z}/{x}/{y}.pbf'] });
    }
    if (url.startsWith('https://tiles.test/v1/14/') && tileOk) {
      return new Response(gridTile(), { headers: { 'Content-Type': 'application/vnd.mapbox-vector-tile' } });
    }
    return new Response('nope', { status: 404 });
  };

  beforeEach(async () => {
    _resetCorridorCaches();
    dir = await fsp.mkdtemp(path.join(os.tmpdir(), 'uknav-corridor-'));
    fetched = [];
    tileOk = true;
  });
  afterEach(async () => {
    await fsp.rm(dir, { recursive: true, force: true });
  });

  it('sends only cells the watch lacks, pages by size, and caches tiles on disk', async () => {
    const want = cellsAlong([[51.5152, -0.1419], [51.5152, -0.1275]], 150);
    const all = await corridorPage(want, new Set(), { dataDir: dir, fetchImpl }, 1e9);
    expect(all.c.length).toBe(want.length);
    expect(all.more).toBe(0);
    expect(all.z).toBe(CELL_Z);
    const tileFetches = fetched.filter((u) => u.startsWith('https://tiles.test/')).length;
    expect(tileFetches).toBeGreaterThan(0);
    expect(tileFetches).toBeLessThanOrEqual(2); // one z14 tile serves many cells

    // Delta: holding the first half returns only the rest
    const have = new Set(all.c.slice(0, 5).map(([x, y]) => cellKey(x, y)));
    const rest = await corridorPage(want, have, { dataDir: dir, fetchImpl }, 1e9);
    expect(rest.c.length).toBe(want.length - 5);
    expect(rest.c.some(([x, y]) => have.has(cellKey(x, y)))).toBe(false);

    // Names: one table per page, label lines point into it
    expect(all.nm).toBeDefined();
    expect([...all.nm!].sort()).toEqual(['Park Ln', 'Station Rd']);
    const withLabels = all.c.filter((e) => e.length === 4);
    expect(withLabels.length).toBeGreaterThan(0);
    for (const e of withLabels) {
      for (const l of decodeCellLines(e[3]!)) {
        expect(all.nm![l.cls]).toBeDefined();
      }
    }

    // Paging
    const small = await corridorPage(want, new Set(), { dataDir: dir, fetchImpl }, 200);
    expect(small.more).toBe(1);
    expect(small.c.length).toBeGreaterThan(0);
    expect(small.c.length).toBeLessThan(want.length);

    // Disk cache: a fresh process (empty memory caches) doesn't refetch
    _resetCorridorCaches();
    fetched = [];
    await corridorPage(want, new Set(), { dataDir: dir, fetchImpl }, 1e9);
    expect(fetched.filter((u) => u.startsWith('https://tiles.test/')).length).toBe(0);
  });

  it('reports cells it could not build when the tile source is down', async () => {
    tileOk = false;
    const want = cellsAlong([[51.5152, -0.1419]], 100);
    const page = await corridorPage(want, new Set(), { dataDir: dir, fetchImpl });
    expect(page.c.length).toBe(0);
    expect(page.miss).toBe(want.length);
  });
});
