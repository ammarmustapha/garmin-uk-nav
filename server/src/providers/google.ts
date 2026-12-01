import { getLineColor } from '../colors.js';
import { decodeGooglePolyline, douglasPeucker, round5 } from '../geo.js';
import { collapseStraight, googleTurn, withArrival } from '../turns.js';
import type { Coord, PlanMode, StoredLegGeo, TransitMode, TripLeg, WalkTurn } from '../types.js';
import { formatHHMM, type PlannedRouteCandidate } from './tfl.js';

interface GoogleRoutesResponse {
  routes?: Array<{
    duration?: string;
    distanceMeters?: number;
    polyline?: { encodedPolyline?: string };
    legs?: Array<{
      duration?: string;
      distanceMeters?: number;
      startLocation?: { latLng?: { latitude?: number; longitude?: number } };
      endLocation?: { latLng?: { latitude?: number; longitude?: number } };
      steps?: Array<{
        distanceMeters?: number;
        staticDuration?: string;
        travelMode?: string;
        polyline?: { encodedPolyline?: string };
        startLocation?: { latLng?: { latitude?: number; longitude?: number } };
        endLocation?: { latLng?: { latitude?: number; longitude?: number } };
        navigationInstruction?: { instructions?: string; maneuver?: string };
        transitDetails?: {
          headsign?: string;
          stopCount?: number;
          stopDetails?: {
            departureStop?: { name?: string };
            arrivalStop?: { name?: string };
            departureTime?: string;
            arrivalTime?: string;
          };
          transitLine?: {
            name?: string;
            nameShort?: string;
            color?: string;
            vehicle?: { type?: string };
          };
        };
      }>;
    }>;
  }>;
}

function parseSeconds(dur: string | undefined): number {
  if (!dur) return 0;
  const m = dur.match(/^(\d+(?:\.\d+)?)s$/);
  return m ? Math.round(Number.parseFloat(m[1]!)) : 0;
}

function mapGoogleVehicleType(vehicleType: string | undefined, lineName: string): TransitMode {
  const lower = lineName.toLowerCase();
  if (lower.includes('elizabeth')) return 'elizabeth';
  if (lower.includes('overground')) return 'overground';
  if (lower.includes('dlr')) return 'dlr';
  const vt = (vehicleType ?? '').toUpperCase();
  if (vt === 'SUBWAY' || vt === 'METRO_RAIL') return 'tube';
  if (vt === 'BUS' || vt === 'INTERCITY_BUS' || vt === 'TROLLEYBUS') return 'bus';
  if (vt === 'TRAM' || vt === 'LIGHT_RAIL') return 'tram';
  if (vt === 'HEAVY_RAIL' || vt === 'COMMUTER_TRAIN' || vt === 'HIGH_SPEED_TRAIN' || vt === 'RAIL') {
    return 'rail';
  }
  return 'rail';
}

export async function planGoogleRoutes(
  fromCoord: Coord,
  fromLabel: string,
  toCoord: Coord,
  toLabel: string,
  mode: PlanMode,
  apiKey: string,
  fetchImpl: typeof fetch = fetch,
): Promise<PlannedRouteCandidate[]> {
  if (!apiKey) return [];

  const travelMode = mode === 'walk' ? 'WALK' : mode === 'cycle' ? 'BICYCLE' : 'TRANSIT';

  const body = {
    origin: { location: { latLng: { latitude: fromCoord[0], longitude: fromCoord[1] } } },
    destination: { location: { latLng: { latitude: toCoord[0], longitude: toCoord[1] } } },
    travelMode,
    computeAlternativeRoutes: true,
    languageCode: 'en-GB',
    units: 'METRIC',
  };

  const res = await fetchImpl('https://routes.googleapis.com/directions/v2:computeRoutes', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'X-Goog-Api-Key': apiKey,
      'X-Goog-FieldMask':
        'routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline,routes.legs.duration,routes.legs.distanceMeters,routes.legs.steps',
    },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(9000),
  });

  if (!res.ok) return [];
  const data = (await res.json()) as GoogleRoutesResponse;
  const routes = (data.routes ?? []).slice(0, 3);
  const now = new Date();
  const candidates: PlannedRouteCandidate[] = [];

  for (const r of routes) {
    const totalSec = parseSeconds(r.duration);
    const totalMins = Math.max(1, Math.round(totalSec / 60));
    const etaDate = new Date(now.getTime() + totalSec * 1000);

    const legs: TripLeg[] = [];
    const legGeos: StoredLegGeo[] = [];
    const legSecs: number[] = [];
    let walkM = 0;
    let cursorMs = now.getTime();

    const steps = r.legs?.flatMap((l) => l.steps ?? []) ?? [];
    for (const st of steps) {
      const dist = Math.max(0, Math.round(st.distanceMeters ?? 0));
      const sec = parseSeconds(st.staticDuration);
      const mins = Math.max(1, Math.round(sec / 60));
      const encoded = st.polyline?.encodedPolyline;
      const poly = encoded ? douglasPeucker(decodeGooglePolyline(encoded), 15, 36) : [];

      if (st.transitDetails) {
        const td = st.transitDetails;
        const ln = (td.transitLine?.nameShort || td.transitLine?.name || 'Transit').trim();
        const m = mapGoogleVehicleType(td.transitLine?.vehicle?.type, ln);
        const c = getLineColor(ln, m, td.transitLine?.color);
        const legFrom = td.stopDetails?.departureStop?.name || fromLabel;
        const legTo = td.stopDetails?.arrivalStop?.name || toLabel;
        const depDate = new Date(cursorMs);
        const arrDate = new Date(cursorMs + sec * 1000);
        const depIso = td.stopDetails?.departureTime;
        const arrIso = td.stopDetails?.arrivalTime;
        if (arrIso && !Number.isNaN(new Date(arrIso).getTime())) {
          cursorMs = new Date(arrIso).getTime();
        } else {
          cursorMs += sec * 1000;
        }

        legs.push({
          m,
          ln,
          c,
          mins,
          dist,
          from: legFrom,
          to: legTo,
          dep: formatHHMM(depIso, depDate),
          arr: formatHHMM(arrIso, arrDate),
          dir: td.headsign || legTo,
          plat: '',
          stops: td.stopDetails?.arrivalStop?.name ? [td.stopDetails.arrivalStop.name] : [],
          turns: [],
        });
        legSecs.push(sec);

        legGeos.push({
          m,
          c,
          poly,
          start: poly[0],
          end: poly[poly.length - 1],
          fromName: legFrom,
          toName: legTo,
        });
      } else {
        const m: TransitMode = st.travelMode === 'BICYCLE' ? 'cycle' : 'walk';
        if (m === 'walk') walkM += dist;
        const c = getLineColor(m === 'cycle' ? 'Cycle' : 'Walk', m);
        const inst = st.navigationInstruction?.instructions || (m === 'cycle' ? 'Cycle' : 'Walk');
        const startLat = st.startLocation?.latLng?.latitude;
        const startLon = st.startLocation?.latLng?.longitude;
        const gt = googleTurn(st.navigationInstruction?.maneuver);
        const turns: WalkTurn[] =
          typeof startLat === 'number' && typeof startLon === 'number'
            ? [[round5(startLat), round5(startLon), inst, dist, gt.typ, gt.mod, '']]
            : [];
        const stepDepDate = new Date(cursorMs);
        cursorMs += sec * 1000;
        const stepArrDate = new Date(cursorMs);

        // Merge consecutive walk/cycle steps into one leg for watch readability
        const prev = legs[legs.length - 1];
        const prevGeo = legGeos[legGeos.length - 1];
        if (prev && prevGeo && prev.m === m) {
          const totalLegSec = (legSecs[legSecs.length - 1] ?? 0) + sec;
          legSecs[legSecs.length - 1] = totalLegSec;
          prev.mins = Math.max(1, Math.round(totalLegSec / 60));
          prev.dist += dist;
          prev.arr = formatHHMM(undefined, stepArrDate);
          prev.turns.push(...turns);
          prevGeo.poly.push(...poly);
          if (poly[poly.length - 1]) prevGeo.end = poly[poly.length - 1];
        } else {
          legs.push({
            m,
            ln: m === 'cycle' ? 'Cycle' : 'Walk',
            c,
            mins,
            dist,
            from: legs.length === 0 ? fromLabel : legs[legs.length - 1]!.to,
            to: toLabel,
            dep: formatHHMM(undefined, stepDepDate),
            arr: formatHHMM(undefined, stepArrDate),
            dir: inst,
            plat: '',
            stops: [],
            turns,
          });
          legSecs.push(sec);
          legGeos.push({
            m,
            c,
            poly: poly.length > 0 ? poly : [fromCoord, toCoord],
            start: poly[0] ?? fromCoord,
            end: poly[poly.length - 1] ?? toCoord,
            fromName: legs.length === 1 ? fromLabel : legs[legs.length - 2]!.to,
            toName: toLabel,
          });
        }
      }
    }

    // Fix intermediate walk/cycle leg destinations and normalize their turns (collapseStraight + arrival).
    for (let i = 0; i < legs.length; i++) {
      const leg = legs[i]!;
      const lg = legGeos[i]!;
      if (leg.m === 'walk' || leg.m === 'cycle') {
        if (i + 1 < legs.length && legs[i + 1]!.from) {
          leg.to = legs[i + 1]!.from;
          lg.toName = leg.to;
        }
        const collapsed = collapseStraight(leg.turns);
        const trimmed =
          collapsed.length > 14
            ? [...collapsed.slice(0, 13), collapsed[collapsed.length - 1]!]
            : collapsed;
        leg.turns = withArrival(trimmed, lg.end, leg.to);
      }
    }

    if (legs.length === 0) continue;

    candidates.push({
      from: fromLabel,
      to: toLabel,
      mins: totalMins,
      dep: formatHHMM(undefined, now),
      eta: formatHHMM(undefined, etaDate),
      walkM,
      disr: null,
      legs,
      legGeos,
    });
  }

  return candidates;
}
