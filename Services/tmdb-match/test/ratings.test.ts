import assert from "node:assert/strict";
import { test } from "node:test";
import { MIN_VOTES, type Ratings, type RatingStore, readRatings, rememberingStore, titleKey, Trakt, withRatings } from "../src/ratings.ts";

// Trakt's answer for The Matrix (2026-11-29), trimmed.
const matrix = {
  trakt: { rating: 8.7857, votes: 62716, distribution: { "10": 25436 } },
  tmdb: { rating: 8.265, votes: 29368, link: "https://www.themoviedb.org/movie/603" },
  imdb: { rating: 8.7, votes: 2224118, link: "https://www.imdb.com/title/tt0133093" },
  metascore: { link: "https://www.imdb.com/title/tt0133093/criticreviews", rating: 73 },
  rotten_tomatoes: { link: "https://www.rottentomatoes.com/m/matrix", rating: 83, state: "fresh", user_rating: 85, user_state: "upright" },
  mal: { rating: null, votes: 0, link: null },
  letterboxd: { rating: 4.17, votes: 2473661, link: "https://letterboxd.com/film/the-matrix" },
};

test("reads every site's score from Trakt's extended answer", () => {
  assert.deepEqual(readRatings(matrix), {
    trakt: { rating: 8.79, votes: 62716 },
    imdb: { rating: 8.7, votes: 2224118 },
    letterboxd: { rating: 4.17, votes: 2473661 },
    metascore: 73,
    rottenTomatoes: { critics: 83, criticsState: "fresh", audience: 85, audienceState: "upright" },
  });
});

test("leaves out scores with too few votes and malformed values", () => {
  assert.equal(readRatings({ trakt: { rating: 9, votes: MIN_VOTES - 1 }, imdb: { rating: 11, votes: 100 }, metascore: { rating: "73" } }), null);
  assert.deepEqual(readRatings({ trakt: { rating: 7.3, votes: MIN_VOTES } }), { trakt: { rating: 7.3, votes: MIN_VOTES } });
  assert.deepEqual(readRatings({ rotten_tomatoes: { rating: 40, state: "<b>", user_rating: null } }), { rottenTomatoes: { critics: 40 } });
  assert.equal(readRatings({ rotten_tomatoes: { rating: null, user_rating: 0, user_state: "unrated" } }), null);
  assert.equal(readRatings({ rotten_tomatoes: { rating: 0 } }), null);
  assert.equal(readRatings(null), null);
  assert.equal(readRatings({ letterboxd: { rating: 4.5, votes: 0 }, metascore: { rating: 0 } }), null);
});

test("maps the TMDB ID to Trakt's and asks for its ratings", async () => {
  const paths: string[] = [];
  const trakt = new Trakt("id", async (input, init) => {
    const url = new URL(input);
    paths.push(url.pathname + url.search);
    assert.equal((init?.headers as any)["trakt-api-key"], "id");
    assert.equal((init?.headers as any)["trakt-api-version"], "2");
    if (url.pathname === "/search/tmdb/1396") return Response.json([{ type: "show", show: { ids: { trakt: 1388, tmdb: 1396 } } }]);
    if (url.pathname === "/shows/1388/ratings") return Response.json(matrix);
    return new Response(null, { status: 404 });
  });
  assert.equal((await trakt.ratings("tv", 1396))?.imdb?.rating, 8.7);
  assert.deepEqual(paths, ["/search/tmdb/1396?type=show", "/shows/1388/ratings?extended=all"]);
  assert.equal(await trakt.ratings("movie", 5), null);
  await assert.rejects(new Trakt("id", async () => new Response(null, { status: 503 })).ratings("movie", 5));
});

function memory(rows: [string, Ratings | null][] = []) {
  const kept = new Map(rows);
  const saved: [string, Ratings | null][] = [];
  const store: RatingStore = {
    load: async (keys) => new Map(keys.filter((key) => kept.has(key)).map((key) => [key, kept.get(key)!])),
    save: async (rows) => { saved.push(...rows); },
  };
  return { store, saved };
}

test("adds kept ratings, asks Trakt for a few missing titles and keeps their answers", async () => {
  const { store, saved } = memory([["movie:1", { imdb: { rating: 7, votes: 50 } }], ["movie:2", null]]);
  const asked: string[] = [];
  const trakt = { ratings: async (type: string, id: number) => { asked.push(`${type}:${id}`); return id === 3 ? { trakt: { rating: 8, votes: 20 } } : null; } } as unknown as Trakt;
  const jobs: Promise<unknown>[] = [];
  const items = [1, 2, 3, 4, 5].map((id) => ({ mediaType: "movie", id }));
  const out = await withRatings(items, (item) => titleKey(item.mediaType, item.id), { store, trakt, now: 0, wait: (job) => jobs.push(job), perRequest: 2 });
  await Promise.all(jobs);
  assert.deepEqual(asked, ["movie:3", "movie:4"]);
  assert.deepEqual(out.map((item: any) => item.ratings ?? null), [{ imdb: { rating: 7, votes: 50 } }, null, { trakt: { rating: 8, votes: 20 } }, null, null]);
  assert.deepEqual(saved, [["movie:3", { trakt: { rating: 8, votes: 20 } }], ["movie:4", null]]);
});

test("degrades to the items as they were", async () => {
  const items = [{ mediaType: "tv", id: 9 }];
  const broken: RatingStore = { load: async () => { throw new Error("no such table"); }, save: async () => {} };
  const trakt = { ratings: async () => { throw new Error("Trakt 500"); } } as unknown as Trakt;
  assert.deepEqual(await withRatings(items, (item) => titleKey(item.mediaType, item.id), { store: broken, trakt, now: 0, wait: () => {} }), items);
  assert.deepEqual(await withRatings(items, (item) => titleKey(item.mediaType, item.id), { store: memory().store, trakt, now: 0, wait: () => {} }), items);
  assert.deepEqual(await withRatings(items, (item) => titleKey(item.mediaType, item.id), { store: memory().store, trakt: null, now: 0, wait: () => {} }), items);
  assert.equal(titleKey("person", 1), null);
});

test("remembers answers in the isolate, and still works while D1 can't be read", async () => {
  let reads = 0;
  const broken: RatingStore = { load: async () => { reads++; throw new Error("no such table"); }, save: async () => { throw new Error("no such table"); } };
  const store = rememberingStore(broken, new Map());
  await store.save([["tv:1", { metascore: 70 }]], 100).catch(() => undefined);
  assert.deepEqual([...(await store.load(["tv:1", "tv:2"], 50))], [["tv:1", { metascore: 70 }]]);
  assert.equal(reads, 1);
  assert.deepEqual([...(await store.load(["tv:1"], 150))], []);
  const { store: inner } = memory([["tv:3", null]]);
  const layered = rememberingStore(inner, new Map());
  assert.deepEqual([...(await layered.load(["tv:3"], 0))], [["tv:3", null]]);
});
