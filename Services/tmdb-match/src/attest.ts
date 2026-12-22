// App Attest ("server pass"): proves a request comes from Yingxia as our team signed it, not from a renamed fork
// re-signed with someone else's Apple ID. The app makes a key in the Secure Enclave, Apple certifies it for our App
// ID (team + bundle ID), and we hand back a short signed token the app sends as X-Yingxia-Pass. A fork's build is
// signed by another team, so Apple certifies it for another App ID and it never gets a token.
// What a request carried (classify) goes to the guard (src/guard.ts).
// Apple's steps: https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server
// Only WebCrypto, so it runs the same in the Worker and under `node --test`.

const encoder = new TextEncoder();

// Apple App Attestation Root CA (https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem),
// valid to 2045-03-15, SHA-256 1C:B9:82:3B:A2:8B:A6:AD:2D:33:A0:06:94:1D:E2:AE:4F:51:3E:F1:D4:E8:31:B9:F7:E0:FA:7B:62:42:C9:32.
export const APPLE_ROOT = `MIICITCCAaegAwIBAgIQC/O+DvHN0uD7jG5yH2IXmDAKBggqhkjOPQQDAzBSMSYw
JAYDVQQDDB1BcHBsZSBBcHAgQXR0ZXN0YXRpb24gUm9vdCBDQTETMBEGA1UECgwK
QXBwbGUgSW5jLjETMBEGA1UECAwKQ2FsaWZvcm5pYTAeFw0yMDAzMTgxODMyNTNa
Fw00NTAzMTUwMDAwMDBaMFIxJjAkBgNVBAMMHUFwcGxlIEFwcCBBdHRlc3RhdGlv
biBSb290IENBMRMwEQYDVQQKDApBcHBsZSBJbmMuMRMwEQYDVQQIDApDYWxpZm9y
bmlhMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAERTHhmLW07ATaFQIEVwTtT4dyctdh
NbJhFs/Ii2FdCgAHGbpphY3+d8qjuDngIN3WVhQUBHAoMeQ/cLiP1sOUtgjqK9au
Yen1mMEvRq9Sk3Jm5X8U62H+xTD3FE9TgS41o0IwQDAPBgNVHRMBAf8EBTADAQH/
MB0GA1UdDgQWBBSskRBTM72+aEH/pwyp5frq5eWKoTAOBgNVHQ8BAf8EBAMCAQYw
CgYIKoZIzj0EAwMDaAAwZQIwQgFGnByvsiVbpTKwSga0kP0e8EeDS4+sQmTvb7vn
53O5+FRXgeLhpJ06ysC5PrOyAjEAp5U4xDgEgllF7En3VcE3iexZZtKeYnpqtijV
oyFraWVIyd/dganmrduC1bmTBGwD`;

// Our App IDs: team WWNM49L69R + every bundle ID we ship (App Store/TestFlight, Beta, Pro, Mac).
export const APP_IDS = ["com.jo32.yingxia.ios", "com.jo32.yingxia.ios.beta", "com.jo32.yingxia.ios.pro", "com.jo32.yingxia.tv",
  "com.jo32.yingxia.macos", "com.jo32.yingxia.mac"].map((bundle) => `WWNM49L69R.${bundle}`);

export const TOKEN_DAYS = 14;
const CHALLENGE_SECONDS = 600;

export class AttestError extends Error {
  readonly code: string;
  constructor(code: string) { super(code); this.code = code; }
}

// ---- bytes ----

export function base64(bytes: Uint8Array): string {
  let text = "";
  for (const byte of bytes) text += String.fromCharCode(byte);
  return btoa(text);
}

export function unbase64(text: string): Uint8Array {
  const plain = text.replace(/-/g, "+").replace(/_/g, "/").replace(/\s+/g, "");
  const binary = atob(plain + "=".repeat((4 - (plain.length % 4)) % 4));
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

const base64url = (bytes: Uint8Array) => base64(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const concat = (...parts: Uint8Array[]) => {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let at = 0;
  for (const part of parts) { out.set(part, at); at += part.length; }
  return out;
};
const same = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((byte, i) => byte === b[i]);
export const sha256 = async (data: Uint8Array) => new Uint8Array(await crypto.subtle.digest("SHA-256", data));
const hex = (bytes: Uint8Array) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");

// ---- CBOR (only what attestation and assertion objects use) ----

export function cbor(bytes: Uint8Array): unknown {
  let at = 0;
  const length = (info: number): number => {
    if (info < 24) return info;
    const size = info === 24 ? 1 : info === 25 ? 2 : info === 26 ? 4 : info === 27 ? 8 : 0;
    if (!size || at + size > bytes.length) throw new AttestError("cbor");
    let value = 0;
    for (let i = 0; i < size; i++) value = value * 256 + bytes[at++];
    return value;
  };
  const item = (): unknown => {
    if (at >= bytes.length) throw new AttestError("cbor");
    const head = bytes[at++];
    const major = head >> 5, value = length(head & 31);
    switch (major) {
      case 0: return value;
      case 1: return -1 - value;
      case 2: case 3: {
        if (at + value > bytes.length) throw new AttestError("cbor");
        const slice = bytes.slice(at, at + value);
        at += value;
        return major === 2 ? slice : new TextDecoder().decode(slice);
      }
      case 4: return Array.from({ length: value }, item);
      case 5: {
        const map = new Map<unknown, unknown>();
        for (let i = 0; i < value; i++) { const key = item(); map.set(key, item()); }
        return map;
      }
      default: throw new AttestError("cbor");
    }
  };
  return item();
}

// ---- DER (certificates and ECDSA signatures) ----

interface Node { tag: number; start: number; header: number; end: number; bytes: Uint8Array }

function der(bytes: Uint8Array, at = 0): Node {
  if (at + 2 > bytes.length) throw new AttestError("der");
  const tag = bytes[at];
  let length = bytes[at + 1], header = 2;
  if (length & 0x80) {
    const count = length & 0x7f;
    if (count < 1 || count > 3) throw new AttestError("der");
    length = 0;
    for (let i = 0; i < count; i++) length = length * 256 + bytes[at + 2 + i];
    header += count;
  }
  const end = at + header + length;
  if (end > bytes.length) throw new AttestError("der");
  return { tag, start: at, header, end, bytes };
}

const content = (node: Node) => node.bytes.subarray(node.start + node.header, node.end);
const whole = (node: Node) => node.bytes.subarray(node.start, node.end);
function children(node: Node): Node[] {
  const out: Node[] = [];
  for (let at = node.start + node.header; at < node.end;) { const child = der(node.bytes, at); out.push(child); at = child.end; }
  return out;
}

const OID = {
  ecdsaSHA256: "2a8648ce3d040302",
  ecdsaSHA384: "2a8648ce3d040303",
  p256: "2a8648ce3d030107",
  p384: "2b81040022",
  nonce: "2a864886f763640802", // 1.2.840.113635.100.8.2, Apple's App Attest nonce
};

interface Certificate { tbs: Uint8Array; hash: "SHA-256" | "SHA-384"; signature: Uint8Array; spki: Uint8Array; curve: "P-256" | "P-384"; extensions: Map<string, Uint8Array> }

export function certificate(bytes: Uint8Array): Certificate {
  const [tbs, algorithm, signature] = children(der(bytes));
  if (!tbs || !algorithm || !signature) throw new AttestError("certificate");
  const fields = children(tbs);
  const offset = fields[0]?.tag === 0xa0 ? 1 : 0; // [0] version
  const spki = fields[offset + 5];
  if (!spki) throw new AttestError("certificate");
  const oid = hex(content(children(algorithm)[0]));
  const hash = oid === OID.ecdsaSHA256 ? "SHA-256" : oid === OID.ecdsaSHA384 ? "SHA-384" : undefined;
  const curveOID = hex(content(children(children(spki)[0])[1]));
  const curve = curveOID === OID.p256 ? "P-256" : curveOID === OID.p384 ? "P-384" : undefined;
  if (!hash || !curve) throw new AttestError("certificate-algorithm");
  const extensions = new Map<string, Uint8Array>();
  const wrapper = fields.find((field) => field.tag === 0xa3);
  if (wrapper) {
    for (const extension of children(children(wrapper)[0])) {
      const parts = children(extension);
      extensions.set(hex(content(parts[0])), content(parts[parts.length - 1]));
    }
  }
  return { tbs: whole(tbs), hash, signature: content(signature).subarray(1), spki: whole(spki), curve, extensions };
}

// DER ECDSA signature (SEQUENCE of two INTEGERs) → the fixed-size r||s WebCrypto wants.
export function rawSignature(signature: Uint8Array, size: number): Uint8Array {
  const [r, s] = children(der(signature));
  if (!r || !s) throw new AttestError("signature");
  const fixed = (integer: Uint8Array) => {
    let bytes = integer;
    while (bytes.length > size && bytes[0] === 0) bytes = bytes.subarray(1);
    if (bytes.length > size) throw new AttestError("signature");
    return concat(new Uint8Array(size - bytes.length), bytes);
  };
  return concat(fixed(content(r)), fixed(content(s)));
}

const sizes = { "P-256": 32, "P-384": 48 };
const importKey = (spki: Uint8Array, curve: "P-256" | "P-384") =>
  crypto.subtle.importKey("spki", spki, { name: "ECDSA", namedCurve: curve }, true, ["verify"]);

async function signedBy(child: Certificate, parent: Certificate): Promise<boolean> {
  const key = await importKey(parent.spki, parent.curve);
  return crypto.subtle.verify({ name: "ECDSA", hash: child.hash }, key, rawSignature(child.signature, sizes[parent.curve]), child.tbs);
}

// ---- attestation ----

export interface AttestedKey { keyId: string; publicKey: string; appId: string; environment: "production" | "development" }

const AAGUID = { production: concat(encoder.encode("appattest"), new Uint8Array(7)), development: encoder.encode("appattestdevelop") };

// The app's first proof: its key ID (base64), Apple's attestation object and the challenge it was made for.
// `root` is our pinned Apple root; tests pass their own.
export async function verifyAttestation(keyId: string, attestation: Uint8Array, challenge: string, appIds = APP_IDS, root = APPLE_ROOT): Promise<AttestedKey> {
  const object = cbor(attestation);
  if (!(object instanceof Map) || object.get("fmt") !== "apple-appattest") throw new AttestError("format");
  const statement = object.get("attStmt"), authData = object.get("authData");
  const chain = statement instanceof Map ? statement.get("x5c") : undefined;
  if (!Array.isArray(chain) || chain.length < 2 || !(authData instanceof Uint8Array) || authData.length < 55) throw new AttestError("format");
  // 1. Leaf ← intermediate ← Apple's root.
  const leaf = certificate(chain[0]), intermediate = certificate(chain[1]), anchor = certificate(unbase64(root));
  if (!(await signedBy(intermediate, anchor)) || !(await signedBy(leaf, intermediate))) throw new AttestError("chain");
  // 2–4. The nonce in the leaf = SHA-256(authData ‖ SHA-256(challenge)).
  const nonce = await sha256(concat(authData, await sha256(encoder.encode(challenge))));
  const extension = leaf.extensions.get(OID.nonce);
  if (!extension) throw new AttestError("nonce");
  const tagged = children(der(extension))[0];
  if (!tagged || !same(content(children(tagged)[0]), nonce)) throw new AttestError("nonce");
  // 5. The key ID is the SHA-256 of the leaf's public key point.
  const jwk = await crypto.subtle.exportKey("jwk", await importKey(leaf.spki, leaf.curve));
  const point = concat(new Uint8Array([4]), unbase64(jwk.x!), unbase64(jwk.y!));
  const id = unbase64(keyId);
  if (!same(await sha256(point), id)) throw new AttestError("key-id");
  // 6. Certified for one of our App IDs.
  const rpIdHash = authData.subarray(0, 32);
  let appId: string | undefined;
  for (const candidate of appIds) if (same(await sha256(encoder.encode(candidate)), rpIdHash)) appId = candidate;
  if (!appId) throw new AttestError(`app-id:${hex(rpIdHash).slice(0, 12)}`);
  // 7–9. Counter 0, App Attest's environment, and the credential is the same key.
  const counter = new DataView(authData.buffer, authData.byteOffset + 33, 4).getUint32(0);
  if (counter !== 0) throw new AttestError("counter");
  const aaguid = authData.subarray(37, 53);
  const environment = same(aaguid, AAGUID.production) ? "production" : same(aaguid, AAGUID.development) ? "development" : undefined;
  if (!environment) throw new AttestError("aaguid");
  const idLength = (authData[53] << 8) | authData[54];
  if (!same(authData.subarray(55, 55 + idLength), id)) throw new AttestError("credential");
  return { keyId: base64(id), publicKey: base64(leaf.spki), appId, environment };
}

// A later proof with the same key (no new attestation, which Apple rate-limits): returns the new counter.
export async function verifyAssertion(key: { publicKey: string; appId: string; counter: number }, assertion: Uint8Array, challenge: string): Promise<number> {
  const object = cbor(assertion);
  const signature = object instanceof Map ? object.get("signature") : undefined;
  const authData = object instanceof Map ? object.get("authenticatorData") : undefined;
  if (!(signature instanceof Uint8Array) || !(authData instanceof Uint8Array) || authData.length < 37) throw new AttestError("format");
  const nonce = await sha256(concat(authData, await sha256(encoder.encode(challenge))));
  const publicKey = await importKey(unbase64(key.publicKey), "P-256");
  if (!(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, rawSignature(signature, 32), nonce))) throw new AttestError("signature");
  if (!same(authData.subarray(0, 32), await sha256(encoder.encode(key.appId)))) throw new AttestError("app-id");
  const counter = new DataView(authData.buffer, authData.byteOffset + 33, 4).getUint32(0);
  if (counter <= key.counter) throw new AttestError("counter");
  return counter;
}

// ---- challenges and tokens (HMAC with the Worker secret ATTEST_SECRET) ----

async function hmac(secret: string, text: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return base64url(new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(text))));
}

// Stateless: the time and a random part, signed. Good for 10 minutes; a replayed attestation still needs the key's
// owner, and a replayed assertion fails the counter check.
export async function makeChallenge(secret: string, now = Date.now()): Promise<string> {
  const body = `c1.${Math.floor(now / 1000)}.${base64url(crypto.getRandomValues(new Uint8Array(16)))}`;
  return `${body}.${await hmac(secret, body)}`;
}

export async function checkChallenge(secret: string, challenge: string, now = Date.now()): Promise<boolean> {
  const parts = challenge.split(".");
  if (parts.length !== 4 || parts[0] !== "c1") return false;
  const age = Math.floor(now / 1000) - Number(parts[1]);
  return age >= -60 && age <= CHALLENGE_SECONDS && (await hmac(secret, parts.slice(0, 3).join("."))) === parts[3];
}

// key: the attested key's short hash, so a pass can be told from another device's. Passes made before 12-22 have none.
export interface Pass { app: string; env: "p" | "d"; exp: number; key?: string }

export async function makeToken(secret: string, key: { keyId: string; appId: string; environment: string }, now = Date.now()): Promise<{ token: string; expires: number }> {
  const expires = Math.floor(now / 1000) + TOKEN_DAYS * 86400;
  const pass: Pass = { app: key.appId.replace(/^WWNM49L69R\./, ""), env: key.environment === "production" ? "p" : "d", exp: expires,
    key: hex(await sha256(unbase64(key.keyId))).slice(0, 16) };
  const body = `p1.${base64url(encoder.encode(JSON.stringify(pass)))}`;
  return { token: `${body}.${await hmac(secret, body)}`, expires };
}

export async function readToken(secret: string, token: string, now = Date.now()): Promise<Pass | "expired" | undefined> {
  const parts = token.split(".");
  if (parts.length !== 3 || parts[0] !== "p1" || (await hmac(secret, `p1.${parts[1]}`)) !== parts[2]) return undefined;
  try {
    const pass = JSON.parse(new TextDecoder().decode(unbase64(parts[1]))) as Pass;
    return pass.exp * 1000 < now ? "expired" : pass;
  } catch { return undefined; }
}

// ---- soft mode: what a request carried ----

// The app sends X-Yingxia-Pass (a token, or "none:<why>") and X-Yingxia-Client ("bundle|name|version|platform",
// name percent-encoded). Older apps send neither; their User-Agent's first word is still the executable's name.
export interface Seen { pass: string; device?: string; bundle: string; name: string; ua: string }

// `issued` signs new passes (PASS_SECRET); `secret` signed the ones before it (ATTEST_SECRET), which run out in 14 days.
export async function classify(headers: Headers, secret: string | undefined, now = Date.now(), issued?: string): Promise<Seen> {
  const header = headers.get("x-yingxia-pass")?.trim() ?? "";
  let pass: string, device: string | undefined;
  if (!header) pass = "absent";
  else if (header.startsWith("none:")) pass = `none:${header.slice(5, 40).replace(/[^\w:.-]/g, "")}`;
  else if (!secret) pass = "unchecked";
  else {
    const read = (issued ? await readToken(issued, header, now) : undefined) ?? await readToken(secret, header, now);
    pass = read === undefined ? "bad" : read === "expired" ? "expired" : `ok:${read.env}:${read.app}`;
    if (typeof read === "object") device = read.key;
  }
  const [bundle = "", name = ""] = (headers.get("x-yingxia-client") ?? "").split("|");
  let decoded = name;
  try { decoded = decodeURIComponent(name); } catch { /* keep as sent */ }
  const ua = (headers.get("user-agent") ?? "").split(" ")[0].slice(0, 40);
  return { pass, ...(device ? { device } : {}), bundle: bundle.slice(0, 60), name: decoded.slice(0, 40), ua };
}

// The route group a request is counted under; pictures (cover/proxy) aren't counted.
export function routeGroup(pathname: string): string | undefined {
  if (pathname.startsWith("/v1/cover/") || pathname.startsWith("/v1/proxy/") || pathname.startsWith("/v1/attest")) return undefined;
  const match = /^\/v1\/([a-z]+)/.exec(pathname);
  return match?.[1];
}
