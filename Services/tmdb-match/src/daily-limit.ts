// Daily cap for clients we can't vouch for (README "Daily limit"). Renamed forks, other people's apps and copies of
// ours re-signed under someone else's Apple ID share TMDB and model costs with everyone; each gets a day's worth.
//
// Not limited: a valid App Attest pass for our own App ID ("ok:…", src/attest.ts) or a key in DAILY_LIMIT_ALLOW.
// Everyone else is counted per day (UTC+8, where most viewers are) under one key:
//   app:<hash>  a copy re-signed under another App ID: the app reports Apple's refusal ("none:failed:app-id:<hash>").
//               A self-signed copy is one person's (12-21: 42 such App IDs, median 67, at most 361 requests a day).
//   ip:<addr>   anything else: versions before the pass, devices without App Attest, requests before a pass arrives,
//               forks and other apps. IPv6 by its /64, which is one subscriber's.
// DAILY_LIMIT: requests a key may make a day. 12-21 an attested install made ~90 a day here: 500 is about 5×.
// DAILY_LIMIT_MODE: enforce | count (counted in D1 client_daily, nothing refused) | off (default).
// DAILY_LIMIT_ALLOW: keys never limited, comma-separated ("ip:203.0.113.7,app:90966ae3c32d").
//
// A refused request gets 429 with `code` + `reason` (also in the X-Yingxia-Limit header) saying why it had no pass:
export const LIMIT_CODES = {
  "resigned-app": 42901, // re-signed under another App ID: counted by that App ID
  "no-pass": 42902,      // no pass header: a version before the pass, a fork or another app
  "no-attest": 42903,    // the app says why it has none: no App Attest on the device, pass pending, attestation failed
  "bad-pass": 42904,     // a pass that is forged, expired or can't be checked
} as const;
export type LimitReason = keyof typeof LIMIT_CODES;

const MESSAGES: Record<LimitReason, string> = {
  "resigned-app": "This copy of Yingxia was re-signed with another Apple ID and has used up today's requests. Install the official Yingxia to keep going. 此映匣经他人 Apple ID 重签，今日请求已用完，请安装官方映匣。",
  "no-pass": "This app isn't a current official Yingxia and has used up today's requests. Update to the latest official Yingxia to keep going. 此应用不是最新的官方映匣，今日请求已用完，请更新到最新的官方映匣。",
  "no-attest": "Apple couldn't verify this device for Yingxia, so it shares a daily limit that is used up. Try again tomorrow. Apple 无法为映匣验证此设备，共用的今日额度已用完，请明天再试。",
  "bad-pass": "This app's Yingxia pass isn't valid and today's requests are used up. Update to the latest official Yingxia to keep going. 此应用的映匣凭证无效，今日请求已用完，请更新到最新的官方映匣。",
};

export interface DailyLimitEnv {
  DB: D1Database;
  DAILY_LIMIT?: string;
  DAILY_LIMIT_MODE?: string;
  DAILY_LIMIT_ALLOW?: string;
}

const DAY = 86400;
const OFFSET = 8 * 3600;
const DEFAULT_LIMIT = 500;

export const limitDay = (now: number) => Math.floor((now / 1000 + OFFSET) / DAY);

// An IPv6 address's first 64 bits; IPv4 (also when mapped into IPv6) as it is.
export function subscriber(ip: string): string {
  if (!ip.includes(":")) return ip;
  if (ip.includes(".")) return ip.slice(ip.lastIndexOf(":") + 1);
  const [head, tail] = ip.toLowerCase().split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = tail === undefined ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return `${groups.slice(0, 4).map((group) => group.replace(/^0+(?=.)/, "")).join(":")}::/64`;
}

// The key a request is counted under, or undefined when it isn't limited.
export function limitKey(pass: string | undefined, ip: string): string | undefined {
  if (pass?.startsWith("ok:")) return undefined;
  const appId = /^none:failed:app-id:([0-9a-f]{6,32})$/.exec(pass ?? "");
  return appId ? `app:${appId[1]}` : `ip:${subscriber(ip)}`;
}

// Why a request without a valid pass has none (src/attest.ts classify: absent | none:<why> | bad | expired | unchecked).
export function limitReason(pass: string | undefined): LimitReason {
  if (!pass || pass === "absent") return "no-pass";
  if (pass.startsWith("none:failed:app-id:")) return "resigned-app";
  if (pass.startsWith("none:")) return "no-attest";
  return "bad-pass";
}

// Keys refused today in this isolate: no D1 call for them until the day turns.
const over = new Map<string, number>();

function refuse(now: number, pass: string | undefined, limit: number): Response {
  const reason = limitReason(pass);
  const code = LIMIT_CODES[reason];
  const retry = (limitDay(now) + 1) * DAY - OFFSET - Math.floor(now / 1000);
  return Response.json(
    { error: "daily-limit", code, reason, limit, retryAfter: retry, message: MESSAGES[reason] },
    { status: 429, headers: { "cache-control": "no-store", "retry-after": String(retry), "x-yingxia-limit": `${code} ${reason}` } },
  );
}

// Counts the request against its key's day and, when enforcing, refuses it past the limit.
// Returns a response to send instead, or undefined to go on. A D1 failure never refuses.
export async function dailyLimit(request: Request, env: DailyLimitEnv, pass: string | undefined, now = Date.now()): Promise<Response | undefined> {
  const mode = env.DAILY_LIMIT_MODE ?? "off";
  if (mode !== "enforce" && mode !== "count") return undefined;
  const key = limitKey(pass, request.headers.get("cf-connecting-ip") ?? "");
  if (!key || (env.DAILY_LIMIT_ALLOW ?? "").split(",").some((entry) => entry.trim() === key)) return undefined;
  const day = limitDay(now);
  const limit = Number(env.DAILY_LIMIT) || DEFAULT_LIMIT;
  if (mode === "enforce" && over.get(key) === day) return refuse(now, pass, limit);
  let count: number;
  try {
    const row = await env.DB.prepare("INSERT INTO client_daily (day, key, n) VALUES (?, ?, 1) ON CONFLICT (day, key) DO UPDATE SET n = n + 1 RETURNING n")
      .bind(day, key).first<{ n: number }>();
    count = row?.n ?? 0;
  } catch {
    return undefined;
  }
  if (mode !== "enforce" || count <= limit) return undefined;
  if (over.size > 50_000) over.clear();
  over.set(key, day);
  return refuse(now, pass, limit);
}
