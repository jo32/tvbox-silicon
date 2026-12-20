// The server pass's endpoints and its soft-mode counting (src/attest.ts explains the scheme).
//   GET  /v1/attest/challenge → { challenge, attest }   attest=false: not this app's turn yet (ATTEST_PERCENT)
//   POST /v1/attest           { keyId, attestation, challenge } → { token, expires }   first proof of a new key
//   POST /v1/attest/assert    { keyId, assertion, challenge }   → { token, expires }   later proofs with that key
// Soft mode: every other request is only counted (attest_stats) by the pass it carried; nothing is refused.
import { AttestError, checkChallenge, classify, makeChallenge, makeToken, routeGroup, unbase64, verifyAssertion, verifyAttestation } from "./attest.ts";

export interface AttestEnv {
  DB: D1Database;
  DETAILS_LIMITER: RateLimit;
  // Signs challenges and tokens (wrangler secret put ATTEST_SECRET). None: the endpoints answer 503, nothing is checked.
  ATTEST_SECRET?: string;
  // Percent of challenge requests told to attest now (Apple asks for a gradual start). Default 100.
  ATTEST_PERCENT?: string;
  // Count 1 in N requests (each counted N times). Default 10.
  ATTEST_LOG_SAMPLE?: string;
}

const day = () => new Date().toISOString().slice(0, 10);
const json = (value: unknown, status = 200) => Response.json(value, { status, headers: { "cache-control": "private, no-store" } });

function event(env: AttestEnv, kind: string, result: string) {
  return env.DB.prepare("INSERT INTO attest_events (day, kind, result, n) VALUES (?, ?, ?, 1) ON CONFLICT (day, kind, result) DO UPDATE SET n = n + 1")
    .bind(day(), kind, result.slice(0, 40)).run().catch(() => undefined);
}

export async function attestRoute(request: Request, env: AttestEnv, ctx: ExecutionContext, pathname: string): Promise<Response | undefined> {
  if (!pathname.startsWith("/v1/attest")) return undefined;
  const secret = env.ATTEST_SECRET;
  if (!secret) return json({ error: "not configured" }, 503);
  if (!(await env.DETAILS_LIMITER.limit({ key: request.headers.get("cf-connecting-ip") ?? "" })).success) return new Response(null, { status: 429 });

  if (pathname === "/v1/attest/challenge" && request.method === "GET") {
    const percent = Number(env.ATTEST_PERCENT ?? "100");
    return json({ challenge: await makeChallenge(secret), attest: Math.random() * 100 < (Number.isFinite(percent) ? percent : 100) });
  }
  const kind = pathname === "/v1/attest" ? "attest" : pathname === "/v1/attest/assert" ? "assert" : undefined;
  if (!kind || request.method !== "POST") return new Response(null, { status: 404 });
  if (Number(request.headers.get("content-length") ?? "0") > 16_384) return new Response(null, { status: 413 });

  let body: { keyId?: unknown; attestation?: unknown; assertion?: unknown; challenge?: unknown };
  try { body = await request.json(); } catch { return new Response(null, { status: 400 }); }
  const { keyId, challenge } = body;
  const proof = kind === "attest" ? body.attestation : body.assertion;
  if (typeof keyId !== "string" || typeof challenge !== "string" || typeof proof !== "string" || keyId.length > 100) return new Response(null, { status: 400 });
  if (!(await checkChallenge(secret, challenge))) {
    ctx.waitUntil(event(env, kind, "challenge"));
    return json({ error: "challenge" }, 400);
  }
  try {
    if (kind === "attest") {
      const key = await verifyAttestation(keyId, unbase64(proof), challenge);
      const now = Math.floor(Date.now() / 1000);
      await env.DB.prepare("INSERT INTO attest_keys (key_id, public_key, app_id, environment, counter, created, seen) VALUES (?, ?, ?, ?, 0, ?, ?) "
        + "ON CONFLICT (key_id) DO UPDATE SET seen = excluded.seen").bind(key.keyId, key.publicKey, key.appId, key.environment, now, now).run();
      ctx.waitUntil(event(env, kind, `ok:${key.environment}`));
      return json(await makeToken(secret, key));
    }
    const row = await env.DB.prepare("SELECT public_key, app_id, environment, counter FROM attest_keys WHERE key_id = ?").bind(keyId)
      .first<{ public_key: string; app_id: string; environment: string; counter: number }>();
    if (!row) {
      ctx.waitUntil(event(env, kind, "unknown-key"));
      return json({ error: "unknown-key" }, 404); // the app makes and attests a new key
    }
    const counter = await verifyAssertion({ publicKey: row.public_key, appId: row.app_id, counter: row.counter }, unbase64(proof), challenge);
    await env.DB.prepare("UPDATE attest_keys SET counter = ?, seen = ? WHERE key_id = ?").bind(counter, Math.floor(Date.now() / 1000), keyId).run();
    ctx.waitUntil(event(env, kind, `ok:${row.environment}`));
    return json(await makeToken(secret, { appId: row.app_id, environment: row.environment }));
  } catch (error) {
    const code = error instanceof AttestError ? error.code : "error";
    ctx.waitUntil(event(env, kind, code));
    return json({ error: code }, 403);
  }
}

// Soft mode: count what this request carried. Sampled, after the response (waitUntil).
export function countPass(request: Request, env: AttestEnv, ctx: ExecutionContext, pathname: string) {
  const group = routeGroup(pathname);
  if (!group) return;
  const sample = Math.max(1, Math.floor(Number(env.ATTEST_LOG_SAMPLE ?? "10")) || 10);
  if (Math.random() * sample >= 1) return;
  ctx.waitUntil(classify(request.headers, env.ATTEST_SECRET).then((seen) =>
    env.DB.prepare("INSERT INTO attest_stats (day, route, pass, bundle, name, ua, n) VALUES (?, ?, ?, ?, ?, ?, ?) "
      + "ON CONFLICT (day, route, pass, bundle, name, ua) DO UPDATE SET n = n + excluded.n")
      .bind(day(), group, seen.pass, seen.bundle, seen.name, seen.ua, sample).run()).catch(() => undefined));
}
