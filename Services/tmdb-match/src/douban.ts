// Douban's score for TMDB titles no other site scores yet: new Chinese and Korean series and variety shows, which
// have few TMDB votes and no IMDb or Trakt entry, so Discover's cards showed nothing for them. The title is found by
// its TMDB ID on Wikidata, else by Douban's own search with the same name and year; the score comes from Douban's
// mobile API. Answers, misses too, are kept in D1 for a few days (src/ratings.ts), and only a few titles are asked
// per request.
import type { Fetcher, MediaType } from "./tmdb.ts";
import type { Score } from "./ratings.ts";

export interface DoubanTitle {
  type: MediaType;
  id: number;
  names: string[]; // the name in the list's language first, then the original one
  year?: number;
}

const AGENT = "Yingxia/1.0 (+https://yingxia.getmegaportal.com)";
const BROWSER = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1";
export const DOUBAN_MIN_VOTES = 10;

/** A name as the two sites can agree on it: width, case, spaces and punctuation set aside. */
export const sameName = (name: string) => name.normalize("NFKC").toLowerCase().replace(/[\s\p{P}\p{S}]+/gu, "");

/** The Douban subject Wikidata gives for the TMDB title, or null. */
async function wikidata(fetcher: Fetcher, title: DoubanTitle): Promise<string | null> {
  const property = title.type === "movie" ? "P4947" : "P4983";
  const query = `SELECT ?d WHERE { ?s wdt:${property} "${title.id}"; wdt:P4529 ?d } LIMIT 1`;
  const response = await fetcher(`https://query.wikidata.org/sparql?format=json&query=${encodeURIComponent(query)}`, {
    headers: { accept: "application/sparql-results+json", "user-agent": AGENT },
  });
  if (!response.ok) throw new Error(`Wikidata ${response.status}`);
  const value = (await response.json() as any)?.results?.bindings?.[0]?.d?.value;
  return typeof value === "string" && /^\d{1,12}$/.test(value) ? value : null;
}

interface Card { id: string; title: string; year?: number; unrated: boolean }

/** Douban's search cards for `name`: films and series only. */
async function suggest(fetcher: Fetcher, name: string): Promise<Card[]> {
  const response = await fetcher(`https://www.douban.com/j/search_suggest?q=${encodeURIComponent(name)}`, {
    headers: { referer: "https://www.douban.com/", "user-agent": BROWSER, accept: "application/json" },
  });
  if (!response.ok) throw new Error(`Douban search ${response.status}`);
  const cards = (await response.json() as any)?.cards;
  return (Array.isArray(cards) ? cards : []).flatMap((card: any): Card[] => {
    const id = /\/subject\/(\d{1,12})\//.exec(String(card?.url ?? ""))?.[1];
    if (card?.type !== "movie" || !id || typeof card.title !== "string") return [];
    const year = Number.parseInt(card.year, 10);
    return [{ id, title: card.title, year: Number.isFinite(year) ? year : undefined, unrated: String(card.card_subtitle ?? "").startsWith("暂无评分") }];
  });
}

/** The one search card that is this title: the same name (or its first season's), and the same year give or take one. */
export function pick(cards: Card[], title: DoubanTitle): Card | null {
  const names = new Set(title.names.filter(Boolean).map(sameName).filter(Boolean));
  const first = title.type === "tv" ? new Set([...names].map((name) => name + "第一季")) : new Set<string>();
  const matches = cards.filter((card) => {
    const name = sameName(card.title);
    if (!names.has(name) && !first.has(name)) return false;
    return title.year === undefined || card.year === undefined || Math.abs(card.year - title.year) <= 1;
  });
  return matches.length === 1 ? matches[0] : null;
}

/** The subject's score, or null when Douban shows none (too few votes). */
async function subjectScore(fetcher: Fetcher, type: MediaType, id: string): Promise<Score | null> {
  const response = await fetcher(`https://m.douban.com/rexxar/api/v2/${type === "movie" ? "movie" : "tv"}/${id}`, {
    headers: { referer: "https://m.douban.com/movie/", "user-agent": BROWSER, accept: "application/json" },
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`Douban ${response.status}`);
  const rating = (await response.json() as any)?.rating;
  const value = rating?.value, votes = rating?.count;
  if (typeof value !== "number" || !(value > 0 && value <= 10) || !Number.isInteger(votes) || votes < DOUBAN_MIN_VOTES) return null;
  return { rating: Math.round(value * 10) / 10, votes };
}

/** Douban's score for the title; null when Douban doesn't have it or shows no score. Throws when a site fails. */
export async function doubanScore(fetcher: Fetcher, title: DoubanTitle): Promise<Score | null> {
  // Wikidata's query service often answers 429 or 502: then the search alone, and a miss isn't kept as one.
  let failed: unknown = null;
  let id = await wikidata(fetcher, title).catch((error) => { failed = error; return null; });
  if (!id) {
    const name = title.names.find(Boolean);
    const card = name ? pick(await suggest(fetcher, name), title) : null;
    if (!card || card.unrated) {
      if (failed) throw failed;
      return null;
    }
    id = card.id;
  }
  return subjectScore(fetcher, title.type, id);
}
