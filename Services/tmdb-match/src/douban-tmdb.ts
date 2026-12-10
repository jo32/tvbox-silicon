// Discover's Douban rows (豆瓣热门电影/剧集/综艺) list Douban's titles by Douban ID. The app needs each one's TMDB title
// for the faces of who watched it (yingxia-accounts /v1/audience is by TMDB work) and to open its page.
//   POST /v1/douban/tmdb  {items: [{id, title, year?, kind: "movie"|"tv"}]}  (at most 40)
//     -> {matches: {<douban id>: <search result as /v1/search gives it> | null}, pending: [<douban id>]}
// null: TMDB has no title that fits. pending: not looked up yet (each request searches TMDB for a few new titles
// only); the app asks again for those a moment later. Every answer is kept in D1 (douban_tmdb), so a title is searched
// for once for everyone: a match for 30 days, no match for 3 (TMDB adds new titles).
// The match is the app's DoubanCatalog.match: the same kind and name (a Douban season title without its "第N季") with
// a year at most one apart, else the first result of that kind with a year that fits. Never a guess across kinds.

import { brief } from "./details.ts";
import { sameName } from "./douban.ts";
import { image, TMDB } from "./tmdb.ts";

export interface DoubanItem { id: string; title: string; year?: number; kind: "movie" | "tv" }
export interface Result { mediaType: "movie" | "tv"; id: number; name: string; originalName?: string; year?: number; poster?: string | null; backdrop?: string | null; overview?: string }

export const MAX_ITEMS = 40;
export const SEARCHES_PER_REQUEST = 8;
const MATCH_SECONDS = 30 * 86400;
const MISS_SECONDS = 3 * 86400;

/** Douban names each season as its own title ("现在就出发 第四季"; some shows a year, "我家那闺女2026", or a number,
 * "恋爱兄妹2"); TMDB has one series. */
export function searchTitle(item: DoubanItem): string {
  const pattern = item.kind === "tv" ? /(\s*第[一二三四五六七八九十百零〇\d]+季|(?<=\D)\s*(19|20)\d\d|(?<=\p{Script=Han})\s*[2-9])$/u : /\s*第[一二三四五六七八九十百零〇\d]+季$/u;
  const found = pattern.exec(item.title);
  return found && found.index > 0 ? item.title.slice(0, found.index) : item.title;
}

/** The TMDB title for a Douban one, or null rather than a guess (see the top of this file). */
export function pickMatch(item: DoubanItem, results: Result[]): Result | null {
  const name = searchTitle(item);
  const season = name !== item.title;
  const key = sameName(name);
  const kind = results.filter((result) => result.mediaType === item.kind);
  const yearFits = (result: Result) => season || item.year === undefined || result.year === undefined || Math.abs(item.year - result.year) <= 1;
  // A season TMDB lists on its own, under Douban's whole name, first.
  const whole = sameName(item.title);
  const own = season ? kind.find((result) => sameName(result.name) === whole || (result.originalName !== undefined && sameName(result.originalName) === whole)) : undefined;
  if (own) return own;
  const named = kind.filter((result) => sameName(result.name) === key || (result.originalName !== undefined && sameName(result.originalName) === key));
  const exact = named.find(yearFits);
  if (exact) return exact;
  if (season || item.year === undefined) return null;
  return kind.find((result) => result.year !== undefined && yearFits(result)) ?? null;
}

/** The request's items, or null when it isn't one. */
export function readItems(body: any): DoubanItem[] | null {
  if (!Array.isArray(body?.items) || body.items.length > MAX_ITEMS) return null;
  const items: DoubanItem[] = [];
  for (const raw of body.items) {
    const id = typeof raw?.id === "string" ? raw.id : "";
    const title = typeof raw?.title === "string" ? raw.title.trim().slice(0, 100) : "";
    if (!/^\d{1,12}$/.test(id) || !title || (raw.kind !== "movie" && raw.kind !== "tv")) return null;
    const year = Number.isInteger(raw.year) && raw.year > 1800 && raw.year < 2200 ? raw.year : undefined;
    items.push({ id, title, year, kind: raw.kind });
  }
  return items;
}

async function search(tmdb: TMDB, item: DoubanItem): Promise<Result | null> {
  const value = await tmdb.get("/search/multi", { query: searchTitle(item), language: "zh-CN", page: 1, include_adult: "false" });
  const results: Result[] = ((value?.results ?? []) as any[])
    .filter((entry) => entry.media_type === "tv" || entry.media_type === "movie")
    .map((entry) => {
      const short = brief(entry);
      return { mediaType: short.mediaType as "movie" | "tv", id: short.id, name: short.name, originalName: short.originalName, year: short.year,
        poster: short.poster, backdrop: image(entry.backdrop_path, "w780"), overview: short.overview };
    });
  return pickMatch(item, results);
}

export async function doubanTMDB(items: DoubanItem[], db: D1Database, tmdb: TMDB, now = Math.floor(Date.now() / 1000)) {
  const matches: Record<string, Result | null> = {};
  const unique = [...new Map(items.map((item) => [item.id, item])).values()];
  if (unique.length) {
    const rows = await db.prepare(`SELECT douban_id, tmdb, checked FROM douban_tmdb WHERE douban_id IN (${unique.map(() => "?").join(",")})`)
      .bind(...unique.map((item) => item.id)).all<{ douban_id: string; tmdb: string | null; checked: number }>();
    for (const row of rows.results) {
      const fresh = now - row.checked < (row.tmdb ? MATCH_SECONDS : MISS_SECONDS);
      if (fresh) matches[row.douban_id] = row.tmdb ? JSON.parse(row.tmdb) : null;
    }
  }
  const missing = unique.filter((item) => !(item.id in matches));
  const searching = missing.slice(0, SEARCHES_PER_REQUEST);
  const found = await Promise.all(searching.map(async (item) => {
    try { return [item, await search(tmdb, item)] as const; } catch { return [item, undefined] as const; }
  }));
  const writes: D1PreparedStatement[] = [];
  for (const [item, result] of found) {
    if (result === undefined) continue; // TMDB failed: asked again next time
    matches[item.id] = result;
    writes.push(db.prepare(`INSERT INTO douban_tmdb (douban_id, kind, tmdb, checked) VALUES (?, ?, ?, ?)
      ON CONFLICT(douban_id) DO UPDATE SET kind = excluded.kind, tmdb = excluded.tmdb, checked = excluded.checked`)
      .bind(item.id, item.kind, result ? JSON.stringify(result) : null, now));
  }
  if (writes.length) await db.batch(writes);
  return { matches, pending: missing.filter((item) => !(item.id in matches)).map((item) => item.id) };
}
