// End-to-end test of the accounts Worker on `wrangler dev`, with stand-ins for Apple, Telegram, GitHub, App Store
// Connect and the mail sender.
// Run: test/run.sh (from Services/accounts). Needs Node 20+.

import { createServer } from "node:http";
import { generateKeyPairSync, createSign, createPublicKey, createHash, verify as verifySignature } from "node:crypto";
import { spawn, execFileSync } from "node:child_process";
import { mkdirSync, writeFileSync, rmSync } from "node:fs";

const WRANGLER = process.env.WRANGLER;
// E2E_PORTS moves them when another server holds one (the M5 is shared).
const [PORT, APPLE, TELEGRAM, GITHUB, ASC, MAIL, AFDIAN = 18783] = (process.env.E2E_PORTS ?? "8790,8791,8792,8793,18781,18782,18783").split(",").map(Number);
const BASE = `http://127.0.0.1:${PORT}`;
const STATE = "test/.state";
let failures = 0;
const check = (ok, what, extra) => {
  console.log(`${ok ? "ok  " : "FAIL"} ${what}${ok || extra === undefined ? "" : " — " + JSON.stringify(extra)}`);
  if (!ok) failures++;
};

// Apple: an RSA key for identity tokens, and a P-256 key standing in for the Sign in with Apple key.
const apple = generateKeyPairSync("rsa", { modulusLength: 2048 });
const jwk = { ...apple.publicKey.export({ format: "jwk" }), kid: "test-kid", alg: "RS256", use: "sig" };
const signIn = generateKeyPairSync("ec", { namedCurve: "P-256" });
const b64 = (value) => Buffer.from(typeof value === "string" ? value : JSON.stringify(value)).toString("base64url");
function identityToken(claims) {
  const body = `${b64({ alg: "RS256", kid: "test-kid" })}.${b64({ iss: "https://appleid.apple.com", aud: "com.jo32.yingxia.ios", exp: Math.floor(Date.now() / 1000) + 600, ...claims })}`;
  return `${body}.${createSign("RSA-SHA256").update(body).sign(apple.privateKey).toString("base64url")}`;
}
const revoked = [];
// Entitlement key: the Worker signs with the private half, the test checks with the public half as the app does.
const entitlement = generateKeyPairSync("ed25519");

const telegramSent = [];
const issues = new Map([
  [101, { number: 101, title: "Crash when searching", state: "closed", state_reason: "completed", labels: [{ name: "feedback" }, { name: "fixed" }], updated_at: "2026-11-01T00:00:00Z" }],
  [102, { number: 102, title: "Same as 101", state: "closed", state_reason: "not_planned", labels: [{ name: "feedback" }, { name: "duplicate" }], updated_at: "2026-11-01T00:00:00Z" }],
  [103, { number: 103, title: "Add sleep timer", state: "open", state_reason: null, labels: [{ name: "feedback" }], updated_at: "2026-11-01T00:00:00Z" }],
]);

// Pull requests the GitHub stand-in lists (filled in once the test knows the account IDs).
const pulls = [];

// App Store Connect: the API key the Worker signs with, the testers it knows (one already in the team), the requests.
const ascKey = generateKeyPairSync("ec", { namedCurve: "P-256" });
const ascTesters = new Map([["old.tester@me.com", "tester-old"]]);
const ascCalls = [];
let ascDown = false;
function ascAuthorized(header) {
  const [head, claims, signature] = (/^Bearer (.+)$/.exec(header ?? "")?.[1] ?? "").split(".");
  if (!signature) return false;
  const h = JSON.parse(Buffer.from(head, "base64url")), c = JSON.parse(Buffer.from(claims, "base64url"));
  return h.alg === "ES256" && h.kid === "ASCKEY1" && c.aud === "appstoreconnect-v1" && c.iss === "cc097225-575e-4c18-837b-b44d6f57024f" &&
    c.exp > Date.now() / 1000 && verifySignature("sha256", Buffer.from(`${head}.${claims}`), { key: ascKey.publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature, "base64url"));
}
// Mail: what the Worker sent, newest last.
const mails = [];
const dnsAsked = [];
const codeFor = (to) => /\b(\d{6})\b/.exec([...mails].reverse().find((mail) => mail.to === to)?.text ?? "")?.[1];

// ifdian: its orders by number, and whether a request's sign was right.
const afdianOrders = new Map([
  ["202611290001", { out_trade_no: "202611290001", user_id: "buyer-a", plan_id: "plan-pro", status: 2, total_amount: "88.00", product_type: 1, sku_detail: [{ sku_id: "s1", count: 1, name: "终身" }] }],
  ["202611290002", { out_trade_no: "202611290002", user_id: "buyer-b", plan_id: "plan-pro", status: 2, total_amount: "176.00", product_type: 1, sku_detail: [{ sku_id: "s1", count: 2, name: "终身" }] }],
  ["202611290003", { out_trade_no: "202611290003", user_id: "buyer-c", plan_id: "plan-other", status: 2, total_amount: "5.00", product_type: 0, sku_detail: [] }],
  ["202611290004", { out_trade_no: "202611290004", user_id: "buyer-d", plan_id: "plan-pro", status: 2, total_amount: "88.00", product_type: 1, sku_detail: [{ sku_id: "s1", count: 1, name: "终身" }] }],
  ["202611290005", { out_trade_no: "202611290005", user_id: "buyer-e", plan_id: "plan-pro", status: 2, total_amount: "176.00", product_type: 1, sku_detail: [{ sku_id: "s1", count: 2, name: "终身" }] }],
  ["202611290006", { out_trade_no: "202611290006", user_id: "buyer-f", plan_id: "plan-pro", status: 1, total_amount: "88.00", product_type: 1, sku_detail: [{ sku_id: "s1", count: 1, name: "终身" }] }],
]);
let afdianBadSign = 0;
const read = (request) => new Promise((resolve) => { let data = ""; request.on("data", (chunk) => (data += chunk)); request.on("end", () => resolve(data)); });
const servers = [
  createServer(async (request, response) => {
    const body = await read(request);
    if (request.url === "/auth/keys") return response.end(JSON.stringify({ keys: [jwk] }));
    if (request.url === "/auth/token") return response.end(JSON.stringify({ refresh_token: "apple-refresh-1", access_token: "x" }));
    if (request.url === "/auth/revoke") { revoked.push(new URLSearchParams(body).get("token")); return response.end(""); }
    response.statusCode = 404; response.end();
  }).listen(APPLE),
  createServer(async (request, response) => {
    if (request.url.startsWith("/i/userpic/320/")) {
      if (request.url !== "/i/userpic/320/tele_user.jpg") { response.statusCode = 404; return response.end(); }
      response.setHeader("content-type", "image/jpeg");
      return response.end(Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 0xff, 0xd9]));
    }
    const body = JSON.parse((await read(request)) || "{}");
    telegramSent.push({ method: request.url.split("/").pop(), body });
    response.end(JSON.stringify({ ok: true, result: true }));
  }).listen(TELEGRAM),
  createServer(async (request, response) => {
    const url = new URL(request.url, "http://x");
    const single = /\/issues\/(\d+)$/.exec(url.pathname);
    if (single) {
      // 299: GitHub answering without the issue; nothing may break on it.
      if (single[1] === "299") return response.end("{}");
      const issue = issues.get(Number(single[1]));
      if (!issue) { response.statusCode = 404; return response.end("{}"); }
      return response.end(JSON.stringify(issue));
    }
    if (url.pathname.endsWith("/issues")) return response.end(JSON.stringify([...issues.values()]));
    if (url.pathname.endsWith("/pulls")) return response.end(JSON.stringify(pulls));
    response.statusCode = 404; response.end();
  }).listen(GITHUB),
  createServer(async (request, response) => {
    const body = JSON.parse((await read(request)) || "null");
    const url = new URL(request.url, "http://x");
    ascCalls.push({ method: request.method, path: url.pathname, query: url.search, body });
    const send = (status, value) => { response.statusCode = status; response.end(value === undefined ? "" : JSON.stringify(value)); };
    if (!ascAuthorized(request.headers.authorization)) return send(401, { errors: [{ detail: "bad token" }] });
    if (ascDown) return send(500, { errors: [{ detail: "down" }] });
    if (request.method === "POST" && url.pathname === "/v1/betaTesters") {
      const email = body.data.attributes.email;
      if (ascTesters.has(email)) return send(409, { errors: [{ detail: "exists" }] });
      const id = `tester-${ascTesters.size + 1}`;
      ascTesters.set(email, id);
      return send(201, { data: { type: "betaTesters", id } });
    }
    if (request.method === "GET" && url.pathname === "/v1/betaTesters") {
      const id = ascTesters.get(url.searchParams.get("filter[email]"));
      return send(200, { data: id ? [{ type: "betaTesters", id }] : [] });
    }
    if (request.method === "POST" && /^\/v1\/betaGroups\/[^/]+\/relationships\/betaTesters$/.test(url.pathname)) return send(204);
    if (request.method === "POST" && url.pathname === "/v1/betaTesterInvitations") return send(201, { data: { type: "betaTesterInvitations", id: "inv-1" } });
    if (request.method === "DELETE" && /^\/v1\/apps\/[^/]+\/relationships\/betaTesters$/.test(url.pathname)) return send(204);
    send(404, {});
  }).listen(ASC),
  createServer(async (request, response) => {
    // DNS-over-HTTPS for the Pro address check: no such domain, a "no mail" MX, or mail servers.
    if (request.method === "GET" && request.url.startsWith("/dns-query")) {
      const url = new URL(request.url, "http://dns");
      const name = url.searchParams.get("name");
      dnsAsked.push(name);
      if (name === "nowhere.example") return response.end(JSON.stringify({ Status: 3 }));
      if (name === "nullmx.example") return response.end(JSON.stringify({ Status: 0, Answer: [{ name, type: 15, data: "0 ." }] }));
      return response.end(JSON.stringify({ Status: 0, Answer: [{ name, type: 15, data: `10 mx.${name}.` }] }));
    }
    mails.push(JSON.parse(await read(request)));
    response.end("{}");
  }).listen(MAIL),
  createServer(async (request, response) => {
    const body = JSON.parse(await read(request));
    const sign = createHash("md5").update(`afd-token` + `params${body.params}ts${body.ts}user_id${body.user_id}`).digest("hex");
    if (request.url !== "/api/open/query-order" || body.user_id !== "afd-user" || body.sign !== sign) {
      afdianBadSign++;
      return response.end(JSON.stringify({ ec: 400005, em: "sign validation failed" }));
    }
    const wanted = JSON.parse(body.params).out_trade_no;
    const list = [...afdianOrders.values()].filter((order) => order.out_trade_no === wanted);
    response.end(JSON.stringify({ ec: 200, em: "", data: { list, total_count: list.length, total_page: 1 } }));
  }).listen(AFDIAN),
];

rmSync(STATE, { recursive: true, force: true });
mkdirSync(STATE, { recursive: true });
const p8 = signIn.privateKey.export({ format: "pem", type: "pkcs8" });
writeFileSync(".dev.vars", [
  `APPLE_API=http://127.0.0.1:${APPLE}`,
  `TELEGRAM_API=http://127.0.0.1:${TELEGRAM}`,
  `TELEGRAM_USERPIC=http://127.0.0.1:${TELEGRAM}/i/userpic/320/`,
  `GITHUB_API=http://127.0.0.1:${GITHUB}`,
  `ADMIN_TOKEN=admin-secret`,
  `TELEGRAM_WEBHOOK_SECRET=hook-secret`,
  `TELEGRAM_BOT=YingxiaTestBot`,
  `GITHUB_TOKEN=gh-test`,
  `APPLE_KEY_ID=KEY123`,
  `APPLE_PRIVATE_KEY=${p8.replace(/\n/g, "")}`,
  `ENTITLEMENT_KEY=${entitlement.privateKey.export({ format: "der", type: "pkcs8" }).toString("base64")}`,
  `REWARD_DAYS=7`,
  `ADMIN_ORIGINS=https://admin.example`,
  `ASC_API=http://127.0.0.1:${ASC}`,
  `ASC_KEY_ID=ASCKEY1`,
  `ASC_PRIVATE_KEY=${ascKey.privateKey.export({ format: "pem", type: "pkcs8" }).replace(/\n/g, "")}`,
  `EMAIL_API=http://127.0.0.1:${MAIL}`,
  `DNS_API=http://127.0.0.1:${MAIL}/dns-query`,
  `TF_DAILY=3`,
  `TF_WEB_ORIGINS=https://yingxia.example`,
  `AFDIAN_API=http://127.0.0.1:${AFDIAN}`,
  `AFDIAN_USER_ID=afd-user`,
  `AFDIAN_TOKEN=afd-token`,
  `AFDIAN_PLANS=plan-pro,plan-pro-2`,
].join("\n") + "\n");

const d1 = (database, args) => execFileSync(WRANGLER, ["d1", "execute", database, "--local", "--persist-to", STATE, ...args], { stdio: "pipe" });
d1("yingxia-accounts", ["--file", "schema.sql"]);
d1("yingxia-reports", ["--file", "../error-reports/schema.sql"]);

const INSTALL = "11111111-2222-3333-4444-555555555555";
const OTHER = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE";
const t = Math.floor(Date.now() / 1000);
// Sent before signing in: 101 and 102 by this install, 103 by another.
d1("yingxia-reports", ["--command", `INSERT INTO feedback (received, install, platform, app, issue) VALUES (${t - 3600}, '${INSTALL}', 'ios', '1.8', 101), (${t - 1800}, '${INSTALL}', 'ios', '1.8', 102), (${t - 900}, '${OTHER}', 'tvos', '1.8', 103)`]);

const dev = spawn(WRANGLER, ["dev", "--local", "--port", String(PORT), "--ip", "127.0.0.1", "--persist-to", STATE, "--test-scheduled"], { stdio: ["ignore", "pipe", "pipe"] });
let devLog = "";
dev.stdout.on("data", (chunk) => (devLog += chunk));
dev.stderr.on("data", (chunk) => (devLog += chunk));
for (let i = 0; i < 60; i++) {
  try { if ((await fetch(`${BASE}/v1/health`)).ok) break; } catch {}
  await new Promise((resolve) => setTimeout(resolve, 500));
}

async function call(method, path, body, token, headers = {}) {
  const response = await fetch(BASE + path, {
    method,
    headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let json = null;
  try { json = JSON.parse(text); } catch {}
  return { status: response.status, json, headers: response.headers };
}
const admin = (method, path, body) => call(method, path, body, "admin-secret");
// The bot's Worker (yx-tg) passing on an update; it sends the {text} we answer.
let botSaid = "";
const hook = async (text, from = { id: 777, first_name: "Tele", username: "tele_user", language_code: "en" }, secret = "hook-secret") => {
  const response = await call("POST", "/v1/telegram/webhook", { update_id: 1, message: { message_id: 1, from, chat: { id: from.id, type: "private" }, text } }, null, { "x-telegram-bot-api-secret-token": secret });
  botSaid = response.json?.text ?? "";
  return response;
};
const lastTelegram = () => botSaid;
// The bot's Worker telling about a /feedback from the Telegram group that became `issue`.
const tgFeedback = (from, issue, secret = "hook-secret") =>
  call("POST", "/v1/telegram/feedback", { from, issue, sent: Math.floor(Date.now() / 1000) }, null, { "x-telegram-bot-api-secret-token": secret });

try {
  const health = await call("GET", "/v1/health");
  check(health.status === 200 && health.json.entitlement && health.json.telegram && health.json.appleRevoke && health.json.testflight, "health shows everything configured", health.json);

  // Sign in with Apple.
  check((await call("POST", "/v1/auth/apple", { identityToken: "a.b.c", install: INSTALL, platform: "ios" })).status === 401, "a forged Apple token is refused");
  const wrongAudience = identityToken({ sub: "apple-1", aud: "com.example.other" });
  check((await call("POST", "/v1/auth/apple", { identityToken: wrongAudience })).status === 401, "another app's Apple token is refused");
  const expired = identityToken({ sub: "apple-1", exp: t - 3600 });
  check((await call("POST", "/v1/auth/apple", { identityToken: expired })).status === 401, "an expired Apple token is refused");
  const apple1 = await call("POST", "/v1/auth/apple", { identityToken: identityToken({ sub: "apple-1", email: "a@privaterelay.appleid.com" }), authorizationCode: "code-1", install: INSTALL, platform: "ios", name: "Ann" });
  check(apple1.status === 200 && apple1.json.token?.startsWith("yxs_"), "Sign in with Apple gives a session", apple1.json);
  const token = apple1.json.token;
  const account = apple1.json.account;
  check(account.name === "Ann" && account.identities[0].provider === "apple" && account.identities[0].label === "a@privaterelay.appleid.com", "the account has the name and Apple identity", account);
  check(account.feedback.sent === 2 && account.feedback.fixed === 1 && account.feedback.adopted === 0 && account.feedback.declined === 1, "feedback sent before signing in counts (2 sent, 1 fixed, 1 duplicate)", account.feedback);
  // 101 (fixed) earns its sent point and 50; 102, a duplicate, earns nothing.
  check(account.points.sent === 1 && account.points.fixed === 1 && account.points.adopted === 0 && account.points.total === 1 + 50 && account.feedback.points === 51,
    "points: +1 a message (not duplicates), +50 a fixed bug", account.points);
  check(account.points.rules.daily === 1 && account.points.rules.fixed === 50 && account.points.rules.adopted === 100 && account.points.rules.sentPerDay === 3 && account.points.rules.pullRequest === 500, "the rules come with the account", account.points.rules);
  check(account.pro.active === true && account.pro.until > t + 6 * 86400, "REWARD_DAYS=7 gave Pro for the adopted issue", account.pro);
  const again = await call("POST", "/v1/auth/apple", { identityToken: identityToken({ sub: "apple-1" }), install: INSTALL, platform: "ios" });
  check(again.json.account.id === account.id && again.json.account.name === "Ann", "signing in again reaches the same account and keeps the name");
  check(again.json.account.pro.until === account.pro.until, "the reward is given once per issue", [again.json.account.pro.until, account.pro.until]);

  // The entitlement verifies with the public key, as the app checks it.
  const ent = account.entitlement;
  const okSignature = verifySignature(null, Buffer.from(ent.payload, "base64url"), entitlement.publicKey, Buffer.from(ent.signature, "base64url"));
  const payload = JSON.parse(Buffer.from(ent.payload, "base64url").toString());
  check(okSignature && payload.user === account.id && payload.until === account.pro.until, "the entitlement is signed and names the person and end", payload);
  const raw = entitlement.publicKey.export({ format: "der", type: "spki" }).subarray(-32).toString("base64");
  console.log(`     (test public key ${raw})`);

  const me = await call("GET", "/v1/me", undefined, token);
  check(me.status === 200 && me.json.id === account.id, "GET /v1/me with the session");
  check((await call("GET", "/v1/me", undefined, "yxs_wrong")).status === 401, "a wrong session is refused");

  // Codes from the admin pages.
  check((await call("POST", "/v1/admin/codes", { count: 1 }, "wrong")).status === 401, "admin API refuses a wrong token");
  const made = await admin("POST", "/v1/admin/codes", { count: 3, days: 30, batch: "launch", note: "test batch" });
  check(made.status === 201 && made.json.codes.length === 3 && /^[0-9A-Z]{4}(-[0-9A-Z]{4}){3}$/.test(made.json.codes[0].code), "admin makes 3 codes", made.json);
  const [code1, code2, code3] = made.json.codes.map((item) => item.code);
  const custom = await admin("POST", "/v1/admin/codes", { codes: ["SPRING-2026"], days: null, maxUses: 2, batch: "spring" });
  check(custom.status === 201 && custom.json.days === null, "admin adds its own lifetime code with 2 uses", custom.json);
  check((await admin("POST", "/v1/admin/codes", { codes: ["spring 2026"] })).status === 400, "the same code (spelled differently) can't be added twice");
  check((await admin("POST", "/v1/admin/codes", { count: 1, days: -5 })).status === 400, "bad days are refused");

  const before = (await call("GET", "/v1/me", undefined, token)).json.pro.until;
  const r1 = await call("POST", "/v1/me/redeem", { code: code1.toLowerCase().replace(/-/g, " ") }, token);
  check(r1.status === 200 && r1.json.account.pro.until === before + 30 * 86400, "redeeming adds 30 days after the current end (any spelling)", [r1.json, before]);
  check((await call("POST", "/v1/me/redeem", { code: code1 }, token)).json?.error === "already_redeemed", "the same person can't redeem a code twice");
  check((await call("POST", "/v1/me/redeem", { code: "NOPE-NOPE-NOPE" }, token)).json?.error === "not_found", "an unknown code is not found");

  // Telegram: sign in through the bot.
  const start = await call("POST", "/v1/auth/telegram", { install: OTHER, platform: "tvos" });
  check(start.status === 200 && start.json.url === `https://t.me/YingxiaTestBot?start=${start.json.code}`, "Telegram sign-in gives a t.me link", start.json);
  check((await call("POST", "/v1/auth/telegram/poll", { code: start.json.code })).status === 202, "polling waits for the bot");
  check((await hook(`/start ${start.json.code}`, undefined, "wrong")).status === 401, "the webhook refuses a wrong secret");
  check((await hook(`/start ${start.json.code}`)).status === 200 && /signed in/.test(lastTelegram()), "the bot confirms the sign-in", lastTelegram());
  const tg = await call("POST", "/v1/auth/telegram/poll", { code: start.json.code });
  check(tg.status === 200 && tg.json.token && tg.json.account.identities[0].label === "@tele_user", "polling then gives a session for the Telegram account", tg.json);
  // The app's check is often cut off on its way back from Telegram: asking again with the same code still signs in.
  const repeated = await call("POST", "/v1/auth/telegram/poll", { code: start.json.code });
  check(repeated.status === 200 && repeated.json.token && repeated.json.token !== tg.json.token && repeated.json.account.id === tg.json.account.id,
    "a lost answer: the same code signs in again until it expires", repeated.json);
  check(tg.json.account.feedback.sent === 1 && tg.json.account.feedback.issues[0].number === 103, "the TV install's feedback counts for the Telegram account", tg.json.account.feedback);
  const tgToken = tg.json.token;

  // #2569: a Telegram rename reaches the member name on the next sign-in, and the old name is not kept.
  const renamed = await call("POST", "/v1/auth/telegram", { install: OTHER, platform: "ios" });
  await hook(`/start ${renamed.json.code}`, { id: 777, first_name: "Renamed", last_name: "Person", username: "tele_user", language_code: "en" });
  const renamedIn = await call("POST", "/v1/auth/telegram/poll", { code: renamed.json.code });
  check(renamedIn.status === 200 && renamedIn.json.account.id === tg.json.account.id && renamedIn.json.account.name === "Renamed Person",
    "renaming in Telegram updates the member name on the next sign-in", renamedIn.json.account);

  check((await call("POST", "/v1/me/redeem", { code: code1 }, tgToken)).json?.error === "used_up", "a one-use code is used up for the next person");
  const life = await call("POST", "/v1/me/redeem", { code: "spring2026" }, tgToken);
  check(life.status === 200 && life.json.account.pro.lifetime === true, "a lifetime code gives lifetime Pro", life.json);
  const lifeAgain = await call("POST", "/v1/me/redeem", { code: code2 }, tgToken);
  check(lifeAgain.json.account.pro.lifetime === true, "days added to lifetime stay lifetime", lifeAgain.json.account.pro);

  // The bot's own commands.
  await hook("/redeem " + code3, { id: 888, first_name: "新", language_code: "zh-hans" });
  check(/兑换成功/.test(lastTelegram()), "redeeming in the bot works (in Chinese for a Chinese Telegram)", lastTelegram());
  await hook("/redeem " + code3, { id: 889, first_name: "Bob", language_code: "en" });
  check(/already been used/.test(lastTelegram()), "the bot says a used code is used", lastTelegram());
  await hook("/me", { id: 888, first_name: "新", language_code: "zh-hans" });
  check(/Pro：有效期至/.test(lastTelegram()), "/me shows Pro in the bot", lastTelegram());
  await hook("hello");
  check(/\/redeem/.test(lastTelegram()), "anything else gets the help text");

  // Adding Telegram to the Apple account.
  const link = await call("POST", "/v1/auth/telegram", { install: INSTALL, platform: "ios" }, token);
  await hook(`/start ${link.json.code}`, { id: 999, first_name: "Ann", username: "ann", language_code: "en" });
  const linked = await call("POST", "/v1/auth/telegram/poll", { code: link.json.code }, token);
  check(linked.status === 200 && !linked.json.token && linked.json.account.identities.length === 2, "a signed-in person can add Telegram to the same account", linked.json);
  const steal = await call("POST", "/v1/auth/telegram", {}, token);
  await hook(`/start ${steal.json.code}`);
  check(/already belongs/.test(lastTelegram()), "a Telegram account of someone else can't be added", lastTelegram());

  // Points for a day of use: once a day per account, and one account per device a day.
  const day1 = await call("POST", "/v1/me/day", undefined, token);
  check(day1.status === 200 && day1.json.counted === true && day1.json.account.points.days === 1, "opening the app counts the day", day1.json);
  const day2 = await call("POST", "/v1/me/day", undefined, token);
  check(day2.json.counted === false && day2.json.account.points.days === 1, "the day counts once", day2.json);
  check((await call("POST", "/v1/me/day")).status === 401, "a day needs a session");
  const sibling = await call("POST", "/v1/auth/apple", { identityToken: identityToken({ sub: "apple-2" }), install: INSTALL, platform: "ios" });
  const day3 = await call("POST", "/v1/me/day", undefined, sibling.json.token);
  check(day3.json.counted === false && day3.json.account.points.days === 0, "another account signed in on the same device doesn't get that day", day3.json);
  await call("POST", "/v1/auth/apple", { identityToken: identityToken({ sub: "apple-1" }), install: INSTALL, platform: "ios" }); // the device is Ann's again

  // /feedback in the Telegram group, passed on by the bot: a point each, 3 a day, each issue once.
  const fan = { id: 4242, first_name: "群友", username: "qun_you", language_code: "zh-hans" };
  check((await tgFeedback(fan, 201, "wrong")).status === 401, "the bot's feedback call needs the secret");
  const said = [];
  for (const issue of [201, 202, 203, 204]) said.push((await tgFeedback(fan, issue)).json?.text ?? "");
  check(said.slice(0, 3).every((text) => /\+1 积分；问题被修复再 \+50，建议被采纳再 \+100/.test(text)) && /已满/.test(said[3]), "group feedback earns a point, 3 a day, and says so", said);
  check((await tgFeedback(fan, 201)).json?.text === null, "the same issue counts once");
  check((await tgFeedback({ ...fan, id: 4343, username: "other" }, 202)).json?.text === null, "and for one person only");
  await tgFeedback({ ...fan, id: 4545, username: "odd" }, 299);
  const odd = await call("POST", "/v1/auth/telegram", { install: OTHER, platform: "ios" });
  await hook(`/start ${odd.json.code}`, { id: 4545, first_name: "Odd", username: "odd", language_code: "en" });
  const oddIn = await call("POST", "/v1/auth/telegram/poll", { code: odd.json.code });
  check(oddIn.status === 200 && oddIn.json.token && oddIn.json.account.feedback.issues[0]?.number === 299,
    "signing in works even when GitHub answers oddly about the person's feedback (and group feedback shows in the app)", oddIn.json);
  for (const [number, extra] of [[201, { labels: [{ name: "feedback" }, { name: "adopted" }] }], [202, { state: "closed", state_reason: "completed" }],
    [203, { labels: [{ name: "feedback" }, { name: "spam" }] }], [204, {}]]) {
    issues.set(number, { number, title: `Group ${number}`, state: "open", labels: [{ name: "feedback" }], updated_at: new Date().toISOString(), ...extra });
  }

  // Merged pull requests, as GitHub lists them.
  const pr = (number, login, id, body, extra = {}) => ({ number, title: `PR ${number}`, user: { login, id, type: "User" }, body, labels: [],
    merged_at: "2026-11-20T00:00:00Z", updated_at: new Date().toISOString(), ...extra });
  pulls.push(
    pr(501, "alice", 11, `Fixes the crash.\n\nYingxia account: ${account.id}`),
    pr(502, "alice", 11, "Another fix, without the account line."),
    pr(503, "bob", 12, "映匣账号：@tele_user"),
    pr(504, "jo32", 1, `Yingxia account: ${account.id}`),
    pr(505, "dependabot[bot]", 2, `Yingxia account: ${account.id}`, { user: { login: "dependabot[bot]", id: 2, type: "Bot" } }),
    pr(506, "carol", 13, `Yingxia account: ${account.id}`, { labels: [{ name: "no-points" }] }),
    pr(507, "dave", 14, `Yingxia account: ${account.id}`, { merged_at: null }),
    pr(508, "erin", 15, "<!-- Yingxia account: your account ID -->\nA fix."),
    pr(509, "frank", 16, "Yingxia account:\ntele_user found this bug."),
  );

  // The 15-minute job: new feedback from a signed-in install, and GitHub adopting it.
  d1("yingxia-reports", ["--command", `INSERT INTO feedback (received, install, platform, app, issue) VALUES (${t + 5}, '${INSTALL}', 'ios', '1.8', 104)`]);
  const early = (await call("GET", "/v1/me", undefined, token)).json;
  check(early.feedback.sent === 3 && early.feedback.issues.some((item) => item.number === 104),
    "a message counts as soon as the account is read, before the 15-minute job", early.feedback);
  issues.set(104, { number: 104, title: "Picture in picture", state: "open", labels: [{ name: "feedback" }, { name: "fixed" }], updated_at: new Date().toISOString() });
  const job = await fetch(`${BASE}/__scheduled?cron=*/15+*+*+*+*`);
  check(job.ok, "the scheduled job runs", job.status);
  const after = (await call("GET", "/v1/me", undefined, token)).json;
  check(after.feedback.sent === 3 && after.feedback.fixed === 2 && after.feedback.adopted === 0, "new feedback is copied and its `fixed` label counts as a fixed bug", after.feedback);
  check(after.points.pullRequests === 2 && after.pullRequests.map((item) => item.number).sort().join() === "501,502",
    "a merged pull request counts for the account its description names, and its author's later ones too", after.pullRequests);
  check(after.points.total === after.points.days + after.points.sent + 2 * 50 + 2 * 500, "the total adds up", after.points);
  const tgAfter = (await call("GET", "/v1/me", undefined, tgToken)).json;
  check(tgAfter.points.pullRequests === 1, "a pull request naming a Telegram @username counts for that account", tgAfter.points);
  await hook("/me", fan);
  check(/建议被采纳 1 条：\+100/.test(lastTelegram()) && /反馈 3 条：\+3/.test(lastTelegram()) && /积分规则/.test(lastTelegram()),
    "adopted only by label (closed isn't enough), spam loses its point, and /me explains the rules", lastTelegram());

  // Admin pages.
  const codes = await admin("GET", "/v1/admin/codes?batch=launch");
  check(codes.json.codes.length === 3 && codes.json.codes.every((item) => item.used === 1), "admin lists the batch with uses", codes.json);
  const detail = await admin("GET", `/v1/admin/codes/${made.json.codes[0].id}`);
  check(detail.json.redemptions.length === 1 && detail.json.redemptions[0].user === account.id, "admin sees who redeemed a code", detail.json);
  const extra = await admin("POST", "/v1/admin/codes", { count: 2, days: 7, batch: "promo" });
  check((await admin("POST", "/v1/admin/codes/revoke", { batch: "promo" })).json.revoked === 2, "admin revokes a batch");
  check((await call("POST", "/v1/me/redeem", { code: extra.json.codes[0].code }, token)).json?.error === "revoked", "a revoked code can't be redeemed");
  const expiring = await admin("POST", "/v1/admin/codes", { count: 1, days: 7, expires: t - 10 });
  check((await call("POST", "/v1/me/redeem", { code: expiring.json.codes[0].code }, token)).json?.error === "expired", "an expired code can't be redeemed");
  const users = await admin("GET", "/v1/admin/users?q=tele_user");
  check(users.json.users.length === 1 && users.json.users[0].sent === 1, "admin finds a person by Telegram username", users.json);
  const byInstall = await admin("GET", `/v1/admin/users?q=${INSTALL.toLowerCase()}`);
  check(byInstall.json.users[0]?.id === account.id, "admin finds a person by install ID");
  const manual = await admin("POST", `/v1/admin/users/${tg.json.account.id}/pro`, { until: 0, note: "ended by hand" });
  check(manual.json.proUntil === null, "admin can end someone's Pro", manual.json.proUntil);
  const given = await admin("POST", `/v1/admin/users/${tg.json.account.id}/pro`, { days: 10, note: "gift" });
  check(given.json.proUntil > t + 9 * 86400 && given.json.grants.some((item) => item.kind === "admin"), "admin can give Pro days", given.json);
  const unmatched = await admin("GET", "/v1/admin/pull-requests?unmatched=1");
  check(unmatched.json.pullRequests.map((item) => item.number).sort().join() === "508,509", "admin sees merged pull requests nobody matched (a claim in a comment, or an empty claim line, doesn't count)", unmatched.json);
  const listed = (await admin("GET", "/v1/admin/pull-requests")).json.pullRequests;
  check(listed.some((item) => item.number === 506 && item.excluded === 1) && !listed.some((item) => [504, 505, 507].includes(item.number)),
    "the owner's, bots' and unmerged pull requests never count; no-points is kept but excluded", listed);
  const handed = await admin("POST", "/v1/admin/pull-requests/508", { user: tg.json.account.id });
  check(handed.json.user === tg.json.account.id && handed.json.how === "admin", "admin gives a pull request to an account", handed.json);
  const adjusted = await admin("POST", `/v1/admin/users/${tg.json.account.id}/points`, { points: -50, note: "test" });
  check(adjusted.json.points.pullRequests === 2 && adjusted.json.points.adjusted === -50 && adjusted.json.adjustments.length === 1, "admin adds or takes away points", adjusted.json.points);
  check((await admin("POST", `/v1/admin/users/${tg.json.account.id}/points`, { points: 0 })).status === 400, "zero points is refused");
  const stats = await admin("GET", "/v1/admin/stats");
  check(stats.json.users >= 3 && stats.json.adopted === 3 && stats.json.pullRequests === 4 && stats.json.pullRequestsUnmatched === 1 && stats.json.activeToday === 1, "admin stats", stats.json);
  const preflight = await fetch(`${BASE}/v1/admin/codes`, { method: "OPTIONS", headers: { origin: "https://admin.example" } });
  check(preflight.status === 204 && preflight.headers.get("access-control-allow-origin") === "https://admin.example", "CORS lets the admin pages call");
  const foreign = await fetch(`${BASE}/v1/admin/codes`, { method: "OPTIONS", headers: { origin: "https://evil.example" } });
  check(!foreign.headers.get("access-control-allow-origin"), "CORS refuses other origins");
  check(telegramSent.length === 0, "the accounts Worker never calls Telegram itself (the bot's Worker sends)", telegramSent);

  // TestFlight invitations with /tf: 3 places a day in these tests.
  const tfUser = (id, language_code = "en") => ({ id, first_name: `T${id}`, language_code });
  const tfSlots = async () => (await call("GET", "/v1/tf/slots")).json;
  const opening = await fetch(`${BASE}/v1/tf/slots`);
  const places = await opening.json();
  check(places.total === 3 && places.left === 3 && places.opens > t && places.opens <= t + 86400 && opening.headers.get("access-control-allow-origin") === "*",
    "the website can read today's places (CORS for anyone)", places);
  check(new Date((places.opens + 8 * 3600) * 1000).getUTCHours() === 20, "places open at 20:00 UTC+8", places.opens);
  await hook("/tf", tfUser(901));
  check(/Yingxia Beta/.test(lastTelegram()) && /3 left/.test(lastTelegram()), "/tf alone explains it and shows the places left", lastTelegram());
  await hook("/tf not-an-address", tfUser(901));
  check(/isn't an email address/.test(lastTelegram()), "a non-address is refused", lastTelegram());
  await hook("/tf someone@example.com", tfUser(901));
  check(/outlook\.com, live\.com, hotmail\.com, msn\.com/.test(lastTelegram()) && mails.length === 0, "the bot lists accepted Microsoft domains and sends no code to an unsupported domain", lastTelegram());
  await hook("/tf First.Last+tv@GoogleMail.com", tfUser(901));
  const code901 = codeFor("first.last+tv@googlemail.com");
  check(code901 && /We emailed a 6-digit code/.test(lastTelegram()) && mails.at(-1).from === "yingxia@getmegaportal.com" && /YingxiaTestBot/.test(mails.at(-1).text),
    "an address gets a 6-digit code by email", [lastTelegram(), mails.at(-1)]);
  check(ascCalls.length === 0 && (await tfSlots()).left === 3, "nothing is invited and no place is taken before the code");
  await hook(`/tf ${code901 === "000000" ? "111111" : "000000"}`, tfUser(901));
  check(/isn't right. 4 tries left/.test(lastTelegram()), "a wrong code says how many tries are left", lastTelegram());
  await hook(`/tf ${code901}`, tfUser(901));
  const made901 = ascCalls.find((item) => item.method === "POST" && item.path === "/v1/betaTesters");
  check(/^Done\. Apple will email a TestFlight invitation to Yingxia Beta to first\.last\+tv@googlemail\.com/.test(lastTelegram()) &&
    made901?.body.data.attributes.email === "first.last+tv@googlemail.com" &&
    made901.body.data.relationships.betaGroups.data[0].id === "b4477339-1186-4f71-9fec-e887f160af07",
    "the right code invites the address to Yingxia Beta's group, signed with the API key", [lastTelegram(), made901]);
  check((await tfSlots()).left === 2, "and takes one place");
  await hook(`/tf ${code901}`, tfUser(901));
  check(/No valid code/.test(lastTelegram()), "a code works once", lastTelegram());
  await hook("/tf other@icloud.com", tfUser(901));
  check(/already have an invitation to Yingxia Beta, sent to fi\*\*\*@googlemail\.com/.test(lastTelegram()), "one invitation per Telegram account", lastTelegram());
  await hook("/tf firstlast@gmail.com", tfUser(902, "zh-hans"));
  check(/这个邮箱已经收到过映匣 Beta的邀请/.test(lastTelegram()), "one per mailbox, whatever the dots, +tag or Gmail domain (in Chinese for Chinese)", lastTelegram());

  // Tries run out.
  await hook("/tf guesser@gmail.com", tfUser(907));
  for (let i = 0; i < 4; i++) await hook(`/tf ${codeFor("guesser@gmail.com") === "999999" ? "999998" : "999999"}`, tfUser(907));
  check(/1 try left/.test(lastTelegram()), "five tries for a code", lastTelegram());
  await hook("/tf another.guess@icloud.com", tfUser(907));
  check(/already used guesser@gmail\.com for Yingxia Beta/.test(lastTelegram()) && !codeFor("another.guess@icloud.com"), "a Telegram account uses one address only", lastTelegram());
  await hook("/tf Guesser+tv@googlemail.com", tfUser(907));
  check(/just sent/.test(lastTelegram()), "but may ask again for the same mailbox", lastTelegram());
  await hook("/tf Some.One-shop@Yahoo.com.TW", tfUser(931));
  check(/emailed a 6-digit code to some\.one-shop@yahoo\.com\.tw/.test(lastTelegram()) && codeFor("some.one-shop@yahoo.com.tw"), "Yahoo country domains are taken too", lastTelegram());
  await hook("/tf some.one-other@yahoo.com.tw", tfUser(931));
  check(/just sent/.test(lastTelegram()), "and a Yahoo -keyword address counts as the same mailbox (not another address)", lastTelegram());
  await hook("/tf 12345678@QQ.com", tfUser(932));
  check(/emailed a 6-digit code to 12345678@qq\.com/.test(lastTelegram()) && codeFor("12345678@qq.com"), "QQ Mail addresses are taken", lastTelegram());
  await hook("/tf Some.Name@163.com", tfUser(933));
  check(/emailed a 6-digit code to some\.name@163\.com/.test(lastTelegram()) && codeFor("some.name@163.com"), "163 Mail addresses are taken", lastTelegram());
  await hook("/tf someone@Foxmail.com", tfUser(934));
  check(/emailed a 6-digit code to someone@foxmail\.com/.test(lastTelegram()) && codeFor("someone@foxmail.com"), "Foxmail addresses are taken", lastTelegram());

  await hook("/tf someone@MSN.com", tfUser(935));
  check(codeFor("someone@msn.com"), "the bot sends a code to MSN addresses", lastTelegram());

  // Someone already in the team (Yingxia's own TestFlight): added to the group, and this app's invitation sent.
  await hook("/tf Old.Tester@me.com", tfUser(903));
  await hook("/tf old.tester@icloud.com", tfUser(903));
  check(/just sent/.test(lastTelegram()), "a second code needs a minute's wait", lastTelegram());
  const before903 = ascCalls.length;
  await hook(`/tf ${codeFor("old.tester@me.com")}`, tfUser(903));
  const calls903 = ascCalls.slice(before903).map((item) => `${item.method} ${item.path}`);
  check(/^Done/.test(lastTelegram()) && calls903.join() === "POST /v1/betaTesters,GET /v1/betaTesters,POST /v1/betaGroups/b4477339-1186-4f71-9fec-e887f160af07/relationships/betaTesters,POST /v1/betaTesterInvitations" &&
    ascCalls.at(-1).body.data.relationships.app.data.id === "6838344462", "a tester Apple already knows is added to the group and invited to this app", [lastTelegram(), calls903]);

  // App Store Connect failing: the place comes back and the code still works.
  await hook("/tf third@icloud.com", tfUser(904));
  const code904 = codeFor("third@icloud.com");
  ascDown = true;
  await hook(`/tf ${code904}`, tfUser(904));
  ascDown = false;
  check(/couldn't be sent right now/.test(lastTelegram()) && (await tfSlots()).left === 1, "when Apple fails, the place is given back", lastTelegram());
  await hook(`/tf ${code904}`, tfUser(904));
  check(/^Done/.test(lastTelegram()) && (await tfSlots()).left === 0, "and the same code works again", lastTelegram());
  await hook("/tf fourth@gmail.com", tfUser(905));
  check(/all taken\. New places open every day at 20:00 \(UTC\+8\), in \d+ (h|min)/.test(lastTelegram()) && !codeFor("fourth@gmail.com"),
    "when today's places are gone, no code is sent and it says when new ones open", lastTelegram());

  // Pro: /pro gives Yingxia Pro to anyone with Pro, no place needed. One address per account, changeable every 90 days.
  const proRemovals = () => ascCalls.filter((item) => item.method === "DELETE" && item.path === "/v1/apps/6838347717/relationships/betaTesters");
  await hook("/pro", tfUser(906));
  check(/has no Pro: redeem a code with \/redeem/.test(lastTelegram()), "/pro without Pro points to /redeem", lastTelegram());
  await hook("/pro pro.person@icloud.com", tfUser(906));
  check(/has no Pro/.test(lastTelegram()) && !codeFor("pro.person@icloud.com"), "and sends no code", lastTelegram());
  await admin("POST", "/v1/admin/codes", { codes: ["MONTH-TF", "MONTH-TF2"], days: 30 });
  await hook("/redeem MONTH-TF", tfUser(906));
  check(/Pro includes Yingxia Pro on TestFlight: send \/pro/.test(lastTelegram()), "redeeming any Pro in the bot tells about /pro", lastTelegram());
  await hook("/tf", tfUser(906));
  check(/You have Pro: \/pro gets you Yingxia Pro/.test(lastTelegram()), "/tf tells Pro members about /pro", lastTelegram());
  await hook("/pro", tfUser(906));
  check(/Pro includes Yingxia Pro on TestFlight\. Send \/pro/.test(lastTelegram()) && /change your address every 90 days/.test(lastTelegram()) && !/Now:/.test(lastTelegram()),
    "/pro alone explains it", lastTelegram());
  await hook("/pro pro.person@icloud.com", tfUser(906));
  check(/Send \/pro followed by the code/.test(lastTelegram()) && /\/pro \d{6}/.test(mails.at(-1).text), "the code is for /pro", [lastTelegram(), mails.at(-1)?.text]);
  await hook(`/pro ${codeFor("pro.person@icloud.com")}`, tfUser(906));
  const madePro = ascCalls.filter((item) => item.method === "POST" && item.path === "/v1/betaTesters").at(-1);
  const proTester = madePro && ascTesters.get("pro.person@icloud.com");
  check(/^Done\. Apple will email a TestFlight invitation to Yingxia Pro/.test(lastTelegram()) && madePro.body.data.attributes.email === "pro.person@icloud.com" &&
    madePro.body.data.relationships.betaGroups.data[0].id === "a9f39cc2-71e0-45ee-9ada-77590ed40ff0" && /you can change it from \d{4}-\d\d-\d\d/.test(lastTelegram()),
    "Pro is invited to Yingxia Pro, even with no Beta places left", [lastTelegram(), madePro]);
  check(!/Places are limited/.test(lastTelegram()), "Yingxia Pro isn't cleaned up for not using it");
  await hook("/pro", tfUser(906));
  check(/Now: pr\*\*\*@icloud\.com/.test(lastTelegram()), "/pro shows the current address", lastTelegram());
  await hook("/pro Pro.Person+x@me.com", tfUser(906));
  check(/is already your Yingxia Pro address/.test(lastTelegram()), "the same mailbox again is already there", lastTelegram());
  await hook("/pro new.person@hotmail.com", tfUser(906));
  check(/can be changed once every 90 days: from \d{4}-\d\d-\d\d/.test(lastTelegram()) && !codeFor("new.person@hotmail.com"),
    "the address can't change within 90 days", lastTelegram());
  await hook("/redeem MONTH-TF2", tfUser(908));
  await hook("/pro pro.person@icloud.com", tfUser(908));
  check(/already used by another Pro account/.test(lastTelegram()), "one address belongs to one Pro account", lastTelegram());
  d1("yingxia-accounts", ["--command", "UPDATE tf_invites SET invited = invited - 91 * 86400 WHERE app = 'pro' AND state = 'invited' AND telegram = '906'"]);
  d1("yingxia-accounts", ["--command", "UPDATE tf_invites SET code_sent = code_sent - 120 WHERE telegram = '906'"]);
  await hook("/pro new.person@hotmail.com", tfUser(906));
  await hook(`/pro ${codeFor("new.person@hotmail.com")}`, tfUser(906));
  check(/^Done\./.test(lastTelegram()) && /pr\*\*\*@icloud\.com has been removed from Yingxia Pro/.test(lastTelegram()) &&
    proRemovals().length === 1 && proRemovals()[0].body.data[0].id === proTester, "after 90 days it changes, and the old address leaves Yingxia Pro only", [lastTelegram(), proRemovals()]);
  d1("yingxia-accounts", ["--command", "UPDATE tf_invites SET code_sent = code_sent - 120 WHERE telegram = '908'"]);
  await hook("/pro pro.person@icloud.com", tfUser(908));
  check(/We emailed a 6-digit code/.test(lastTelegram()), "and is free for another Pro account", lastTelegram());

  // The daily cleanup: lists Beta invitations, reports removed testers; they may ask again a week later.
  check((await call("GET", "/v1/admin/tf/invites?app=beta")).status === 401, "the cleanup's API needs the admin token");
  const invited = (await admin("GET", "/v1/admin/tf/invites?app=beta")).json.invites;
  check(invited.length === 3 && invited.every((item) => item.tester && item.invited && item.pro === 0), "the cleanup sees the Beta invitations", invited);
  const proInvited = (await admin("GET", "/v1/admin/tf/invites?app=pro")).json.invites;
  check(proInvited.length === 1 && proInvited[0].pro === 1 && proInvited[0].tester === ascTesters.get("new.person@hotmail.com"), "and the Pro ones, marked Pro", proInvited);
  const proAccounts = (await admin("GET", "/v1/admin/tf/pro-accounts")).json.accounts;
  check(proAccounts.length >= 1 && proAccounts.every((item) => "last" in item), "the cleanup sees Pro accounts and their last active day", proAccounts);
  const removed = await admin("POST", "/v1/admin/tf/removed", { testers: ["tester-old", "tester-unknown", ascTesters.get("new.person@hotmail.com")] });
  check(removed.json.removed === 1, "removed Beta testers are marked (never Pro ones)", removed.json);
  const prunedBefore = proRemovals().length;
  await fetch(`${BASE}/__scheduled?cron=*/15+*+*+*+*`);
  check(proRemovals().length === prunedBefore, "the cron leaves Yingxia Pro alone while Pro lasts");
  d1("yingxia-accounts", ["--command", "UPDATE users SET pro_until = strftime('%s','now') - 2 * 86400 WHERE id = (SELECT user_id FROM tf_invites WHERE app = 'pro' AND state = 'invited' AND telegram = '906')"]);
  await fetch(`${BASE}/__scheduled?cron=*/15+*+*+*+*`);
  check(proRemovals().length === prunedBefore, "nor in the 3 days after Pro ends");
  d1("yingxia-accounts", ["--command", "UPDATE users SET pro_until = strftime('%s','now') - 4 * 86400 WHERE id = (SELECT user_id FROM tf_invites WHERE app = 'pro' AND state = 'invited' AND telegram = '906')"]);
  await fetch(`${BASE}/__scheduled?cron=*/15+*+*+*+*`);
  check(proRemovals().length === prunedBefore + 1 && proRemovals().at(-1).body.data[0].id === ascTesters.get("new.person@hotmail.com") &&
    (await admin("GET", "/v1/admin/tf/invites?app=pro")).json.invites.length === 0, "then the cron removes the address from Yingxia Pro", proRemovals().at(-1));
  await hook("/tf old.tester@icloud.com", tfUser(903));
  check(/removed on \d{4}-\d\d-\d\d because it wasn't used for 7 days\. You can ask again from \d{4}-\d\d-\d\d/.test(lastTelegram()), "someone removed waits 7 days to ask again", lastTelegram());
  d1("yingxia-accounts", ["--command", `UPDATE tf_invites SET removed = removed - 8 * 86400 WHERE tester = 'tester-old'`]);
  await hook("/tf old.tester@icloud.com", tfUser(903));
  check(/all taken/.test(lastTelegram()), "after 7 days they may ask again (today's places permitting)", lastTelegram());

  // The website: hold a place for 10 minutes, email a code, confirm it.
  d1("yingxia-accounts", ["--command", "UPDATE tf_slots SET used = 0"]);
  const SITE = "https://yingxia.example";
  const web = async (path, body = {}, origin = SITE) => {
    const response = await fetch(`${BASE}/v1/tf/web/${path}`, { method: "POST", headers: { "content-type": "application/json", origin }, body: JSON.stringify(body) });
    return { status: response.status, json: await response.json().catch(() => null), headers: response.headers };
  };
  const webPreflight = await fetch(`${BASE}/v1/tf/web/hold`, { method: "OPTIONS", headers: { origin: SITE, "access-control-request-method": "POST" } });
  check(webPreflight.status === 204 && webPreflight.headers.get("access-control-allow-origin") === SITE && /content-type/.test(webPreflight.headers.get("access-control-allow-headers")),
    "the website may call the claim API from the browser");
  check((await web("hold", {}, "https://evil.example")).status === 403, "other sites may not");
  const held = await web("hold");
  check(held.status === 200 && /^h_\w{24}$/.test(held.json.hold) && held.json.expires - Math.floor(Date.now() / 1000) > 590 &&
    held.json.expires - Math.floor(Date.now() / 1000) <= 600 && held.json.left === 2 && held.headers.get("access-control-allow-origin") === SITE,
    "Get an invitation holds a place for 10 minutes, and it counts as taken", held.json);
  check((await tfSlots()).left === 2, "the website's count shows the held place as gone");
  const hold = held.json.hold;
  check((await web("email", { hold, email: "nope" })).json?.error === "invalid", "the page gets error codes: not an address");
  check((await web("email", { hold, email: "x@outlook.com.example.com" })).json?.error === "domain", "a Microsoft domain must match in full");
  check((await web("email", { hold, email: "x@yahoo.co.jp" })).json?.error === "domain", "yahoo.com* is yahoo.com and its country domains only");
  check((await web("email", { hold, email: "x@yahoo.com.tw.evil.com" })).json?.error === "domain", "and not a longer domain");
  check((await web("email", { hold, email: "First.Last@gmail.com" })).json?.error === "invited", "a mailbox the bot already invited is refused");
  const sent = await web("email", { hold, email: "Web.Person@Outlook.com" });
  const webCode = codeFor("web.person@outlook.com");
  check(sent.status === 200 && sent.json.sent === "web.person@outlook.com" && webCode && /website/.test(mails.at(-1).text) && !/@YingxiaTestBot/.test(mails.at(-1).text),
    "an address gets a code by email that says to enter it on the website", [sent.json, mails.at(-1)?.text]);
  check((await web("email", { hold, email: "web.person@outlook.com" })).json?.error === "wait", "a second code needs a minute");
  const wrong = await web("confirm", { hold, code: webCode === "000000" ? "111111" : "000000" });
  check(wrong.status === 400 && wrong.json.error === "wrong" && wrong.json.left === 4, "a wrong code says how many tries are left", wrong.json);
  const beforeWeb = ascCalls.length;
  const done = await web("confirm", { hold, code: webCode });
  const webMade = ascCalls.slice(beforeWeb).find((item) => item.method === "POST" && item.path === "/v1/betaTesters");
  check(done.status === 200 && done.json.invited === "web.person@outlook.com" && webMade?.body.data.relationships.betaGroups.data[0].id === "b4477339-1186-4f71-9fec-e887f160af07",
    "the right code invites the address to Yingxia Beta", [done.json, webMade]);
  check((await tfSlots()).left === 2 && (await web("confirm", { hold, code: webCode })).json?.error === "used", "the held place is now used, once");
  check((await admin("GET", "/v1/admin/tf/invites?app=beta")).json.invites.some((item) => item.tester === ascTesters.get("web.person@outlook.com")),
    "the daily cleanup sees website invitations too");
  const webAgain = await web("hold");
  check((await web("email", { hold: webAgain.json.hold, email: "Web.Person+tv@outlook.com" })).json?.error === "invited", "one invitation per mailbox, website or bot");
  check((await web("release", { hold: webAgain.json.hold })).json?.released && (await tfSlots()).left === 2, "Cancel gives the place back");
  check((await web("email", { hold: webAgain.json.hold, email: "late@icloud.com" })).json?.error === "expired", "a released hold is over");
  const lapse = await web("hold");
  check((await tfSlots()).left === 1, "another hold takes a place");
  d1("yingxia-accounts", ["--command", `UPDATE tf_holds SET expires = strftime('%s','now') - 1 WHERE id = '${lapse.json.hold}'`]);
  check((await tfSlots()).left === 2 && (await web("email", { hold: lapse.json.hold, email: "late@icloud.com" })).status === 410,
    "after 10 minutes the place goes back by itself", await tfSlots());
  d1("yingxia-accounts", ["--command", "UPDATE tf_slots SET total = 20"]);
  const many = [await web("hold"), await web("hold"), await web("hold")];
  check(many.every((item) => item.status === 200) && (await web("hold")).json?.error === "busy", "3 held places at a time per network");
  for (const item of many) await web("release", { hold: item.json.hold });
  for (let i = 0; i < 4; i++) { const extra = await web("hold"); await web("release", { hold: extra.json.hold }); }
  check((await web("hold")).json?.error === "limit", "and 10 a day");
  d1("yingxia-accounts", ["--command", "DELETE FROM tf_holds; UPDATE tf_slots SET used = total"]);
  const full = await web("hold");
  check(full.status === 409 && full.json.error === "full" && full.json.left === 0 && full.json.opens > Date.now() / 1000, "when today's places are gone it says when new ones open", full.json);

  // Yingxia Pro bought in the bot with Telegram Stars: the bot passes the payment on, and gets a lifetime code once.
  const star = (path, body, secret = "hook-secret") => call("POST", path, body, null, { "x-telegram-bot-api-secret-token": secret });
  const buyer = { id: 4242, first_name: "Buyer", language_code: "en" };
  const payment = { currency: "XTR", total_amount: 500, invoice_payload: "pro-lifetime", telegram_payment_charge_id: "stxCHARGE1", provider_payment_charge_id: "" };
  check((await star("/v1/telegram/purchase", { from: buyer, payment }, "wrong")).status === 401, "only the bot may pass on payments");
  check((await star("/v1/telegram/purchase", { from: buyer, payment: { ...payment, currency: "USD" } })).status === 400, "only Telegram Stars");
  check((await star("/v1/telegram/purchase", { from: buyer, payment: { ...payment, invoice_payload: "pro-30" } })).status === 400, "only the lifetime product");
  const bought = await star("/v1/telegram/purchase", { from: buyer, payment });
  const boughtCode = bought.json?.code;
  check(bought.status === 200 && /^[0-9A-Z]{4}(-[0-9A-Z]{4}){3}$/.test(boughtCode ?? "") && bought.json.text.includes(`/redeem ${boughtCode}`) && /lifetime/.test(bought.json.text),
    "a payment gets a lifetime code, and how to use it", bought.json);
  const twice = await star("/v1/telegram/purchase", { from: buyer, payment });
  check(twice.json?.code === boughtCode && twice.json.again, "the same payment twice gives the same code, not a second one", twice.json);
  const sales = await admin("GET", "/v1/admin/purchases");
  check(sales.json?.sold === 1 && sales.json.stars === 500 && sales.json.purchases[0].hint === boughtCode.replace(/-/g, "").slice(-4) && !("code" in sales.json.purchases[0]),
    "the admin pages list sales by the code's last four characters", sales.json);
  const support = await star("/v1/telegram/paysupport", { from: buyer });
  check(support.json?.text.includes(boughtCode) && support.json.text.includes("stxCHARGE1") && /not redeemed yet/.test(support.json.text), "/paysupport shows the purchase and its code again", support.json);
  check(/No Yingxia Pro purchases/.test((await star("/v1/telegram/paysupport", { from: { id: 4243, language_code: "en" } })).json?.text ?? ""), "and says so when there are none");
  await hook(`/redeem ${boughtCode}`, buyer);
  check(/Code redeemed\. Pro: lifetime/.test(lastTelegram()), "the bought code redeems as lifetime Pro", lastTelegram());
  const look = await star("/v1/telegram/refund", { charge: "stxCHARGE1" });
  check(look.json?.telegram === 4242 && look.json.stars === 500 && look.json.redeemedBy.length === 1 && !look.json.refunded, "a refund first looks the payment up (who paid, who redeemed it)", look.json);
  const refunded = await star("/v1/telegram/refund", { charge: "stxCHARGE1", done: true });
  check(refunded.json?.refunded > 0 && (await admin("GET", `/v1/admin/codes/${refunded.json.codeId}`)).json?.revoked === 1, "then marks it refunded and revokes the code", refunded.json);
  check((await star("/v1/telegram/refund", { charge: "nope" })).status === 404, "an unknown payment can't be refunded");

  // Yingxia Pro bought on ifdian: the buyer sends the order number to the bot, which passes it here.
  const ifdianFan = { id: 5151, first_name: "Fan", language_code: "zh-hans" };
  const claim = (order, from = ifdianFan, secret = "hook-secret") => star("/v1/telegram/afdian", { from, order }, secret);
  check((await claim("202611290001", fan, "wrong")).status === 401, "only the bot may claim ifdian orders");
  check(/请发送 \/afdian/.test((await claim("abc")).json?.text ?? ""), "a non-number gets how to send it");
  const one = await claim(" 2026 1129 0001 ");
  check(one.json?.codes?.length === 1 && one.json.text.includes(`/redeem ${one.json.codes[0]}`) && afdianBadSign === 0, "a paid ifdian order gets a lifetime code (signed request)", one.json);
  check((await claim("202611290001")).json?.again && (await claim("202611290001")).json.text.includes(one.json.codes[0]), "the same order again shows the same code");
  check((await claim("202611290001", { id: 5152, language_code: "en" })).json?.taken, "another Telegram account can't claim it");
  const two = await claim("202611290002");
  check(two.json?.codes?.length === 2 && new Set(two.json.codes).size === 2, "two bought, two codes", two.json);
  check(/不是映匣 Pro/.test((await claim("202611290003")).json?.text ?? ""), "an order for another item gets no code");
  check(/没有找到/.test((await claim("202611299999")).json?.text ?? ""), "an unknown order number gets no code");
  const fanSupport = (await star("/v1/telegram/paysupport", { from: ifdianFan })).json?.text ?? "";
  check(fanSupport.includes(one.json.codes[0]) && fanSupport.includes("爱发电订单号: 202611290002") && !fanSupport.includes("⭐"), "/paysupport lists ifdian codes by order number", fanSupport);
  const salesNow = (await admin("GET", "/v1/admin/purchases")).json;
  check(salesNow?.sold === 3 && salesNow.stars === 0 && salesNow.purchases.some((row) => row.product === "afdian-lifetime"), "the admin list has the ifdian codes", salesNow);

  // Settings › Supporters: the last payers, newest first; only real payments, only people with an account.
  let supporterReads = 0;
  const supporterList = async () => (await call("GET", `/v1/supporters?t=${++supporterReads}`)).json?.supporters;
  check(JSON.stringify(await supporterList()) === "[]", "no supporters yet: admin codes and refunded payments don't count, buyers without an account aren't listed");
  await hook("/me", ifdianFan);
  const withFan = await supporterList();
  check(withFan?.length === 1 && withFan[0].name === "Fan" && withFan[0].avatar === null && /^\d{4}-\d{2}-\d{2}$/.test(withFan[0].paid),
    "an ifdian buyer with an account is listed (no username, no picture)", withFan);
  await new Promise((resolve) => setTimeout(resolve, 1100));
  const teleFrom = { id: 777, first_name: "Tele", username: "tele_user", language_code: "en" };
  await star("/v1/telegram/purchase", { from: teleFrom, payment: { ...payment, telegram_payment_charge_id: "stxCHARGE2" } });
  const both = await supporterList();
  check(both?.length === 2 && both[0].avatar && both[1].name === "Fan", "the newest payment comes first (a Telegram @username gives a picture)", both);
  check(both && both.every((item) => Object.keys(item).sort().join(",") === "avatar,name,paid") && !JSON.stringify(both).match(/u_|tele_user|777|stx|afdian/),
    "only names, pictures and days go out (no IDs, usernames, charges)", both);
  const picture = await fetch(BASE + new URL(both[0].avatar).pathname);
  check(picture.status === 200 && picture.headers.get("content-type") === "image/jpeg" && (await picture.arrayBuffer()).byteLength === 9, "a supporter's Telegram picture comes through the Worker");
  check((await fetch(`${BASE}/v1/supporters/avatar/${"0".repeat(24)}`)).status === 404, "other pictures don't");
  const teleMe = (await call("GET", "/v1/me", undefined, tgToken)).json;
  check(teleMe?.supporter?.paid === true && teleMe.supporter.shown === true, "a payer's account says it is listed", teleMe?.supporter);
  check((await call("GET", "/v1/me", undefined, token)).json?.supporter?.paid === false, "someone who never paid has nothing to switch");
  const hidden = await call("POST", "/v1/me/supporter", { shown: false }, tgToken);
  check(hidden.json?.account?.supporter?.shown === false && (await supporterList()).map((item) => item.name).join(",") === "Fan", "a payer can leave the list", hidden.json);
  check((await call("POST", "/v1/me/supporter", { shown: "no" }, tgToken)).status === 400, "the switch takes true or false");
  await call("POST", "/v1/me/supporter", { shown: true }, tgToken);
  check((await supporterList())[0]?.avatar === both[0].avatar, "and come back");

  // Adding Telegram to an account signed in with Apple, when the bot already made an account for that Telegram user
  // (/redeem, /me, /tf and /pro make one): it is merged in, unless it is a real account of its own.
  // Sign-ins are limited to 20 a minute per address (LIMITER): wait for the next minute when these many run into it.
  const signInCall = async (...args) => {
    for (let i = 0; ; i++) {
      const response = await call(...args);
      if (response.status !== 429 || i === 15) return response;
      await new Promise((resolve) => setTimeout(resolve, 5000));
    }
  };
  const appleIn = async (sub, install = "") =>
    (await signInCall("POST", "/v1/auth/apple", { identityToken: identityToken({ sub, email: `${sub}@privaterelay.appleid.com` }), install, platform: "ios", name: sub })).json;
  const addTelegram = async (session, from) => {
    const started = await signInCall("POST", "/v1/auth/telegram", { platform: "ios" }, session);
    await hook(`/start ${started.json.code}`, from);
    const said = lastTelegram();
    const polled = await call("POST", "/v1/auth/telegram/poll", { code: started.json.code }, session);
    return { said, status: polled.status, account: polled.json?.account };
  };
  const accountOf = async (telegramID) => (await admin("GET", `/v1/admin/users?q=${telegramID}`)).json.users[0]?.id;
  const tgFrom = (id) => ({ id, first_name: `M${id}`, username: `merge_${id}`, language_code: "en" });
  const mergeCodes = (await admin("POST", "/v1/admin/codes", { count: 6, days: 30, batch: "merge" })).json.codes.map((item) => item.code);

  // Plain: a Telegram account the bot never saw.
  const plain = await appleIn("apple-m1");
  const plainLink = await addTelegram(plain.token, tgFrom(6001));
  check(/^Telegram has been added to your Yingxia account\. Go back/.test(plainLink.said) && plainLink.status === 200 && plainLink.account.identities.length === 2,
    "adding a new Telegram account just adds it", plainLink);

  // The stuck case: Pro redeemed in the app with Apple; /pro in the bot made an empty account for the Telegram user.
  const stuck = (await signInCall("POST", "/v1/auth/apple", {
    identityToken: identityToken({ sub: "apple-m2", email: "app.person@live.com" }), platform: "ios", name: "apple-m2",
  })).json;
  const redeemedWithLive = await call("POST", "/v1/me/redeem", { code: mergeCodes[0] }, stuck.token);
  check(redeemedWithLive.status === 200 && redeemedWithLive.json.account.pro.active,
    "an Apple account with a Live email can redeem Pro", redeemedWithLive.json);
  await hook("/pro", tgFrom(6002));
  check(/has no Pro/.test(lastTelegram()) && /Add Telegram/.test(lastTelegram()), "/pro without Pro says how to bring Pro from an Apple account", lastTelegram());
  const empty = await accountOf(6002);
  const stuckLink = await addTelegram(stuck.token, tgFrom(6002));
  check(/carried over/.test(stuckLink.said) && stuckLink.status === 200 && stuckLink.account.id === stuck.account.id && stuckLink.account.identities.length === 2 &&
    stuckLink.account.pro.active, "adding a Telegram account the bot made merges it into the signed-in account", stuckLink);
  check(empty && empty !== stuck.account.id && (await admin("GET", `/v1/admin/users/${empty}`)).status === 404, "and deletes the empty one", empty);
  await hook("/pro", tgFrom(6002));
  check(/Pro includes Yingxia Pro on TestFlight\. Send \/pro/.test(lastTelegram()), "then /pro in the bot sees the Apple account's Pro", lastTelegram());

  // Pro and points made in the bot come along; so do its app sign-ins (a TV signed in with Telegram).
  const M_TV = "00000000-0000-0000-0000-0000000000B1", M_PHONE = "00000000-0000-0000-0000-0000000000B2";
  await hook(`/redeem ${mergeCodes[1]}`, tgFrom(6003));
  issues.set(301, { number: 301, title: "Group 301", state: "open", labels: [{ name: "feedback" }], updated_at: new Date().toISOString() });
  await tgFeedback(tgFrom(6003), 301);
  const botMade = await accountOf(6003);
  await admin("POST", `/v1/admin/users/${botMade}/points`, { points: 5, note: "merge test" });
  const tv = await signInCall("POST", "/v1/auth/telegram", { install: M_TV, platform: "tvos" });
  await hook(`/start ${tv.json.code}`, tgFrom(6003));
  const tvToken = (await call("POST", "/v1/auth/telegram/poll", { code: tv.json.code })).json.token;
  await call("POST", "/v1/me/day", undefined, tvToken);
  const giver = (await call("GET", "/v1/me", undefined, tvToken)).json;
  const owner = await appleIn("apple-m3", M_PHONE);
  await call("POST", "/v1/me/day", undefined, owner.token);
  const carried = await addTelegram(owner.token, tgFrom(6003));
  const ca = carried.account;
  check(/carried over/.test(carried.said) && ca?.pro.active && ca.pro.until === giver.pro.until, "Pro made in the bot is carried over (the later end)", [ca?.pro, giver.pro]);
  check(ca?.points.sent === 1 && ca.points.adjusted === 5 && ca.points.days === 1 && ca.feedback.issues.some((item) => item.number === 301),
    "points are carried over (feedback, admin points; a day both had counts once)", ca?.points);
  const tvNow = await call("GET", "/v1/me", undefined, tvToken);
  check(tvNow.status === 200 && tvNow.json.id === owner.account.id, "an app signed in to the merged account is now in the signed-in one", tvNow.json?.id);
  const ownerAdmin = (await admin("GET", `/v1/admin/users/${owner.account.id}`)).json;
  check(ownerAdmin.grants.some((item) => item.kind === "code" && item.via === "telegram") && ownerAdmin.installs.length === 2, "its grants and installs move too", ownerAdmin);

  // A Yingxia Pro address asked for in the bot comes along.
  await hook(`/redeem ${mergeCodes[2]}`, tgFrom(6004));
  await hook("/pro merge.pro@icloud.com", tgFrom(6004));
  await hook(`/pro ${codeFor("merge.pro@icloud.com")}`, tgFrom(6004));
  const tfOwner = await appleIn("apple-m4");
  const tfLink = await addTelegram(tfOwner.token, tgFrom(6004));
  await hook("/pro", tgFrom(6004));
  const proRows = (await admin("GET", "/v1/admin/tf/invites?app=pro")).json.invites;
  check(/carried over/.test(tfLink.said) && /Now: me\*\*\*@icloud\.com/.test(lastTelegram()) &&
    proRows.some((item) => item.user_id === tfOwner.account.id && item.tester === ascTesters.get("merge.pro@icloud.com") && item.pro === 1),
    "a Yingxia Pro address is carried over", [tfLink.said, lastTelegram(), proRows]);

  // Both with a Yingxia Pro address (Pro from the same code): the newer address stays, the older leaves Yingxia Pro.
  await admin("POST", "/v1/admin/codes", { codes: ["SHARED-MERGE"], days: 30, maxUses: 2 });
  const bothPro = await appleIn("apple-m5");
  await call("POST", "/v1/me/redeem", { code: "SHARED-MERGE" }, bothPro.token);
  d1("yingxia-accounts", ["--command", `INSERT INTO tf_invites (id, app, telegram, user_id, email, canonical, code_sent, state, invited, tester) VALUES ('tf_mergeold', 'pro', 'app:${bothPro.account.id}', '${bothPro.account.id}', 'g.old@icloud.com', 'g.old@icloud.com', ${t - 864000}, 'invited', ${t - 864000}, 'tester-gold')`]);
  await hook("/redeem SHARED-MERGE", tgFrom(6005));
  await hook("/pro g.new@icloud.com", tgFrom(6005));
  await hook(`/pro ${codeFor("g.new@icloud.com")}`, tgFrom(6005));
  const bothLink = await addTelegram(bothPro.token, tgFrom(6005));
  const bothRows = (await admin("GET", "/v1/admin/tf/invites?app=pro")).json.invites.filter((item) => item.user_id === bothPro.account.id);
  check(/carried over/.test(bothLink.said) && bothRows.length === 1 && bothRows[0].tester === ascTesters.get("g.new@icloud.com"),
    "both Pro from the same code: merged, and the newer Yingxia Pro address stays", [bothLink.said, bothRows]);
  await fetch(`${BASE}/__scheduled?cron=*/15+*+*+*+*`);
  check(proRemovals().some((item) => item.body.data[0].id === "tester-gold"), "the older address leaves Yingxia Pro with the cron", proRemovals());

  // Refused: the other account has Apple too, or both have Pro from different grants. Nothing changes.
  const firstApple = await appleIn("apple-m6");
  await addTelegram(firstApple.token, tgFrom(6006));
  const secondApple = await appleIn("apple-m7");
  const appleRefused = await addTelegram(secondApple.token, tgFrom(6006));
  check(/already belongs to another Yingxia account/.test(appleRefused.said) && /contact an admin of the Yingxia Telegram group/.test(appleRefused.said) &&
    appleRefused.status === 202 && (await admin("GET", `/v1/admin/users/${firstApple.account.id}`)).json.identities.length === 2,
    "an account with Apple too is never merged by itself (contact an admin)", appleRefused);
  const proA = await appleIn("apple-m8");
  const proAUntil = (await call("POST", "/v1/me/redeem", { code: mergeCodes[3] }, proA.token)).json.account.pro.until;
  await hook(`/redeem ${mergeCodes[4]}`, { ...tgFrom(6007), language_code: "zh-hans" });
  const proB = await accountOf(6007);
  const proStart = await signInCall("POST", "/v1/auth/telegram", { platform: "ios" }, proA.token);
  await hook(`/start ${proStart.json.code}`, { ...tgFrom(6007), language_code: "zh-hans" });
  check(/已关联另一个映匣账户/.test(lastTelegram()) && /联系映匣 Telegram 群的管理员/.test(lastTelegram()) && (await admin("GET", `/v1/admin/users/${proB}`)).status === 200,
    "two accounts each with their own Pro are never merged by themselves (in Chinese too)", lastTelegram());

  // The admin merges by hand, with no refusals.
  check((await call("POST", `/v1/admin/users/${proA.account.id}/merge`, { from: proB }, "wrong")).status === 401, "merging needs the admin token");
  check((await admin("POST", `/v1/admin/users/${proA.account.id}/merge`, { from: proA.account.id })).status === 400, "an account can't merge into itself");
  check((await admin("POST", `/v1/admin/users/${proA.account.id}/merge`, { from: "u_NOPE" })).status === 404, "nor with an unknown one");
  const proBUntil = (await admin("GET", `/v1/admin/users/${proB}`)).json.proUntil;
  const byHand = await admin("POST", `/v1/admin/users/${proA.account.id}/merge`, { from: proB });
  check(byHand.status === 200 && byHand.json.merged === proB && byHand.json.identities.length === 2 && byHand.json.grants.length === 2 &&
    byHand.json.proUntil === Math.max(proBUntil, proAUntil) && (await admin("GET", `/v1/admin/users/${proB}`)).status === 404,
    "the admin merges two Pro accounts (the later end, both grants)", byHand.json);
  const applesMerged = await admin("POST", `/v1/admin/users/${secondApple.account.id}/merge`, { from: firstApple.account.id });
  const appleAgain = await appleIn("apple-m6");
  check(applesMerged.status === 200 && applesMerged.json.identities.length === 3 && appleAgain.account.id === secondApple.account.id,
    "and two accounts with Apple: either Apple ID then signs in to the one left", applesMerged.json);

  // Join Yingxia Pro on TestFlight in the app: /pro's rules, for the signed-in account.
  const appTF = (path, body, session) => call(body === undefined ? "GET" : "POST", `/v1/me/testflight${path}`, body, session);
  check((await appTF("")).status === 401, "the app's TestFlight needs a session");
  const notPro = await appTF("", undefined, plain.token);
  check(notPro.status === 200 && notPro.json.pro === false && notPro.json.invite === null, "an account without Pro sees it has none", notPro.json);
  check((await appTF("/email", { email: "x@icloud.com" }, plain.token)).json?.error === "not_pro", "and gets no code", plain.account.id);
  const tfStart = await appTF("", undefined, stuck.token);
  check(tfStart.json?.pro === true && tfStart.json.invite === null && tfStart.json.pending === null && tfStart.json.changeDays === 90 &&
    ["yahoo.com", "foxmail.com", "outlook.com", "live.com", "hotmail.com", "msn.com"].every((domain) => tfStart.json.domains.includes(domain)), "a Pro account sees the rules and the accepted domains", tfStart.json);
  check((await appTF("/email", { email: "nope" }, stuck.token)).json?.error === "invalid", "the app gets error codes: not an address");
  check((await appTF("/email", { email: "x@outlook.com.example.com" }, stuck.token)).json?.error === "domain", "and not an accepted domain");
  const appSent = await appTF("/email", { email: "App.Person@Live.com" }, stuck.token);
  const appCode = codeFor("app.person@live.com");
  check(appSent.status === 200 && appSent.json.sent === "app.person@live.com" && appSent.json.testflight.pending?.email === "app.person@live.com" &&
    appCode && /Settings › Account › Join Yingxia Pro on TestFlight/.test(mails.at(-1).text) && !/@YingxiaTestBot/.test(mails.at(-1).text),
    "an address gets a code by email that says to enter it in the app", [appSent.json, mails.at(-1)?.text]);
  check((await appTF("/email", { email: "app.person@live.com" }, stuck.token)).json?.error === "wait", "a second code needs a minute");
  check((await appTF("/confirm", { code: "12345" }, stuck.token)).json?.error === "wrong", "a code is 6 digits");
  const appWrong = await appTF("/confirm", { code: appCode === "000000" ? "111111" : "000000" }, stuck.token);
  check(appWrong.status === 400 && appWrong.json.error === "wrong" && appWrong.json.left === 4, "a wrong code says how many tries are left", appWrong.json);
  const appDone = await appTF("/confirm", { code: appCode }, stuck.token);
  const appMade = ascCalls.filter((item) => item.method === "POST" && item.path === "/v1/betaTesters").at(-1);
  check(appDone.status === 200 && appDone.json.invited === "app.person@live.com" && appDone.json.previous === null &&
    appMade?.body.data.attributes.email === "app.person@live.com" && appMade.body.data.relationships.betaGroups.data[0].id === "a9f39cc2-71e0-45ee-9ada-77590ed40ff0" &&
    appDone.json.testflight.invite?.email === "app.person@live.com" && appDone.json.testflight.pending === null &&
    appDone.json.testflight.invite.changeFrom - appDone.json.testflight.invite.invited === 90 * 86400,
    "the right code invites the address to Yingxia Pro, and says when it can change", [appDone.json, appMade]);
  check((await appTF("/confirm", { code: appCode }, stuck.token)).json?.error === "none", "a code works once");
  await hook("/pro", tgFrom(6002));
  check(/Now: ap\*\*\*@live\.com/.test(lastTelegram()), "the bot's /pro shows the address set in the app (one address per account)", lastTelegram());
  check((await appTF("/email", { email: "app.person+tv@live.com" }, stuck.token)).json?.error === "current", "the same mailbox is already the address");
  const tooSoon = (await appTF("/email", { email: "other.app@gmail.com" }, stuck.token)).json;
  check(tooSoon?.error === "too_soon" && tooSoon.changeFrom === appDone.json.testflight.invite.changeFrom, "the address can't change within 90 days", tooSoon);
  check((await appTF("/email", { email: "app.person@live.com" }, owner.token)).json?.error === "taken", "nor be another Pro account's");
  check((await appTF("/confirm", { code: "123456" }, owner.token)).json?.error === "none", "confirming without a code");
  d1("yingxia-accounts", ["--command", `UPDATE tf_invites SET invited = invited - 91 * 86400, code_sent = code_sent - 120 WHERE telegram = 'app:${stuck.account.id}'`]);
  await appTF("/email", { email: "other.app@gmail.com" }, stuck.token);
  const appOld = ascTesters.get("app.person@live.com");
  const changed = await appTF("/confirm", { code: codeFor("other.app@gmail.com") }, stuck.token);
  check(changed.status === 200 && changed.json.previous === "app.person@live.com" && changed.json.testflight.invite.email === "other.app@gmail.com" &&
    proRemovals().at(-1)?.body.data[0].id === appOld, "after 90 days it changes, and the old address leaves Yingxia Pro", [changed.json, proRemovals().at(-1)]);

  // The website's Claim Pro: an ifdian order number instead of Telegram, then the Yingxia Pro invitation by email.
  const proSite = async (path, body = {}, origin = "https://yingxia.example") => {
    for (let i = 0; ; i++) {
      const response = await fetch(`${BASE}/v1/pro/web/${path}`, { method: "POST", headers: { "content-type": "application/json", origin }, body: JSON.stringify(body) });
      const answer = { status: response.status, json: await response.json().catch(() => null), headers: response.headers };
      if (answer.json?.error !== "slow_down" || i === 15) return answer;
      await new Promise((resolve) => setTimeout(resolve, 5000));
    }
  };
  const proPreflight = await fetch(`${BASE}/v1/pro/web/claim`, { method: "OPTIONS", headers: { origin: "https://yingxia.example", "access-control-request-method": "POST" } });
  check(proPreflight.status === 204 && proPreflight.headers.get("access-control-allow-origin") === "https://yingxia.example", "the website may call Claim Pro from the browser");
  check((await proSite("claim", { order: "202611290004" }, "https://evil.example")).status === 403, "other sites may not");
  check((await proSite("claim", { order: "abc" })).json?.error === "order", "Claim Pro wants an order number");
  check((await proSite("claim", { order: "202611299999" })).json?.error === "not_found", "an unknown order isn't Pro");
  check((await proSite("claim", { order: "202611290003" })).json?.error === "other_item", "an order for another item isn't Pro");
  check((await proSite("claim", { order: "202611290006" })).json?.error === "unpaid", "an unpaid order isn't Pro yet");
  check((await proSite("claim", { order: "202611290001" })).json?.error === "telegram", "an order claimed in the bot stays the bot's");
  const pwWebClaim = await proSite("claim", { order: " 2026 1129 0004 " });
  check(pwWebClaim.status === 200 && pwWebClaim.json.pro === true && pwWebClaim.json.gifts.length === 0 && pwWebClaim.json.testflight.invite === null &&
    pwWebClaim.headers.get("access-control-allow-origin") === "https://yingxia.example", "a paid order gives Pro on the website", pwWebClaim.json);
  const proAgain = await proSite("claim", { order: "202611290004" });
  const pwWebOwner = JSON.parse(d1("yingxia-accounts", ["--json", "--command", "SELECT telegram, COUNT(*) AS n FROM purchases WHERE charge LIKE 'afdian:202611290004%'"]).toString())[0].results[0];
  check(proAgain.json?.pro === true && pwWebOwner.n === 1 && /^web:u_\w{20}$/.test(pwWebOwner.telegram), "claiming again finds the same claim", [proAgain.json, pwWebOwner]);
  check(/claimed on the Yingxia website/.test((await claim("202611290004", { id: 5153, language_code: "en" })).json?.text ?? ""), "the bot sends website claims to the website");
  const pwPair = await proSite("claim", { order: "202611290005" });
  check(pwPair.json?.pro === true && pwPair.json.gifts.length === 1 && /^[A-Z0-9]{4}(-[A-Z0-9]{4}){3}$/.test(pwPair.json.gifts[0]), "an order of two gives Pro and one code to give away", pwPair.json);
  const mailsBefore = mails.length;
  check((await proSite("invite", { order: "202611290004", email: "nope" })).json?.error === "invalid", "the address must be an address");
  check((await proSite("invite", { order: "202611290004", email: "x@mailinator.com" })).json?.error === "disposable", "throwaway mail services aren't taken");
  check((await proSite("invite", { order: "202611290004", email: "x@eu.mailinator.com" })).json?.error === "disposable", "nor their subdomains");
  check((await proSite("invite", { order: "202611290004", email: "x@nowhere.example" })).json?.error === "no_mail", "a domain that doesn't exist gets no mail");
  check((await proSite("invite", { order: "202611290004", email: "x@nullmx.example" })).json?.error === "no_mail", "nor one that says it takes none");
  const pwDone = await proSite("invite", { order: "202611290004", email: "Web.Buyer@Company.example" });
  const pwMade = ascCalls.filter((item) => item.method === "POST" && item.path === "/v1/betaTesters").at(-1);
  check(pwDone.status === 200 && pwDone.json.invited === "web.buyer@company.example" && pwDone.json.testflight.invite?.email === "web.buyer@company.example" &&
    pwMade?.body.data.attributes.email === "web.buyer@company.example" && pwMade.body.data.relationships.betaGroups.data[0].id === "a9f39cc2-71e0-45ee-9ada-77590ed40ff0" &&
    mails.length === mailsBefore && dnsAsked.includes("company.example"),
    "any address that gets mail is invited to Yingxia Pro right away, no code", [pwDone.json, pwMade, dnsAsked]);
  check((await proSite("claim", { order: "202611290004" })).json?.testflight?.invite?.email === "web.buyer@company.example", "coming back shows the invitation");
  check((await proSite("invite", { order: "202611290004", email: "web.buyer@company.example" })).json?.error === "current", "the same address again is already invited");
  const pwChange = await proSite("invite", { order: "202611290004", email: "other.web@gmail.com" });
  check(pwChange.json?.error === "too_soon" && pwChange.json.changeFrom > Date.now() / 1000 + 89 * 86400, "the address changes only after 90 days", pwChange.json);
  check((await proSite("invite", { order: "202611290005", email: "web.buyer+x@company.example" })).json?.error === "taken", "another order can't take the same mailbox");
  ascDown = true;
  check((await proSite("invite", { order: "202611290005", email: "pair.buyer@gmail.com" })).json?.error === "not_sent", "when Apple fails, it says so");
  ascDown = false;
  check((await proSite("invite", { order: "202611290005", email: "pair.buyer@gmail.com" })).json?.invited === "pair.buyer@gmail.com", "and trying again works");
  // Settings › Account › Add an ifdian order: someone signed in takes over the website's account of the order.
  const attacher = await appleIn("apple-attach");
  const attachOrder = (order, token) => call("POST", "/v1/me/afdian", { order }, token);
  check((await attachOrder("202611290005")).status === 401, "adding an order wants a sign-in");
  check((await attachOrder("nope", attacher.token)).json?.error === "order", "adding an order wants its number");
  check((await attachOrder("202611290001", attacher.token)).json?.error === "telegram", "an order claimed in the bot isn't taken over");
  const attached = await attachOrder(" 2026 1129 0005 ", attacher.token);
  check(attached.status === 200 && attached.json.attached === true && attached.json.account.pro.active === true &&
    attached.json.gifts.length === 1 && attached.json.gifts[0] === pwPair.json.gifts[0], "the signed-in account takes over the website's Pro and the gift code", attached.json);
  const attachedOwner = JSON.parse(d1("yingxia-accounts", ["--json", "--command", `SELECT (SELECT COUNT(*) FROM purchases WHERE telegram = 'web:${attacher.account.id}') AS buys, (SELECT COUNT(*) FROM tf_invites WHERE telegram = 'web:${attacher.account.id}' AND user_id = '${attacher.account.id}' AND state = 'invited') AS invites`]).toString())[0].results[0];
  check(attachedOwner.buys === 2 && attachedOwner.invites === 1, "the order and its Yingxia Pro address follow the account", attachedOwner);
  const attachedAgain = await attachOrder("202611290005", attacher.token);
  check(attachedAgain.status === 200 && attachedAgain.json.attached === false && attachedAgain.json.gifts.length === 1, "adding it again changes nothing", attachedAgain.json);
  const attacher2 = await appleIn("apple-attach-2");
  check((await attachOrder("202611290005", attacher2.token)).json?.error === "taken", "another account can't take an order an account already has");
  check((await proSite("claim", { order: "202611290005" })).json?.pro === true, "the website still shows the order");
  d1("yingxia-accounts", ["--command", `UPDATE users SET pro_until = 0 WHERE id = '${pwWebOwner.telegram.slice(4)}'; UPDATE codes SET revoked = 1 WHERE id = (SELECT code_id FROM purchases WHERE charge = 'afdian:202611290004')`]);
  const pwRefundedWeb = await proSite("claim", { order: "202611290004" });
  check(pwRefundedWeb.json?.pro === false, "a refunded order (Pro taken away, code revoked) isn't Pro any more", pwRefundedWeb.json);

  // Signing out and deleting the account.
  const second = (await signInCall("POST", "/v1/auth/apple", { identityToken: identityToken({ sub: "apple-1" }), install: INSTALL, platform: "ios" })).json.token;
  check((await call("POST", "/v1/sign-out", undefined, second)).status === 200 && (await call("GET", "/v1/me", undefined, second)).status === 401, "sign-out ends that session only");
  check((await call("GET", "/v1/me", undefined, token)).status === 200, "the other session still works");
  const gone = await call("DELETE", "/v1/me", undefined, token);
  check(gone.status === 200 && revoked.includes("apple-refresh-1"), "deleting the account revokes Apple's token", revoked);
  check((await call("GET", "/v1/me", undefined, token)).status === 401, "and the session is gone");
  const orphan = (await admin("GET", "/v1/admin/pull-requests")).json.pullRequests.find((item) => item.number === 501);
  check(orphan && orphan.user === null, "a deleted account's pull requests no longer count for anyone", orphan);
  const fresh = await signInCall("POST", "/v1/auth/apple", { identityToken: identityToken({ sub: "apple-1" }), install: INSTALL, platform: "ios" });
  check(fresh.json.account.id !== account.id && fresh.json.account.pro.active === false, "signing in after deletion starts a new account", fresh.json.account);
} catch (problem) {
  failures++;
  console.log("FAIL", problem);
  console.log(devLog.slice(-4000));
} finally {
  dev.kill();
  servers.forEach((server) => server.close());
  rmSync(".dev.vars", { force: true });
}
console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
