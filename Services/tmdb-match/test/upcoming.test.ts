import assert from "node:assert/strict";
import { test } from "node:test";
import { isUpcomingRegion, regionLanguage, upcoming, upcomingItems, upcomingWindow } from "../src/catalog.ts";
import { TMDB } from "../src/tmdb.ts";

const film = (id: number, date: string | null, extra: Record<string, unknown> = {}) => ({
  id, title: `Film ${id}`, release_date: date, poster_path: `/p${id}.jpg`, ...extra,
});
const series = (id: number, date: string | null, extra: Record<string, unknown> = {}) => ({
  id, name: `Series ${id}`, first_air_date: date, poster_path: `/s${id}.jpg`, ...extra,
});

test("the window starts today and covers six months", () => {
  assert.deepEqual(upcomingWindow(new Date("2026-12-25T04:00:00Z")), { from: "2026-12-25", to: "2027-06-23" });
  assert.deepEqual(upcomingWindow(new Date("2026-12-25T04:00:00Z"), 1), { from: "2026-12-25", to: "2026-12-26" });
});

test("only the region's own list is served", () => {
  assert.equal(isUpcomingRegion("CN"), true);
  assert.equal(isUpcomingRegion("KR"), true);
  assert.equal(isUpcomingRegion("cn"), false);
  assert.equal(isUpcomingRegion("FR"), false);
  assert.equal(regionLanguage("CN"), "zh");
  assert.equal(regionLanguage("GB"), "en");
  assert.equal(regionLanguage("FR"), undefined);
});

test("dates outside the window and undated rows are left out, soonest first", () => {
  const items = upcomingItems(
    [film(1, "2027-01-10"), film(2, "2026-12-20"), film(3, null)],
    [series(1, "2026-12-26"), series(2, "2026-12-26")],
    "2026-12-25", "2027-06-23");
  // Soonest first: the series' date comes before the film's, whatever order the two lists arrive in.
  assert.deepEqual(items.map((item) => `${item.mediaType}:${item.id}`), ["tv:1", "tv:2", "movie:1"]);
  // The two series share a date, so their identities decide, and the list reads the same twice.
  assert.equal(items[0].date, "2026-12-26");
});

test("a work listed twice is shown once, and the list is capped", () => {
  const items = upcomingItems([film(1, "2027-01-01"), film(1, "2027-01-01")], [], "2026-12-25", "2027-06-23");
  assert.equal(items.length, 1);
  const many = upcomingItems(Array.from({ length: 80 }, (_, index) => film(index + 1, "2027-01-0" + ((index % 9) + 1))),
    [], "2026-12-25", "2027-06-23", 60);
  assert.equal(many.length, 60);
});

test("the list asks discover once per media type, in the region's dates", async () => {
  const asked: string[] = [];
  const tmdb = new TMDB("test", async (input) => {
    const url = String(input);
    asked.push(url);
    if (url.includes("/discover/movie")) {
      return Response.json({ results: [film(1, "2027-01-01", { media_type: "movie" }), film(2, "2026-01-01")] });
    }
    assert.equal(url.includes("/discover/tv"), true);
    return Response.json({ results: [series(3, "2026-12-31")] });
  }, null);
  const value = await upcoming(tmdb, "zh-CN", "CN", new Date("2026-12-25T00:00:00Z"));
  assert.deepEqual(value.items.map((item) => `${item.mediaType}:${item.id}`), ["tv:3", "movie:1"]);
  assert.equal(value.region, "CN");
  assert.equal(asked.length, 2);
  const films = new URL(asked.find((url) => url.includes("/discover/movie"))!, "https://example.com");
  assert.equal(films.searchParams.get("region"), "CN");
  assert.equal(films.searchParams.get("with_release_type"), "1|2|3");
  // Soonest first: discover's own order is by popularity, which is not what a "coming soon" row shows.
  assert.equal(films.searchParams.get("sort_by"), "primary_release_date.asc");
  const seriesQuery = new URL(asked.find((url) => url.includes("/discover/tv"))!, "https://example.com");
  assert.equal(seriesQuery.searchParams.get("with_original_language"), "zh");
});

test("an answer from TMDB that fails is reported, not served as an empty list", async () => {
  const tmdb = new TMDB("test", async () => new Response(null, { status: 500 }), null);
  await assert.rejects(() => upcoming(tmdb, "zh-CN", "CN", new Date("2026-12-25T00:00:00Z")));
});
