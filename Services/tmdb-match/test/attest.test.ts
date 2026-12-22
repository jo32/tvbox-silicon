import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash, generateKeyPairSync, sign, type KeyObject } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { AttestError, base64, cbor, checkChallenge, classify, makeChallenge, makeToken, readToken, routeGroup, unbase64,
  verifyAssertion, verifyAttestation } from "../src/attest.ts";

const SECRET = "test-secret";
const APP = "WWNM49L69R.com.jo32.yingxia.ios";
const sha = (data: Uint8Array | string) => new Uint8Array(createHash("sha256").update(data).digest());

// A tiny CBOR writer for the test objects (maps with text keys, byte strings, arrays).
function encode(value: unknown): Uint8Array {
  const head = (major: number, length: number) => length < 24 ? [major << 5 | length] : length < 256 ? [major << 5 | 24, length] : [major << 5 | 25, length >> 8, length & 255];
  if (value instanceof Uint8Array) return Uint8Array.from([...head(2, value.length), ...value]);
  if (typeof value === "string") { const bytes = new TextEncoder().encode(value); return Uint8Array.from([...head(3, bytes.length), ...bytes]); }
  if (Array.isArray(value)) return Uint8Array.from([...head(4, value.length), ...value.flatMap((item) => [...encode(item)])]);
  const entries = Object.entries(value as Record<string, unknown>);
  return Uint8Array.from([...head(5, entries.length), ...entries.flatMap(([key, item]) => [...encode(key), ...encode(item)])]);
}

const pemBody = (pem: string) => pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
const der = (pem: string) => unbase64(pemBody(pem));

interface Fixture { root: string; keyId: string; attestation: Uint8Array; challenge: string; leafKey: KeyObject }

// A fake Apple chain made with openssl: root (P-384) → intermediate (P-384) → leaf (P-256, with the nonce extension).
function fixture(challenge: string, options: { appId?: string; counter?: number; aaguid?: string; nonce?: Uint8Array } = {}): Fixture {
  const dir = mkdtempSync(join(tmpdir(), "attest-"));
  try {
    const run = (...args: string[]) => execFileSync("openssl", args, { cwd: dir, stdio: ["ignore", "pipe", "pipe"] });
    run("ecparam", "-name", "secp384r1", "-genkey", "-noout", "-out", "root.key");
    run("req", "-x509", "-new", "-key", "root.key", "-subj", "/CN=Test Root", "-days", "2", "-sha384", "-out", "root.pem");
    run("ecparam", "-name", "secp384r1", "-genkey", "-noout", "-out", "int.key");
    run("req", "-new", "-key", "int.key", "-subj", "/CN=Test Intermediate", "-out", "int.csr");
    run("x509", "-req", "-in", "int.csr", "-CA", "root.pem", "-CAkey", "root.key", "-set_serial", "1", "-days", "2", "-sha384", "-out", "int.pem");

    const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
    const jwk = publicKey.export({ format: "jwk" });
    const point = Uint8Array.from([4, ...unbase64(jwk.x!), ...unbase64(jwk.y!)]);
    const id = sha(point);
    const aaguid = new TextEncoder().encode((options.aaguid ?? "appattest").padEnd(16, "\0"));
    const counter = options.counter ?? 0;
    const authData = Uint8Array.from([...sha(options.appId ?? APP), 0x40, counter >>> 24, (counter >> 16) & 255, (counter >> 8) & 255, counter & 255,
      ...aaguid, 0, 32, ...id]);
    const nonce = options.nonce ?? sha(Uint8Array.from([...authData, ...sha(challenge)]));
    const value = ["30", "24", "a1", "22", "04", "20", ...Array.from(nonce, (byte) => byte.toString(16).padStart(2, "0"))].join(":");
    writeFileSync(join(dir, "leaf.key"), privateKey.export({ format: "pem", type: "pkcs8" }));
    writeFileSync(join(dir, "ext.cnf"), `[ext]\n1.2.840.113635.100.8.2 = DER:${value}\n`);
    run("req", "-new", "-key", "leaf.key", "-subj", "/CN=Test Leaf", "-out", "leaf.csr");
    run("x509", "-req", "-in", "leaf.csr", "-CA", "int.pem", "-CAkey", "int.key", "-set_serial", "2", "-days", "2", "-sha256",
      "-extfile", "ext.cnf", "-extensions", "ext", "-out", "leaf.pem");
    const read = (name: string) => readFileSync(join(dir, name), "utf8");
    const attestation = encode({ fmt: "apple-appattest", attStmt: { x5c: [der(read("leaf.pem")), der(read("int.pem"))], receipt: new Uint8Array(4) }, authData });
    return { root: pemBody(read("root.pem")), keyId: base64(id), attestation, challenge, leafKey: privateKey };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const rejects = async (promise: Promise<unknown>, code: string | RegExp) =>
  assert.rejects(promise, (error: unknown) => error instanceof AttestError && (typeof code === "string" ? error.code === code : code.test(error.code)));

test("a genuine attestation for our App ID passes, and its key signs later assertions", async () => {
  const f = fixture("challenge-1");
  const key = await verifyAttestation(f.keyId, f.attestation, f.challenge, [APP], f.root);
  assert.equal(key.appId, APP);
  assert.equal(key.environment, "production");
  assert.equal(key.keyId, f.keyId);

  const assertion = (counter: number, challenge: string) => {
    const authData = Uint8Array.from([...sha(APP), 0x40, 0, 0, 0, counter]);
    const nonce = sha(Uint8Array.from([...authData, ...sha(challenge)]));
    return encode({ signature: new Uint8Array(sign("sha256", nonce, { key: f.leafKey, dsaEncoding: "der" })), authenticatorData: authData });
  };
  const stored = { publicKey: key.publicKey, appId: APP, counter: 0 };
  assert.equal(await verifyAssertion(stored, assertion(1, "c2"), "c2"), 1);
  await rejects(verifyAssertion({ ...stored, counter: 1 }, assertion(1, "c3"), "c3"), "counter");
  await rejects(verifyAssertion(stored, assertion(2, "c4"), "other"), "signature");
});

test("a fork re-signed by another team is refused", async () => {
  const f = fixture("c", { appId: "ABCDE12345.com.someone.greasytv" });
  await rejects(verifyAttestation(f.keyId, f.attestation, f.challenge, [APP], f.root), /^app-id:/);
});

test("development builds are told apart; wrong challenge, key, counter or root are refused", async () => {
  const dev = fixture("c", { aaguid: "appattestdevelop" });
  assert.equal((await verifyAttestation(dev.keyId, dev.attestation, dev.challenge, [APP], dev.root)).environment, "development");

  const f = fixture("right");
  await rejects(verifyAttestation(f.keyId, f.attestation, "wrong", [APP], f.root), "nonce");
  await rejects(verifyAttestation(base64(sha("other")), f.attestation, f.challenge, [APP], f.root), "key-id");
  await rejects(verifyAttestation(f.keyId, f.attestation, f.challenge, [APP]), "chain"); // Apple's real root didn't sign it
  const counted = fixture("c", { counter: 3 });
  await rejects(verifyAttestation(counted.keyId, counted.attestation, counted.challenge, [APP], counted.root), "counter");
  await rejects(verifyAttestation(f.keyId, encode({ fmt: "packed" }), f.challenge, [APP], f.root), "format");
});

test("challenges and tokens are signed and expire", async () => {
  const now = Date.UTC(2026, 11, 20);
  const challenge = await makeChallenge(SECRET, now);
  assert.ok(await checkChallenge(SECRET, challenge, now + 60_000));
  assert.ok(!(await checkChallenge(SECRET, challenge, now + 3_600_000)));
  assert.ok(!(await checkChallenge("other", challenge, now)));

  const { token, expires } = await makeToken(SECRET, { keyId: "AAAA", appId: APP, environment: "production" }, now);
  assert.deepEqual(await readToken(SECRET, token, now), { app: "com.jo32.yingxia.ios", env: "p", exp: expires, key: "709e80c88487a241" });
  assert.equal(await readToken(SECRET, token, expires * 1000 + 1), "expired");
  assert.equal(await readToken("other", token, now), undefined);
  assert.equal(await readToken(SECRET, token.slice(0, -2) + "xx", now), undefined);
});

test("requests are counted by what they carried", async () => {
  const now = Date.UTC(2026, 11, 20);
  const { token } = await makeToken(SECRET, { keyId: "AAAA", appId: APP, environment: "development" }, now);
  const seen = (headers: Record<string, string>) => classify(new Headers(headers), SECRET, now);
  assert.deepEqual(await seen({ "user-agent": "Yingxia/97 CFNetwork/3860 Darwin/26.0" }), { pass: "absent", bundle: "", name: "", ua: "Yingxia/97" });
  assert.equal((await seen({ "x-yingxia-pass": token })).pass, "ok:d:com.jo32.yingxia.ios");
  assert.equal((await seen({ "x-yingxia-pass": "p1.forged.sig" })).pass, "bad");
  assert.equal((await seen({ "x-yingxia-pass": "none:unsupported" })).pass, "none:unsupported");
  const fork = await seen({ "x-yingxia-pass": "none:failed:app-id", "x-yingxia-client": `com.x.greasy|${encodeURIComponent("Greasy TV")}|1.8.55 (94)|ios` });
  assert.deepEqual([fork.pass, fork.bundle, fork.name], ["none:failed:app-id", "com.x.greasy", "Greasy TV"]);
  assert.equal(routeGroup("/v1/match"), "match");
  assert.equal(routeGroup("/v1/catalog/search"), "catalog");
  assert.equal(routeGroup("/v1/cover/abc"), undefined);
  assert.equal(routeGroup("/v1/attest/challenge"), undefined);
});

test("CBOR reads the shapes Apple sends", () => {
  const value = cbor(encode({ a: [new Uint8Array([1, 2]), "x"] })) as Map<string, unknown>;
  assert.deepEqual(value.get("a"), [new Uint8Array([1, 2]), "x"]);
  assert.throws(() => cbor(new Uint8Array([0x5f])), AttestError);
});

test("passes signed with the new secret and with the old one are both good", async () => {
  const now = Date.parse("2026-12-22T00:00:00Z"), key = { keyId: "AAAA", appId: APP, environment: "production" };
  const seen = async (signer: string) => (await classify(new Headers({ "x-yingxia-pass": (await makeToken(signer, key, now)).token }), "old", now, "new")).pass;
  assert.deepEqual([await seen("new"), await seen("old"), await seen("forged")], ["ok:p:com.jo32.yingxia.ios", "ok:p:com.jo32.yingxia.ios", "bad"]);
});
