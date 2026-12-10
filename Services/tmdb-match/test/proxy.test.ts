import assert from "node:assert/strict";
import { test } from "node:test";
import { forward, relayTarget } from "../src/proxy.ts";

test("relays only the listed hosts and paths", () => {
  assert.equal(relayTarget("images.tmdb.org/t/p/w500/abc.jpg", "")?.url, "https://images.tmdb.org/t/p/w500/abc.jpg");
  assert.equal(relayTarget("image.tmdb.org/t/p/original/abc.png", "")?.relay.kind, "image");
  assert.equal(relayTarget("img9.doubanio.com/view/photo/s_ratio_poster/public/p2913485656.webp", "")?.relay.referer, "https://movie.douban.com/");
  assert.equal(relayTarget("lain.bgm.tv/r/400/pic/cover/l/ab/cd/1234_x.jpg", "")?.relay.kind, "image");
  assert.equal(relayTarget("m.douban.com/rexxar/api/v2/tv/36172040", "")?.relay.kind, "api");
  assert.equal(relayTarget("m.douban.com/rexxar/api/v2/subject_collection/movie_showing/items", "?start=0&count=30")?.url,
    "https://m.douban.com/rexxar/api/v2/subject_collection/movie_showing/items?start=0&count=30");
  assert.equal(relayTarget("query.wikidata.org/sparql", "?query=x&format=json")?.relay.keep, 86400);
  assert.equal(relayTarget("api.graphql.imdb.com/", "")?.relay.post, true);

  for (const rest of [
    "example.com/a.jpg", "images.tmdb.org/3/movie/1", "images.tmdb.org/t/p/w500/../x.jpg", "evil.com/images.tmdb.org/t/p/w500/a.jpg",
    "img9.doubanio.com/view/a.mp4", "m.douban.com/movie/subject/1", "www.douban.com/j/other", "imdb-video.media-imdb.com/x.mp4",
    "images.tmdb.org", "/images.tmdb.org/t/p/w500/a.jpg", "images.tmdb.org.evil.com/t/p/w500/a.jpg",
  ]) assert.equal(relayTarget(rest, ""), null, rest);
});

const fetcher = (answer: () => Response, seen: { url?: string; init?: RequestInit }[] = []) =>
  (async (url: string, init?: RequestInit) => { seen.push({ url, init }); return answer(); }) as unknown as typeof fetch;

test("pictures must answer as pictures and get the host's referer", async () => {
  const seen: { url?: string; init?: RequestInit }[] = [];
  const target = relayTarget("img1.doubanio.com/view/photo/m/public/p1.jpg", "")!;
  const request = new Request("https://w/v1/proxy/img1.doubanio.com/view/photo/m/public/p1.jpg", { headers: { referer: "https://evil/", cookie: "a=b", "user-agent": "Yingxia" } });
  const ok = await forward(request, target.url, target.relay, fetcher(() => new Response("img", { headers: { "content-type": "image/jpeg" } }), seen));
  assert.equal(ok.status, 200);
  assert.equal(ok.headers.get("content-type"), "image/jpeg");
  assert.equal(ok.headers.get("x-yingxia-proxy"), "1");
  const sent = new Headers(seen[0].init?.headers);
  assert.equal(sent.get("referer"), "https://movie.douban.com/");
  assert.equal(sent.get("cookie"), null);
  assert.equal(sent.get("user-agent"), "Yingxia");

  const html = await forward(request, target.url, target.relay, fetcher(() => new Response("<html>", { headers: { "content-type": "text/html" } })));
  assert.equal(html.status, 502);
  const video = await forward(request, target.url, target.relay, fetcher(() => new Response("x", { headers: { "content-type": "video/mp4" } })));
  assert.equal(video.status, 502);
  const missing = await forward(request, target.url, target.relay, fetcher(() => new Response(null, { status: 404 })));
  assert.equal(missing.status, 404);
});

test("APIs pass their own status and refuse other methods", async () => {
  const target = relayTarget("m.douban.com/rexxar/api/v2/movie/1", "")!;
  const gone = await forward(new Request("https://w/x"), target.url, target.relay, fetcher(() => Response.json({ msg: "not found" }, { status: 404 })));
  assert.equal(gone.status, 404);
  assert.equal(gone.headers.get("content-type"), "application/json");
  assert.equal(gone.headers.get("x-yingxia-proxy"), "1");
  const post = await forward(new Request("https://w/x", { method: "POST", body: "{}" }), target.url, target.relay, fetcher(() => new Response("")));
  assert.equal(post.status, 405);

  const imdb = relayTarget("api.graphql.imdb.com/", "")!;
  const seen: { url?: string; init?: RequestInit }[] = [];
  const answer = await forward(new Request("https://w/x", { method: "POST", body: "{\"query\":\"q\"}", headers: { "content-type": "application/json", "x-imdb-client-name": "imdb-web-next" } }),
    imdb.url, imdb.relay, fetcher(() => Response.json({ data: {} }), seen));
  assert.equal(answer.status, 200);
  const sent = new Headers(seen[0].init?.headers);
  assert.equal(sent.get("origin"), "https://www.imdb.com");
  assert.equal(sent.get("x-imdb-client-name"), "imdb-web-next");
  assert.equal(new TextDecoder().decode(seen[0].init?.body as ArrayBuffer), "{\"query\":\"q\"}");
  const stream = await forward(new Request("https://w/x", { method: "POST", body: "{}" }), imdb.url, imdb.relay,
    fetcher(() => new Response("#EXTM3U", { headers: { "content-type": "application/x-mpegurl" } })));
  assert.equal(stream.status, 502);
});

test("relays the shared badge packs and their pictures, and nothing else on their hosts", async () => {
  assert.equal(relayTarget("raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/pppboom.json", "")?.relay.kind, "json");
  assert.equal(relayTarget("raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/resource-icons/stream-001.png", "")?.relay.kind, "image");
  assert.equal(relayTarget("streambridge-studio-markers.vercel.app/badges-noframe.json", "")?.relay.kind, "json");
  assert.equal(relayTarget("streambridge-studio-markers.vercel.app/badges/tint19n/stream-001.png", "")?.relay.kind, "image");
  for (const rest of [
    "raw.githubusercontent.com/someone/else/main/a.json", "raw.githubusercontent.com/someone/else/main/a.png",
    "raw.githubusercontent.com/zxxlxj/rex-m/main/script.js", "raw.githubusercontent.com/zxxlxj/rex-m/main/video.mp4",
    "streambridge-studio-markers.vercel.app/index.html", "other.vercel.app/badges.json",
  ]) assert.equal(relayTarget(rest, ""), null, rest);

  const target = relayTarget("raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/pppboom.json", "")!;
  const request = new Request("https://w/v1/proxy/raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/pppboom.json");
  const ok = await forward(request, target.url, target.relay, fetcher(() => new Response("{}", { headers: { "content-type": "text/plain; charset=utf-8" } })));
  assert.equal(ok.status, 200);
  assert.equal(ok.headers.get("content-type"), "application/json; charset=utf-8");
  assert.equal(ok.headers.get("x-yingxia-proxy"), "1");
  assert.equal(await ok.text(), "{}");
  const html = await forward(request, target.url, target.relay, fetcher(() => new Response("<html>", { headers: { "content-type": "text/html" } })));
  assert.equal(html.status, 502);
  const gone = await forward(request, target.url, target.relay, fetcher(() => new Response("404", { status: 404, headers: { "content-type": "text/plain" } })));
  assert.equal(gone.status, 404);
});
