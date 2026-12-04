import assert from "node:assert/strict";
import { test } from "node:test";
import { doubanScore, pick, sameName } from "../src/douban.ts";
import { doubanKey, LIBRARY_LIMIT, type RatingSource, type Ratings, readLibraryTitles, withRatings } from "../src/ratings.ts";

type Answer = (url: string) => Response;
const fetcher = (answer: Answer, seen: string[] = []) => (async (url: string) => { seen.push(url); return answer(url); }) as any;
const wikidata = (id?: string) => Response.json({ results: { bindings: id ? [{ d: { value: id } }] : [] } });
const subject = (value: number, count: number) => Response.json({ rating: { value, count, max: 10 } });

test("names match across width, case and punctuation", () => {
  assert.equal(sameName("古乐风华录 "), sameName("古乐风华录"));
  assert.equal(sameName("Running Man！"), sameName("running man"));
  const cards = [{ id: "1", title: "古乐风华录", year: 2026, unrated: false }, { id: "2", title: "古乐风华录 番外", year: 2026, unrated: false }];
  assert.equal(pick(cards, { type: "tv", id: 9, names: ["古乐风华录"], year: 2025 })?.id, "1");
  assert.equal(pick(cards, { type: "tv", id: 9, names: ["古乐风华录"], year: 2020 }), null, "years too far apart");
  assert.equal(pick([...cards, { id: "3", title: "古乐风华录", year: 2026, unrated: false }], { type: "tv", id: 9, names: ["古乐风华录"] }), null, "two the same: none");
  assert.equal(pick([{ id: "4", title: "献鱼 第一季", year: 2025, unrated: false }], { type: "tv", id: 9, names: ["献鱼"], year: 2025 })?.id, "4");
});

test("Wikidata's subject first, else Douban's search", async () => {
  const seen: string[] = [];
  const byWiki = await doubanScore(fetcher((url) => url.includes("wikidata") ? wikidata("36172040") : subject(5.5, 56332), seen), { type: "tv", id: 1, names: ["献鱼"] });
  assert.deepEqual(byWiki, { rating: 5.5, votes: 56332 });
  assert.equal(seen.length, 2);
  assert.match(seen[1], /m\.douban\.com\/rexxar\/api\/v2\/tv\/36172040$/);

  const search = (subtitle: string) => (url: string) => url.includes("wikidata") ? wikidata()
    : url.includes("search_suggest") ? Response.json({ cards: [{ type: "movie", url: "https://movie.douban.com/subject/35235327/", title: "古乐风华录", year: "2026", card_subtitle: subtitle }] })
    : subject(7.1, 800);
  assert.deepEqual(await doubanScore(fetcher(search("7.1分 / 2026")), { type: "tv", id: 2, names: ["古乐风华录"], year: 2026 }), { rating: 7.1, votes: 800 });
  const unrated: string[] = [];
  assert.equal(await doubanScore(fetcher(search("暂无评分 / 2026"), unrated), { type: "tv", id: 2, names: ["古乐风华录"], year: 2026 }), null);
  assert.equal(unrated.length, 2, "no subject call for an unrated card");
  assert.equal(await doubanScore(fetcher((url) => url.includes("wikidata") ? wikidata("1") : subject(8, 3)), { type: "movie", id: 3, names: ["x"] }), null, "too few votes");
  await assert.rejects(doubanScore(fetcher(() => new Response(null, { status: 503 })), { type: "movie", id: 3, names: ["x"] }));
  // Wikidata down: the search still finds it, and a miss then is an error, not kept.
  const down = (url: string) => url.includes("wikidata") ? new Response(null, { status: 502 }) : search("7.1分 / 2026")(url);
  assert.deepEqual(await doubanScore(fetcher(down), { type: "tv", id: 2, names: ["古乐风华录"], year: 2026 }), { rating: 7.1, votes: 800 });
  await assert.rejects(doubanScore(fetcher(down), { type: "tv", id: 2, names: ["别的"], year: 2026 }));
});

function source(kept: Map<string, Ratings | null>, douban: any, saved: [string, Ratings | null][][] = []): RatingSource {
  return {
    store: { load: async (keys) => new Map(keys.filter((key) => kept.has(key)).map((key) => [key, kept.get(key)!])), save: async (rows) => { saved.push(rows); } },
    trakt: { ratings: async () => null } as any, now: 1000, wait: () => {}, douban, waitMs: 500,
  } as RatingSource;
}

test("Douban scores only titles nothing else scores, once Trakt has answered", async () => {
  const items = [{ mediaType: "tv", id: 1, name: "甲" }, { mediaType: "tv", id: 2, name: "乙" }, { mediaType: "tv", id: 3, name: "丙" }, { mediaType: "tv", id: 4, name: "丁" }];
  const kept = new Map<string, Ratings | null>([["tv:1", null], ["tv:2", { imdb: { rating: 7, votes: 100 } }], ["tv:4", null], [doubanKey("tv:4"), null]]);
  const asked: string[] = [];
  const saved: [string, Ratings | null][][] = [];
  const douban = fetcher((url) => url.includes("wikidata") ? wikidata("42") : subject(8.2, 1200), asked);
  const key = (item: any) => `${item.mediaType}:${item.id}`;
  const out: any[] = await withRatings(items, key, source(kept, douban, saved), (item) => ({ type: "tv", id: item.id, names: [item.name] }));
  assert.deepEqual(out[0].ratings, { douban: { rating: 8.2, votes: 1200 } });
  assert.deepEqual(out[1].ratings, { imdb: { rating: 7, votes: 100 } }, "IMDb's score already shows");
  assert.equal(out[2].ratings, undefined, "Trakt not answered yet");
  assert.equal(out[3].ratings, undefined, "a kept miss isn't asked again");
  assert.equal(asked.filter((url) => url.includes("wikidata")).length, 1);
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.ok(saved.some((rows) => rows.some(([k]) => k === doubanKey("tv:1"))));

  const without: any[] = await withRatings(items, key, source(kept, douban));
  assert.equal(without[0].ratings, undefined, "no describe: no Douban");
});

test("library titles are checked", () => {
  assert.deepEqual(readLibraryTitles({ titles: [{ type: "tv", id: 5, name: " 骑有此理 ", originalName: "骑有此理", year: 2026 }] }),
    [{ type: "tv", id: 5, name: "骑有此理", originalName: "骑有此理", year: 2026 }]);
  assert.equal(readLibraryTitles({ titles: [{ type: "movie", id: 7, year: "2026" }] })[0].year, undefined);
  for (const body of [null, {}, { titles: "x" }, { titles: [{ type: "person", id: 1 }] }, { titles: [{ type: "tv", id: -1 }] }, { titles: [{ type: "tv", id: 1.5 }] },
    { titles: Array.from({ length: LIBRARY_LIMIT + 1 }, (_, id) => ({ type: "tv", id: id + 1 })) }]) {
    assert.throws(() => readLibraryTitles(body), JSON.stringify(body)?.slice(0, 40));
  }
});
