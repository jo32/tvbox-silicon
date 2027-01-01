// Public, bounded catalog lists for the app's Discover tab. Credentials stay in the Worker.
import { nameWorks } from "./chinese-names.ts";
import { image, type MediaType, type TMDB, yearOf } from "./tmdb.ts";

/** Seconds the data center keeps TMDB's answer for a catalog list (details and the rest: a day). */
export const LIST_SECONDS = 30 * 60;

export const catalogFeeds = {
  trending: { path: "/trending/all/week" },
  movies: { path: "/movie/popular", type: "movie" },
  television: { path: "/tv/popular", type: "tv" },
  onTheAir: { path: "/tv/on_the_air", type: "tv" },
  nowPlaying: { path: "/movie/now_playing", type: "movie" },
  upcoming: { path: "/movie/upcoming", type: "movie" },
  topMovies: { path: "/movie/top_rated", type: "movie" },
  topTelevision: { path: "/tv/top_rated", type: "tv" },
  animation: { path: "/discover/tv", type: "tv", params: { with_genres: 16, sort_by: "popularity.desc" } },
  // Chinese dramas: Chinese-language series without the reality and talk shows that make up `variety` and
  // without animation, which has its own row; both otherwise lead this list too, so Discover's rows showed
  // the same shows twice (#1547, #4596).
  chinese: { path: "/discover/tv", type: "tv", params: { with_original_language: "zh", without_genres: "10764,10767,16", sort_by: "popularity.desc" } },
  korean: { path: "/discover/tv", type: "tv", params: { with_original_language: "ko", sort_by: "popularity.desc" } },
  variety: { path: "/discover/tv", type: "tv", params: { with_genres: "10764|10767", with_original_language: "zh", sort_by: "popularity.desc" } },
  family: { path: "/discover/movie", type: "movie", params: { with_genres: 10751, sort_by: "popularity.desc" } },
  kids: { path: "/discover/tv", type: "tv", params: { with_genres: 10762, sort_by: "popularity.desc" } },
  netflix: { path: "/discover/tv", type: "tv", params: { with_networks: 213, sort_by: "popularity.desc" } },
  disney: { path: "/discover/tv", type: "tv", params: { with_networks: 2739, sort_by: "popularity.desc" } },
  appleTV: { path: "/discover/tv", type: "tv", params: { with_networks: 2552, sort_by: "popularity.desc" } },
  hbo: { path: "/discover/tv", type: "tv", params: { with_networks: 49, sort_by: "popularity.desc" } },
  primeVideo: { path: "/discover/tv", type: "tv", params: { with_networks: 1024, sort_by: "popularity.desc" } },
  paramountPlus: { path: "/discover/tv", type: "tv", params: { with_networks: 4330, sort_by: "popularity.desc" } },
  warner: { path: "/discover/movie", type: "movie", params: { with_companies: 174, sort_by: "popularity.desc" } },
  universal: { path: "/discover/movie", type: "movie", params: { with_companies: 33, sort_by: "popularity.desc" } },
  paramount: { path: "/discover/movie", type: "movie", params: { with_companies: 4, sort_by: "popularity.desc" } },
  sony: { path: "/discover/movie", type: "movie", params: { with_companies: 34, sort_by: "popularity.desc" } },
  waltDisney: { path: "/discover/movie", type: "movie", params: { with_companies: 2, sort_by: "popularity.desc" } },
} satisfies Record<string, { path: string; type?: MediaType; params?: Record<string, string | number> }>;

export type CatalogFeed = keyof typeof catalogFeeds;

export function isCatalogFeed(value: string): value is CatalogFeed {
  return Object.hasOwn(catalogFeeds, value);
}

// Ignore malformed, adult, person and duplicate results; keep the type in the identity because
// a movie and a series can share a numeric TMDB ID.
export function catalogItems(body: any, fallbackType?: MediaType) {
  const seen = new Set<string>();
  return (Array.isArray(body?.results) ? body.results : []).flatMap((item: any) => {
    const mediaType = item.media_type ?? fallbackType;
    if (mediaType !== "movie" && mediaType !== "tv") return [];
    const name = mediaType === "tv" ? item.name : item.title;
    const key = `${mediaType}:${item.id}`;
    if (item.adult || !Number.isSafeInteger(item.id) || item.id <= 0 || typeof name !== "string" || !name.trim() || seen.has(key)) return [];
    seen.add(key);
    return [{
      id: item.id,
      mediaType,
      name: name.trim().slice(0, 200),
      originalName: String((mediaType === "tv" ? item.original_name : item.original_title) ?? "").slice(0, 200),
      date: typeof (mediaType === "tv" ? item.first_air_date : item.release_date) === "string" ? (mediaType === "tv" ? item.first_air_date : item.release_date) : null,
      year: yearOf(mediaType === "tv" ? item.first_air_date : item.release_date),
      overview: typeof item.overview === "string" ? item.overview.slice(0, 2000) : "",
      poster: image(item.poster_path, "w500"),
      backdrop: image(item.backdrop_path, "w1280"),
      rating: item.vote_count > 0 && typeof item.vote_average === "number" && Number.isFinite(item.vote_average) ? item.vote_average : null,
      // The app shows TMDB's score from 10 votes.
      votes: Number.isSafeInteger(item.vote_count) && item.vote_count >= 0 ? item.vote_count : null,
      genreIDs: Array.isArray(item.genre_ids) ? item.genre_ids.filter((id: unknown) => Number.isSafeInteger(id)) : [],
    }];
  });
}

export async function catalog(tmdb: TMDB, feed: CatalogFeed, language: string, page: number) {
  const source: { path: string; type?: MediaType; params?: Record<string, string | number> } = catalogFeeds[feed];
  // Lists move during the day: TMDB is asked again after 30 minutes (src/answers.ts keeps the answer as long).
  const body = await tmdb.get(source.path, { ...source.params, language, page, include_adult: "false" }, undefined, LIST_SECONDS);
  const items = catalogItems(body, source.type);
  await nameWorks(tmdb, items, language);
  return {
    items,
    page,
    totalPages: Math.min(500, Math.max(page, Number(body?.total_pages) || page)),
  };
}

// Brands added after 1.8.57 (#8057). Apps up to then decode a brand's feed strictly, so one they don't know failed
// their whole collections answer (people, networks and studios all went blank): only apps that ask with
// `brands=2` get these.
const laterNetworks: [number, CatalogFeed][] = [[1024, "primeVideo"], [4330, "paramountPlus"]];
const laterCompanies: [number, CatalogFeed][] = [[2, "waltDisney"]];

/**
 * Coming soon (#9110): films not out yet and series that haven't started, soonest first, each with its day.
 *
 * TMDB's own lists can't say this: `/movie/upcoming` starts in the past, and there is none for series. `discover` can,
 * most awaited first (by date it starts with dozens of titles nobody has heard of), and the list is put in order of
 * days afterwards. Two questions each: what the viewer's own country waits for (cinema dates there; series in its
 * language), and what the world does, as TMDB knows few cinema dates outside the biggest markets. At most five TMDB
 * requests, and one for each title without a Chinese name, kept 30 minutes like the other lists.
 */
export const UPCOMING_DAYS = 180;

/** Whose cinema dates and series come first, by the app's language. */
const HOMES: Record<string, { region: string; series: string }> = {
  "zh-CN": { region: "CN", series: "zh" },
  "zh-TW": { region: "TW", series: "zh" },
  "zh-HK": { region: "HK", series: "zh" },
  "ja-JP": { region: "JP", series: "ja" },
  "ko-KR": { region: "KR", series: "ko" },
};
/** Every language the app asks in (`TMDBMatch.language`). One list for every endpoint: Korean once had its own page only. */
export const LANGUAGES: ReadonlySet<string> = new Set([...Object.keys(HOMES), "en-US"]);

export const upcomingHome = (language: string) => HOMES[language] ?? { region: "US", series: "en" };

/** "yyyy-MM-dd", from the day before (it may still be yesterday where the viewer is; the app drops what has passed). */
export function upcomingWindow(now: Date, days = UPCOMING_DAYS): { from: string; to: string } {
  const day = (offset: number) => new Date(now.getTime() + offset * 86_400_000).toISOString().slice(0, 10);
  return { from: day(-1), to: day(days) };
}

/** The first `limit` works of `lists` (the earlier list's date wins) with a picture and a day inside the window. */
export function upcomingItems(lists: any[], type: MediaType, from: string, to: string, limit: number) {
  const kept = new Map<number, any>();
  for (const list of lists) {
    for (const item of catalogItems(list, type)) {
      if (kept.size >= limit) break;
      if (!item.poster || !/^\d{4}-\d{2}-\d{2}$/.test(item.date ?? "") || item.date < from || item.date > to || kept.has(item.id)) continue;
      kept.set(item.id, item);
    }
  }
  return [...kept.values()];
}

export async function upcoming(tmdb: TMDB, language: string, now = new Date()) {
  const { from, to } = upcomingWindow(now);
  const home = upcomingHome(language);
  const ask = (path: string, params: Record<string, string | number>) =>
    tmdb.get(path, { ...params, language, include_adult: "false", sort_by: "popularity.desc" }, undefined, LIST_SECONDS);
  // With `region`, `release_date` is that country's; 2 and 3 are cinema releases, limited and wide.
  const cinemas = (page: number) => ask("/discover/movie", { region: home.region, with_release_type: "2|3", "release_date.gte": from, "release_date.lte": to, page });
  // News and talk shows "start" every week and nobody waits for them.
  const series = (params: Record<string, string>) => ask("/discover/tv", { "first_air_date.gte": from, "first_air_date.lte": to, without_genres: "10763,10767", page: 1, ...params });
  const [near, nearMore, films, own, shows] = await Promise.all([
    cinemas(1), cinemas(2),
    ask("/discover/movie", { "primary_release_date.gte": from, "primary_release_date.lte": to, page: 1 }),
    series({ with_original_language: home.series }),
    series({}),
  ]);
  const half = (list: any) => ({ results: (Array.isArray(list?.results) ? list.results : []).slice(0, 12) });
  const items = [
    ...upcomingItems([near, films, nearMore], "movie", from, to, 36),
    ...upcomingItems([half(own), shows, own], "tv", from, to, 24),
  ];
  items.sort((a, b) => a.date.localeCompare(b.date));
  await nameWorks(tmdb, items, language);
  return { items, page: 1, totalPages: 1 };
}

export async function catalogCollections(tmdb: TMDB, language: string, later = false) {
  const brands = async (kind: "network" | "company", entries: [number, CatalogFeed][]) => Promise.all(entries.map(async ([id, feed]) => {
    try {
      const value = await tmdb.get(`/${kind}/${id}`);
      return value ? { feed, name: String(value.name ?? ""), logo: image(value.logo_path, "w500") } : null;
    } catch { return null; }
  }));
  const [people, networks, companies] = await Promise.all([
    tmdb.get("/person/popular", { language, page: 1 }),
    brands("network", [[213, "netflix"], [2739, "disney"], [2552, "appleTV"], [49, "hbo"], ...(later ? laterNetworks : [])]),
    brands("company", [[174, "warner"], [33, "universal"], [4, "paramount"], [34, "sony"], ...(later ? laterCompanies : [])]),
  ]);
  const shown = (Array.isArray(people?.results) ? people.results : []).filter((person: any) => !person.adult && person.profile_path && Number.isSafeInteger(person.id))
      .slice(0, 16).map((person: any) => ({ id: person.id, name: String(person.name ?? ""), profile: image(person.profile_path, "w185"),
        works: catalogItems({ results: person.known_for }) })).filter((person: any) => person.works.length > 0);
  await nameWorks(tmdb, shown.flatMap((person: any) => person.works), language);
  return {
    people: shown,
    networks: networks.filter(Boolean), companies: companies.filter(Boolean),
  };
}
