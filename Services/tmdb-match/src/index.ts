// Finds the TMDB movie or series behind a source's video for the app's detail page (Sources/TVCore/TMDBMatch.swift).
// An AI agent searches TMDB (src/agent.ts); its answer is kept in D1 by title, so the next viewer of the same
// title, on any source, gets it at once. The app sees progress while the agent works: the answer is a stream of
// JSON lines, the last one the result. TMDB's own answers are cached per data center for a day (src/tmdb.ts).
// It also works the other way: each matched source video is linked to its TMDB work, so a TMDB title found with
// /v1/search lists the source videos viewers found it on (/v1/sources).
import { identify, ModelError, prefix, type Source, type Verdict } from "./agent.ts";
import { skipReason } from "./skip.ts";
import { variantFor } from "./prefetch.ts";
import { SKIP_REASON, sourceSkip, sourceSkipMode, type SourceStats } from "./source-skip.ts";
import { cacheKey, readSource, readSourceVideo, type SourceVideo, text } from "./source.ts";
import { brief, details } from "./details.ts";
import { type Fetcher, image, type MediaType, TMDB, UpstreamError } from "./tmdb.ts";
import { DurableObject } from "cloudflare:workers";
import { catalogPerson } from "./catalog-person.ts";
import { catalogSearch, readCatalogSearch } from "./catalog-search.ts";
import { catalog, catalogCollections, isCatalogFeed, isUpcomingRegion, upcoming } from "./catalog.ts";
import { featured } from "./featured.ts";
import { modelConfig } from "./provider.ts";
import { d1RatingStore, type RatingSource, readLibraryTitles, rememberingStore, titleKey, Trakt, TRAKT_API, withRatings } from "./ratings.ts";
import type { DoubanTitle } from "./douban.ts";
import { forward, relayTarget } from "./proxy.ts";
import { doubanTMDB, readItems } from "./douban-tmdb.ts";
import { answer } from "./answers.ts";
import { attestRoute, type AttestEnv } from "./attest-routes.ts";
import { classify, routeGroup } from "./attest.ts";
import { guard, type GuardEnv } from "./guard.ts";
import { buildCalendar, type Calendar, calendarFor, type CalendarKind, type CalendarStore, coverSource, isRegion, servingCovers } from "./calendar.ts";

interface Env extends AttestEnv, GuardEnv {
  DB: D1Database;
  GEMINI_RELAY: DurableObjectNamespace<GeminiRelay>;
  MATCH_LIMITER: RateLimit;
  DETAILS_LIMITER: RateLimit;
  CATALOG_SEARCH_LIMITER: RateLimit;
  // Secrets: wrangler secret put OPENAI_API_KEY / GEMINI_API_KEY / TMDB_TOKEN (TMDB's v4 read access token).
  AI_PROVIDER?: string;
  OPENAI_API_KEY?: string;
  OPENAI_MODEL?: string;
  GEMINI_API_KEY: string;
  TMDB_TOKEN: string;
  GEMINI_MODEL: string;
  // Trakt app's client ID (wrangler secret put TRAKT_CLIENT_ID): other sites' ratings (src/ratings.ts). None: no ratings.
  TRAKT_CLIENT_ID?: string;
  // Agent runs a day, all viewers together: a cap on what a flood of new titles (or abuse) can cost.
  DAILY_RUNS: string;
  // Percent of titles whose first searches the Worker runs before the model's first turn (src/prefetch.ts); 0 = none.
  PREFETCH_PERCENT?: string;
  // The per-source rule (src/source-skip.ts): on | shadow | off.
  SOURCE_SKIP?: string;
}

const MAX_BODY = 64 * 1024;
const DAY = 86400;
// How long an answer stands. TMDB adds titles every day, so "not found" is asked again sooner.
const KEEP = { matched: 120 * DAY, ambiguous: 30 * DAY, notFound: 7 * DAY };
// An AI-generated video or a short drama won't turn up on TMDB later: keep that answer as long as a match.
const keep = (verdict: Verdict) => (verdict.status === "notFound" && /^(AI-generated|Short drama)/i.test(verdict.reason) ? KEEP.matched : KEEP[verdict.status]);
const LANGUAGES = new Set(["zh-CN", "zh-TW", "zh-HK", "en-US", "ja-JP"]);

interface Row {
  key: string;
  status: Verdict["status"];
  media_type: MediaType | null;
  tmdb_id: number | null;
  season: number | null;
  numbering: Verdict["numbering"];
  episode_offset: number;
  confidence: number;
  unmatched: string;
  reason: string;
  candidates: string;
}

function ratingSource(env: Env, ctx: ExecutionContext): RatingSource {
  return { store: rememberingStore(d1RatingStore(env.DB)), trakt: env.TRAKT_CLIENT_ID ? new Trakt(env.TRAKT_CLIENT_ID, traktRelay(env)) : null, now: Math.floor(Date.now() / 1000),
    wait: (job) => ctx.waitUntil(job), douban: (input, init) => fetch(input, init) };
}
const catalogKey = (item: any) => titleKey(item?.mediaType, item?.id);
const names = (...values: unknown[]) => values.filter((value): value is string => typeof value === "string" && value.trim() !== "");
// A list title Douban should score: one whose own TMDB score doesn't show (no score, or under 10 votes, as the app
// hides those).
const catalogTitle = (item: any): DoubanTitle | null => {
  if (!catalogKey(item) || (typeof item.rating === "number" && item.rating > 0 && (item.votes ?? 10) >= 10)) return null;
  return { type: item.mediaType, id: item.id, names: names(item.name, item.originalName), year: Number.isInteger(item.year) ? item.year : undefined };
};
// A calendar title with no score of its own (TMDB's for series, Bangumi's for anime).
const calendarTitle = (item: any): DoubanTitle | null => {
  if (!titleKey(item?.tmdb?.type, item?.tmdb?.id) || (typeof item.rating === "number" && item.rating > 0)) return null;
  return { type: item.tmdb.type, id: item.tmdb.id, names: names(item.title, item.originalTitle) };
};
async function rated<T extends object | null>(value: T, source?: RatingSource): Promise<T> {
  return value && source ? (await withRatings([value], catalogKey, source))[0] : value;
}

// What the app gets: the verdict, the candidates to choose from, and for a match its details.
async function result(tmdb: TMDB, verdict: Verdict, candidates: unknown[], language: string, cached: boolean, ratings?: RatingSource) {
  const matched = verdict.status === "matched" && verdict.mediaType && verdict.id !== null;
  return {
    type: "result",
    status: verdict.status,
    match: matched
      ? { mediaType: verdict.mediaType, id: verdict.id, season: verdict.season, numbering: verdict.numbering, offset: verdict.offset, confidence: verdict.confidence, unmatched: verdict.unmatched }
      : null,
    season: verdict.season,
    numbering: verdict.numbering,
    unmatched: verdict.unmatched,
    candidates,
    details: matched ? await rated(await details(tmdb, verdict.mediaType!, verdict.id!, language, verdict.season), ratings) : null,
    cached,
  };
}

function fromRow(row: Row): Verdict {
  const candidates = JSON.parse(row.candidates || "[]");
  return {
    status: row.status,
    mediaType: row.media_type,
    id: row.tmdb_id,
    season: row.season,
    numbering: row.numbering,
    offset: row.episode_offset ?? 0,
    confidence: row.confidence,
    unmatched: row.unmatched,
    reason: row.reason,
    candidates: candidates.map((item: any) => ({ mediaType: item.mediaType, id: item.id })),
  };
}

const GEMINI = "https://generativelanguage.googleapis.com/";
const OPENAI = "https://api.openai.com/v1/";

interface RelayReply {
  status: number;
  headers: [string, string][];
  body: ArrayBuffer;
}

// Gemini turns away calls from some places Cloudflare runs Workers (Hong Kong, where viewers in China land:
// "User location is not supported"), and a placement hint did not change what Google sees. A Durable Object made
// with a location hint does run there, so the model's calls go out through one in eastern North America.
// OpenAI uses the US jurisdiction (a hint alone isn't a guarantee). Keep the existing class and binding names.
export class GeminiRelay extends DurableObject<Env> {
  private pending: { target: string; body: string; resolve: (reply: RelayReply) => void; reject: (error: unknown) => void }[] = [];

  async fetch(request: Request) {
    const target = request.headers.get("x-model-target") ?? request.url;
    if (target.startsWith(TRAKT_API) && request.method === "GET") return fetch(target, { headers: request.headers });
    if (!target.startsWith(GEMINI) && !target.startsWith(OPENAI)) return new Response(null, { status: 400 });
    const headers = new Headers(request.headers);
    headers.delete("x-model-target");
    if (target.startsWith(OPENAI)) {
      const body = await request.text();
      // An alarm has its own server-side request context, independent of the viewer's edge metadata.
      const reply = await new Promise<RelayReply>((resolve, reject) => {
        this.pending.push({ target, body, resolve, reject });
        void this.ctx.storage.setAlarm(Date.now()).catch(reject);
      });
      return new Response(reply.body, { status: reply.status, headers: reply.headers });
    }
    return fetch(target, { method: "POST", headers, body: request.body });
  }

  async alarm() {
    const requests = this.pending.splice(0);
    await Promise.all(requests.map(async ({ target, body, resolve, reject }) => {
      // A timer of our own, cleared as soon as the answer is in. AbortSignal.timeout's timer can't be cleared: it kept
      // the object from hibernating, and billed as busy, for the full 60 seconds after every ~2-second call.
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(new Error("model call timed out")), 60_000);
      try {
        const response = await fetch(target, {
          method: "POST",
          headers: { authorization: `Bearer ${this.env.OPENAI_API_KEY}`, "content-type": "application/json", "accept-encoding": "identity" },
          body,
          signal: controller.signal,
        });
        // Streams belong to their event: only buffered bytes cross back into the waiting fetch handler.
        resolve({ status: response.status, headers: [...response.headers], body: await response.arrayBuffer() });
      } catch (error) {
        reject(error);
      } finally {
        clearTimeout(timer);
      }
    }));
  }
}

// Trakt's edge turned away the Worker's direct calls (HTTP 429, "error code: 1015": its Cloudflare rate limit for the
// address Workers share) when tested on 2026-11-29, so its calls go out from the North American relays, as Gemini's do.
function traktRelay(env: Env): Fetcher {
  return (url, init) => {
    const stub = env.GEMINI_RELAY.get(env.GEMINI_RELAY.idFromName(`trakt-${Math.floor(Math.random() * 4)}`), { locationHint: "enam" });
    return stub.fetch(url, { ...init, method: "GET" });
  };
}

// A few relays, so one busy object doesn't hold up every lookup.
function relay(env: Env): Fetcher {
  return (url, init) => {
    const openai = url.startsWith(OPENAI);
    const namespace = openai ? env.GEMINI_RELAY.jurisdiction("us") : env.GEMINI_RELAY;
    const name = `${openai ? "openai" : "gemini"}-${Math.floor(Math.random() * 4)}`;
    const stub = namespace.get(namespace.idFromName(name), { locationHint: "enam" });
    if (!openai) return stub.fetch(url, init);
    const headers = new Headers(init?.headers);
    headers.set("x-model-target", url);
    return stub.fetch("https://model-relay.internal/", { ...init, headers });
  };
}

// Gemini's context cache for the prefix every model call starts with (instructions and tools, about 1,600 tokens):
// cached tokens cost a tenth. One cache serves every run for an hour; D1 keeps its name so other isolates use it too,
// and a run that finds none (or one about to expire) makes the next. A new prompt, tool or model makes a new one.
const CACHE_TTL = 3600;
let prefixCache: { version: string; name: string; expires: number } | null = null;

async function cachedPrefix(env: Env): Promise<string | undefined> {
  const bytes = new TextEncoder().encode(env.GEMINI_MODEL + JSON.stringify(prefix()));
  const version = [...new Uint8Array(await crypto.subtle.digest("SHA-256", bytes))].slice(0, 8).map((b) => b.toString(16).padStart(2, "0")).join("");
  const now = Math.floor(Date.now() / 1000);
  // Five minutes' margin: a run lasts well under that.
  if (prefixCache?.version === version && prefixCache.expires > now + 300) return prefixCache.name || undefined;
  const row = await env.DB.prepare("SELECT name, expires FROM gemini_cache WHERE version = ? AND expires > ?").bind(version, now + 300).first<{ name: string; expires: number }>();
  if (row) {
    prefixCache = { version, ...row };
    return row.name;
  }
  try {
    const response = await relay(env)(`${GEMINI}v1beta/cachedContents`, {
      method: "POST",
      headers: { "x-goog-api-key": env.GEMINI_API_KEY, "content-type": "application/json" },
      body: JSON.stringify({ model: `models/${env.GEMINI_MODEL}`, ...prefix(), ttl: `${CACHE_TTL}s` }),
    });
    if (!response.ok) throw new Error(`${response.status}: ${(await response.text()).slice(0, 500)}`);
    const value: any = await response.json();
    const expires = Math.floor(Date.parse(value.expireTime) / 1000) || now + CACHE_TTL;
    await env.DB.prepare("INSERT OR REPLACE INTO gemini_cache (version, name, expires) VALUES (?, ?, ?)").bind(version, value.name, expires).run();
    prefixCache = { version, name: value.name, expires };
    return value.name;
  } catch (error) {
    // Runs work without it, at full price; try again in ten minutes rather than on every run.
    console.warn("Gemini cache not made:", (error as Error).message);
    prefixCache = { version, name: "", expires: now + 600 + 300 };
    return undefined;
  }
}

async function forgetPrefix(env: Env, name: string) {
  prefixCache = null;
  await env.DB.prepare("DELETE FROM gemini_cache WHERE name = ?").bind(name).run();
}

// Requests for the same title in this isolate share one agent run.
const running = new Map<string, Promise<{ verdict: Verdict; candidates: unknown[] }>>();

async function match(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  if (Number(request.headers.get("content-length") ?? 0) > MAX_BODY) return new Response(null, { status: 413 });
  let body: any;
  try {
    body = JSON.parse((await request.text()).slice(0, MAX_BODY));
  } catch {
    return new Response(null, { status: 400 });
  }
  const source = readSource(body);
  if (!source) return new Response(null, { status: 400 });
  const video = readSourceVideo(body);
  const language = LANGUAGES.has(body?.language) ? body.language : "zh-CN";
  const key = cacheKey(source);
  const now = Math.floor(Date.now() / 1000);
  const tmdb = new TMDB(env.TMDB_TOKEN);

  const stream = new TransformStream<Uint8Array, Uint8Array>();
  const writer = stream.writable.getWriter();
  const encoder = new TextEncoder();
  // The viewer may leave mid-run; the run still finishes and is kept for the next one.
  const send = (event: Record<string, unknown>) => writer.write(encoder.encode(JSON.stringify(event) + "\n")).catch(() => undefined);

  const job = (async () => {
    try {
      // Adult videos and short dramas TMDB doesn't list: "not found" at once, without the model (skip.ts). Nothing is
      // kept or counted, since this costs nothing to work out again.
      const skipped = skipReason(source);
      if (skipped) {
        ctx.waitUntil(count(env, { skipped: 1 }));
        const verdict: Verdict = { status: "notFound", mediaType: null, id: null, season: null, numbering: "season", offset: 0, confidence: 1, unmatched: "", reason: skipped, candidates: [] };
        await send(await result(tmdb, verdict, [], language, true));
        return;
      }
      const row = await env.DB.prepare("SELECT * FROM matches WHERE key = ? AND expires > ?").bind(key, now).first<Row>();
      if (row) {
        ctx.waitUntil(env.DB.prepare("UPDATE matches SET hits = hits + 1 WHERE key = ?").bind(key).run());
        const verdict = fromRow(row);
        if (video) ctx.waitUntil(link(env, video, source, verdict, "agent"));
        await send(await result(tmdb, verdict, JSON.parse(row.candidates || "[]"), language, true, ratingSource(env, ctx)));
        return;
      }
      let run = running.get(key);
      if (run) {
        await send({ type: "progress", step: "waiting" });
      } else {
        // A source whose titles TMDB never has (src/source-skip.ts).
        const mode = sourceSkipMode(env.SOURCE_SKIP);
        const bySource = video && mode !== "off" ? sourceSkip(await sourceStats(env, video.source), mode) : null;
        if (bySource === "skip") {
          ctx.waitUntil(count(env, { skipped_source: 1 }));
          const verdict: Verdict = { status: "notFound", mediaType: null, id: null, season: null, numbering: "season", offset: 0, confidence: 1, unmatched: "", reason: SKIP_REASON, candidates: [] };
          await send(await result(tmdb, verdict, [], language, true));
          return;
        }
        if (bySource === "sample") ctx.waitUntil(count(env, { source_sampled: 1 }));
        if (!(await env.MATCH_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) {
          await send({ type: "error", code: "busy", message: "Too many lookups. Try again in a minute." });
          return;
        }
        const today = new Date().toISOString().slice(0, 10);
        const usage = await env.DB.prepare("INSERT INTO usage (day, runs) VALUES (?, 1) ON CONFLICT (day) DO UPDATE SET runs = runs + 1 RETURNING runs")
          .bind(today)
          .first<{ runs: number }>();
        // Counted for the record; a cap applies only when DAILY_RUNS is above 0 (none by default).
        const cap = Number(env.DAILY_RUNS || 0);
        if (cap > 0 && (usage?.runs ?? 0) > cap) {
          await send({ type: "error", code: "busy", message: "The lookup service is at its daily limit. Try again tomorrow." });
          return;
        }
        run = agent(source, key, tmdb, env, ctx, video, bySource, (event) => void send({ type: "progress", ...event }));
        running.set(key, run);
        run.finally(() => running.delete(key)).catch(() => undefined);
      }
      const { verdict, candidates } = await run;
      if (video) ctx.waitUntil(link(env, video, source, verdict, "agent"));
      await send({ type: "progress", step: verdict.status === "matched" ? "loading" : "done" });
      await send(await result(tmdb, verdict, candidates, language, false, ratingSource(env, ctx)));
    } catch (error) {
      // Failures are not answers: nothing is kept, and the app says the lookup failed rather than "not found".
      const code = error instanceof UpstreamError ? "upstream" : error instanceof ModelError ? "model" : "internal";
      console.error(code, (error as Error).message);
      await send({ type: "error", code, message: (error as Error).message.slice(0, 200) });
    } finally {
      await writer.close().catch(() => undefined);
    }
  })();
  ctx.waitUntil(job);
  return new Response(stream.readable, {
    headers: { "content-type": "application/x-ndjson; charset=utf-8", "cache-control": "no-store", "x-content-type-options": "nosniff" },
  });
}

// Adds to today's counters in `usage` (column names are this file's own, never a request's).
function count(env: Env, counters: Record<string, number>) {
  const columns = Object.keys(counters);
  return env.DB.prepare(
    `INSERT INTO usage (day, runs, ${columns.join(", ")}) VALUES (?, 0, ${columns.map(() => "?").join(", ")})
     ON CONFLICT (day) DO UPDATE SET ${columns.map((column) => `${column} = ${column} + excluded.${column}`).join(", ")}`,
  )
    .bind(new Date().toISOString().slice(0, 10), ...Object.values(counters))
    .run()
    .catch((error) => console.error("usage", (error as Error).message));
}

// source_stats rows, kept a few minutes per isolate: the rule needs 50 runs, so a few minutes' lag changes nothing.
const sourceCache = new Map<string, { stats: SourceStats | null; expires: number }>();
async function sourceStats(env: Env, source: string): Promise<SourceStats | null> {
  const kept = sourceCache.get(source);
  if (kept && kept.expires > Date.now()) return kept.stats;
  let stats: SourceStats | null;
  try {
    stats = await env.DB.prepare("SELECT runs, matched, ambiguous FROM source_stats WHERE source = ?").bind(source).first<SourceStats>();
  } catch (error) {
    console.error("source_stats", (error as Error).message);
    return null;
  }
  if (sourceCache.size > 2000) sourceCache.clear();
  sourceCache.set(source, { stats, expires: Date.now() + 5 * 60_000 });
  return stats;
}

// One model run for a source video, counted for the per-source rule.
function recordSource(env: Env, video: SourceVideo, status: Verdict["status"], tokens: number, now: number) {
  sourceCache.delete(video.source);
  return env.DB.prepare(
    `INSERT INTO source_stats (source, source_name, runs, matched, not_found, ambiguous, tokens, last) VALUES (?, ?, 1, ?, ?, ?, ?, ?)
     ON CONFLICT (source) DO UPDATE SET source_name = excluded.source_name, runs = runs + 1, matched = matched + excluded.matched,
       not_found = not_found + excluded.not_found, ambiguous = ambiguous + excluded.ambiguous, tokens = tokens + excluded.tokens, last = excluded.last`,
  )
    .bind(video.source, video.sourceName, Number(status === "matched"), Number(status === "notFound"), Number(status === "ambiguous"), tokens, now)
    .run()
    .catch((error) => console.error("source_stats", (error as Error).message));
}

const WOULD_SKIP = { matched: "would_skip_matched", ambiguous: "would_skip_ambiguous", notFound: "would_skip_not_found" } as const;

// `bySource`: what the per-source rule said (src/source-skip.ts). A sampled run is kept out of the prefetch canary.
async function agent(
  source: Source,
  key: string,
  tmdb: TMDB,
  env: Env,
  ctx: ExecutionContext,
  video: SourceVideo | null,
  bySource: ReturnType<typeof sourceSkip>,
  progress: (event: Record<string, unknown>) => void,
) {
  const started = Date.now();
  const model = modelConfig(env);
  model.fetcher = relay(env);
  if (model.provider === "gemini") {
    const cache = await cachedPrefix(env);
    Object.assign(model, { cache, cacheLost: () => void forgetPrefix(env, cache!).catch(() => {}) });
  }
  const variant = bySource === "sample" ? "source-sample" : variantFor(key, Number(env.PREFETCH_PERCENT || 0));
  const outcome = await identify(source, tmdb, model, progress, undefined, undefined, variant === "prefetch");
  const { verdict, seen } = outcome;
  // The candidates as cards (name, year, poster), so a cached answer needs no search to show them.
  const candidates = verdict.candidates.map((item) => seen.get(`${item.mediaType}:${item.id}`)).filter(Boolean);
  const now = Math.floor(Date.now() / 1000);
  await env.DB.prepare(
    `INSERT OR REPLACE INTO matches (key, title, year, type, status, media_type, tmdb_id, season, numbering, episode_offset, confidence, unmatched,
       reason, candidates, model, turns, requests, tokens, cached_tokens, millis, created, expires, hits, variant, category, source, output_tokens)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?)`,
  )
    .bind(
      key,
      source.title,
      source.year ?? null,
      source.type ?? null,
      verdict.status,
      verdict.mediaType,
      verdict.id,
      verdict.season,
      verdict.numbering,
      verdict.offset,
      verdict.confidence,
      verdict.unmatched,
      verdict.reason,
      JSON.stringify(candidates),
      model.model,
      outcome.turns,
      tmdb.requests,
      outcome.tokens,
      outcome.cachedTokens,
      Date.now() - started,
      now,
      now + keep(verdict),
      variant,
      source.category ?? "",
      video?.source ?? "",
      outcome.outputTokens,
    )
    .run();
  if (video) ctx.waitUntil(recordSource(env, video, verdict.status, outcome.tokens, now));
  if (bySource === "shadow") ctx.waitUntil(count(env, { would_skip: 1, [WOULD_SKIP[verdict.status]]: 1, would_skip_tokens: outcome.tokens }));
  return { verdict, candidates };
}

// Links a source video to the work it was matched to. An agent's answer never replaces what a viewer picked.
async function link(env: Env, video: SourceVideo, source: Source, verdict: Pick<Verdict, "status" | "mediaType" | "id" | "season">, via: "agent" | "viewer") {
  if (verdict.status !== "matched" || !verdict.mediaType || verdict.id === null) return;
  await env.DB.prepare(
    `INSERT INTO links (source, item, source_name, title, year, media_type, tmdb_id, season, via, seen) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (source, item) DO UPDATE SET source_name = excluded.source_name, title = excluded.title, year = excluded.year,
       media_type = excluded.media_type, tmdb_id = excluded.tmdb_id, season = excluded.season, via = excluded.via, seen = excluded.seen
     WHERE links.via = 'agent' OR excluded.via = 'viewer'`,
  )
    .bind(video.source, video.item, video.sourceName, source.title, source.year ?? null, verdict.mediaType, verdict.id, verdict.season, via, Math.floor(Date.now() / 1000))
    .run()
    .catch((error) => console.error("link", (error as Error).message));
}

// The viewer picked the work for a source video in the app ("Not this title?"): others see that source for it too.
async function chosen(request: Request, env: Env): Promise<Response> {
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  let body: any;
  try {
    body = JSON.parse((await request.text()).slice(0, MAX_BODY));
  } catch {
    return new Response(null, { status: 400 });
  }
  const source = readSource(body?.request);
  const video = readSourceVideo(body?.request);
  const mediaType = body?.mediaType === "tv" || body?.mediaType === "movie" ? (body.mediaType as MediaType) : null;
  const id = Number(body?.id);
  if (!source || !video || !mediaType || !Number.isInteger(id) || id <= 0) return new Response(null, { status: 400 });
  const season = mediaType === "tv" && Number.isInteger(body?.season) && body.season >= 0 ? (body.season as number) : null;
  await link(env, video, source, { status: "matched", mediaType, id, season }, "viewer");
  return new Response(null, { status: 204 });
}

// TMDB's movies and series for a name, each with how many source videos are linked to it.
async function search(request: Request, env: Env): Promise<Response> {
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  const url = new URL(request.url);
  const query = text(url.searchParams.get("q"), 100);
  const language = url.searchParams.get("language") ?? "zh-CN";
  if (!query || !LANGUAGES.has(language)) return new Response(null, { status: 400 });
  try {
    const value = await new TMDB(env.TMDB_TOKEN).get("/search/multi", { query, language, page: 1, include_adult: "false" });
    const results = ((value?.results ?? []) as any[])
      .filter((item) => item.media_type === "tv" || item.media_type === "movie")
      .map((item) => ({ ...brief(item), votes: undefined, countries: undefined, originalLanguage: undefined, overview: text(item.overview, 300), backdrop: image(item.backdrop_path, "w780") }));
    const counts = new Map<string, number>();
    if (results.length) {
      const rows = await env.DB.prepare(
        `SELECT media_type, tmdb_id, COUNT(*) AS n FROM links WHERE tmdb_id IN (${results.map(() => "?").join(",")}) GROUP BY media_type, tmdb_id`,
      )
        .bind(...results.map((item) => item.id))
        .all<{ media_type: string; tmdb_id: number; n: number }>();
      for (const row of rows.results) counts.set(`${row.media_type}:${row.tmdb_id}`, row.n);
    }
    return Response.json(
      results.map((item) => ({ ...item, sources: counts.get(`${item.mediaType}:${item.id}`) ?? 0 })),
      { headers: { "cache-control": "no-store" } },
    );
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

// The source videos linked to a TMDB work, most recently seen first.
async function sources(request: Request, env: Env): Promise<Response> {
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  const url = new URL(request.url);
  const type = url.searchParams.get("type");
  const id = Number(url.searchParams.get("id"));
  if ((type !== "tv" && type !== "movie") || !Number.isInteger(id) || id <= 0) return new Response(null, { status: 400 });
  const rows = await env.DB.prepare(
    "SELECT source, source_name, item, title, year, season, seen FROM links WHERE tmdb_id = ? AND media_type = ? ORDER BY seen DESC LIMIT 200",
  )
    .bind(id, type)
    .all<{ source: string; source_name: string; item: string; title: string; year: string | null; season: number | null; seen: number }>();
  return Response.json(
    rows.results.map((row) => ({ source: row.source, sourceName: row.source_name, item: row.item, title: row.title, year: row.year, season: row.season, seen: row.seen })),
    { headers: { "cache-control": "no-store" } },
  );
}

// TMDB has no such work: answered 404, and not kept.
class NotFound extends Error {}

// One work's details, for a candidate the viewer picked, and for Discover's hero and Yingxia shelves (kept, src/answers.ts).
async function lookup(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  const url = new URL(request.url);
  const type = url.searchParams.get("type");
  const id = Number(url.searchParams.get("id"));
  const season = url.searchParams.get("season");
  const language = url.searchParams.get("language") ?? "zh-CN";
  if ((type !== "tv" && type !== "movie") || !Number.isInteger(id) || id <= 0 || !LANGUAGES.has(language)) return new Response(null, { status: 400 });
  const number = season !== null && /^\d{1,3}$/.test(season) ? Number(season) : null;
  try {
    return await answer(`details/${type}/${id}/${number ?? "-"}/${language}`, async () => {
      const value = await details(new TMDB(env.TMDB_TOKEN), type, id, language, number);
      if (!value) throw new NotFound();
      return rated(value, ratingSource(env, ctx));
    }, { wait: (job) => ctx.waitUntil(job) });
  } catch (error) {
    if (error instanceof NotFound) return new Response(null, { status: 404 });
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const { pathname } = new URL(request.url);
    // The guard first (src/guard.ts), with the request's App Attest pass; pictures (cover/proxy) without.
    const group = routeGroup(pathname);
    const seen = group ? await classify(request.headers, env.ATTEST_SECRET, Date.now(), env.PASS_SECRET) : undefined;
    const refused = await guard(request, env, { worker: "tmdb", route: group, appOnly: true, pass: seen?.pass, device: seen?.device });
    if (refused) return refused;
    // Server pass endpoints (src/attest-routes.ts).
    const attest = await attestRoute(request, env, ctx, pathname);
    if (attest) return attest;
    if (pathname === "/v1/match" && request.method === "POST") return match(request, env, ctx);
    if (pathname === "/v1/details" && request.method === "GET") return lookup(request, env, ctx);
    if (pathname === "/v1/catalog/search" && request.method === "GET") return searchCatalog(request, env, ctx);
    if (pathname === "/v1/catalog" && request.method === "GET") return browse(request, env, ctx);
    if (pathname === "/v1/catalog/collections" && request.method === "GET") return browseCollections(request, env, ctx);
    if (pathname === "/v1/catalog/upcoming" && request.method === "GET") return browseUpcoming(request, env, ctx);
    if (pathname === "/v1/search" && request.method === "GET") return search(request, env);
    if (pathname === "/v1/sources" && request.method === "GET") return sources(request, env);
    if (pathname === "/v1/link" && request.method === "POST") return chosen(request, env);
    if (pathname === "/v1/calendar" && request.method === "GET") return airing(request, env, ctx);
    if (pathname === "/v1/ratings" && request.method === "POST") return libraryRatings(request, env, ctx);
    if (pathname === "/v1/douban/tmdb" && request.method === "POST") return doubanMatches(request, env);
    if (pathname.startsWith("/v1/cover/") && request.method === "GET") return cover(request, ctx);
    if (pathname.startsWith("/v1/proxy/")) return proxied(request);
    return new Response(null, { status: 404 });
  },

  // Daily: drop answers that have run out, and old usage counts.
  async scheduled(_event: ScheduledController, env: Env) {
    const now = Math.floor(Date.now() / 1000);
    await env.DB.batch([
      env.DB.prepare("DELETE FROM matches WHERE expires < ?").bind(now),
      env.DB.prepare("DELETE FROM gemini_cache WHERE expires < ?").bind(now),
      env.DB.prepare("DELETE FROM usage WHERE day < ?").bind(new Date((now - 60 * DAY) * 1000).toISOString().slice(0, 10)),
    ]);
    // On its own: before migrations/0006 runs the table isn't there.
    await env.DB.prepare("DELETE FROM trakt_ratings WHERE expires < ?").bind(now).run().catch(() => undefined);
    await env.DB.prepare("DELETE FROM douban_tmdb WHERE checked < ?").bind(now - 60 * DAY).run().catch(() => undefined);
    const before = new Date((now - 60 * DAY) * 1000).toISOString().slice(0, 10);
    await env.DB.prepare("DELETE FROM attest_events WHERE day < ?").bind(before).run().catch(() => undefined);
  },
} satisfies ExportedHandler<Env>;

// The scores of the viewer's own titles (followed series, favorited movies), which the app keeps without any: read
// as the lists' are (src/ratings.ts), Douban's too for titles none of the others score. A few more are asked of
// Trakt and Douban on each request, so the app asks again for those still without.
// Discover's Douban rows: each title's TMDB title, for the faces of who watched it and its page (src/douban-tmdb.ts).
async function doubanMatches(request: Request, env: Env): Promise<Response> {
  if (Number(request.headers.get("content-length") ?? "0") > 16_384) return new Response(null, { status: 413 });
  if (!(await env.CATALOG_SEARCH_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  let items: ReturnType<typeof readItems>;
  try { items = readItems(await request.json()); } catch { return new Response(null, { status: 400 }); }
  if (!items) return new Response(null, { status: 400 });
  try {
    return Response.json(await doubanTMDB(items, env.DB, new TMDB(env.TMDB_TOKEN)), { headers: { "cache-control": "private, no-store" } });
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

async function libraryRatings(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  if (Number(request.headers.get("content-length") ?? "0") > 32_768) return new Response(null, { status: 413 });
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  let titles: ReturnType<typeof readLibraryTitles>;
  try { titles = readLibraryTitles(await request.json()); } catch { return new Response(null, { status: 400 }); }
  const key = (title: { type: string; id: number }) => titleKey(title.type, title.id);
  const rated = await withRatings(titles, key, ratingSource(env, ctx),
    (title) => ({ type: title.type, id: title.id, names: names(title.name, title.originalName), year: title.year }));
  const ratings: Record<string, unknown> = {};
  for (const title of rated) ratings[key(title)!] = (title as { ratings?: unknown }).ratings ?? null;
  return Response.json({ ratings }, { headers: { "cache-control": "private, no-store" } });
}

async function browse(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  const feed = url.searchParams.get("feed") ?? "trending";
  const language = url.searchParams.get("language") ?? "zh-CN";
  const page = Number(url.searchParams.get("page") ?? "1");
  if ((!isCatalogFeed(feed) && feed !== "featured") || !LANGUAGES.has(language) || !Number.isInteger(page) || page < 1 || page > 500) return new Response(null, { status: 400 });
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  if (feed === "featured") return browseFeatured(env, ctx, language);
  try {
    // Kept whole (src/answers.ts): TMDB and the ratings are read for it at most every 30 minutes.
    return await answer(`catalog/${feed}/${page}/${language}`, async () => {
      const value = await catalog(new TMDB(env.TMDB_TOKEN), feed, language, page);
      return { ...value, items: await withRatings(value.items, catalogKey, ratingSource(env, ctx), catalogTitle) };
    }, { wait: (job) => ctx.waitUntil(job) });
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

// Coming soon (#9110): the films and series not out yet, soonest first, dated in the viewer's region. Two discover
// queries and the region's dates; the answer's ratings are the rails' (`catalogKey`, `catalogTitle`).
async function browseUpcoming(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  const language = url.searchParams.get("language") ?? "zh-CN";
  const region = (url.searchParams.get("region") ?? "CN").toUpperCase();
  if (!LANGUAGES.has(language) || !isUpcomingRegion(region)) return new Response(null, { status: 400 });
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  try {
    // Kept whole for 30 minutes (src/answers.ts), per region and language: the dates are the region's.
    return await answer(`catalog/upcoming/${region}/${language}`, async () => {
      const value = await upcoming(new TMDB(env.TMDB_TOKEN), language, region);
      return { ...value, items: await withRatings(value.items, catalogKey, ratingSource(env, ctx), catalogTitle) };
    }, { wait: (job) => ctx.waitUntil(job) });
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

// Discover's featured carousel (src/featured.ts). A build reads IMDb, Douban and about 20 TMDB lookups, so the list
// is kept per data center: 3 hours, or 15 minutes when one of the charts didn't answer. The answer with its ratings is
// kept as the other rails' are, for 30 minutes (src/answers.ts); an empty list is never kept.
async function browseFeatured(env: Env, ctx: ExecutionContext, language: string): Promise<Response> {
  const key = new Request(`https://yingxia-tmdb.getmegaportal.com/v1/catalog?feed=featured&language=${encodeURIComponent(language)}`);
  const build = async () => {
    const kept = await caches.default.match(key).catch(() => undefined);
    let value: { items?: unknown[] };
    if (kept) value = (await kept.json()) as { items?: unknown[] };
    else {
      const { complete, ...built } = await featured(new TMDB(env.TMDB_TOKEN), language);
      value = built;
      if (built.items.length > 0) {
        const keep = new Response(JSON.stringify(built), { headers: { "content-type": "application/json", "cache-control": `max-age=${complete ? 3 * 3600 : 900}` } });
        ctx.waitUntil(caches.default.put(key, keep).catch(() => undefined));
      }
    }
    return { ...value, items: await withRatings(value.items ?? [], catalogKey, ratingSource(env, ctx), catalogTitle) };
  };
  try {
    return await answer(`catalog/featured/1/${language}`, build,
      { wait: (job) => ctx.waitUntil(job), keepIf: (value) => ((value as { items?: unknown[] }).items?.length ?? 0) > 0 });
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

async function browseCollections(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  const language = url.searchParams.get("language") ?? "zh-CN";
  // `brands=2`: an app that skips brands it doesn't know, so it can be sent the ones added later (catalog.ts).
  const later = url.searchParams.get("brands") === "2";
  if (!LANGUAGES.has(language)) return new Response(null, { status: 400 });
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  try {
    return await answer(`collections/${language}${later ? "/2" : ""}`, () => catalogCollections(new TMDB(env.TMDB_TOKEN), language, later), { wait: (job) => ctx.waitUntil(job) });
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

async function searchCatalog(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  const language = url.searchParams.get("language") ?? "zh-CN";
  if (!LANGUAGES.has(language)) return new Response(null, { status: 400 });
  let input: ReturnType<typeof readCatalogSearch>;
  try { input = readCatalogSearch(url.searchParams); } catch { return new Response(null, { status: 400 }); }
  if (!(await env.CATALOG_SEARCH_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  try {
    const value: any = await (input.mode === "profile" ? catalogPerson(new TMDB(env.TMDB_TOKEN), input.personID!, language) : catalogSearch(new TMDB(env.TMDB_TOKEN), input, language));
    if (Array.isArray(value?.items)) value.items = await withRatings(value.items, catalogKey, ratingSource(env, ctx), catalogTitle);
    return Response.json(value, { headers: { "cache-control": "private, max-age=300" } });
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 200) }, { status: 502 });
  }
}

// The week's anime or TV calendar (src/calendar.ts). Built from outside sources at most every few hours and kept in
// D1, so a viewer never waits on them unless nothing is kept yet. Anime names don't depend on the language.
function calendarStore(db: D1Database): CalendarStore {
  return {
    load: async (kind, language) => (await db.prepare("SELECT body FROM calendars WHERE kind = ? AND language = ?").bind(kind, language).first<{ body: string }>())?.body ?? null,
    save: async (kind, language, calendar: Calendar) => {
      await db.prepare("INSERT OR REPLACE INTO calendars (kind, language, source, built, body) VALUES (?, ?, ?, ?, ?)")
        .bind(kind, language, calendar.source, calendar.built, JSON.stringify(calendar)).run();
    },
  };
}

async function airing(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  const kind = url.searchParams.get("kind") ?? "anime";
  const language = url.searchParams.get("language") ?? "zh-CN";
  const region = url.searchParams.get("region") ?? "all";
  if ((kind !== "anime" && kind !== "tv") || !LANGUAGES.has(language) || !isRegion(region)) return new Response(null, { status: 400 });
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });
  // No Cache API for the builds' TMDB requests: a build runs a few times a day, and every lookup counts as a subrequest.
  const build = () => buildCalendar(kind as CalendarKind, { fetch: (input, init) => fetch(input, init), now: Date.now(), language, region,
    tmdb: env.TMDB_TOKEN ? new TMDB(env.TMDB_TOKEN, undefined, null) : null });
  try {
    // Kept whole for 30 minutes (src/answers.ts). Anime doesn't depend on the language; the covers name this host.
    const scope = kind === "anime" ? "*" : `${language}|${region}`;
    return await answer(`calendar/${kind}/${encodeURIComponent(scope)}/${url.host}`, async () => {
      const calendar = await calendarFor(kind, scope, calendarStore(env.DB), build, Date.now(), (job) => ctx.waitUntil(job));
      return rateCalendar(servingCovers(calendar, url.origin), ratingSource(env, ctx));
    }, { wait: (job) => ctx.waitUntil(job) });
  } catch (error) {
    return Response.json({ error: (error as Error).message.slice(0, 300) }, { status: 502 });
  }
}

// Ratings for the calendar's TMDB titles, today's first: those are the ones Discover shows.
async function rateCalendar(calendar: Calendar, source: RatingSource): Promise<Calendar> {
  const today = new Intl.DateTimeFormat("en-CA", { timeZone: calendar.timeZone || "Asia/Shanghai" }).format(new Date());
  const order = [...calendar.days].sort((a, b) => Number(b.date === today) - Number(a.date === today) || Number(b.date > today) - Number(a.date > today));
  const items = order.flatMap((day) => day.items);
  const scored = await withRatings(items, (item) => titleKey(item.tmdb?.type, item.tmdb?.id), source, calendarTitle);
  const byItem = new Map(items.map((item, index) => [item, scored[index]]));
  return { ...calendar, days: calendar.days.map((day) => ({ ...day, items: day.items.map((item) => byItem.get(item) ?? item) })) };
}

// A picture or lookup the app relays through here when asked to (src/proxy.ts); anything else is a 404.
async function proxied(request: Request): Promise<Response> {
  const url = new URL(request.url);
  const target = relayTarget(url.pathname.slice("/v1/proxy/".length), url.search);
  if (!target) return new Response(null, { status: 404 });
  try {
    return await forward(request, target.url, target.relay);
  } catch {
    return new Response(null, { status: 502 });
  }
}

// A calendar cover from Bangumi's image host (see servingCovers), cached at the edge: covers never change.
async function cover(request: Request, ctx: ExecutionContext): Promise<Response> {
  const source = coverSource(new URL(request.url).pathname.slice("/v1/cover/".length));
  if (!source) return new Response(null, { status: 404 });
  const cache = caches.default;
  const kept = await cache.match(request);
  if (kept) return kept;
  const upstream = await fetch(source, { cf: { cacheEverything: true, cacheTtl: 30 * DAY } });
  const type = upstream.headers.get("content-type") ?? "";
  if (!upstream.ok || !type.startsWith("image/")) return new Response(null, { status: upstream.status === 404 ? 404 : 502 });
  const response = new Response(upstream.body, { headers: { "content-type": type, "cache-control": `public, max-age=${30 * DAY}, immutable` } });
  ctx.waitUntil(cache.put(request, response.clone()));
  return response;
}
