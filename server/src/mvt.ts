// Minimal Mapbox Vector Tile (MVT 2.x) reader: just enough to pull line
// geometry and string/number attributes out of one layer. No dependencies.
// Spec: https://github.com/mapbox/vector-tile-spec/tree/master/2.1

export interface MvtFeature {
  type: number; // 1 point, 2 line, 3 polygon
  props: Record<string, string | number | boolean>;
  /** Rings / lines in tile units (0..extent, may overshoot by the tile buffer). */
  lines: Array<Array<[number, number]>>;
}

export interface MvtLayer {
  name: string;
  extent: number;
  features: MvtFeature[];
}

class Pbf {
  pos = 0;
  constructor(readonly buf: Uint8Array, readonly end = buf.length) {}

  varint(): number {
    let result = 0;
    let shift = 0;
    let b: number;
    do {
      if (this.pos >= this.end) throw new Error('mvt: truncated varint');
      b = this.buf[this.pos++]!;
      result += (b & 0x7f) * 2 ** shift;
      shift += 7;
    } while (b & 0x80);
    return result;
  }

  skip(wire: number): void {
    if (wire === 0) this.varint();
    else if (wire === 1) this.pos += 8;
    else if (wire === 2) this.pos += this.varint();
    else if (wire === 5) this.pos += 4;
    else throw new Error(`mvt: unsupported wire type ${wire}`);
  }

  sub(): Pbf {
    const len = this.varint();
    const start = this.pos;
    this.pos += len;
    const p = new Pbf(this.buf, start + len);
    p.pos = start;
    return p;
  }

  string(): string {
    const len = this.varint();
    const s = new TextDecoder().decode(this.buf.subarray(this.pos, this.pos + len));
    this.pos += len;
    return s;
  }

  packed(): number[] {
    const p = this.sub();
    const out: number[] = [];
    while (p.pos < p.end) out.push(p.varint());
    return out;
  }
}

function zigzag(n: number): number {
  return n % 2 === 1 ? -(n + 1) / 2 : n / 2;
}

function readValue(p: Pbf): string | number | boolean {
  let v: string | number | boolean = '';
  while (p.pos < p.end) {
    const tag = p.varint();
    const field = Math.floor(tag / 8);
    const wire = tag & 7;
    if (field === 1) v = p.string();
    else if (field === 2) {
      v = new DataView(p.buf.buffer, p.buf.byteOffset + p.pos, 4).getFloat32(0, true);
      p.pos += 4;
    } else if (field === 3) {
      v = new DataView(p.buf.buffer, p.buf.byteOffset + p.pos, 8).getFloat64(0, true);
      p.pos += 8;
    } else if (field === 4 || field === 5) v = p.varint();
    else if (field === 6) v = zigzag(p.varint());
    else if (field === 7) v = p.varint() !== 0;
    else p.skip(wire);
  }
  return v;
}

function decodeGeometry(cmds: number[]): Array<Array<[number, number]>> {
  const lines: Array<Array<[number, number]>> = [];
  let cur: Array<[number, number]> | null = null;
  let x = 0;
  let y = 0;
  let i = 0;
  while (i < cmds.length) {
    const ci = cmds[i++]!;
    const id = ci & 7;
    const count = ci >> 3;
    if (id === 1 || id === 2) {
      for (let k = 0; k < count && i + 1 < cmds.length + 1; k++) {
        x += zigzag(cmds[i++]!);
        y += zigzag(cmds[i++]!);
        if (id === 1) {
          cur = [];
          lines.push(cur);
        }
        cur?.push([x, y]);
      }
    } else if (id === 7) {
      if (cur && cur.length > 0) cur.push([cur[0]![0], cur[0]![1]]);
    } else {
      break;
    }
  }
  return lines;
}

/** Decode one named layer (all features, or only geometry type `onlyType`). */
export function readMvtLayer(buf: Uint8Array, layerName: string, onlyType?: number): MvtLayer | null {
  const tile = new Pbf(buf);
  while (tile.pos < tile.end) {
    const tag = tile.varint();
    if (tag >> 3 !== 3 || (tag & 7) !== 2) {
      tile.skip(tag & 7);
      continue;
    }
    const lp = tile.sub();
    let name = '';
    let extent = 4096;
    const keys: string[] = [];
    const values: Array<string | number | boolean> = [];
    const raw: Pbf[] = [];
    while (lp.pos < lp.end) {
      const t = lp.varint();
      const f = t >> 3;
      if (f === 1) name = lp.string();
      else if (f === 2) raw.push(lp.sub());
      else if (f === 3) keys.push(lp.string());
      else if (f === 4) values.push(readValue(lp.sub()));
      else if (f === 5) extent = lp.varint();
      else lp.skip(t & 7);
    }
    if (name !== layerName) continue;
    const features: MvtFeature[] = [];
    for (const fp of raw) {
      let type = 0;
      let tags: number[] = [];
      let geom: number[] = [];
      while (fp.pos < fp.end) {
        const t = fp.varint();
        const f = t >> 3;
        if (f === 2) tags = fp.packed();
        else if (f === 3) type = fp.varint();
        else if (f === 4) geom = fp.packed();
        else fp.skip(t & 7);
      }
      if (onlyType !== undefined && type !== onlyType) continue;
      const props: Record<string, string | number | boolean> = {};
      for (let k = 0; k + 1 < tags.length; k += 2) {
        const key = keys[tags[k]!];
        const val = values[tags[k + 1]!];
        if (key !== undefined && val !== undefined) props[key] = val;
      }
      features.push({ type, props, lines: decodeGeometry(geom) });
    }
    return { name, extent, features };
  }
  return null;
}
