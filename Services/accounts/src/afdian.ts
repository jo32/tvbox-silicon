// Yingxia Pro bought on ifdian (爱发电, afdian.com / ifdian.net). The buyer sends the order number to the bot
// (/afdian <number>, or just the number, in a private chat); the bot passes it here behind the webhook secret. This
// Worker asks ifdian's API about that order (AFDIAN_USER_ID + the AFDIAN_TOKEN secret), and when it is paid and for one
// of AFDIAN_PLANS, makes one lifetime code per item bought. The codes are kept in `purchases` (charge
// "afdian:<order>", then "afdian:<order>:2" and so on), so the order can be claimed once, by one Telegram account,
// and /paysupport shows the codes again. ifdian's webhook isn't used: it isn't signed, and the API answers the same.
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

async function claimed(env: Env, order: string) {
  return (await env.DB.prepare("SELECT telegram, code FROM purchases WHERE charge = ? OR charge LIKE ? ORDER BY rowid")
    .bind(`afdian:${order}`, `afdian:${order}:%`).all<{ telegram: string; code: string }>()).results;
}

function answerClaimed(from: any, rows: { telegram: string; code: string }[], order: string) {
  if (rows[0].telegram === String(from.id)) return json({ text: codesText(from, rows.map((row) => row.code), order), again: true });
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
  if (!/^\d{10,40}$/.test(order)) {
    return json({ text: say(from,
      "Send /afdian followed by your ifdian order number (订单号, a long number in ifdian › My orders), e.g. /afdian 202611291234567890123456789",
      "请发送 /afdian 加爱发电订单号（在爱发电「我的订单」里，一串很长的数字），例如 /afdian 202611291234567890123456789") });
  }
  const known = await claimed(env, order);
  if (known.length) return answerClaimed(from, known, order);
  if (!(await env.REDEEM_LIMITER.limit({ key: `afdian:${from.id}` })).success) {
    return json({ text: say(from, "Too many tries. Wait a minute and send it again.", "尝试太频繁了，请等一分钟再发。") });
  }
  let found: Order | null;
  try {
    found = await afdianOrder(env, order);
  } catch (error) {
    console.error(`afdian ${order}: ${error}`);
    return json({ text: say(from, "ifdian can't be reached right now. Send the order number again in a few minutes.", "暂时连不上爱发电，请过几分钟再发一次订单号。") });
  }
  if (!found) {
    return json({ text: say(from,
      `There's no ifdian order ${order} for Yingxia. Check the number: it's the 订单号 in ifdian › My orders.`,
      `没有找到映匣的爱发电订单 ${order}。请检查订单号：在爱发电「我的订单」里。`) });
  }
  if (found.status !== 2) {
    return json({ text: say(from, `ifdian order ${order} isn't paid yet.`, `爱发电订单 ${order} 还没有付款成功。`) });
  }
  const plans = (env.AFDIAN_PLANS ?? "").split(",").map((plan) => plan.trim()).filter(Boolean);
  if (!plans.includes(found.plan_id ?? "")) {
    console.error(`afdian ${order}: plan ${found.plan_id} isn't in AFDIAN_PLANS`);
    return json({ text: say(from,
      `ifdian order ${order} isn't for Yingxia Pro. If you bought Pro, send /paysupport.`,
      `爱发电订单 ${order} 不是映匣 Pro 的订单。如果你购买的是 Pro，请发 /paysupport。`) });
  }
  const count = items(found);
  const made = (await createCodes(env, {
    days: null, count, batch: "afdian",
    note: `ifdian order ${order}, ¥${found.total_amount ?? "?"}, ifdian user ${found.user_id ?? "?"}, Telegram ${from.id}`,
  })).codes;
  const time = now();
  const insert = (index: number) => env.DB.prepare(
    "INSERT OR IGNORE INTO purchases (charge, telegram, product, stars, code_id, code, created) VALUES (?, ?, ?, 0, ?, ?, ?)",
  ).bind(index ? `afdian:${order}:${index + 1}` : `afdian:${order}`, String(from.id), AFDIAN_PRODUCT, made[index].id, made[index].code, time);
  if (!(await insert(0).run()).meta.changes) {
    // Claimed at the same moment by another message: keep the first claim's codes.
    await env.DB.batch(made.map((code) => env.DB.prepare("UPDATE codes SET revoked = 1 WHERE id = ?").bind(code.id)));
    return answerClaimed(from, await claimed(env, order), order);
  }
  if (made.length > 1) await env.DB.batch(made.slice(1).map((_, index) => insert(index + 1)));
  return json({ text: codesText(from, made.map((code) => code.code), order), codes: made.map((code) => code.code) });
}
