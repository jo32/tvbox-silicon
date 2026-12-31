import assert from "node:assert/strict";
import { test } from "node:test";
import { catalog } from "../src/catalog.ts";
import { chineseName, isChinese } from "../src/chinese-names.ts";
import { TMDB } from "../src/tmdb.ts";

test("a Japanese or Korean name is not a Chinese one", () => {
  assert.deepEqual(["黑寡妇", "Black Widow", "鬼滅の刃", "런닝맨", "X档案"].map(isChinese), [true, false, false, false, true]);
});

test("the viewer's own region first, then the others, then alternative titles", () => {
  const page = { translations: { translations: [
    { iso_639_1: "zh", iso_3166_1: "CN", data: { title: "" } }, { iso_639_1: "zh", iso_3166_1: "TW", data: { title: "捍衛戰士" } }] },
    alternative_titles: { titles: [{ iso_3166_1: "US", title: "TG2" }, { iso_3166_1: "CN", title: "壮志凌云2" }] } };
  assert.equal(chineseName(page, "movie", "zh-CN"), "捍衛戰士");
  assert.equal(chineseName({ alternative_titles: page.alternative_titles }, "movie", "zh-CN"), "壮志凌云2");
  assert.equal(chineseName(null, "movie", "zh-CN"), null);
});

test("a list reads only the pages of titles without a Chinese name, and only for a Chinese viewer; a failed page changes nothing", async () => {
  let pages: string[] = [];
  const tmdb = new TMDB("test", async (input) => {
    const path = new URL(String(input)).pathname;
    if (path === "/3/movie/popular") return Response.json({ results: [{ id: 1, title: "黑寡妇" }, { id: 2, title: "Top Gun" }, { id: 3, title: "Broken" }] });
    pages.push(path);
    return path === "/3/movie/3" ? new Response(null, { status: 500 })
      : Response.json({ alternative_titles: { titles: [{ iso_3166_1: "CN", title: "壮志凌云" }] } });
  }, null);
  const names = async (language: string) => (await catalog(tmdb, "movies", language, 1)).items.map((item: any) => item.name);
  assert.deepEqual(await names("zh-CN"), ["黑寡妇", "壮志凌云", "Broken"]);
  assert.deepEqual(pages.sort(), ["/3/movie/2", "/3/movie/3"]);
  pages = [];
  assert.deepEqual(await names("en-US"), ["黑寡妇", "Top Gun", "Broken"]);
  assert.deepEqual(pages, []);
});
