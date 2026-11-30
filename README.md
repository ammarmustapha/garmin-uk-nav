# Garmin UK Transit Nav (Venu 3 & Forerunner)

A watch-first **Citymapper-style UK transit & offline visual navigation app** for Garmin **Venu 3 / Venu 3S** and **Forerunner** watches (`fr165`, `fr255`, `fr265`, `fr570`, `fr955`, `fr965`, `fr970`), paired with a tiny HTTPS backend and mobile "Send to Watch" PWA.

## Features
- **Start directly on your watch:** Saved Places (Home, Work, favourites), Nearby UK/London live departures, on-watch Search (`TextPicker`), or pick up a trip queued from your phone.
- **Citymapper-style Journey View:** Official UK transit line colour badges, live countdowns, direction/platform, stop counts, alighting stop, and walking turns.
- **Live Visual Map View:** Dark-mode map tiles pre-rendered with coloured route polylines and overlaid natively with your live GPS blue dot, heading tick, distance-to-next-turn pill, and vibration alerts (`100m` / `25m`).
- **One-Tap Offline Mode (Underground & Airplane Mode):** Downloads the full itinerary, polyline, and 3–6 route map tiles into watch flash storage (`Application.Storage`). Keeps tracking GPS above ground and lets you step through stops underground.
- **Mobile "Send to Watch" PWA:** Dark-mode mobile web page with Android **Web Share Target** so you can share any place from Google Maps or Citymapper straight to your watch.
- **Multi-Watch Support:** Same Monkey C codebase works on touch + 2-button watches (Venu 3) and 5-button watches (Forerunner AMOLED & MIP), adapting screen size (`260×260` through `454×454`) automatically.

---

## Architecture

```
Garmin Watch (Monkey C) <--BT/Garmin Connect--> HTTPS Backend (Node + sharp) --> TfL Unified API (free)
                                                       ^                     --> Google Routes v2 (optional UK-wide)
Mobile Browser / PWA (Send to Watch) ------------------+                     --> OpenStreetMap dark tiles (cached)
```

- **London & TfL coverage:** Works out of the box with **£0 / zero API keys** using the free **TfL Unified API** + **Postcodes.io** + **OpenStreetMap** tiles (auto-styled to AMOLED dark mode server-side).
- **Rest of UK (National Rail & regional buses):** Add an optional `GOOGLE_MAPS_API_KEY` (Google Routes API v2 free monthly tier covers single-user usage easily).

---

## Option A: Self-Host with Docker / Coolify (Default)

This repo includes `docker-compose.coolify.yml` + `Dockerfile.tailscale` + `tailscale/serve.json` for 24/7 zero-cost self-hosting with automatic Tailscale Funnel HTTPS and local disk caching (`/data`).

1. Create a Coolify Docker Compose stack pointing at `docker-compose.coolify.yml`.
2. Set environment variables in Coolify:
   - `WATCH_API_TOKEN` — generate a strong random secret (`openssl rand -hex 24`)
   - `TS_AUTHKEY` — reusable Tailscale auth key (for the Tailscale Funnel sidecar)
   - `PUBLIC_BASE_URL` — e.g. `https://uknav.tailededb2.ts.net`
   - `TFL_APP_KEY` *(optional)* — free TfL API key for higher rate limits
   - `GOOGLE_MAPS_API_KEY` *(optional)* — enables UK-wide National Rail & regional bus routing outside London
3. Deploy and verify `GET https://<your-host>/api/health` returns `{"ok":true,...}`.

---

## Option B: Fork & Deploy to Vercel (Easy Setup for Friends)

If you forked this repo and want a quick hosted backend on **Vercel**:

1. **Fork** this repository on GitHub.
2. Go to [vercel.com/new](https://vercel.com/new) → import your fork → set **Root Directory** to `server`.
3. Add Environment Variables in Vercel:
   - `WATCH_API_TOKEN` — any strong secret you choose (`openssl rand -hex 24`)
   - `PUBLIC_BASE_URL` — your Vercel URL, e.g. `https://garmin-uk-nav.vercel.app`
   - *(Optional, recommended on Vercel for persistent favourites across cold starts)* `UPSTASH_REDIS_REST_URL` and `UPSTASH_REDIS_REST_TOKEN` (free tier)
   - *(Optional)* `TFL_APP_KEY` and `GOOGLE_MAPS_API_KEY`
4. Click **Deploy**.
5. Open `https://<your-vercel-url>/` on your phone → enter your `WATCH_API_TOKEN` in Settings → add your Home/Work favourites → install to Home Screen as a PWA.

---

## Build & Sideload the Garmin Watch App

### 1. Install Garmin Connect IQ SDK (One-Time)
- **macOS / Windows / Linux GUI:** Download the [Connect IQ SDK Manager](https://developer.garmin.com/connect-iq/sdk/), sign in with a free Garmin account, install **SDK 9.3.0** (or ≥ 7.4.3), and download your watch device profile (e.g. `venu3`, `fr265`, `fr965`).
- **Linux CLI (headless):**
  ```bash
  # Install connect-iq-sdk-manager (https://github.com/lindell/connect-iq-sdk-manager-cli)
  connect-iq-sdk-manager agreement accept
  connect-iq-sdk-manager login
  connect-iq-sdk-manager sdk download 9.3.0
  connect-iq-sdk-manager sdk set 9.3.0
  connect-iq-sdk-manager device download -d venu3 -d fr265 -d fr965
  ```

### 2. Generate Your Developer Signing Key (One-Time, Never Commit)
```bash
mkdir -p ~/.config/garmin-ciq && chmod 700 ~/.config/garmin-ciq
openssl genrsa -out ~/.config/garmin-ciq/developer_key.pem 4096
openssl pkcs8 -topk8 -inform PEM -outform DER \
  -in ~/.config/garmin-ciq/developer_key.pem \
  -out ~/.config/garmin-ciq/developer_key.der -nocrypt
chmod 400 ~/.config/garmin-ciq/developer_key.*
```

### 3. Compile for Your Watch
Point the build at your own backend URL & token via environment variables (leaves git clean, no secrets committed):
```bash
cd watch
WATCH_BASE_URL="https://your-backend-url" \
WATCH_API_TOKEN="your-secret-token" \
./build.sh venu3
# Or for a Forerunner:
# ./build.sh fr265 fr965
```

### 4. Sideload onto Your Watch via USB
- Plug your Garmin watch into your computer over USB.
- Copy `watch/bin/uknav-<device>.prg` into the watch's `GARMIN/APPS/` folder (or on Linux run `./sideload.sh bin/uknav-venu3.prg`).
- Unplug the watch — it will verify and install **UK Transit Nav** in your Apps list.

---

## Watch Controls
| Action | Venu 3 (Touch + 2 Buttons) | Forerunner (5 Buttons) |
|---|---|---|
| Scroll legs / stops / map tiles | Swipe up/down | Up / Down buttons |
| Open Map / Select | Tap / Top button | Start (top-right) button |
| Trip Actions (Save Offline, Refresh) | Long-press / Menu | Hold Up (Menu) |
| Back | Bottom button / Swipe right | Back (bottom-right) |

---

## Local Development & Tests
```bash
cd server
env -u NODE_ENV pnpm install
env -u NODE_ENV pnpm test
env -u NODE_ENV pnpm typecheck
```
