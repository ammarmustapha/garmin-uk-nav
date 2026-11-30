import { getLineColor } from '../colors.js';
import { douglasPeucker, round5 } from '../geo.js';
import type { Coord, PlanMode, TransitMode, WalkTurn } from '../types.js';
import { formatHHMM, type PlannedRouteCandidate } from './tfl.js';

interface OsrmResponse {
  code?: string;
  routes?: Array<{
    duration?: number;
    distance?: number;
    geometry?: {
      type?: string;
      coordinates?: Array<[number, number]>;
    };
    legs?: Array<{
      steps?: Array<{
        distance?: number;
        name?: string;
        maneuver?: {
          type?: string;
          modifier?: string;
          location?: [number, number];
        };
      }>;
    }>;
  }>;
}

function formatOsrmInstruction(step: {
  name?: string;
  maneuver?: { type?: string; modifier?: string };
}): string {
  const type = step.maneuver?.type ?? 'continue';
  const mod = step.maneuver?.modifier ? `${step.maneuver.modifier} ` : '';
  const road = step.name ? `onto ${step.name}` : '';
  if (type === 'depart') return `Head ${mod}${road}`.trim();
  if (type === 'arrive') return 'Arrive at destination';
  return `${type[0]!.toUpperCase()}${type.slice(1)} ${mod}${road}`.trim();
}

export async function planOsrmRoute(
  fromCoord: Coord,
  fromLabel: string,
  toCoord: Coord,
  toLabel: string,
  mode: PlanMode,
  fetchImpl: typeof fetch = fetch,
): Promise<PlannedRouteCandidate[]> {
  const profile = mode === 'cycle' ? 'bike' : 'foot';
  const url = `https://router.project-osrm.org/route/v1/${profile}/${round5(fromCoord[1])},${round5(fromCoord[0])};${round5(toCoord[1])},${round5(toCoord[0])}?overview=full&geometries=geojson&steps=true`;

  const res = await fetchImpl(url, { signal: AbortSignal.timeout(8000) });
  if (!res.ok) return [];

  const data = (await res.json()) as OsrmResponse;
  const route = data.routes?.[0];
  if (!route) return [];

  const sec = Math.max(60, Math.round(route.duration ?? 60));
  const mins = Math.max(1, Math.round(sec / 60));
  const dist = Math.max(0, Math.round(route.distance ?? 0));
  const now = new Date();
  const eta = new Date(now.getTime() + sec * 1000);

  const m: TransitMode = mode === 'cycle' ? 'cycle' : 'walk';
  const ln = m === 'cycle' ? 'Cycle' : 'Walk';
  const c = getLineColor(ln, m);

  const rawCoords: Coord[] = (route.geometry?.coordinates ?? []).map(([lon, lat]) => [
    round5(lat),
    round5(lon),
  ]);
  const poly = rawCoords.length >= 2 ? douglasPeucker(rawCoords, 15, 48) : [fromCoord, toCoord];

  const turns: WalkTurn[] = (route.legs?.[0]?.steps ?? [])
    .filter((s) => Array.isArray(s.maneuver?.location) && s.maneuver!.location!.length >= 2)
    .slice(0, 12)
    .map((s) => {
      const [lon, lat] = s.maneuver!.location!;
      return [
        round5(lat),
        round5(lon),
        formatOsrmInstruction(s),
        Math.max(0, Math.round(s.distance ?? 0)),
      ];
    });

  return [
    {
      from: fromLabel,
      to: toLabel,
      mins,
      dep: formatHHMM(undefined, now),
      eta: formatHHMM(undefined, eta),
      walkM: m === 'walk' ? dist : 0,
      disr: null,
      legs: [
        {
          m,
          ln,
          c,
          mins,
          dist,
          from: fromLabel,
          to: toLabel,
          dep: formatHHMM(undefined, now),
          arr: formatHHMM(undefined, eta),
          dir: turns[0]?.[2] || `${ln} to ${toLabel}`,
          plat: '',
          stops: [],
          turns,
        },
      ],
      legGeos: [
        {
          m,
          c,
          poly,
          start: poly[0] ?? fromCoord,
          end: poly[poly.length - 1] ?? toCoord,
          fromName: fromLabel,
          toName: toLabel,
        },
      ],
    },
  ];
}
