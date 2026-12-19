// node --test test/*.test.ts
import assert from "node:assert/strict";
import { test } from "node:test";
import { firstMessage, identify } from "../src/agent.ts";
import { plannedSearches, searchTitle, variantFor } from "../src/prefetch.ts";
import { TMDB } from "../src/tmdb.ts";

const json = (value: unknown) => new Response(JSON.stringify(value), { headers: { "content-type": "application/json" } });

test("searchTitle drops tags, season and episode markers, editions and drive-listing noise", () => {
  const cases: [string, string][] = [
    ["繁花", "繁花"],
    ["鸡皮疙瘩(剧版)第二季", "鸡皮疙瘩"],
    ["暗黑（第一至三季）", "暗黑"],
    ["伦敦生活 第一季", "伦敦生活"],
    ["怪奇物语 S01-S05", "怪奇物语"],
    ["黑客军团 Season 2", "黑客军团"],
    ["指环王：力量之戒 第三季 (2026) 共8集 4K 杜比视界", "指环王:力量之戒"],
    ["两京十五日(2026)更至16集[4K][古装/剧情][成毅/林更新]", "两京十五日"],
    ["《谷雨》(2026)【全30集 超前完结】【4K 超高清】【内置简体中文字幕】", "谷雨"],
    ["✅ ━━━━【从你的全世界路过 (2016)】【4K 60FPS高码】【国语中字】 ━━━━✅ 4月前", "从你的全世界路过"],
    ["【野兽之心】【4K/1080】【无水印收藏】 提取码：6666 7天前", "野兽之心"],
    ["名称：仙逆(2025)臻彩4K 更新169集", "仙逆"],
    ["花儿与少年8第八季 更11.13 最新一期", "花儿与少年8"],
    ["天龙八部.40集全.2003.国语中字", "天龙八部"],
    ["坏家伙们第二季粤语", "坏家伙们"],
    ["英雄联盟：双城之战第二季普通话版", "英雄联盟:双城之战"],
    ["无处逢生4K", "无处逢生"],
    ["一点就到家 (2020) 4K 高码", "一点就到家"],
    ["名侦探柯南剧场版", "名侦探柯南"],
    ["4K简中【赛博朋克：边缘行者 第二季】全10话（未删减）", "赛博朋克:边缘行者"],
    ["去你的岛 4K超清 高码率完整版", "去你的岛"],
    ["【电影】空枪.2026", "空枪"],
    ["复仇者联盟5 国音双音轨 4K.UHD蓝光原盘REMUX 杜比视界", "复仇者联盟5"],
    ["The Super Mario Bros Movie 2023 V2 UHD BluRay REMUX 2160p HEVC", "The Super Mario Bros Movie"],
    ["Dune.Part.Two.2024.2160p.WEB-DL.DDP5.1", "Dune Part Two"],
    ["妄人妄途.Maareesan.2025.1080p.NF.WEB-DL", "妄人妄途"],
    // Numbers and years that are the name stay.
    ["2012", "2012"],
    ["流浪地球2", "流浪地球2"],
    ["七十二家房客", "七十二家房客"],
  ];
  for (const [title, expected] of cases) assert.equal(searchTitle(title), expected, title);
});

test("plannedSearches: cleaned title, then the title as given, as the source's type or both", () => {
  assert.deepEqual(plannedSearches({ title: "繁花", type: "tv" }), [{ query: "繁花", type: "tv" }]);
  assert.deepEqual(plannedSearches({ title: "伦敦生活 第一季", type: "tv" }), [
    { query: "伦敦生活", type: "tv" },
    { query: "伦敦生活 第一季", type: "tv" },
  ]);
  assert.deepEqual(plannedSearches({ title: "不虚此行" }), [
    { query: "不虚此行", type: "tv" },
    { query: "不虚此行", type: "movie" },
  ]);
  assert.equal(plannedSearches({ title: "无处逢生4K", type: null }).length, 4);
});

test("variantFor is stable per key and gives about the asked share", () => {
  assert.equal(variantFor("2|繁花|2023|tv", 20), variantFor("2|繁花|2023|tv", 20));
  const keys = Array.from({ length: 4000 }, (_, index) => `2|title ${index}||`);
  assert.ok(keys.every((key) => variantFor(key, 0) === "control"));
  assert.ok(keys.every((key) => variantFor(key, 100) === "prefetch"));
  const share = keys.filter((key) => variantFor(key, 20) === "prefetch").length / keys.length;
  assert.ok(share > 0.17 && share < 0.23, String(share));
  // A key in the 20% stays in when the share grows.
  assert.ok(keys.filter((key) => variantFor(key, 20) === "prefetch").every((key) => variantFor(key, 50) === "prefetch"));
});

test("firstMessage is unchanged without prefetch", () => {
  const message = firstMessage({ title: "繁花" });
  assert.match(message, /^Which TMDB work is this source video\?\n\{/);
  assert.doesNotMatch(message, /already done/);
});

// A TMDB with one series (亚瑟罗宾, id 7) and one movie (id 8) found by 亚瑟罗宾; nothing for other queries.
function tmdb() {
  const requests: string[] = [];
  const value = new TMDB("t", async (url) => {
    requests.push(url);
    const query = decodeURIComponent(/query=([^&]*)/.exec(url)?.[1] ?? "");
    if (url.includes("/search/tv")) return json(query === "亚瑟罗宾" ? { total_results: 1, results: [{ id: 7, name: "亚瑟罗宾", first_air_date: "2019-01-01" }] } : { total_results: 0, results: [] });
    if (url.includes("/search/movie")) return json(query === "亚瑟罗宾" ? { total_results: 1, results: [{ id: 8, title: "亚瑟罗宾大电影", release_date: "2021-01-01" }] } : { total_results: 0, results: [] });
    if (url.includes("/tv/7?")) return json({ id: 7, name: "亚瑟罗宾", original_name: "Arthur", first_air_date: "2019-01-01", genres: [{ name: "动画" }], seasons: [{ season_number: 4, episode_count: 10 }] });
    if (url.includes("/movie/8?")) return json({ id: 8, title: "亚瑟罗宾大电影", release_date: "2021-01-01" });
    return new Response(null, { status: 404 });
  }, null);
  return { tmdb: value, requests };
}

function gemini(turns: any[][]) {
  const sent: any[] = [];
  const fetcher = async (_url: string, init?: RequestInit) => {
    sent.push(JSON.parse(String(init?.body)));
    const parts = turns.shift();
    return json({ candidates: [{ content: { role: "model", parts } }], usageMetadata: { totalTokenCount: 100 } });
  };
  return { model: { key: "k", model: "m", fetcher }, sent };
}
const call = (name: string, args: unknown) => ({ functionCall: { name, args, id: name }, thoughtSignature: "sig" });

test("with prefetch the first message holds the searches done, with details, and the model can submit at once", async () => {
  const { tmdb: client, requests } = tmdb();
  const { model, sent } = gemini([[call("submit", { status: "matched", mediaType: "tv", id: 7, season: 4, confidence: 0.95, reason: "Name fits." })]]);
  const events: any[] = [];
  const outcome = await identify({ title: "亚瑟罗宾第四季" }, client, model, (event) => events.push(event), undefined, undefined, true);
  assert.equal(outcome.turns, 1);
  assert.equal(outcome.verdict.status, "matched");
  assert.equal(outcome.verdict.id, 7);
  // Cleaned and as given, each as series and movie: 4 searches, counted against the limit.
  assert.equal(outcome.used.searches, 4);
  assert.deepEqual(events.filter((event) => event.step === "search").map((event) => event.query), ["亚瑟罗宾", "亚瑟罗宾第四季"]);
  const text: string = sent[0].contents[0].parts[0].text;
  assert.match(text, /^Which TMDB work is this source video\?/);
  assert.match(text, /These searches are already done for you/);
  assert.match(text, /submit it now, in this turn/);
  const done = JSON.parse(text.split("\n").find((line) => line.startsWith("["))!);
  assert.deepEqual(done.map((entry: any) => [entry.query, entry.type, entry.total]), [
    ["亚瑟罗宾", "tv", 1],
    ["亚瑟罗宾", "movie", 1],
    ["亚瑟罗宾第四季", "tv", 0],
    ["亚瑟罗宾第四季", "movie", 0],
  ]);
  // The same details the search tool attaches to its first results.
  assert.equal(done[0].results[0].originalName, "Arthur");
  assert.deepEqual(done[0].results[0].genres, ["动画"]);
  assert.equal(done[0].results[0].poster, undefined);
  assert.equal(done[2].results, "No results.");
  // 4 searches and 2 details; the prompt and tools are the same as without prefetch.
  assert.equal(requests.length, 6);
  assert.equal(sent[0].systemInstruction.parts[0].text.length > 0, true);
});

test("prefetched searches count toward the limit, and a result repeated by a later search is listed once", async () => {
  const requests: string[] = [];
  const client = new TMDB("t", async (url) => {
    requests.push(url);
    if (url.includes("/search/tv")) return json({ total_results: 1, results: [{ id: 7, name: "繁花", first_air_date: "2023-12-27" }] });
    return json({ id: 7, name: "繁花", first_air_date: "2023-12-27", seasons: [] });
  }, null);
  const { model, sent } = gemini([
    [call("search", { query: "Blossoms Shanghai", type: "tv" })],
    [call("submit", { status: "matched", mediaType: "tv", id: 7, season: 1, confidence: 0.9, reason: "x" })],
  ]);
  const outcome = await identify({ title: "繁花 第一季", type: "tv" }, client, model, () => {}, { searches: 2, details: 6, seasons: 3, turns: 10 }, undefined, true);
  assert.equal(outcome.verdict.id, 7);
  const done = JSON.parse(sent[0].contents[0].parts[0].text.split("\n").find((line: string) => line.startsWith("[")));
  assert.equal(done[0].results.length, 1);
  assert.deepEqual(done[1].results, []);
  assert.equal(done[1].alsoAbove, 1);
  // The model's own search found the limit used up.
  assert.match(JSON.stringify(sent[1].contents[2].parts[0].functionResponse.response.result), /No searches left/);
});

test("OpenAI gets the same first message with prefetch", async () => {
  const { tmdb: client } = tmdb();
  const sent: any[] = [];
  const config = {
    provider: "openai" as const, key: "k", model: "gpt-6-luna",
    fetcher: async (_url: string, init?: RequestInit) => {
      sent.push(JSON.parse(String(init?.body)));
      const args = { status: "matched", mediaType: "tv", id: 7, season: 1, confidence: 0.9, reason: "x" };
      return Response.json({ status: "completed", output: [{ type: "function_call", id: "fc_1", call_id: "1", name: "submit", arguments: JSON.stringify(args) }], usage: { total_tokens: 10 } });
    },
  };
  const outcome = await identify({ title: "亚瑟罗宾", type: "tv" }, client, config, () => {}, undefined, undefined, true);
  assert.equal(outcome.verdict.id, 7);
  assert.equal(outcome.turns, 1);
  assert.match(JSON.stringify(sent[0].input[0].content), /These searches are already done for you/);
});
