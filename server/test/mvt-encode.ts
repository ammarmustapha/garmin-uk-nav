// Tiny MVT writer for tests: line features with string attributes, following
// the vector-tile spec, so the reader is tested against spec-shaped bytes.

function varint(n: number, out: number[]): void {
  while (n > 0x7f) {
    out.push((n & 0x7f) | 0x80);
    n = Math.floor(n / 128);
  }
  out.push(n);
}

function zz(n: number): number {
  return n < 0 ? -2 * n - 1 : 2 * n;
}

function field(num: number, wire: number, out: number[]): void {
  varint(num * 8 + wire, out);
}

function bytesField(num: number, data: number[], out: number[]): void {
  field(num, 2, out);
  varint(data.length, out);
  out.push(...data);
}

function str(s: string): number[] {
  return [...new TextEncoder().encode(s)];
}

export interface TestLine {
  props: Record<string, string>;
  lines: Array<Array<[number, number]>>;
}

export function encodeMvt(layers: Array<{ name: string; features: TestLine[]; extent?: number }>): Uint8Array {
  const tile: number[] = [];
  for (const layer of layers) {
    const keys: string[] = [];
    const vals: string[] = [];
    const body: number[] = [];
    bytesField(1, str(layer.name), body);
    for (const f of layer.features) {
      const feat: number[] = [];
      const tags: number[] = [];
      for (const [k, v] of Object.entries(f.props)) {
        let ki = keys.indexOf(k);
        if (ki < 0) ki = keys.push(k) - 1;
        let vi = vals.indexOf(v);
        if (vi < 0) vi = vals.push(v) - 1;
        tags.push(ki, vi);
      }
      const tagBytes: number[] = [];
      for (const t of tags) varint(t, tagBytes);
      bytesField(2, tagBytes, feat);
      field(3, 0, feat);
      varint(2, feat); // LINESTRING
      const geom: number[] = [];
      let cx = 0;
      let cy = 0;
      for (const line of f.lines) {
        varint((1 & 7) | (1 << 3), geom); // MoveTo x1
        varint(zz(line[0]![0] - cx), geom);
        varint(zz(line[0]![1] - cy), geom);
        cx = line[0]![0];
        cy = line[0]![1];
        varint((2 & 7) | ((line.length - 1) << 3), geom); // LineTo x(n-1)
        for (const [x, y] of line.slice(1)) {
          varint(zz(x - cx), geom);
          varint(zz(y - cy), geom);
          cx = x;
          cy = y;
        }
      }
      bytesField(4, geom, feat); // packed uint32 (geom already holds the varint bytes)
      bytesField(2, feat, body);
    }
    for (const k of keys) bytesField(3, str(k), body);
    for (const v of vals) {
      const val: number[] = [];
      bytesField(1, str(v), val);
      bytesField(4, val, body);
    }
    field(5, 0, body);
    varint(layer.extent ?? 4096, body);
    field(15, 0, body);
    varint(2, body);
    bytesField(3, body, tile);
  }
  return new Uint8Array(tile);
}

/** A z14 tile: minor streets every 256 units, one primary road, a footway, plus lines the watch must not get. */
export function gridTile(): Uint8Array {
  const feats: TestLine[] = [];
  for (let v = 128; v < 4096; v += 256) {
    feats.push({ props: { class: 'minor' }, lines: [[[0, v], [4096, v]]] });
    feats.push({ props: { class: 'minor' }, lines: [[[v, 0], [v, 4096]]] });
  }
  feats.push({ props: { class: 'primary' }, lines: [[[0, 0], [4096, 4096]]] });
  feats.push({ props: { class: 'path', subclass: 'footway' }, lines: [[[100, 3000], [900, 3000], [900, 3800]]] });
  feats.push({ props: { class: 'service' }, lines: [[[10, 10], [4000, 20]]] });
  feats.push({ props: { class: 'rail', subclass: 'rail', brunnel: 'tunnel' }, lines: [[[0, 50], [4096, 60]]] });
  feats.push({ props: { class: 'rail', subclass: 'rail' }, lines: [[[0, 4000], [4096, 4010]]] });
  const names: TestLine[] = [
    { props: { class: 'minor', name: 'Station Road' }, lines: [[[0, 128], [4096, 128]]] },
    { props: { class: 'minor', name: 'Station Road' }, lines: [[[128, 0], [128, 4096]]] },
    { props: { class: 'primary', name: 'Park Lane' }, lines: [[[0, 0], [4096, 4096]]] },
    { props: { class: 'path', subclass: 'footway', name: '590' }, lines: [[[100, 3000], [900, 3000]]] },
    { props: { class: 'rail', name: 'Brighton Main Line' }, lines: [[[0, 4000], [4096, 4010]]] },
  ];
  return encodeMvt([
    { name: 'building', features: [{ props: { class: 'x' }, lines: [[[1, 1], [2, 2]]] }] },
    { name: 'transportation', features: feats },
    { name: 'transportation_name', features: names },
  ]);
}

