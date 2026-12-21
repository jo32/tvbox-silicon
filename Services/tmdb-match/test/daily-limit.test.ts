import assert from "node:assert/strict";
import test from "node:test";
import { dailyLimit, LIMIT_CODES, limitDay, limitKey, limitReason, subscriber, type DailyLimitEnv } from "../src/daily-limit.ts";

// Just enough D1 for the counting upsert.
function fakeDB(fail = false) {
  const rows = new Map<string, number>();
  const db = {
    prepare: () => ({
      bind: (day: number, key: string) => ({
        first: async () => {
          if (fail) throw new Error("D1 down");
          const n = (rows.get(`${day}|${key}`) ?? 0) + 1;
          rows.set(`${day}|${key}`, n);
          return { n };
        },
      }),
    }),
  };
  return { db: db as unknown as D1Database, rows };
}

const request = (ip: string) => new Request("https://w.example/v1/details", { headers: { "cf-connecting-ip": ip } });
const now = Date.UTC(2026, 11, 21, 12);

test("a pass for our App ID is never limited; a re-signed copy counts by its App ID, anything else by address", () => {
  assert.equal(limitKey("ok:p:com.jo32.yingxia.ios", "1.2.3.4"), undefined);
  assert.equal(limitKey("none:failed:app-id:90966ae3c32d", "1.2.3.4"), "app:90966ae3c32d");
  for (const pass of [undefined, "absent", "none:pending", "none:unsupported", "none:failed:network", "bad", "expired"]) {
    assert.equal(limitKey(pass, "1.2.3.4"), "ip:1.2.3.4", String(pass));
  }
});

test("IPv6 addresses count by their /64, mapped IPv4 as IPv4", () => {
  assert.equal(subscriber("2408:8207:1234:5678:aaaa:bbbb:cccc:dddd"), "2408:8207:1234:5678::/64");
  assert.equal(subscriber("2408:8207:0034::1"), "2408:8207:34:0::/64");
  assert.equal(subscriber("2408:8207:34:0:ffff::9"), "2408:8207:34:0::/64");
  assert.equal(subscriber("::ffff:203.0.113.7"), "203.0.113.7");
  assert.equal(subscriber("203.0.113.7"), "203.0.113.7");
});

test("past the limit a key is refused until the day turns in UTC+8; other keys and passes go on", async () => {
  const { db } = fakeDB();
  const env: DailyLimitEnv = { DB: db, DAILY_LIMIT_MODE: "enforce", DAILY_LIMIT: "3" };
  for (let i = 0; i < 3; i++) assert.equal(await dailyLimit(request("198.51.100.1"), env, "absent", now), undefined);
  const refused = await dailyLimit(request("198.51.100.1"), env, "absent", now);
  assert.equal(refused?.status, 429);
  const body = await refused!.json() as { error: string; code: number; reason: string; limit: number; retryAfter: number };
  assert.deepEqual([body.error, body.code, body.reason, body.limit, body.retryAfter], ["daily-limit", 42902, "no-pass", 3, 4 * 3600]);
  assert.equal(refused!.headers.get("x-yingxia-limit"), "42902 no-pass");
  // 12:00 UTC is 20:00 in UTC+8: four hours to the next day.
  assert.equal(refused!.headers.get("retry-after"), String(4 * 3600));
  assert.equal((await dailyLimit(request("198.51.100.1"), env, "absent", now))?.status, 429);
  assert.equal(await dailyLimit(request("198.51.100.1"), env, "ok:p:com.jo32.yingxia.tv", now), undefined);
  assert.equal(await dailyLimit(request("198.51.100.2"), env, "absent", now), undefined);
  const tomorrow = now + 4 * 3600 * 1000;
  assert.equal(limitDay(tomorrow), limitDay(now) + 1);
  assert.equal(await dailyLimit(request("198.51.100.1"), env, "absent", tomorrow), undefined);
});

test("every device of one re-signed copy shares its App ID's day", async () => {
  const { db, rows } = fakeDB();
  const env: DailyLimitEnv = { DB: db, DAILY_LIMIT_MODE: "enforce", DAILY_LIMIT: "2" };
  const pass = "none:failed:app-id:fe6f11a6ca54";
  assert.equal(await dailyLimit(request("198.51.100.10"), env, pass, now), undefined);
  assert.equal(await dailyLimit(request("198.51.100.11"), env, pass, now), undefined);
  const refused = await dailyLimit(request("198.51.100.12"), env, pass, now);
  assert.equal(refused?.status, 429);
  assert.equal((await refused!.json() as { code: number }).code, 42901);
  assert.deepEqual([...rows.keys()], [`${limitDay(now)}|app:fe6f11a6ca54`]);
});

test("count mode, allowed keys, off and a failing D1 never refuse", async () => {
  const counted = fakeDB();
  const count: DailyLimitEnv = { DB: counted.db, DAILY_LIMIT_MODE: "count", DAILY_LIMIT: "1" };
  for (let i = 0; i < 5; i++) assert.equal(await dailyLimit(request("192.0.2.1"), count, "absent", now), undefined);
  assert.equal(counted.rows.get(`${limitDay(now)}|ip:192.0.2.1`), 5);
  const allow: DailyLimitEnv = { DB: fakeDB().db, DAILY_LIMIT_MODE: "enforce", DAILY_LIMIT: "1", DAILY_LIMIT_ALLOW: "ip:192.0.2.2, app:abc123" };
  for (let i = 0; i < 3; i++) assert.equal(await dailyLimit(request("192.0.2.2"), allow, "absent", now), undefined);
  const off = fakeDB();
  assert.equal(await dailyLimit(request("192.0.2.3"), { DB: off.db, DAILY_LIMIT: "1" }, "absent", now), undefined);
  assert.equal(off.rows.size, 0);
  const down: DailyLimitEnv = { DB: fakeDB(true).db, DAILY_LIMIT_MODE: "enforce", DAILY_LIMIT: "1" };
  for (let i = 0; i < 3; i++) assert.equal(await dailyLimit(request("192.0.2.4"), down, "absent", now), undefined);
});

test("each reason a request had no valid pass gets its own code", () => {
  assert.equal(limitReason("none:failed:app-id:fe6f11a6ca54"), "resigned-app");
  assert.equal(limitReason(undefined), "no-pass");
  assert.equal(limitReason("absent"), "no-pass");
  for (const pass of ["none:unsupported", "none:pending", "none:failed:network", "none:failed:dc3", "none:failed:challenge"]) assert.equal(limitReason(pass), "no-attest", pass);
  for (const pass of ["bad", "expired", "unchecked"]) assert.equal(limitReason(pass), "bad-pass", pass);
  assert.deepEqual(Object.values(LIMIT_CODES), [42901, 42902, 42903, 42904]);
});
