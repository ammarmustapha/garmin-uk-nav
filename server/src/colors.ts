import type { TransitMode } from './types.js';

/**
 * High-contrast UK transit line hex colours (without '#' prefix) tuned for AMOLED readability.
 * Note: Northern line uses #9CA3AF (high-contrast silver-grey) instead of #000000 so it remains
 * clearly visible on dark-mode map tiles and AMOLED watch screens.
 */
const LINE_COLORS: Record<string, string> = {
  // London Underground
  bakerloo: 'B36305',
  central: 'E32017',
  circle: 'FFD300',
  district: '00782A',
  'hammersmith-city': 'F3A9BB',
  'hammersmith & city': 'F3A9BB',
  jubilee: 'A0A5A9',
  metropolitan: '9B0056',
  northern: '9CA3AF',
  piccadilly: '2563EB', // Slightly brightened from #003688 for dark AMOLED legibility
  victoria: '0098D4',
  'waterloo-city': '95CDBA',
  'waterloo & city': '95CDBA',

  // TfL Rail / Overground / DLR / Tram
  elizabeth: '9364CC', // Brightened purple from #6950A1 for dark background contrast
  'elizabeth line': '9364CC',
  dlr: '00A4A7',
  'london-overground': 'EE7C0E',
  overground: 'EE7C0E',
  liberty: '9CA3AF',
  lioness: 'FFA600',
  mildmay: '277BC0',
  suffragette: '18A95D',
  weaver: '9B0058',
  windrush: 'DC241F',
  tram: '84B817',

  // Major UK rail / metro operators
  thameslink: 'FF5AA4',
  southern: '4ADE80',
  southeastern: '38BDF8',
  'south western railway': '38BDF8',
  'great western railway': '22C55E',
  'greater anglia': 'EF4444',
  'london northwestern railway': '34D399',
  'avanti west coast': '2DD4BF',
  lner: 'EF4444',
  'east midlands railway': 'C084FC',
  'cross country': 'FB7185',
  'northern rail': '60A5FA',
  northernrail: '60A5FA',
  transpennine: '38BDF8',
  scotrail: '60A5FA',
  c2c: 'EC4899',
  chiltern: '60A5FA',
  'gatwick express': 'F43F5E',
  'heathrow express': 'A78BFA',
  'stansted express': '38BDF8',
  merseyrail: 'FACC15',
  metrolink: 'FACC15',
  'tyne and wear metro': 'FACC15',
};

const MODE_COLORS: Record<TransitMode, string> = {
  tube: '0098D4',
  elizabeth: '9364CC',
  overground: 'EE7C0E',
  dlr: '00A4A7',
  bus: 'DC241F',
  rail: '38BDF8',
  tram: '84B817',
  walk: '8E9AAF',
  cycle: '22C55E',
};

export function normalizeHexColor(raw?: string | null): string | null {
  if (!raw) return null;
  const cleaned = raw.trim().replace(/^#/, '').toUpperCase();
  if (!/^[0-9A-F]{6}$/.test(cleaned)) return null;
  // Avoid near-black colours on AMOLED dark mode
  const r = Number.parseInt(cleaned.slice(0, 2), 16);
  const g = Number.parseInt(cleaned.slice(2, 4), 16);
  const b = Number.parseInt(cleaned.slice(4, 6), 16);
  const luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  if (luminance < 45) return '9CA3AF';
  return cleaned;
}

export function getLineColor(lineName: string | undefined, mode: TransitMode, explicitHex?: string | null): string {
  const key = (lineName ?? '').trim().toLowerCase();
  if (key && LINE_COLORS[key]) {
    return LINE_COLORS[key];
  }
  if (key) {
    // Prefer the longest key contained in `key` (so "northern rail" beats "northern").
    let bestKey = '';
    let bestVal: string | null = null;
    for (const [k, v] of Object.entries(LINE_COLORS)) {
      if (k.length < 4) continue;
      if (key.includes(k) && k.length > bestKey.length) {
        bestKey = k;
        bestVal = v;
      }
    }
    if (bestVal) return bestVal;
    // Only allow prefix/substring match into LINE_COLORS for meaningful names (>= 4 chars)
    // so short route codes like "EL", "SE", or "C1" do not false-match unrelated rail lines.
    if (key.length >= 4) {
      for (const [k, v] of Object.entries(LINE_COLORS)) {
        if (k.length >= 4 && k.includes(key)) {
          return v;
        }
      }
    }
  }
  const normalized = normalizeHexColor(explicitHex);
  if (normalized) return normalized;
  return MODE_COLORS[mode] ?? '8E9AAF';
}

export function mapTflMode(rawMode: string | undefined): TransitMode {
  const m = (rawMode ?? '').toLowerCase().trim();
  if (m === 'tube') return 'tube';
  if (m === 'elizabeth-line' || m === 'elizabeth' || m === 'tflrail') return 'elizabeth';
  if (m === 'overground' || m === 'london-overground') return 'overground';
  if (m === 'dlr') return 'dlr';
  if (m === 'bus' || m === 'coach' || m === 'replacement-bus') return 'bus';
  if (m === 'tram') return 'tram';
  if (m === 'walking' || m === 'walk') return 'walk';
  if (m === 'cycle' || m === 'cycling' || m === 'bicycle') return 'cycle';
  if (m === 'national-rail' || m === 'rail' || m === 'train' || m === 'river-bus') return 'rail';
  return 'rail';
}
