// Yingxia Pro bought on ifdian (爱发电), claimed on the website without Telegram: the Pro card's "Claim Pro".
//
//   POST /v1/pro/web/claim   {order}          checks the order with ifdian and claims it for the website
//   POST /v1/pro/web/email   {order, email}   emails a 6-digit code to a TF_DOMAINS address
//   POST /v1/pro/web/confirm {order, code}    checks the code; App Store Connect invites the address to Yingxia Pro
//
// All three answer {pro, gifts, testflight} (testflight as in src/tfapp.ts), or {error}. The order number proves it is
// the buyer, as in the bot's /afdian. The first claim makes the order's codes (src/afdian.ts: purchases charge
// afdian:<order>, owner "web:<account>") and redeems the first for a new Yingxia account of the order's own, with no
// sign-in: the order number is its key. An order of several items shows the other codes as gifts. The account's
// Yingxia Pro address then follows the app's rules (src/tfapp.ts, src/tf.ts): one address, changeable every
// TF_PRO_CHANGE_DAYS, and it leaves Yingxia Pro if the order is refunded (Pro taken away by hand). An order claimed in
// the bot stays the bot's, and the other way round.
//
// Errors: order (not an order number), closed (ifdian not set up), not_found, unpaid, other_item, unreachable (ifdian),
// telegram (claimed in the bot), invalid or domain (the address), current, too_soon (with changeFrom), taken, wait,
// too_many, unavailable, failed (the email), none (no valid code), wrong (with left), not_sent (Apple failed; the same
// code works again), slow_down. Only TF_WEB_ORIGINS may call it from a browser.

import { claimed, claimOrder, ORDER_NUMBER, paidOrder } from "./afdian";
import { isPro, redeem } from "./pro";
import { User } from "./session";
import { checkCode, CODE_MINUTES, emailCode, invitePro, mailbox, proBlock } from "./tf";
import { status } from "./tfapp";
import { cors } from "./tfweb";
import { Env, json, now, parse, randomText, sha256, text } from "./util";

const keyOf = (user: User) => `web:${user.id}`;

const letter = (code: string) =>
  `你的验证码是 ${code}，${CODE_MINUTES} 分钟内有效。请在映匣网站的「映匣 Pro」里输入它。\n` +
  `确认后，Apple 会把映匣 Pro 的 TestFlight 邀请发到这个邮箱。如果不是你本人申请的，忽略这封邮件即可。\n\n` +
  `Your code is ${code}, valid for ${CODE_MINUTES} minutes. Enter it in Yingxia Pro on the Yingxia website.\n` +
  `Apple will then email a TestFlight invitation to Yingxia Pro to this address. If you didn't ask for this, ignore this email.\n`;

const user = (env: Env, id: string) => env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(id).first<User>();

// The order's website account, claiming the order first if nobody has. Its Pro comes from the order's first code; if
// that didn't go through the first time, it's redeemed again here.
async function account(env: Env, order: string, network: string): Promise<{ user: User; gifts: string[] } | string> {
  let rows = await claimed(env, order);
  if (!rows.length) {
    if (!env.AFDIAN_TOKEN || !env.AFDIAN_USER_ID) return "closed";
    if (!(await env.REDEEM_LIMITER.limit({ key: `proweb:${network}` })).success) return "slow_down";
    const paid = await paidOrder(env, order);
    if (typeof paid === "string") return paid;
    const id = "u_" + randomText(20);
    await env.DB.prepare("INSERT INTO users (id, created, name) VALUES (?, ?, '')").bind(id, now()).run();
    if (!(await claimOrder(env, paid, `web:${id}`, "website"))) {
      await env.DB.prepare("DELETE FROM users WHERE id = ?").bind(id).run(); // claimed at the same moment elsewhere
    }
    rows = await claimed(env, order);
  }
  if (!rows[0].telegram.startsWith("web:")) return "telegram";
  let found = await user(env, rows[0].telegram.slice(4));
  if (!found) return "not_found"; // the account was deleted by hand
  if (!isPro(found)) {
    const done = await redeem(env, found, rows[0].code, "web");
    if (typeof done !== "string") found = (await user(env, found.id)) ?? found;
    else if (done !== "already_redeemed") console.error(`proweb ${order}: redeem ${done}`);
  }
  return { user: found, gifts: rows.slice(1).map((row) => row.code) };
}

const STATUS: Record<string, number> = {
  order: 400, closed: 503, not_found: 404, unpaid: 409, other_item: 409, unreachable: 502, telegram: 409, slow_down: 429,
  invalid: 400, domain: 400, current: 409, too_soon: 409, taken: 409, wait: 429, too_many: 429, unavailable: 503,
  failed: 502, none: 410, wrong: 400, not_sent: 502, not_pro: 409,
};

export async function proWeb(request: Request, env: Env, path: string): Promise<Response> {
  const headers = cors(request, env);
  if (!headers) return json({ error: "origin" }, 403);
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (request.method !== "POST") return json({ error: "method" }, 405, headers);
  const answer = (body: Record<string, unknown>, status = 200) => json(body, status, { ...headers, "cache-control": "no-store" });
  const fail = (code: string, extra: Record<string, unknown> = {}) => answer({ error: code, ...extra }, STATUS[code] ?? 400);
  const network = await sha256("proweb:" + (request.headers.get("cf-connecting-ip") ?? "local"));
  if (!(await env.LIMITER.limit({ key: `proweb:${network}` })).success) return fail("slow_down");
  const body = await parse(request);
  if (body instanceof Response) return fail("order");
  const order = text(body?.order, 80).replace(/\s+/g, "");
  if (!ORDER_NUMBER.test(order)) return fail("order");
  const found = await account(env, order, network);
  if (typeof found === "string") return fail(found);
  const { user, gifts } = found;
  const state = async () => ({ pro: isPro(user), gifts, testflight: await status(env, user, keyOf(user)) });

  if (path === "/v1/pro/web/claim") return answer(await state());

  if (path === "/v1/pro/web/email") {
    const box = mailbox(env, text(body?.email, 254));
    if (box === "invalid" || box === "domain") return fail(box);
    const block = await proBlock(env, user, box.canonical);
    if (block?.reason === "too_soon") return fail("too_soon", { email: block.invite.email, changeFrom: block.next });
    if (block) return fail(block.reason);
    const sent = await emailCode(env, keyOf(user), user, "pro", box, letter);
    if (sent !== "sent") return fail(sent);
    return answer({ sent: box.email, expires: now() + CODE_MINUTES * 60, ...(await state()) });
  }

  if (path === "/v1/pro/web/confirm") {
    const code = text(body?.code, 16).trim();
    if (!/^\d{6}$/.test(code)) return fail("wrong", { left: null });
    if (!(await env.REDEEM_LIMITER.limit({ key: `tf:${keyOf(user)}` })).success) return fail("slow_down");
    const row = await checkCode(env, keyOf(user), code);
    if (row === "none") return fail("none");
    if ("wrong" in row) return fail("wrong", { left: row.wrong });
    const done = await invitePro(env, user, row);
    if (done === "failed") return fail("not_sent");
    if ("reason" in done) return fail(done.reason);
    return answer({ invited: row.email, ...(await state()) });
  }
  return fail("not_found");
}
