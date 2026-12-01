// Yingxia Pro bought on ifdian (爱发电, afdian.com / ifdian.net). The buyer sends the order number to the bot
// (/afdian <number>, or just the number, in a private chat); the bot passes it here behind the webhook secret. This
// Worker asks ifdian's API about that order (AFDIAN_USER_ID + the AFDIAN_TOKEN secret), and when it is paid and for one
// of AFDIAN_PLANS, makes one lifetime code per item bought. The codes are kept in `purchases` (charge
// "afdian:<order>", then "afdian:<order>:2" and so on), so the order can be claimed once, by one Telegram account,
// and /paysupport shows the codes again. The website claims orders too (src/proweb.ts), with the same checks.
// ifdian's webhook isn't used: it isn't signed, and the API answers the same.
//   POST /v1/telegram/afdian {from, order} -> {text}
import { createCodes } from "./pro";
import { Env, json, now, same, say } from "./util";

export const AFDIAN_PRODUCT = "afdian-lifetime";
const MOST = 20; // codes for one order

interface Order { out_trade_no: string; user_id?: string; plan_id?: string; status?: number; total_amount?: string; product_type?: number; sku_detail?: { count?: number | string }[] }

const allowed = (request: Request, env: Env) =>
  Boolean(env.TELEGRAM_WEBHOOK_SECRET) && same(request.headers.get("x-telegram-bot-api-secret-token") ?? "", env.TELEGRAM_WEBHOOK_SECRET!);

async function md5(text: string) {
  const digest = await crypto.subtle.digest("MD5", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

// ifdian's query-order for one order number: the order, or null when ifdian has none by that number.
// sign = md5(token + "params" + params + "ts" + ts + "user_id" + user_id) (guide.afdian.com/creator/developer).
export async function afdianOrder(env: Env, number: string): Promise<Order | null> {
  const params = JSON.stringify({ out_trade_no: number });
  const ts = now();
  const sign = await md5(`${env.AFDIAN_TOKEN}params${params}ts${ts}user_id${env.AFDIAN_USER_ID}`);
  const response = await fetch(`${env.AFDIAN_API || "https://afdian.com"}/api/open/query-order`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ user_id: env.AFDIAN_USER_ID, params, ts, sign }),
  });
  if (!response.ok) throw new Error(`ifdian ${response.status}`);
  const body: any = await response.json();
  if (body?.ec !== 200) throw new Error(`ifdian ec ${body?.ec}: ${body?.em}`);
  return ((body.data?.list ?? []) as Order[]).find((order) => order.out_trade_no === number) ?? null;
}

// Items bought: a sale item (product_type 1) counts its options' quantities; anything else is one.
function items(order: Order) {
  const counted = order.product_type === 1 ? (order.sku_detail ?? []).reduce((sum, sku) => sum + (Math.trunc(Number(sku.count)) || 0), 0) : 0;
  return Math.min(Math.max(counted, 1), MOST);
}

function codesText(from: any, codes: string[], order: string) {
  const list = codes.join("\n");
  const first = codes[0];
  const one = codes.length === 1;
  return say(from,
    `Thank you! ${one ? "Your Yingxia Pro (lifetime) redeem code" : `Your ${codes.length} Yingxia Pro (lifetime) redeem codes`} for ifdian order ${order}:\n\n${list}\n\n` +
      `To use ${one ? "it" : "one"} yourself, send /redeem ${first} here, or enter it in the app (Settings › Account). ` +
      `Each code works once, so you can also give ${one ? "it" : "them"} to someone else. Problems: /paysupport`,
    `感谢支持！爱发电订单 ${order} 的映匣 Pro 终身兑换码${one ? "" : `（${codes.length} 个）`}：\n\n${list}\n\n` +
      `自己用的话，在这里发送 /redeem ${first}，或在 App 的「设置 › 账号」里输入。` +
      `每个兑换码只能用一次，也可以送给别人。有问题请发 /paysupport`);
}

export async function claimed(env: Env, order: string) {
  return (await env.DB.prepare("SELECT telegram, code, code_id FROM purchases WHERE charge = ? OR charge LIKE ? ORDER BY rowid")
    .bind(`afdian:${order}`, `afdian:${order}:%`).all<{ telegram: string; code: string; code_id: string }>()).results;
}

export const ORDER_NUMBER = /^\d{10,40}$/;

// What ifdian says about an order: paid for Pro (with the number of items), or why it can't be claimed.
export type OrderCheck = { order: Order; count: number } | "not_found" | "unpaid" | "other_item" | "unreachable";

export async function paidOrder(env: Env, number: string): Promise<OrderCheck> {
  let found: Order | null;
  try {
    found = await afdianOrder(env, number);
  } catch (error) {
    console.error(`afdian ${number}: ${error}`);
    return "unreachable";
  }
  if (!found) return "not_found";
  if (found.status !== 2) return "unpaid";
  const plans = (env.AFDIAN_PLANS ?? "").split(",").map((plan) => plan.trim()).filter(Boolean);
  if (!plans.includes(found.plan_id ?? "")) {
    console.error(`afdian ${number}: plan ${found.plan_id} isn't in AFDIAN_PLANS`);
    return "other_item";
  }
  return { order: found, count: items(found) };
}

// Makes the paid order's codes and keeps them in `purchases` for `owner` (a Telegram user ID, or "web:<account>" for
// the website, src/proweb.ts). Null when another claim of the same order got there first (its codes stay).
export async function claimOrder(env: Env, paid: { order: Order; count: number }, owner: string, who: string) {
  const order = paid.order.out_trade_no;
  const made = (await createCodes(env, {
    days: null, count: paid.count, batch: "afdian",
    note: `ifdian order ${order}, ¥${paid.order.total_amount ?? "?"}, ifdian user ${paid.order.user_id ?? "?"}, ${who}`,
  })).codes;
  const time = now();
  const insert = (index: number) => env.DB.prepare(
    "INSERT OR IGNORE INTO purchases (charge, telegram, product, stars, code_id, code, created) VALUES (?, ?, ?, 0, ?, ?, ?)",
  ).bind(index ? `afdian:${order}:${index + 1}` : `afdian:${order}`, owner, AFDIAN_PRODUCT, made[index].id, made[index].code, time);
  if (!(await insert(0).run()).meta.changes) {
    await env.DB.batch(made.map((code) => env.DB.prepare("UPDATE codes SET revoked = 1 WHERE id = ?").bind(code.id)));
    return null;
  }
  if (made.length > 1) await env.DB.batch(made.slice(1).map((_, index) => insert(index + 1)));
  return made;
}

function answerClaimed(from: any, rows: { telegram: string; code: string }[], order: string) {
  if (rows[0].telegram === String(from.id)) return json({ text: codesText(from, rows.map((row) => row.code), order), again: true });
  if (rows[0].telegram.startsWith("web:")) {
    return json({ text: say(from,
      `ifdian order ${order} was claimed on the Yingxia website. Enter the order number there again to see it: https://yingxia.getmegaportal.com/#pro`,
      `爱发电订单 ${order} 已在映匣网站上领取。请在网站上再次输入订单号查看：https://yingxia.getmegaportal.com/#pro`), taken: true });
  }
  return json({ text: say(from,
    `ifdian order ${order} was already claimed by another Telegram account. If that wasn't you, send /paysupport.`,
    `爱发电订单 ${order} 已被另一个 Telegram 账号领取。如果不是你领的，请发 /paysupport。`), taken: true });
}

export async function afdianClaim(request: Request, env: Env): Promise<Response> {
  if (!env.TELEGRAM_WEBHOOK_SECRET) return new Response(null, { status: 503 });
  if (!allowed(request, env)) return new Response(null, { status: 401 });
  const body: any = await request.json().catch(() => null);
  const from = body?.from;
  if (!from || typeof from.id !== "number" || from.is_bot) return new Response(null, { status: 400 });
  const order = String(body?.order ?? "").replace(/\s+/g, "");
  if (!env.AFDIAN_TOKEN || !env.AFDIAN_USER_ID) {
    return json({ text: say(from, "Claiming ifdian orders isn't open yet. Try again later, or send /paysupport.", "爱发电订单领取暂未开放，请稍后再试，或发 /paysupport。") });
  }
  if (!ORDER_NUMBER.test(order)) {
    return json({ text: say(from,
      "Send /afdian followed by your ifdian order number (订单号, a long number in ifdian › My orders), e.g. /afdian 202611291234567890123456789",
      "请发送 /afdian 加爱发电订单号（在爱发电「我的订单」里，一串很长的数字），例如 /afdian 202611291234567890123456789") });
  }
  const known = await claimed(env, order);
  if (known.length) return answerClaimed(from, known, order);
  if (!(await env.REDEEM_LIMITER.limit({ key: `afdian:${from.id}` })).success) {
    return json({ text: say(from, "Too many tries. Wait a minute and send it again.", "尝试太频繁了，请等一分钟再发。") });
  }
  const paid = await paidOrder(env, order);
  switch (paid) {
    case "unreachable":
      return json({ text: say(from, "ifdian can't be reached right now. Send the order number again in a few minutes.", "暂时连不上爱发电，请过几分钟再发一次订单号。") });
    case "not_found":
      return json({ text: say(from,
        `There's no ifdian order ${order} for Yingxia. Check the number: it's the 订单号 in ifdian › My orders.`,
        `没有找到映匣的爱发电订单 ${order}。请检查订单号：在爱发电「我的订单」里。`) });
    case "unpaid":
      return json({ text: say(from, `ifdian order ${order} isn't paid yet.`, `爱发电订单 ${order} 还没有付款成功。`) });
    case "other_item":
      return json({ text: say(from,
        `ifdian order ${order} isn't for Yingxia Pro. If you bought Pro, send /paysupport.`,
        `爱发电订单 ${order} 不是映匣 Pro 的订单。如果你购买的是 Pro，请发 /paysupport。`) });
  }
  const made = await claimOrder(env, paid, String(from.id), `Telegram ${from.id}`);
  // Claimed at the same moment by another message: keep the first claim's codes.
  if (!made) return answerClaimed(from, await claimed(env, order), order);
  return json({ text: codesText(from, made.map((code) => code.code), order), codes: made.map((code) => code.code) });
}
