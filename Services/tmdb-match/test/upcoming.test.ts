import assert from "node:assert/strict";
import { test } from "node:test";
import { LANGUAGES, upcoming, upcomingHome, upcomingItems, upcomingWindow } from "../src/catalog.ts";
import { TMDB } from "../src/tmdb.ts";

const now = new Date("2026-12-25T04:00:00Z");
const film = (id: number, date: string | null, extra: Record<string, unknown> = {}) => ({
  id, title: `Film ${id}`, release_date: date, poster_path: `/p${id}.jpg`, ...extra,
});
const series = (id: number, date: string | null) => ({ id, name: `Series ${id}`, first_air_date: date, poster_path: `/s${id}.jpg` });

test("the window starts where it may still be yesterday and covers six months", () => {
  assert.deepEqual(upcomingWindow(now), { from: "2026-12-24", to: "2027-06-23" });
});

test("the viewer's own country, by the app's language", () => {
  assert.equal(upcomingHome("zh-CN").region, "CN");
  assert.equal(upcomingHome("zh-TW").region, "TW");
  assert.equal(upcomingHome("en-US").region, "US");
  assert.equal(upcomingHome("fr-FR").region, "US");
});

test("past, undated and pictureless works are left out, and the first list's date wins", () => {
  const items = upcomingItems(
    [{ results: [film(1, "2027-01-10"), film(2, "2026-12-01"), film(3, null), film(4, "2027-02-01", { poster_path: null })] },
     { results: [film(1, "2027-01-01"), film(5, "2027-03-01")] }, null],
    "movie", "2026-12-24", "2027-06-23", 10);
  assert.deepEqual(items.map((item) => [item.id, item.date]), [[1, "2027-01-10"], [5, "2027-03-01"]]);
  assert.equal(upcomingItems([{ results: Array.from({ length: 20 }, (_, i) => film(i + 1, "2027-01-01")) }], "movie", "2026-12-24", "2027-06-23", 7).length, 7);
});

test("asks TMDB five times, most awaited first, and answers in order of days", async () => {
  const asked: URL[] = [];
  const tmdb = new TMDB("test", async (input) => {
    const url = new URL(String(input));
    if (/\/(tv|movie)\/\d+$/.test(url.pathname)) return new Response(null, { status: 404 });
    asked.push(url);
    if (url.pathname.endsWith("/tv")) return Response.json({ results: url.searchParams.has("with_original_language") ? [series(3, "2026-12-31")] : [series(1, "2027-02-01")] });
    return Response.json({ results: url.searchParams.has("region") ? [film(1, "2027-01-01")] : [film(1, "2026-12-30"), film(9, "2027-05-01")] });
  }, null);
  const value = await upcoming(tmdb, "zh-CN", now);
  // A film and a series may share an id.
  assert.deepEqual(value.items.map((item) => `${item.mediaType}:${item.id}`), ["tv:3", "movie:1", "tv:1", "movie:9"]);
  assert.equal(value.items[1].date, "2027-01-01");
  assert.equal(asked.length, 5);
  assert.ok(asked.every((url) => url.searchParams.get("sort_by") === "popularity.desc"));
  const cinemas = asked.filter((url) => url.searchParams.has("region"));
  assert.ok(cinemas.every((url) => url.searchParams.get("region") === "CN" && url.searchParams.get("with_release_type") === "2|3"));
  assert.ok(asked.some((url) => url.searchParams.get("with_original_language") === "zh"));
});

test("a failure is an error, not an empty list", async () => {
  const tmdb = new TMDB("test", async () => new Response(null, { status: 500 }), null);
  await assert.rejects(() => upcoming(tmdb, "zh-CN", now));
});

test("every app language is accepted, Korean too", () => {
  assert.deepEqual([...LANGUAGES].sort(), ["en-US", "ja-JP", "ko-KR", "zh-CN", "zh-HK", "zh-TW"]);
});
