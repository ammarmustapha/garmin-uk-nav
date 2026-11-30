import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import type { Favourite, QueuedTripSummary, StoredTrip } from './types.js';
import { round5 } from './geo.js';
import { resolveWritableDataDir } from './config.js';

export interface Store {
  readonly backend: 'sqlite' | 'upstash';
  listFavourites(): Promise<Favourite[]>;
  addFavourite(input: { id?: string; n: string; q: string; lat: number; lon: number }): Promise<Favourite>;
  deleteFavourite(id: string): Promise<boolean>;
  saveTrip(id: string, data: StoredTrip, ttlSeconds?: number): Promise<void>;
  getTrip(id: string): Promise<StoredTrip | null>;
  pruneExpiredTrips(): Promise<void>;
  getQueuedTrip(): Promise<QueuedTripSummary | null>;
  setQueuedTrip(summary: QueuedTripSummary): Promise<void>;
  clearQueuedTrip(): Promise<void>;
  close(): void;
}

// 3 hours: long enough to navigate a planned trip end to end (nav tiles and reroutes read it).
const DEFAULT_TRIP_TTL_SECONDS = 3 * 60 * 60;

function makeFavourite(input: { id?: string; n: string; q: string; lat: number; lon: number }): Favourite {
  const slug = input.n
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 16);
  const id =
    input.id?.trim() ||
    (slug ? `${slug}_${crypto.randomBytes(2).toString('hex')}` : `fav_${crypto.randomBytes(3).toString('hex')}`);
  return {
    id,
    n: input.n.trim().slice(0, 32),
    q: input.q.trim().slice(0, 64),
    lat: round5(input.lat),
    lon: round5(input.lon),
  };
}

export function createSqliteStore(preferredDataDir: string): Store {
  const dataDir = resolveWritableDataDir(preferredDataDir);
  fs.mkdirSync(dataDir, { recursive: true });
  const dbPath = path.join(dataDir, 'uknav.sqlite');
  const db = new DatabaseSync(dbPath);

  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;

    CREATE TABLE IF NOT EXISTS favourites (
      id TEXT PRIMARY KEY,
      n TEXT NOT NULL,
      q TEXT NOT NULL,
      lat REAL NOT NULL,
      lon REAL NOT NULL,
      created_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS trips (
      id TEXT PRIMARY KEY,
      data_json TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      expires_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS queued_trip (
      singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
      trip_id TEXT NOT NULL,
      summary_json TEXT NOT NULL,
      queued_at INTEGER NOT NULL
    );
  `);

  const listFavStmt = db.prepare(
    'SELECT id, n, q, lat, lon FROM favourites ORDER BY created_at ASC',
  );
  const insertFavStmt = db.prepare(
    'INSERT OR REPLACE INTO favourites (id, n, q, lat, lon, created_at) VALUES (?, ?, ?, ?, ?, ?)',
  );
  const deleteFavStmt = db.prepare('DELETE FROM favourites WHERE id = ?');

  const upsertTripStmt = db.prepare(
    'INSERT OR REPLACE INTO trips (id, data_json, created_at, expires_at) VALUES (?, ?, ?, ?)',
  );
  const getTripStmt = db.prepare(
    'SELECT data_json, expires_at FROM trips WHERE id = ?',
  );
  const pruneTripsStmt = db.prepare('DELETE FROM trips WHERE expires_at < ?');

  const getQueueStmt = db.prepare(
    'SELECT summary_json FROM queued_trip WHERE singleton = 1',
  );
  const setQueueStmt = db.prepare(
    'INSERT OR REPLACE INTO queued_trip (singleton, trip_id, summary_json, queued_at) VALUES (1, ?, ?, ?)',
  );
  const clearQueueStmt = db.prepare('DELETE FROM queued_trip WHERE singleton = 1');

  const nowSec = () => Math.floor(Date.now() / 1000);

  return {
    backend: 'sqlite',

    async listFavourites(): Promise<Favourite[]> {
      const rows = listFavStmt.all() as Array<{
        id: string;
        n: string;
        q: string;
        lat: number;
        lon: number;
      }>;
      return rows.map((r) => ({
        id: r.id,
        n: r.n,
        q: r.q,
        lat: round5(r.lat),
        lon: round5(r.lon),
      }));
    },

    async addFavourite(input): Promise<Favourite> {
      const fav = makeFavourite(input);
      insertFavStmt.run(fav.id, fav.n, fav.q, fav.lat, fav.lon, nowSec());
      return fav;
    },

    async deleteFavourite(id: string): Promise<boolean> {
      const res = deleteFavStmt.run(id);
      return Number(res.changes ?? 0) > 0;
    },

    async saveTrip(id: string, data: StoredTrip, ttlSeconds = DEFAULT_TRIP_TTL_SECONDS): Promise<void> {
      const now = nowSec();
      upsertTripStmt.run(id, JSON.stringify(data), now, now + ttlSeconds);
    },

    async getTrip(id: string): Promise<StoredTrip | null> {
      const row = getTripStmt.get(id) as { data_json: string; expires_at: number } | undefined;
      if (!row) return null;
      if (row.expires_at < nowSec()) {
        return null;
      }
      try {
        return JSON.parse(row.data_json) as StoredTrip;
      } catch {
        return null;
      }
    },

    async pruneExpiredTrips(): Promise<void> {
      pruneTripsStmt.run(nowSec());
    },

    async getQueuedTrip(): Promise<QueuedTripSummary | null> {
      const row = getQueueStmt.get() as { summary_json: string } | undefined;
      if (!row) return null;
      try {
        return JSON.parse(row.summary_json) as QueuedTripSummary;
      } catch {
        return null;
      }
    },

    async setQueuedTrip(summary: QueuedTripSummary): Promise<void> {
      setQueueStmt.run(summary.id, JSON.stringify(summary), summary.at);
    },

    async clearQueuedTrip(): Promise<void> {
      clearQueueStmt.run();
    },

    close(): void {
      db.close();
    },
  };
}

/**
 * Optional Upstash Redis REST backend for Vercel forks (zero extra npm dependencies).
 * Activated only when both UPSTASH_REDIS_REST_URL and UPSTASH_REDIS_REST_TOKEN are set.
 */
export function createUpstashStore(
  restUrl: string,
  restToken: string,
  fetchImpl: typeof fetch = fetch,
): Store {
  const baseUrl = restUrl.replace(/\/+$/, '');
  const FAVS_KEY = 'uknav:favs';
  const QUEUED_KEY = 'uknav:queued';
  const tripKey = (id: string) => `uknav:trip:${id}`;

  async function cmd<T = unknown>(args: Array<string | number>): Promise<T> {
    const res = await fetchImpl(baseUrl, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${restToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(args),
    });
    if (!res.ok) {
      throw new Error(`Upstash Redis error: HTTP ${res.status}`);
    }
    const json = (await res.json()) as { result?: T; error?: string };
    if (json.error) {
      throw new Error(`Upstash Redis error: ${json.error}`);
    }
    return json.result as T;
  }

  return {
    backend: 'upstash',

    async listFavourites(): Promise<Favourite[]> {
      const raw = await cmd<string[] | Record<string, string> | null>(['HGETALL', FAVS_KEY]);
      if (!raw) return [];
      const entries: string[] = Array.isArray(raw)
        ? raw.filter((_, idx) => idx % 2 === 1)
        : Object.values(raw);
      const out: Array<Favourite & { _at?: number }> = [];
      for (const val of entries) {
        try {
          const parsed = JSON.parse(val) as Favourite & { _at?: number };
          out.push(parsed);
        } catch {
          // ignore malformed entry
        }
      }
      out.sort((a, b) => (a._at ?? 0) - (b._at ?? 0));
      return out.map(({ id, n, q, lat, lon }) => ({
        id,
        n,
        q,
        lat: round5(lat),
        lon: round5(lon),
      }));
    },

    async addFavourite(input): Promise<Favourite> {
      const fav = makeFavourite(input);
      await cmd(['HSET', FAVS_KEY, fav.id, JSON.stringify({ ...fav, _at: Date.now() })]);
      return fav;
    },

    async deleteFavourite(id: string): Promise<boolean> {
      const removed = await cmd<number>(['HDEL', FAVS_KEY, id]);
      return Number(removed) > 0;
    },

    async saveTrip(id: string, data: StoredTrip, ttlSeconds = DEFAULT_TRIP_TTL_SECONDS): Promise<void> {
      await cmd(['SET', tripKey(id), JSON.stringify(data), 'EX', Math.max(60, ttlSeconds)]);
    },

    async getTrip(id: string): Promise<StoredTrip | null> {
      const raw = await cmd<string | null>(['GET', tripKey(id)]);
      if (!raw) return null;
      try {
        return JSON.parse(raw) as StoredTrip;
      } catch {
        return null;
      }
    },

    async pruneExpiredTrips(): Promise<void> {
      // Redis handles TTL expiration automatically.
    },

    async getQueuedTrip(): Promise<QueuedTripSummary | null> {
      const raw = await cmd<string | null>(['GET', QUEUED_KEY]);
      if (!raw) return null;
      try {
        return JSON.parse(raw) as QueuedTripSummary;
      } catch {
        return null;
      }
    },

    async setQueuedTrip(summary: QueuedTripSummary): Promise<void> {
      await cmd(['SET', QUEUED_KEY, JSON.stringify(summary)]);
    },

    async clearQueuedTrip(): Promise<void> {
      await cmd(['DEL', QUEUED_KEY]);
    },

    close(): void {
      // Stateless HTTP client
    },
  };
}

export function createStore(options: {
  dataDir: string;
  upstashRedisRestUrl?: string;
  upstashRedisRestToken?: string;
  fetchImpl?: typeof fetch;
}): Store {
  if (options.upstashRedisRestUrl && options.upstashRedisRestToken) {
    return createUpstashStore(
      options.upstashRedisRestUrl,
      options.upstashRedisRestToken,
      options.fetchImpl,
    );
  }
  return createSqliteStore(options.dataDir);
}
