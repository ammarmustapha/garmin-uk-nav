import type {
  HomeResponse,
  NearbyResponse,
  PlanResponse,
  TripResponse,
} from './types.js';

export const BYTE_BUDGETS = {
  home: 3 * 1024, // 3 KB
  plan: 4 * 1024, // 4 KB
  nearby: 6 * 1024, // 6 KB
  trip: 8 * 1024, // 8 KB
  mapTile: 35 * 1024, // 35 KB
} as const;

export function jsonByteLength(data: unknown): number {
  return Buffer.byteLength(JSON.stringify(data), 'utf8');
}

function trunc(s: string, max: number): string {
  if (s.length <= max) return s;
  return `${s.slice(0, Math.max(1, max - 1))}…`;
}

export function enforceHomeBudget(res: HomeResponse): HomeResponse {
  const out: HomeResponse = {
    favs: res.favs.map((f) => ({
      ...f,
      n: trunc(f.n, 24),
      q: trunc(f.q, 32),
    })),
    queued: res.queued
      ? {
          ...res.queued,
          to: trunc(res.queued.to, 32),
          sum: trunc(res.queued.sum, 40),
        }
      : null,
  };

  while (jsonByteLength(out) > BYTE_BUDGETS.home && out.favs.length > 0) {
    out.favs.pop();
  }
  return out;
}

export function enforceNearbyBudget(res: NearbyResponse): NearbyResponse {
  const out: NearbyResponse = {
    stops: res.stops.slice(0, 6).map((s) => ({
      ...s,
      n: trunc(s.n, 32),
      deps: s.deps.slice(0, 3).map((d) => ({
        ...d,
        ln: trunc(d.ln, 20),
        dir: trunc(d.dir, 28),
        plat: trunc(d.plat, 12),
      })),
    })),
  };

  while (jsonByteLength(out) > BYTE_BUDGETS.nearby && out.stops.length > 1) {
    out.stops.pop();
  }
  return out;
}

export function enforcePlanBudget(res: PlanResponse): PlanResponse {
  const out: PlanResponse = {
    to: trunc(res.to, 40),
    opts: res.opts.slice(0, 3).map((o) => ({
      ...o,
      legs: o.legs.slice(0, 6).map((l) => ({
        ...l,
        ln: trunc(l.ln, 20),
      })),
    })),
  };

  while (jsonByteLength(out) > BYTE_BUDGETS.plan && out.opts.length > 1) {
    out.opts.pop();
  }
  return out;
}

export function enforceTripBudget(res: TripResponse): TripResponse {
  const out: TripResponse = {
    ...res,
    from: trunc(res.from, 36),
    to: trunc(res.to, 36),
    disr: res.disr ? trunc(res.disr, 96) : null,
    legs: res.legs.map((l) => ({
      ...l,
      ln: trunc(l.ln, 22),
      from: trunc(l.from, 30),
      to: trunc(l.to, 30),
      dir: trunc(l.dir, 36),
      plat: trunc(l.plat, 16),
      stops: l.stops.map((s) => trunc(s, 26)),
      turns: l.turns.map(([lat, lon, inst, dist]) => [lat, lon, trunc(inst, 34), dist]),
    })),
    poly: [...res.poly],
    tiles: res.tiles.slice(0, 5),
  };

  if (jsonByteLength(out) <= BYTE_BUDGETS.trip) return out;

  // Step 1: Trim intermediate stops to max 8 per leg (preserving destination stop)
  for (const leg of out.legs) {
    if (leg.stops.length > 8) {
      leg.stops = [...leg.stops.slice(0, 7), leg.stops[leg.stops.length - 1]!];
    }
  }
  if (jsonByteLength(out) <= BYTE_BUDGETS.trip) return out;

  // Step 2: Trim walk turns to max 6 per leg
  for (const leg of out.legs) {
    if (leg.turns.length > 6) {
      leg.turns = [...leg.turns.slice(0, 5), leg.turns[leg.turns.length - 1]!];
    }
  }
  if (jsonByteLength(out) <= BYTE_BUDGETS.trip) return out;

  // Step 3: Thin overall polyline while preserving start and end
  while (jsonByteLength(out) > BYTE_BUDGETS.trip && out.poly.length > 12) {
    const next: typeof out.poly = [];
    for (let i = 0; i < out.poly.length; i += 2) {
      next.push(out.poly[i]!);
    }
    const last = out.poly[out.poly.length - 1]!;
    if (next[next.length - 1] !== last) next.push(last);
    out.poly = next;
  }
  if (jsonByteLength(out) <= BYTE_BUDGETS.trip) return out;

  // Step 4: Drop intermediate stop names if still over budget
  for (const leg of out.legs) {
    if (leg.stops.length > 2) {
      leg.stops = [leg.stops[leg.stops.length - 1]!];
    }
  }
  if (jsonByteLength(out) <= BYTE_BUDGETS.trip) return out;

  // Step 5: Drop turns and extra tiles beyond overview if still over budget
  for (const leg of out.legs) {
    if (leg.turns.length > 2) {
      leg.turns = [leg.turns[0]!, leg.turns[leg.turns.length - 1]!];
    }
  }
  while (jsonByteLength(out) > BYTE_BUDGETS.trip && out.tiles.length > 1) {
    out.tiles.pop();
  }

  return out;
}
