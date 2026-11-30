# Garmin UK Nav — Shared API Contract (`server/` ↔ `watch/`)

All watch endpoints return **compact UTF-8 JSON** strictly within the Garmin Connect IQ memory budget (**≤ 8 KB per JSON response**). Coordinates are `[lat, lon]` rounded to 5 decimal places (~1.1 m).

## Authentication
- All `/api/*` endpoints (except `/api/health` and PWA static assets `/`, `/sw.js`, `/manifest.webmanifest`) require authentication when `WATCH_API_TOKEN` is set.
- JSON requests accept either `X-Api-Key: <token>` header or `?k=<token>` query param.
- `/api/map-tile` accepts either `?t=<hmac>` (HMAC-SHA256 hex prefix of `tripId:tileId:w:h:colors` using `WATCH_API_TOKEN`, valid without leaking the raw token) OR `X-Api-Key` / `?k=<token>`.
- Fail closed: missing/invalid token returns `401 {"err":"unauthorized"}`.

## Endpoints

### `GET /api/health`
Public health check (no auth):
```json
{ "ok": true, "service": "garmin-uk-nav", "version": "0.1.0" }
```

### `GET /api/home?lat=<f>&lon=<f>` (Budget: ≤ 3 KB)
Returns saved favourites and the currently queued "Send to Watch" trip (if any).
```json
{
  "favs": [
    { "id": "home", "n": "Home", "q": "SW1A 1AA", "lat": 51.50101, "lon": -0.14159 }
  ],
  "queued": {
    "id": "trp_abc123",
    "to": "King's Cross",
    "mins": 28,
    "eta": "14:22",
    "sum": "Victoria • 6 stops",
    "at": 1732968000
  }
}
```
`queued` is `null` if none is queued.

### `GET /api/nearby?lat=<f>&lon=<f>` (Budget: ≤ 6 KB)
Returns up to 6 nearest UK/London transit stops with up to 3 live departures each.
```json
{
  "stops": [
    {
      "id": "940GZZLUOXC",
      "n": "Oxford Circus",
      "m": "tube",
      "dist": 140,
      "deps": [
        { "ln": "Victoria", "c": "0098D4", "dir": "Brixton", "min": 2, "plat": "SB 6" }
      ]
    }
  ]
}
```
Modes `m`: `"tube"`, `"elizabeth"`, `"overground"`, `"dlr"`, `"bus"`, `"rail"`, `"tram"`, `"walk"`.

### `GET /api/plan?from=<lat,lon|query>&to=<lat,lon|query>&mode=transit|walk|cycle[&near=<lat,lon>]` (Budget: ≤ 4 KB)
Plans a UK journey (TfL Unified API for London/TfL + Google Routes API v2 or OSRM fallback for UK-wide), caches the full trimmed trip server-side for 30 min, and returns up to 3 options.

**Place lookup near the caller.** When one end is a `lat,lon` (the watch always sends its position as `from`), the text end is resolved near that point: a TfL station (StopPoint search, tube/rail/DLR/Overground/Elizabeth/tram) within 50 km wins, then an OpenStreetMap place within 50 km, then a TfL bus stop within 50 km. A nearby street or bus stop whose name only *contains* the query (e.g. "Leeds Road" for "Leeds") is used only if nothing UK-wide matches. Only if nothing is near does the lookup fall back to UK-wide OpenStreetMap. Postcodes always go to postcodes.io. When both ends are text, pass `near=<lat,lon>` to get the same bias. Example: from Oxford Circus, `to=Kings Cross` resolves to King's Cross & St Pancras International, not the Kings Cross hamlet in Buckinghamshire.

```json
{
  "to": "King's Cross St. Pancras",
  "opts": [
    {
      "id": "trp_abc123",
      "mins": 24,
      "eta": "14:18",
      "walkM": 420,
      "legs": [
        { "m": "walk", "ln": "Walk", "c": "8E9AAF" },
        { "m": "tube", "ln": "Victoria", "c": "0098D4" }
      ],
      "disr": false
    }
  ]
}
```

### `GET /api/trip/:id?w=454&h=454&colors=64` (Budget: ≤ 8 KB)
Returns the full watch-ready compact itinerary, walking waypoints, simplified route polyline, and signed offline map tile descriptors.
```json
{
  "id": "trp_abc123",
  "from": "Current location",
  "to": "King's Cross St. Pancras",
  "mins": 24,
  "eta": "14:18",
  "dep": "13:54",
  "disr": null,
  "legs": [
    {
      "m": "walk",
      "ln": "Walk",
      "c": "8E9AAF",
      "mins": 5,
      "dist": 380,
      "from": "Current location",
      "to": "Oxford Circus",
      "dep": "13:54",
      "arr": "13:59",
      "dir": "Head north on Regent St",
      "plat": "",
      "stops": [],
      "turns": [
        [51.51420, -0.14190, "Left onto Oxford St", 180],
        [51.51522, -0.14185, "Enter Oxford Circus", 200]
      ]
    },
    {
      "m": "tube",
      "ln": "Victoria",
      "c": "0098D4",
      "mins": 8,
      "dist": 2900,
      "from": "Oxford Circus",
      "to": "King's Cross St. Pancras",
      "dep": "14:01",
      "arr": "14:09",
      "dir": "Walthamstow Central",
      "plat": "Northbound",
      "stops": ["Warren Street", "Euston", "King's Cross St. Pancras"],
      "turns": []
    }
  ],
  "poly": [[51.51420, -0.14190], [51.51522, -0.14185], [51.53080, -0.12380]],
  "tiles": [
    {
      "id": "ov",
      "lbl": "Overview",
      "leg": -1,
      "bbox": [51.51000, -0.15000, 51.53500, -0.11500],
      "url": "/api/map-tile?tripId=trp_abc123&tileId=ov&w=454&h=454&colors=64&t=<hmac>"
    }
  ]
}
```
- `bbox` is `[minLat, minLon, maxLat, maxLon]` representing the exact Web Mercator bounds of the `w × h` PNG returned by `url`.
- The watch projects any GPS `(lat, lon)` onto pixel `(x, y)` using standard Web Mercator `mercY(lat) = ln(tan(pi/4 + lat*pi/360))`:
  - `x = (lon - minLon) / (maxLon - minLon) * w`
  - `y = (mercY(maxLat) - mercY(lat)) / (mercY(maxLat) - mercY(minLat)) * h`
- Maximum 5 tiles per trip (`ov` overview + up to 4 zoomed segment tiles for start/walking/interchange/destination).

### `GET /api/map-tile?tripId=<id>&tileId=<tileId>&w=454&h=454&colors=64&t=<hmac>` (Budget: ≤ 35 KB PNG)
- Returns `Content-Type: image/png` directly (no redirect, no extra bytes).
- Renders OpenStreetMap raster tiles (styled to AMOLED dark mode server-side, or a custom `MAP_TILE_URL_TEMPLATE`) cached locally in `${DATA_DIR}/tiles/osm/`, composites to `w × h` with round-watch corner masking, draws the route polyline (official line hex colours) + start/change/end markers via SVG overlay, and quantizes to `colors` (default `64`, clamped `16..128`).

### PWA Management Endpoints
- `GET /api/favourites` — list favourites
- `POST /api/favourites` — `{ "n": "Home", "q": "SW1A 1AA", "lat": 51.501, "lon": -0.141 }` (auto-geocodes if `lat`/`lon` omitted; add `"near": "lat,lon"` to resolve the query near that point)
- `DELETE /api/favourites/:id` — remove favourite
- `POST /api/queue` — `{ "from": "lat,lon or query", "to": "query or lat,lon", "mode": "transit", "near": "lat,lon (optional)" }` — plans the trip (same near-caller place lookup as `/api/plan`) and sets it as the watch's `queued` trip.
- `DELETE /api/queue` — clears the queued trip.
- `GET /share?title=&text=&url=` — Web Share Target handler on the PWA that extracts a place/postcode/Google Maps or Citymapper share URL and pre-fills "Send to Watch".
