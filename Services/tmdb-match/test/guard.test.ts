import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { guard } from "../src/guard.ts";

const request = new Request("https://yingxia-tmdb.getmegaportal.com/v1/catalog?x=1", { headers: { "user-agent": "TVBox-iOS/99", "cf-connecting-ip": "1.2.3.4" } });
const asked = (check: (visit: Record<string, unknown>) => Promise<unknown>) => guard(request, { GUARD: { check } }, { worker: "tmdb", route: "catalog", pass: "absent" });

test("tells the guard about the request and sends its refusal", async () => {
  let visit: Record<string, unknown> = {};
  const refused = await asked(async (v) => { visit = v; return { status: 429, headers: { "retry-after": "60" }, body: "{}" }; });
  assert.equal(refused?.status, 429);
  assert.equal(refused?.headers.get("retry-after"), "60");
  assert.deepEqual([visit.worker, visit.route, visit.method, visit.path, visit.agent, visit.ip, visit.pass], ["tmdb", "catalog", "GET", "/v1/catalog", "TVBox-iOS/99", "1.2.3.4", "absent"]);
  assert.equal((await asked(async () => ({ status: 404, headers: {}, body: null })))?.status, 404);
});

test("goes on when the guard says so, is missing, fails or hangs", async () => {
  assert.equal(await asked(async () => null), undefined);
  assert.equal(await guard(request, {}, { worker: "tmdb" }), undefined);
  assert.equal(await asked(async () => { throw new Error("down"); }), undefined);
  assert.equal(await asked(() => new Promise(() => {})), undefined);
});

test("every Worker's copy of guard.ts is the same", () => {
  const here = readFileSync(new URL("../src/guard.ts", import.meta.url), "utf8");
  for (const other of ["error-reports", "apple-music"]) assert.equal(readFileSync(new URL(`../../${other}/src/guard.ts`, import.meta.url), "utf8"), here, other);
});
