import assert from "node:assert/strict";
import { test } from "node:test";
import { doubanTMDB, type DoubanItem, pickMatch, readItems, type Result, SEARCHES_PER_REQUEST, searchTitle } from "../src/douban-tmdb.ts";
import { TMDB } from "../src/tmdb.ts";

const movie = (id: number, name: string, year?: number, originalName?: string): Result => ({ mediaType: "movie", id, name, year, originalName });
const tv = (id: number, name: string, year?: number): Result => ({ mediaType: "tv", id, name, year });

// A D1 for douban_tmdb only: the two statements douban-tmdb.ts runs.
function fakeDB(rows = new Map<string, { douban_id: string; kind: string; tmdb: string | null; checked: number }>()) {
  const statement = (sql: string, args: any[] = []) => ({
    bind: (...values: any[]) => statement(sql, values),
    all: async () => ({ results: args.map((id) => rows.get(id)).filter(Boolean) }),
    run: async () => { rows.set(args[0], { douban_id: args[0], kind: args[1], tmdb: args[2], checked: args[3] }); return {}; },
  });
  return { rows, db: { prepare: (sql: string) => statement(sql), batch: async (list: any[]) => { for (const one of list) await one.run(); return []; } } as any };
}

test("a Douban season title searches by the series' name", () => {
  assert.equal(searchTitle({ id: "1", title: "现在就出发 第四季", kind: "tv" }), "现在就出发");
  assert.equal(searchTitle({ id: "1", title: "我家那闺女2026", kind: "tv" }), "我家那闺女");
  assert.equal(searchTitle({ id: "1", title: "银翼杀手2049", kind: "movie" }), "银翼杀手2049");
  assert.equal(searchTitle({ id: "1", title: "2046", kind: "tv" }), "2046", "a name that is a year stays");
  assert.equal(searchTitle({ id: "1", title: "第一季", kind: "tv" }), "第一季");
  assert.equal(searchTitle({ id: "1", title: "恋爱兄妹2", kind: "tv" }), "恋爱兄妹");
  assert.equal(searchTitle({ id: "1", title: "误杀瞒天记3", kind: "movie" }), "误杀瞒天记3", "a film's number is its name");
  assert.equal(searchTitle({ id: "1", title: "Friends 2", kind: "tv" }), "Friends 2");
});

test("the same kind and name, a year at most one apart; else the first of that kind and year; never a guess", () => {
  const item: DoubanItem = { id: "1", title: "泥面人", year: 2026, kind: "movie" };
  assert.equal(pickMatch(item, [tv(1, "泥面人", 2026), movie(2, "泥面人", 1990), movie(3, "泥面人", 2025)])?.id, 3);
  assert.equal(pickMatch(item, [movie(4, "Mud Man", 2026, "泥面人！")])?.id, 4, "original name, punctuation aside");
  assert.equal(pickMatch(item, [movie(5, "别的片", 2026)])?.id, 5, "Douban and TMDB spell it differently");
  assert.equal(pickMatch(item, [movie(6, "别的片", 2020), tv(7, "泥面人", 2026)]), null);
  assert.equal(pickMatch({ ...item, year: undefined }, [movie(8, "别的片", 2026)]), null, "no year to check a different name by");
  const season: DoubanItem = { id: "2", title: "现在就出发 第四季", year: 2026, kind: "tv" };
  assert.equal(pickMatch(season, [tv(9, "现在就出发", 2023)])?.id, 9, "a later season keeps the series' first year");
  assert.equal(pickMatch(season, [tv(10, "别的综艺", 2026)]), null);
  const numbered: DoubanItem = { id: "3", title: "恋爱兄妹2", year: 2026, kind: "tv" };
  assert.equal(pickMatch(numbered, [tv(11, "恋爱兄妹", 2024)])?.id, 11);
  assert.equal(pickMatch(numbered, [tv(11, "恋爱兄妹", 2024), tv(12, "恋爱兄妹 2", 2026)])?.id, 12, "its own entry first");
});

test("requests: Douban IDs, titles and kinds only, 40 at most", () => {
  assert.deepEqual(readItems({ items: [{ id: "36172040", title: " 献鱼 ", year: 2025, kind: "tv" }] }), [{ id: "36172040", title: "献鱼", year: 2025, kind: "tv" }]);
  assert.equal(readItems({ items: [{ id: "x", title: "献鱼", kind: "tv" }] }), null);
  assert.equal(readItems({ items: [{ id: "1", title: "献鱼", kind: "person" }] }), null);
  assert.equal(readItems({ items: Array.from({ length: 41 }, (_, i) => ({ id: String(i), title: "a", kind: "tv" })) }), null);
  assert.equal(readItems({ items: [{ id: "1", title: "a", year: "2025", kind: "tv" }] })?.[0].year, undefined);
});

test("searched once for everyone: kept, a few new ones a request, the rest pending, failures asked again", async () => {
  const searched: string[] = [];
  const tmdb = new TMDB("t", async (url) => {
    const query = new URL(String(url)).searchParams.get("query")!;
    searched.push(query);
    if (query === "坏") return new Response("no", { status: 500 });
    const results = query === "无" ? [] : [{ media_type: "movie", id: Number(query.slice(1)) || 1, title: query, release_date: "2026-01-01", poster_path: "/p.jpg" }];
    return Response.json({ results });
  }, null);
  const { db, rows } = fakeDB();
  const items: DoubanItem[] = Array.from({ length: SEARCHES_PER_REQUEST + 2 }, (_, i) => ({ id: String(100 + i), title: `片${i + 1}`, year: 2026, kind: "movie" }));
  const first = await doubanTMDB([...items, items[0]], db, tmdb, 1000);
  assert.equal(searched.length, SEARCHES_PER_REQUEST, "a few searches a request, each title once");
  assert.equal(first.matches["100"]?.id, 1);
  assert.equal(first.matches["100"]?.poster?.endsWith("/p.jpg"), true);
  assert.deepEqual(first.pending, ["108", "109"]);

  const second = await doubanTMDB(items, db, tmdb, 2000);
  assert.equal(searched.length, SEARCHES_PER_REQUEST + 2, "only the pending ones");
  assert.deepEqual(second.pending, []);
  assert.equal(Object.keys(second.matches).length, items.length);

  const none = await doubanTMDB([{ id: "200", title: "无", kind: "movie" }, { id: "201", title: "坏", kind: "movie" }], db, tmdb, 3000);
  assert.equal(none.matches["200"], null, "TMDB has none: kept as none");
  assert.deepEqual(none.pending, ["201"], "TMDB failed: not kept, asked again");
  assert.equal(rows.has("201"), false);
  const count = searched.length;
  await doubanTMDB([{ id: "200", title: "无", kind: "movie" }], db, tmdb, 3000 + 2 * 86400);
  assert.equal(searched.length, count, "a miss is kept for days");
  await doubanTMDB([{ id: "200", title: "无", kind: "movie" }], db, tmdb, 3000 + 4 * 86400);
  assert.equal(searched.length, count + 1, "then looked up again: TMDB adds titles");
});
