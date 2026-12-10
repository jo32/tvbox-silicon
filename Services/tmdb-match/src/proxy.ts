// The app's opt-in relay (Settings › "Load Pictures and Info Through Yingxia"): on networks that block or crawl
// TMDB's, Douban's, Bangumi's or IMDb's own hosts, the app sends those pictures and the few lookups it makes itself
// through /v1/proxy/<host><path>?<query> here instead. Only the hosts and paths below are relayed, so this is not an
// open proxy, and pictures must answer as pictures: video never comes through here.

export interface Relay {
  host: RegExp;
  path: RegExp;
  /** A picture; an API's answer, passed on whatever it is; or a JSON file, which must answer as one. */
  kind: "image" | "api" | "json";
  /** Sent upstream as the Referer (and Origin), whatever the app sent: these hosts refuse requests without theirs. */
  referer?: string;
  origin?: string;
  post?: boolean;
  /** A second test the path must pass as well: on a host shared by everyone, only these paths. */
  only?: RegExp;
  /** Seconds the edge keeps an API answer; pictures are kept 30 days. */
  keep?: number;
}

const PICTURE = /^\/[\w./%-]+\.(?:jpe?g|png|webp|gif|svg|avif)$/i;
/** The badge packs users shared (Settings › Video Tag Style), and their pictures: their hosts are blocked in China. */
const REX_M = /^\/zxxlxj\/rex-m\/[\w./%-]+$/;

export const RELAYS: Relay[] = [
  { host: /^images?\.tmdb\.org$/, path: /^\/t\/p\/[a-z0-9_]+\/[\w.-]+\.(?:jpe?g|png|webp|svg)$/i, kind: "image" },
  { host: /^img\d+\.doubanio\.com$/, path: PICTURE, kind: "image", referer: "https://movie.douban.com/" },
  { host: /^lain\.bgm\.tv$/, path: PICTURE, kind: "image" },
  { host: /^m\.douban\.com$/, path: /^\/rexxar\/api\/v2\/[\w/]+$/, kind: "api", referer: "https://m.douban.com/movie/", keep: 3600 },
  { host: /^www\.douban\.com$/, path: /^\/j\/search_suggest$/, kind: "api", referer: "https://www.douban.com/", keep: 3600 },
  { host: /^query\.wikidata\.org$/, path: /^\/sparql$/, kind: "api", keep: 86400 },
  { host: /^raw\.githubusercontent\.com$/, path: /^\/zxxlxj\/rex-m\/[\w./%-]+\.json$/i, kind: "json", keep: 3600 },
  { host: /^raw\.githubusercontent\.com$/, path: PICTURE, kind: "image", only: REX_M },
  { host: /^streambridge-studio-markers\.vercel\.app$/, path: /^\/[\w./%-]+\.json$/i, kind: "json", keep: 3600 },
  { host: /^streambridge-studio-markers\.vercel\.app$/, path: PICTURE, kind: "image" },
  { host: /^api\.graphql\.imdb\.com$/, path: /^\/$/, kind: "api", referer: "https://www.imdb.com/", origin: "https://www.imdb.com", post: true },
];

/** Headers the app's request may pass on; cookies and anything else stay behind. */
const PASSED = ["accept", "accept-language", "content-type", "user-agent", "x-imdb-client-name"];

/** The upstream address and its rule for /v1/proxy/<rest>, or null when it isn't one this Worker relays. */
export function relayTarget(rest: string, search: string): { url: string; relay: Relay } | null {
  const slash = rest.indexOf("/");
  if (slash <= 0) return null;
  const host = rest.slice(0, slash).toLowerCase(), path = rest.slice(slash);
  if (path.includes("..") || path.includes("//")) return null;
  const relay = RELAYS.find((r) => r.host.test(host) && r.path.test(path) && (r.only?.test(path) ?? true));
  return relay ? { url: `https://${host}${path}${search}`, relay } : null;
}

const MAX_BODY = 64 * 1024;

/** Marks an answer as this relay's: the app trusts only marked answers, and asks the host itself otherwise. */
export const MARK = "x-yingxia-proxy";

/** Fetches `url` for the app's request under `relay`, keeping only a picture for picture hosts. */
export async function forward(request: Request, url: string, relay: Relay, fetcher: typeof fetch = fetch): Promise<Response> {
  const method = request.method;
  if (method !== "GET" && !(relay.post && method === "POST")) return new Response(null, { status: 405 });
  const headers = new Headers();
  for (const name of PASSED) {
    const value = request.headers.get(name);
    if (value) headers.set(name, value);
  }
  if (relay.referer) headers.set("referer", relay.referer);
  if (relay.origin) headers.set("origin", relay.origin);
  let body: ArrayBuffer | undefined;
  if (method === "POST") {
    body = await request.arrayBuffer();
    if (body.byteLength > MAX_BODY) return new Response(null, { status: 413 });
  }
  const keep = relay.kind === "image" ? 30 * 86400 : relay.keep;
  const cf = method === "GET" && keep ? { cacheEverything: true, cacheTtl: keep } : undefined;
  const upstream = await fetcher(url, { method, headers, body, redirect: "follow", ...(cf ? { cf } : {}) } as RequestInit);
  const type = upstream.headers.get("content-type") ?? "";
  if (relay.kind === "image") {
    if (!upstream.ok || !type.startsWith("image/")) return new Response(null, { status: upstream.status === 404 ? 404 : 502 });
    return new Response(upstream.body, { headers: { "content-type": type, "cache-control": `public, max-age=${keep}, immutable`, [MARK]: "1" } });
  }
  if (relay.kind === "json") {
    const json = type.startsWith("application/json") || type.startsWith("text/plain");
    if (!upstream.ok || !json) return new Response(null, { status: upstream.status === 404 ? 404 : 502 });
    return new Response(upstream.body, { headers: { "content-type": "application/json; charset=utf-8", "cache-control": `public, max-age=${keep}`, [MARK]: "1" } });
  }
  // An API's own answer, failures too: the app reads Douban's 404 as "no such title".
  if (type.startsWith("video/") || type.startsWith("audio/") || type.includes("mpegurl")) return new Response(null, { status: 502 });
  const out = new Headers({ "cache-control": cf ? `public, max-age=${Math.min(keep ?? 0, 3600)}` : "no-store", [MARK]: "1" });
  if (type) out.set("content-type", type);
  return new Response(upstream.body, { status: upstream.status, headers: out });
}
