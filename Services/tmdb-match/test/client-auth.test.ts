import assert from "node:assert/strict";
import { generateKeyPairSync, sign } from "node:crypto";
import test from "node:test";
import { checkSignature, clientAuth, parseKeys, signingMessage } from "../src/client-auth.ts";

const { privateKey, publicKey } = generateKeyPairSync("ed25519");
const pub = Buffer.from(publicKey.export({ format: "jwk" }).x!, "base64url").toString("base64");
const KEYS = `api1:${pub}`;
const now = Date.UTC(2026, 11, 20, 12);

function header(method: string, path: string, seconds = Math.floor(now / 1000), kid = "api1", key = privateKey) {
  const signature = sign(null, Buffer.from(signingMessage(method, path, seconds)), key).toString("base64url");
  return `yx1.${kid}.${seconds}.${signature}`;
}

test("a signature made with the key passes; anything else is told apart", async () => {
  const keys = parseKeys(KEYS);
  const url = "https://w.example/v1/me/playlists?x=1";
  assert.equal(await checkSignature("POST", url, header("POST", "/v1/me/playlists"), keys, now), "ok");
  assert.equal(await checkSignature("POST", url, null, keys, now), "none");
  assert.equal(await checkSignature("GET", url, header("POST", "/v1/me/playlists"), keys, now), "bad");
  assert.equal(await checkSignature("POST", "https://w.example/v1/other", header("POST", "/v1/me/playlists"), keys, now), "bad");
  assert.equal(await checkSignature("POST", url, header("POST", "/v1/me/playlists", Math.floor(now / 1000) - 3 * 86400), keys, now), "stale");
  assert.equal(await checkSignature("POST", url, header("POST", "/v1/me/playlists", undefined, "api9"), keys, now), "unknown-key");
  const other = generateKeyPairSync("ed25519").privateKey;
  assert.equal(await checkSignature("POST", url, header("POST", "/v1/me/playlists", undefined, "api1", other), keys, now), "bad");
  assert.equal(await checkSignature("POST", url, "yx1.api1.x.y", keys, now), "bad");
  assert.equal(await checkSignature("POST", url, "garbage", keys, now), "bad");
});

test("percent-encoded paths are signed as sent", async () => {
  const path = "/v1/playlists/%E6%98%A0%E5%8C%A3";
  assert.equal(await checkSignature("GET", `https://w.example${path}`, header("GET", path), parseKeys(KEYS), now), "ok");
});

test("count mode refuses nothing and counts; enforce refuses only app-only requests without a signature or pass", async () => {
  const points: unknown[] = [];
  const stats = { writeDataPoint: (point: unknown) => points.push(point) } as unknown as AnalyticsEngineDataset;
  const unsigned = () => new Request("https://w.example/v1/match", { method: "POST", headers: { "user-agent": "TVBox-iOS/98 CFNetwork" } });
  const signed = () => new Request("https://w.example/v1/match", { method: "POST", headers: { "x-yingxia-sig": header("POST", "/v1/match") } });
  const options = { worker: "tmdb", route: "match", appOnly: true };

  assert.equal(await clientAuth(unsigned(), { CLIENT_KEYS: KEYS, CLIENT_STATS: stats }, options, now), undefined);
  assert.deepEqual((points[0] as { blobs: string[] }).blobs, ["tmdb", "match", "none", "", "", "", "TVBox-iOS/98", "app"]);

  const enforce = { CLIENT_AUTH: "enforce", CLIENT_KEYS: KEYS, CLIENT_STATS: stats };
  assert.equal((await clientAuth(unsigned(), enforce, options, now))?.status, 401);
  assert.equal(await clientAuth(signed(), enforce, options, now), undefined);
  assert.equal(await clientAuth(unsigned(), enforce, { ...options, pass: "ok:p:com.jo32.yingxia.ios" }, now), undefined);
  assert.equal(await clientAuth(unsigned(), enforce, { ...options, appOnly: false }, now), undefined);
  assert.equal(await clientAuth(unsigned(), { CLIENT_AUTH: "off" }, options, now), undefined);
  assert.equal(points.length, 5); // "off" doesn't count
});
