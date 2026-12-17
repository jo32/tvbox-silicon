// Discover's answers (catalog rails, the featured carousel, collections, calendars, a title's details), kept whole in
// the data center's cache (Cache API, explicit keys): a viewer gets the kept answer, and the answer is built again
// from TMDB and the other sources at most once per FRESH seconds per key and data center. A kept answer past FRESH is
// still served while a new one is built in the background (up to STALE more seconds); one built in the background
// that fails leaves the old one in place. None of these answers depends on who asks: per-viewer answers (ratings of
// the viewer's own titles, Douban matches) are never kept here.

/** Seconds an answer is served as it is. */
export const FRESH = 30 * 60;
/** Seconds past FRESH an answer is still served while a new one is built. Older ones are built again before answering. */
export const STALE = 6 * 3600;
/** How long the cache keeps an entry at all: past FRESH + STALE it is only the fallback when a build fails. */
const KEEP = 2 * 86400;
/** Bump when an answer's shape changes, so kept answers of the old shape aren't served by the new code. */
export const VERSION = "1";
/** Another isolate building the same answer: the copy counts as fresh this long, so the data center builds it once. */
const CLAIM = 60;

export interface AnswerOptions {
  cache?: Cache | null;
  /** For work after the answer has gone (ctx.waitUntil). */
  wait: (job: Promise<unknown>) => void;
  now?: number;
  /** An answer not worth keeping (an empty list): served, not kept. */
  keepIf?: (value: unknown) => boolean;
  fresh?: number;
  stale?: number;
}

// Answers being built in the background in this isolate, so one viewer's request starts at most one.
const building = new Set<string>();

const defaultCache = (): Cache | null => (typeof caches === "undefined" ? null : (caches as any).default);

/** The cache entry's address for `key` (a path of the answer's parameters, e.g. `catalog/trending/1/zh-CN`). */
export function answerRequest(key: string): Request {
  return new Request(`https://yingxia-tmdb.getmegaportal.com/answers/${VERSION}/${key}`);
}

function stored(body: string, built: number): Response {
  return new Response(body, { headers: { "content-type": "application/json", "cache-control": `max-age=${KEEP}`, "x-built": String(built) } });
}

/** The app's copy: kept by the device until this answer would be built again here. */
function reply(body: string, age: number, fresh: number, state: "hit" | "stale" | "miss"): Response {
  const left = Math.max(0, Math.floor(fresh - age));
  return new Response(body, {
    headers: { "content-type": "application/json", "cache-control": `public, max-age=${left}`, "x-yingxia-answer": state, age: String(Math.max(0, Math.floor(age))) },
  });
}

/** The answer for `key`: kept, or built with `build` (whose error is thrown when nothing is kept to fall back on). */
export async function answer(key: string, build: () => Promise<unknown>, options: AnswerOptions): Promise<Response> {
  const cache = options.cache !== undefined ? options.cache : defaultCache();
  const now = options.now ?? Date.now();
  const fresh = options.fresh ?? FRESH, stale = options.stale ?? STALE;
  const keepIf = options.keepIf ?? (() => true);
  const request = answerRequest(key);
  const put = (body: string, built: number) => cache?.put(request, stored(body, built)).catch(() => undefined) ?? Promise.resolve();
  const make = async () => {
    const value = await build();
    const body = JSON.stringify(value);
    return { body, keep: keepIf(value) };
  };

  const kept = await cache?.match(request).catch(() => undefined);
  if (kept) {
    const built = Number(kept.headers.get("x-built")) || 0;
    const age = (now - built) / 1000;
    const body = await kept.text();
    if (age < fresh) return reply(body, age, fresh, "hit");
    if (age < fresh + stale) {
      if (!building.has(key)) {
        building.add(key);
        options.wait((async () => {
          try {
            // Claimed first: other isolates here serve the old copy as fresh for a minute instead of building too.
            await put(body, now - (fresh - CLAIM) * 1000);
            const next = await make();
            if (next.keep) await put(next.body, Date.now());
          } catch {
            // The old copy stays; the claim runs out and a later request tries again.
          } finally {
            building.delete(key);
          }
        })());
      }
      return reply(body, age, fresh, "stale");
    }
    // Too old to serve while building: built now, and the old copy only when that fails.
    try {
      const next = await make();
      if (next.keep) options.wait(put(next.body, now));
      return reply(next.body, 0, fresh, "miss");
    } catch {
      return reply(body, age, fresh, "stale");
    }
  }
  const next = await make();
  if (next.keep) options.wait(put(next.body, now));
  return reply(next.body, 0, fresh, "miss");
}
