// Public, bounded catalog lists for the app's Discover tab. Credentials stay in the Worker.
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
  return {
    items: catalogItems(body, source.type),
    page,
    totalPages: Math.min(500, Math.max(page, Number(body?.total_pages) || page)),
  };
}

// Brands added after 1.8.57 (#8057). Apps up to then decode a brand's feed strictly, so one they don't know failed
// their whole collections answer (people, networks and studios all went blank): only apps that ask with
// `brands=2` get these.
const laterNetworks: [number, CatalogFeed][] = [[1024, "primeVideo"]];
const laterCompanies: [number, CatalogFeed][] = [[2, "waltDisney"]];

/**
 * Coming soon (#9110): the films not out yet and the series that have not started, in one list, soonest first.
 *
 * Neither comes from a catalog rail. `/movie/upcoming` dates its films in one region's cinemas and carries no date the
 * app can show, and TMDB has no "series starting soon" list at all. Both come from `discover` instead, asked with the
 * viewer's region so each `release_date` is that region's date, and narrowed to the release types an audience waits
 * for: a premiere, a limited opening, a wide opening. A digital release (type 4) is not a day to go and watch.
 */
export const UPCOMING_DAYS = 180;

/** The regions the list is built for: the app's own (src.region) and the four biggest catalogues besides. */
export const UPCOMING_REGIONS = ["CN", "HK", "TW", "US", "JP", "KR", "GB"] as const;
export type UpcomingRegion = (typeof UPCOMING_REGIONS)[number];

export function isUpcomingRegion(value: string): value is UpcomingRegion {
  return (UPCOMING_REGIONS as readonly string[]).includes(value);
}

/** The window the list covers, "yyyy-MM-dd": today, to `days` from it. Both ends are days a viewer can plan around. */
export function upcomingWindow(now: Date, days = UPCOMING_DAYS): { from: string; to: string } {
  const day = (date: Date) => date.toISOString().slice(0, 10);
  return { from: day(now), to: day(new Date(now.getTime() + days * 86_400_000)) };
}

/**
 * The rows a list shows: dated inside the window, one per work (a film can be listed twice while it moves), soonest
 * first, films and series together. `date` is the region's release date for a film and the first air date for a
 * series. A date outside the window is dropped rather than shown as "soon": discover answers by popularity too.
 */
export function upcomingItems(films: any[], series: any[], from: string, to: string, limit = 60) {
  const kept: { key: string; date: string; item: any }[] = [];
  const seen = new Set<string>();
  for (const item of [...catalogItems({ results: films }, "movie"), ...catalogItems({ results: series }, "tv")]) {
    const date = typeof item.date === "string" ? item.date.slice(0, 10) : "";
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || date < from || date > to) continue;
    const key = `${item.mediaType}:${item.id}`;
    if (seen.has(key)) continue;
    seen.add(key);
    kept.push({ key, date, item });
  }
  return kept.sort((a, b) => a.date.localeCompare(b.date) || a.key.localeCompare(b.key)).slice(0, limit).map((row) => row.item);
}

export async function upcoming(tmdb: TMDB, language: string, region: UpcomingRegion, now = new Date(), days = UPCOMING_DAYS) {
  const { from, to } = upcomingWindow(now, days);
  const [films, series] = await Promise.all([
    // `region` makes each film's `release_date` that region's, and `with_release_type` leaves out the digital-only rows.
    tmdb.get("/discover/movie", { language, region, sort_by: "primary_release_date.asc", "primary_release_date.gte": from,
      "primary_release_date.lte": to, with_release_type: "1|2|3", "vote_count.gte": 0, include_adult: "false", page: 1 },
      undefined, LIST_SECONDS),
    tmdb.get("/discover/tv", { language, sort_by: "first_air_date.asc", "first_air_date.gte": from, "first_air_date.lte": to,
      with_original_language: regionLanguage(region), include_adult: "false", page: 1 }, undefined, LIST_SECONDS),
  ]);
  return { items: upcomingItems(films?.results ?? [], series?.results ?? [], from, to), page: 1, totalPages: 1, from, to, region };
}

/** The language a region's series are usually made in, so its list is not the world's whole output. */
export function regionLanguage(region: string): string | undefined {
  switch (region) {
    case "CN": case "HK": case "TW": return "zh";
    case "JP": return "ja";
    case "KR": return "ko";
    case "US": case "GB": return "en";
    default: return undefined;
  }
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
  return {
    people: (Array.isArray(people?.results) ? people.results : []).filter((person: any) => !person.adult && person.profile_path && Number.isSafeInteger(person.id))
      .slice(0, 16).map((person: any) => ({ id: person.id, name: String(person.name ?? ""), profile: image(person.profile_path, "w185"),
        works: catalogItems({ results: person.known_for }) })).filter((person: any) => person.works.length > 0),
    networks: networks.filter(Boolean), companies: companies.filter(Boolean),
  };
}
