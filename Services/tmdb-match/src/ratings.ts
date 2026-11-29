// Other sites' scores for TMDB titles, from Trakt: `/ratings?extended=all` answers Trakt's own score with IMDb's,
// Rotten Tomatoes', Metacritic's and Letterboxd's in one call. Lists, the featured carousel, the calendar and details
// carry them as `ratings`, so the app asks nothing per poster. Each title's answer is kept in D1 for a day, as TMDB's
// own answers are (src/tmdb.ts): a list costs one query, and titles not kept yet are asked a few per request (the
// Workers plan allows 50 subrequests), the rest on the next requests. No client ID, no table or no answer: no ratings.
import type { Fetcher, MediaType } from "./tmdb.ts";

export interface Score { rating: number; votes: number }
export interface Ratings {
  trakt?: Score;
  imdb?: Score;
  letterboxd?: Score; // out of 5
  metascore?: number; // 0–100
  rottenTomatoes?: { critics?: number; criticsState?: string; audience?: number; audienceState?: string };
}

export const MIN_VOTES = 10; // fewer votes than this say little: that score is left out
export const KEEP = 86400;
export const PER_REQUEST = 6; // titles asked of Trakt per request, two calls each
const WAIT_MS = 2500; // a list doesn't wait longer for Trakt; later answers are still kept
export const TRAKT_API = "https://api.trakt.tv/";

const score = (value: any, max: number): Score | undefined => {
  const rating = value?.rating, votes = value?.votes;
  if (typeof rating !== "number" || !Number.isFinite(rating) || rating <= 0 || rating > max) return undefined;
  if (!Number.isInteger(votes) || votes < MIN_VOTES) return undefined;
  return { rating: Math.round(rating * 100) / 100, votes };
};
const percent = (value: unknown) => (typeof value === "number" && Number.isInteger(value) && value >= 0 && value <= 100 ? value : undefined);
const state = (value: unknown) => (typeof value === "string" && /^[a-z_]{1,24}$/.test(value) ? value : undefined);

/** Trakt's `extended=all` ratings as the app reads them, or null when none is worth showing. */
export function readRatings(body: any): Ratings | null {
  const ratings: Ratings = {};
  const trakt = score(body?.trakt, 10), imdb = score(body?.imdb, 10), letterboxd = score(body?.letterboxd, 5);
  if (trakt) ratings.trakt = trakt;
  if (imdb) ratings.imdb = imdb;
  if (letterboxd) ratings.letterboxd = letterboxd;
  const metascore = percent(body?.metascore?.rating);
  if (metascore !== undefined && metascore > 0) ratings.metascore = metascore;
  const rt = body?.rotten_tomatoes;
  // A title nobody scored yet comes as 0 with the state "unrated".
  const rated = (value: number | undefined, kind: string | undefined) => value !== undefined && kind !== "unrated" && (value > 0 || kind !== undefined);
  const critics = percent(rt?.rating), criticsState = state(rt?.state);
  const audience = percent(rt?.user_rating), audienceState = state(rt?.user_state);
  if (rated(critics, criticsState) || rated(audience, audienceState)) {
    ratings.rottenTomatoes = {};
    if (rated(critics, criticsState)) Object.assign(ratings.rottenTomatoes, { critics, criticsState });
    if (rated(audience, audienceState)) Object.assign(ratings.rottenTomatoes, { audience, audienceState });
  }
  return Object.keys(ratings).length ? JSON.parse(JSON.stringify(ratings)) : null;
}

export class Trakt {
  private clientID: string;
  private fetcher: Fetcher;
  constructor(clientID: string, fetcher: Fetcher = (input, init) => fetch(input, init)) {
    this.clientID = clientID;
    this.fetcher = fetcher;
  }

  private async get(path: string): Promise<any> {
    const response = await this.fetcher(TRAKT_API + path.slice(1), {
      headers: { "trakt-api-version": "2", "trakt-api-key": this.clientID, "content-type": "application/json", "user-agent": "Yingxia/1.0 (+https://yingxia.getmegaportal.com)", accept: "application/json" },
    });
    if (response.status === 404) return null;
    if (!response.ok) throw new Error(`Trakt ${response.status} ${response.headers.get("x-ratelimit") ?? ""} ${(await response.text()).slice(0, 200)}`);
    return response.json();
  }

  /** The title's ratings; null when Trakt doesn't have it or has no score worth showing. Throws when Trakt fails. */
  async ratings(type: MediaType, id: number): Promise<Ratings | null> {
    const kind = type === "tv" ? "show" : "movie";
    const found = await this.get(`/search/tmdb/${id}?type=${kind}`);
    const work = (Array.isArray(found) ? found : []).map((hit: any) => hit?.[kind]).find((each: any) => each?.ids?.tmdb === id);
    const trakt = work?.ids?.trakt;
    if (!Number.isSafeInteger(trakt)) return null;
    return readRatings(await this.get(`/${kind}s/${trakt}/ratings?extended=all`));
  }
}

export interface RatingStore {
  load(keys: string[], now: number): Promise<Map<string, Ratings | null>>;
  save(rows: [string, Ratings | null][], expires: number): Promise<void>;
}

export function d1RatingStore(db: D1Database): RatingStore {
  return {
    async load(keys, now) {
      const kept = new Map<string, Ratings | null>();
      for (let start = 0; start < keys.length; start += 90) {
        const chunk = keys.slice(start, start + 90);
        const rows = await db.prepare(`SELECT key, body FROM trakt_ratings WHERE expires > ? AND key IN (${chunk.map(() => "?").join(",")})`)
          .bind(now, ...chunk).all<{ key: string; body: string }>();
        for (const row of rows.results) kept.set(row.key, JSON.parse(row.body));
      }
      return kept;
    },
    async save(rows, expires) {
      await db.batch(rows.map(([key, ratings]) =>
        db.prepare("INSERT OR REPLACE INTO trakt_ratings (key, body, expires) VALUES (?, ?, ?)").bind(key, JSON.stringify(ratings), expires)));
    },
  };
}

// Answers this isolate has read or asked already: most requests then need no D1 query at all, and the ratings still
// work, kept for the isolate's life only, while D1 can't be read (before migrations/0006 runs).
const isolate = new Map<string, { ratings: Ratings | null; expires: number }>();

export function rememberingStore(inner: RatingStore, memory = isolate, limit = 5000): RatingStore {
  const remember = (key: string, ratings: Ratings | null, expires: number) => {
    if (memory.size >= limit) memory.delete(memory.keys().next().value!);
    memory.set(key, { ratings, expires });
  };
  return {
    async load(keys, now) {
      const kept = new Map<string, Ratings | null>();
      const rest = keys.filter((key) => {
        const hit = memory.get(key);
        if (hit && hit.expires > now) kept.set(key, hit.ratings);
        return !(hit && hit.expires > now);
      });
      if (rest.length) {
        try {
          for (const [key, ratings] of await inner.load(rest, now)) {
            kept.set(key, ratings);
            remember(key, ratings, now + 3600);
          }
        } catch (error) {
          console.warn("ratings not read:", (error as Error).message);
        }
      }
      return kept;
    },
    async save(rows, expires) {
      for (const [key, ratings] of rows) remember(key, ratings, expires);
      await inner.save(rows, expires);
    },
  };
}

export interface RatingSource {
  store: RatingStore;
  trakt: Trakt | null;
  now: number; // unix seconds
  wait: (job: Promise<unknown>) => void;
  perRequest?: number;
  waitMs?: number;
}

export const titleKey = (type: unknown, id: unknown) => ((type === "tv" || type === "movie") && Number.isSafeInteger(id) && (id as number) > 0 ? `${type}:${id}` : null);

/** The items with `ratings` added where some are known; the items as they were when nothing can be read. */
export async function withRatings<T extends object>(items: T[], keyOf: (item: T) => string | null, source: RatingSource): Promise<T[]> {
  if (!source.trakt || items.length === 0) return items;
  const keys = [...new Set(items.map(keyOf).filter((key): key is string => key !== null))].slice(0, 400);
  let kept: Map<string, Ratings | null>;
  try {
    kept = await source.store.load(keys, source.now);
  } catch (error) {
    console.warn("ratings not read:", (error as Error).message);
    return items;
  }
  const asked = keys.filter((key) => !kept.has(key)).slice(0, source.perRequest ?? PER_REQUEST);
  if (asked.length) {
    const answers: [string, Ratings | null][] = [];
    const jobs = Promise.all(asked.map(async (key) => {
      const [type, id] = key.split(":");
      try {
        const ratings = await source.trakt!.ratings(type as MediaType, Number(id));
        answers.push([key, ratings]);
        kept.set(key, ratings);
      } catch (error) {
        console.warn("Trakt:", (error as Error).message);
      }
    }));
    source.wait(jobs.then(() => (answers.length ? source.store.save(answers, source.now + KEEP) : undefined)).catch(() => undefined));
    await Promise.race([jobs, new Promise((resolve) => setTimeout(resolve, source.waitMs ?? WAIT_MS))]);
  }
  return items.map((item) => {
    const key = keyOf(item);
    const ratings = key ? kept.get(key) : null;
    return ratings ? { ...item, ratings } : item;
  });
}
