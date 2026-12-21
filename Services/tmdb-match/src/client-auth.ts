// Client signature ("api key") check shared by Yingxia's Workers. The same file lives in each Worker:
// Services/tmdb-match, Services/error-reports, Services/apple-music, yingxia-accounts, yingxia-sources.
//
// Release and device builds of the app carry an Ed25519 private key that is NOT in the public source. It is put in
// at build time by Scripts/generate-script-vault.sh (key "api1" in ~/.config/yingxia/script-keys) and signs every
// request to our Workers: `X-Yingxia-Sig: yx1.<kid>.<unix seconds>.<base64url signature>` over
// "yx1\n<METHOD>\n<path>\n<seconds>" (path percent-encoded, no query, no body). Renamed forks built from GitHub
// don't have the key. It isn't a perfect secret: it ships inside our builds, so a determined person could pull it out
// with a debugger. Apple's App Attest (src/attest.ts in tmdb-match) is the part that can't be copied.
//
// CLIENT_AUTH: "count" (default: nothing is refused, each request is counted in Analytics Engine) | "enforce"
// (requests the Worker marks as app-only get 401 without a valid signature or App Attest pass) | "off".
// CLIENT_KEYS: "api1:<base64 raw public key>[,api2:…]". Counts: dataset yingxia_client_auth (README "Client auth").

export interface ClientAuthEnv {
  CLIENT_AUTH?: string;
  CLIENT_KEYS?: string;
  CLIENT_STATS?: AnalyticsEngineDataset;
}

export type SigState = "ok" | "none" | "bad" | "stale" | "unknown-key";

const WINDOW = 24 * 3600; // device clocks drift; replay isn't the threat this guards against
const encoder = new TextEncoder();

export const signingMessage = (method: string, path: string, seconds: number) => `yx1\n${method.toUpperCase()}\n${path || "/"}\n${seconds}`;

function bytes(text: string): Uint8Array<ArrayBuffer> {
  const plain = text.replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(plain + "=".repeat((4 - (plain.length % 4)) % 4));
  const out = new Uint8Array(new ArrayBuffer(binary.length));
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

const imported = new Map<string, Promise<CryptoKey>>();
function publicKey(base64: string): Promise<CryptoKey> {
  let key = imported.get(base64);
  if (!key) {
    key = crypto.subtle.importKey("raw", bytes(base64), { name: "Ed25519" }, false, ["verify"]);
    imported.set(base64, key);
  }
  return key;
}

export function parseKeys(text: string | undefined): Map<string, string> {
  const keys = new Map<string, string>();
  for (const part of (text ?? "").split(",")) {
    const [id, value] = part.trim().split(":");
    if (id && value) keys.set(id, value);
  }
  return keys;
}

export async function checkSignature(method: string, url: string, header: string | null, keys: Map<string, string>, now = Date.now()): Promise<SigState> {
  if (!header) return "none";
  const parts = header.trim().split(".");
  if (parts.length !== 4 || parts[0] !== "yx1") return "bad";
  const [, kid, secondsText, signature] = parts;
  const key = keys.get(kid);
  if (!key) return "unknown-key";
  const seconds = Number(secondsText);
  if (!Number.isInteger(seconds)) return "bad";
  try {
    const valid = await crypto.subtle.verify({ name: "Ed25519" }, await publicKey(key), bytes(signature),
      encoder.encode(signingMessage(method, new URL(url).pathname, seconds)));
    if (!valid) return "bad";
  } catch {
    return "bad";
  }
  return Math.abs(Math.floor(now / 1000) - seconds) > WINDOW ? "stale" : "ok";
}

export interface ClientAuthOptions {
  worker: string;        // which Worker counts it
  route: string;         // a short route group, e.g. "match", "me", "tvbox"
  appOnly: boolean;      // only the app calls it (refused when enforcing); browsers/webhooks/pictures stay open
  pass?: string;         // App Attest outcome when the Worker checks one (tmdb-match): "ok:…" passes when enforcing
}

// Counts the request and, when enforcing, refuses an app-only request without a valid signature or pass.
// Returns a response to send instead, or undefined to go on.
export async function clientAuth(request: Request, env: ClientAuthEnv, options: ClientAuthOptions, now = Date.now()): Promise<Response | undefined> {
  const mode = env.CLIENT_AUTH ?? "count";
  if (mode === "off") return undefined;
  const sig = await checkSignature(request.method, request.url, request.headers.get("x-yingxia-sig"), parseKeys(env.CLIENT_KEYS), now);
  const [bundle = "", name = ""] = (request.headers.get("x-yingxia-client") ?? "").split("|");
  let decoded = name;
  try { decoded = decodeURIComponent(name); } catch { /* keep as sent */ }
  try {
    env.CLIENT_STATS?.writeDataPoint({
      indexes: [options.worker],
      blobs: [options.worker, options.route, sig, options.pass ?? "", bundle.slice(0, 60), decoded.slice(0, 40),
        (request.headers.get("user-agent") ?? "").split(" ")[0].slice(0, 40), options.appOnly ? "app" : "open"],
      doubles: [1],
    });
  } catch { /* counting never breaks a request */ }
  if (mode !== "enforce" || !options.appOnly || sig === "ok" || options.pass?.startsWith("ok:")) return undefined;
  return Response.json({ error: "client", message: "Please update Yingxia. 请更新映匣。" }, { status: 401, headers: { "cache-control": "no-store" } });
}
