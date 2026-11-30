export type TransitMode =
  | 'tube'
  | 'elizabeth'
  | 'overground'
  | 'dlr'
  | 'bus'
  | 'rail'
  | 'tram'
  | 'walk'
  | 'cycle';

export type PlanMode = 'transit' | 'walk' | 'cycle';

export type Coord = [lat: number, lon: number];

export type BBox = [minLat: number, minLon: number, maxLat: number, maxLon: number];

export interface Favourite {
  id: string;
  n: string;
  q: string;
  lat: number;
  lon: number;
}

export interface QueuedTripSummary {
  id: string;
  to: string;
  mins: number;
  eta: string;
  sum: string;
  at: number;
}

export interface HomeResponse {
  favs: Favourite[];
  queued: QueuedTripSummary | null;
}

export interface Departure {
  ln: string;
  c: string;
  dir: string;
  min: number;
  plat: string;
}

export interface NearbyStop {
  id: string;
  n: string;
  m: TransitMode;
  dist: number;
  deps: Departure[];
}

export interface NearbyResponse {
  stops: NearbyStop[];
}

export interface PlanLegSummary {
  m: TransitMode;
  ln: string;
  c: string;
}

export interface PlanOption {
  id: string;
  mins: number;
  eta: string;
  walkM: number;
  legs: PlanLegSummary[];
  disr: boolean;
}

export interface PlanResponse {
  to: string;
  opts: PlanOption[];
}

export type WalkTurn = [lat: number, lon: number, instruction: string, distM: number];

export interface TripLeg {
  m: TransitMode;
  ln: string;
  c: string;
  mins: number;
  dist: number;
  from: string;
  to: string;
  dep: string;
  arr: string;
  dir: string;
  plat: string;
  stops: string[];
  turns: WalkTurn[];
}

export interface TileDescriptor {
  id: string;
  lbl: string;
  leg: number;
  bbox: BBox;
  url: string;
}

export interface TripResponse {
  id: string;
  from: string;
  to: string;
  mins: number;
  eta: string;
  dep: string;
  disr: string | null;
  legs: TripLeg[];
  poly: Coord[];
  tiles: TileDescriptor[];
}

/** Internal rich leg polyline/marker metadata cached server-side for high-quality map tile rendering */
export interface StoredLegGeo {
  m: TransitMode;
  c: string;
  poly: Coord[];
  start?: Coord;
  end?: Coord;
  fromName: string;
  toName: string;
}

export interface StoredTileTarget {
  id: string;
  lbl: string;
  leg: number;
  points: Coord[];
}

export interface StoredTrip {
  trip: Omit<TripResponse, 'tiles'>;
  legGeos: StoredLegGeo[];
  tileTargets: StoredTileTarget[];
  summary: string;
}
