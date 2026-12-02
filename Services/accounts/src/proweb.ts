// Yingxia Pro bought on ifdian (爱发电), claimed on the website without Telegram or the app: the Pro card's "Claim Pro".
//
//   POST /v1/pro/web/claim  {order}          checks the order with ifdian and claims it for the website
//   POST /v1/pro/web/invite {order, email}   App Store Connect invites the address to Yingxia Pro
//
// Both answer {pro, gifts, testflight} (testflight as in src/tfapp.ts), or {error}. The order number proves it is the
// buyer, as in the bot's /afdian, so there's no emailed code: the order is paid for. The first claim makes the order's
// codes (src/afdian.ts: purchases charge afdian:<order>, owner "web:<account>") and redeems the first for a new Yingxia
// account of the order's own, with no sign-in: the order number is its key. An order of several items shows the other
// codes as gifts. Any address that gets mail will do (openMailbox: not a throwaway domain, has mail servers). The
// account's Yingxia Pro address follows the app's rules otherwise: one address, changeable every TF_PRO_CHANGE_DAYS,
// and it leaves Yingxia Pro if the order is refunded (Pro taken away by hand). An order claimed in the bot stays the
// bot's, and the other way round.
//
// Errors: order (not an order number), closed (ifdian not set up), not_found, unpaid, other_item, unreachable (ifdian),
// telegram (claimed in the bot), invalid, disposable or no_mail (the address), current, too_soon (with changeFrom),
// taken, not_sent (Apple failed; try again), slow_down. Only TF_WEB_ORIGINS may call it from a browser.

import { claimed, claimOrder, ORDER_NUMBER, paidOrder } from "./afdian";
import { mergeAccounts } from "./merge";
import { isPro, redeem } from "./pro";
import { User } from "./session";
import { Invite, invitePro, openMailbox, proBlock } from "./tf";
import { status } from "./tfapp";
import { cors } from "./tfweb";
import { Env, json, now, parse, randomText, sha256, text } from "./util";

const keyOf = (user: User) => `web:${user.id}`;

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

// Settings › Account › Add an ifdian order: the signed-in account takes over what the order's website account holds, so
// Pro bought on ifdian shows in the app the person already uses. An order nobody has claimed is claimed for them. The
// order number is the proof, as on the website. Only an account with no sign-in of its own (the website's) is taken
// over: the order of another real account, or of a Telegram one, is not. Claiming again by the same account is fine.
// Gifts are the order's other codes (an order of several items).
export async function attachOrder(env: Env, user: User, order: string): Promise<{ gifts: string[]; attached: boolean } | string> {
  if (!ORDER_NUMBER.test(order)) return "order";
  const found = await account(env, order, `me:${user.id}`);
  if (typeof found === "string") return found;
  if (found.user.id === user.id) return { gifts: found.gifts, attached: false };
  const signIn = await env.DB.prepare("SELECT 1 FROM identities WHERE user_id = ? LIMIT 1").bind(found.user.id).first();
  if (signIn) return "taken";
  await mergeAccounts(env, user.id, found.user.id);
  return { gifts: found.gifts, attached: true };
}

const STATUS: Record<string, number> = {
  order: 400, closed: 503, not_found: 404, unpaid: 409, other_item: 409, unreachable: 502, telegram: 409, slow_down: 429,
  invalid: 400, disposable: 400, no_mail: 400, current: 409, too_soon: 409, taken: 409, not_sent: 502, not_pro: 409,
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

  if (path === "/v1/pro/web/invite") {
    const box = await openMailbox(env, text(body?.email, 254));
    if (typeof box === "string") return fail(box);
    const block = await proBlock(env, user, box.canonical);
    if (block?.reason === "too_soon") return fail("too_soon", { email: block.invite.email, changeFrom: block.next });
    if (block) return fail(block.reason);
    if (!(await env.REDEEM_LIMITER.limit({ key: `tf:${keyOf(user)}` })).success) return fail("slow_down");
    const id = "tf_" + randomText(16);
    await env.DB.prepare(
      "INSERT INTO tf_invites (id, app, telegram, user_id, email, canonical, code_hash, code_sent, state) VALUES (?, 'pro', ?, ?, ?, ?, NULL, ?, 'pending')",
    ).bind(id, keyOf(user), user.id, box.email, box.canonical, now()).run();
    const row = (await env.DB.prepare("SELECT * FROM tf_invites WHERE id = ?").bind(id).first<Invite>())!;
    const done = await invitePro(env, user, row);
    if (done === "failed") {
      await env.DB.prepare("UPDATE tf_invites SET state = 'replaced' WHERE id = ?").bind(id).run();
      return fail("not_sent");
    }
    if ("reason" in done) return fail(done.reason);
    return answer({ invited: box.email, ...(await state()) });
  }
  return fail("not_found");
}
