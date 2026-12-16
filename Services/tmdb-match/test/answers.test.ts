import assert from "node:assert/strict";
import { test } from "node:test";
import { answer, answerRequest, FRESH, STALE } from "../src/answers.ts";

// The data center's cache, in memory.
class MemoryCache {
  entries = new Map<string, { body: string; headers: [string, string][] }>();
  async match(request: Request) {
    const entry = this.entries.get(request.url);
    return entry ? new Response(entry.body, { headers: entry.headers }) : undefined;
  }
  async put(request: Request, response: Response) {
    this.entries.set(request.url, { body: await response.text(), headers: [...response.headers] });
  }
}

function harness() {
  const cache = new MemoryCache();
  const jobs: Promise<unknown>[] = [];
  let builds = 0;
  const options = (now: number) => ({ cache: cache as unknown as Cache, now, wait: (job: Promise<unknown>) => void jobs.push(job) });
  const settle = async () => { while (jobs.length) await jobs.shift(); };
  const counting = (value: unknown) => async () => { builds++; return value; };
  return { cache, options, settle, counting, builds: () => builds };
}

const T = Date.UTC(2026, 11, 17, 2, 0, 0);

test("a miss builds and keeps the answer; within 30 minutes it is served without building again", async () => {
  const h = harness();
  const first = await answer("catalog/trending/1/zh-CN", h.counting({ items: [1] }), h.options(T));
  assert.equal(first.headers.get("x-yingxia-answer"), "miss");
  assert.equal(first.headers.get("cache-control"), `public, max-age=${FRESH}`);
  assert.deepEqual(await first.json(), { items: [1] });
  await h.settle();
  const second = await answer("catalog/trending/1/zh-CN", h.counting({ items: [2] }), h.options(T + (FRESH - 60) * 1000));
  assert.equal(second.headers.get("x-yingxia-answer"), "hit");
  assert.deepEqual(await second.json(), { items: [1] });
  // The device keeps it only until it would be built again here.
  assert.equal(second.headers.get("cache-control"), "public, max-age=60");
  assert.equal(h.builds(), 1);
});

test("past 30 minutes the kept answer is served at once and built again in the background, once", async () => {
  const h = harness();
  await answer("k", h.counting("old"), h.options(T));
  await h.settle();
  const later = T + (FRESH + 5) * 1000;
  const stale = await answer("k", h.counting("new"), h.options(later));
  assert.equal(stale.headers.get("x-yingxia-answer"), "stale");
  assert.equal(await stale.json(), "old");
  assert.equal(stale.headers.get("cache-control"), "public, max-age=0");
  // A second viewer while the build runs: the claimed copy, no second build.
  const meanwhile = await answer("k", h.counting("newer"), h.options(later + 1000));
  assert.equal(await meanwhile.json(), "old");
  await h.settle();
  assert.equal(h.builds(), 2);
  const fresh = await answer("k", h.counting("unused"), h.options(Date.now() + 1000));
  assert.equal(fresh.headers.get("x-yingxia-answer"), "hit");
  assert.equal(await fresh.json(), "new");
});

test("a failed background build keeps the old answer", async () => {
  const h = harness();
  await answer("k", h.counting({ v: 1 }), h.options(T));
  await h.settle();
  const failing = async () => { throw new Error("TMDB 503"); };
  const stale = await answer("k", failing, h.options(T + (FRESH + 5) * 1000));
  assert.deepEqual(await stale.json(), { v: 1 });
  await h.settle();
  // Still there, and still asked again once the claim has run out.
  const again = await answer("k", h.counting({ v: 2 }), h.options(T + (FRESH + 120) * 1000));
  assert.deepEqual(await again.json(), { v: 1 });
  await h.settle();
  assert.equal(h.builds(), 2);
});

test("too old to serve while building: built before answering, the old one only when that fails", async () => {
  const h = harness();
  await answer("k", h.counting("old"), h.options(T));
  await h.settle();
  const late = T + (FRESH + STALE + 60) * 1000;
  const failed = await answer("k", async () => { throw new Error("down"); }, h.options(late));
  assert.equal(await failed.json(), "old");
  const rebuilt = await answer("k", h.counting("new"), h.options(late));
  assert.equal(rebuilt.headers.get("x-yingxia-answer"), "miss");
  assert.equal(await rebuilt.json(), "new");
});

test("nothing kept and the build fails: the error reaches the handler; empty answers are served but not kept", async () => {
  const h = harness();
  await assert.rejects(answer("k", async () => { throw new Error("down"); }, h.options(T)), /down/);
  const empty = await answer("f", h.counting({ items: [] }), { ...h.options(T), keepIf: (value) => ((value as any).items.length > 0) });
  assert.deepEqual(await empty.json(), { items: [] });
  await h.settle();
  assert.equal(h.cache.entries.size, 0);
});

test("keys keep answers apart, and carry the shape version", async () => {
  const h = harness();
  await answer("catalog/trending/1/zh-CN", h.counting("zh"), h.options(T));
  await answer("catalog/trending/1/en-US", h.counting("en"), h.options(T));
  await h.settle();
  assert.equal(await (await answer("catalog/trending/1/zh-CN", h.counting("x"), h.options(T))).json(), "zh");
  assert.equal(await (await answer("catalog/trending/1/en-US", h.counting("x"), h.options(T))).json(), "en");
  assert.match(answerRequest("a/b").url, /\/answers\/\d+\/a\/b$/);
});
