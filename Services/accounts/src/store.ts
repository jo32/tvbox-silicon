// Yingxia Pro sold in the Telegram bot for Telegram Stars. The bot (jo32/yx-tg) sends the invoice, checks the
// pre-checkout query and receives the payment; it hands each successful payment here, behind the same secret as the
// webhook. Each payment gets one lifetime redeem code, made once even when the bot sends the payment twice, and kept
// in `purchases` so /paysupport can show it again and a refund can revoke it.
//   POST /v1/telegram/purchase   {from, payment}  -> {text} with the code
//   POST /v1/telegram/paysupport {from}           -> {text} listing the sender's purchases
//   POST /v1/telegram/refund     {charge, done}   -> the purchase; with done: true it is marked refunded and its code revoked
// Orders from ifdian (src/afdian.ts) are kept in `purchases` too, as product afdian-lifetime with charge afdian:<order>.
import { AFDIAN_PRODUCT } from "./afdian";
import { createCodes } from "./pro";
import { Env, json, now, same, say } from "./util";

export const PRODUCT = "pro-lifetime";

interface Purchase { charge: string; telegram: string; product: string; stars: number; code_id: string; code: string; created: number; refunded: number | null }

const allowed = (request: Request, env: Env) =>
  Boolean(env.TELEGRAM_WEBHOOK_SECRET) && same(request.headers.get("x-telegram-bot-api-secret-token") ?? "", env.TELEGRAM_WEBHOOK_SECRET!);

const day = (time: number) => new Date((time + 8 * 3600) * 1000).toISOString().slice(0, 10);

function codeText(from: any, code: string) {
  return say(from,
    `Thank you! Your Yingxia Pro (lifetime) redeem code:\n\n${code}\n\n` +
      `To use it yourself, send /redeem ${code} here, or enter it in the app (Settings › Account). ` +
      `It works once, so you can also give it to someone else. Problems with a payment: /paysupport`,
    `感谢支持！你的映匣 Pro 终身兑换码：\n\n${code}\n\n` +
      `自己用的话，在这里发送 /redeem ${code}，或在 App 的「设置 › 账号」里输入。` +
      `兑换码只能用一次，也可以送给别人。付款有问题请发 /paysupport`);
}

export async function purchase(request: Request, env: Env): Promise<Response> {
  if (!env.TELEGRAM_WEBHOOK_SECRET) return new Response(null, { status: 503 });
  if (!allowed(request, env)) return new Response(null, { status: 401 });
  const body: any = await request.json().catch(() => null);
  const from = body?.from;
  const payment = body?.payment;
  const charge = typeof payment?.telegram_payment_charge_id === "string" ? payment.telegram_payment_charge_id : "";
  if (!from || typeof from.id !== "number" || from.is_bot || !charge || charge.length > 200 ||
    payment.currency !== "XTR" || payment.invoice_payload !== PRODUCT || !(Number(payment.total_amount) > 0)) {
    return new Response(null, { status: 400 });
  }
  const known = await env.DB.prepare("SELECT * FROM purchases WHERE charge = ?").bind(charge).first<Purchase>();
  if (known) return json({ text: codeText(from, known.code), code: known.code, again: true });
  const made = await createCodes(env, { days: null, batch: "telegram-stars", note: `Telegram ${from.id}, ${payment.total_amount} Stars, ${charge}` });
  const code = made.codes[0];
  const saved = await env.DB.prepare(
    "INSERT OR IGNORE INTO purchases (charge, telegram, product, stars, code_id, code, created) VALUES (?, ?, ?, ?, ?, ?, ?)",
  ).bind(charge, String(from.id), PRODUCT, Math.trunc(Number(payment.total_amount)), code.id, code.code, now()).run();
  if (!saved.meta.changes) {
    // The same payment arrived twice at once: keep the first code, drop this one.
    await env.DB.prepare("UPDATE codes SET revoked = 1 WHERE id = ?").bind(code.id).run();
    const first = await env.DB.prepare("SELECT * FROM purchases WHERE charge = ?").bind(charge).first<Purchase>();
    return json({ text: codeText(from, first!.code), code: first!.code, again: true });
  }
  return json({ text: codeText(from, code.code), code: code.code });
}

export async function paySupport(request: Request, env: Env): Promise<Response> {
  if (!env.TELEGRAM_WEBHOOK_SECRET) return new Response(null, { status: 503 });
  if (!allowed(request, env)) return new Response(null, { status: 401 });
  const from = ((await request.json().catch(() => null)) as any)?.from;
  if (!from || typeof from.id !== "number") return new Response(null, { status: 400 });
  const rows = await env.DB.prepare(
    "SELECT p.*, c.used FROM purchases p JOIN codes c ON c.id = p.code_id WHERE p.telegram = ? ORDER BY p.created DESC LIMIT 10",
  ).bind(String(from.id)).all<Purchase & { used: number }>();
  const contact = env.STORE_SUPPORT ?? "";
  const ask = say(from,
    contact ? `For a missing code, a double payment or a refund, write to ${contact} with the payment ID below.` : "For a missing code, a double payment or a refund, message an admin of the Yingxia Telegram group privately with the payment ID below.",
    contact ? `没收到兑换码、重复付款或需要退款，请带上下面的付款编号联系 ${contact}。` : "没收到兑换码、重复付款或需要退款，请私聊映匣 Telegram 群的管理员，并附上下面的付款编号。");
  if (!rows.results.length) {
    return json({ text: say(from, `No Yingxia Pro purchases from this Telegram account yet. ${ask}`, `这个 Telegram 账号还没有购买过映匣 Pro。${ask}`) });
  }
  const lines = rows.results.map((row) => {
    const state = row.refunded ? say(from, "refunded", "已退款") : row.used ? say(from, "redeemed", "已兑换") : say(from, "not redeemed yet", "未兑换");
    if (row.product === AFDIAN_PRODUCT) {
      const order = row.charge.split(":")[1];
      return `${day(row.created)} · ${say(from, "ifdian", "爱发电")} · ${row.refunded ? "—" : row.code} · ${state}\n${say(from, "ifdian order", "爱发电订单号")}: ${order}`;
    }
    return `${day(row.created)} · ${row.stars} ⭐ · ${row.refunded ? "—" : row.code} · ${state}\n${say(from, "Payment ID", "付款编号")}: ${row.charge}`;
  });
  return json({ text: `${say(from, "Your Yingxia Pro purchases:", "你购买的映匣 Pro：")}\n\n${lines.join("\n\n")}\n\n${ask}` });
}

export async function refund(request: Request, env: Env): Promise<Response> {
  if (!env.TELEGRAM_WEBHOOK_SECRET) return new Response(null, { status: 503 });
  if (!allowed(request, env)) return new Response(null, { status: 401 });
  const body: any = await request.json().catch(() => null);
  const charge = typeof body?.charge === "string" ? body.charge : "";
  const row = charge ? await env.DB.prepare(
    "SELECT p.*, c.used FROM purchases p JOIN codes c ON c.id = p.code_id WHERE p.charge = ?",
  ).bind(charge).first<Purchase & { used: number }>() : null;
  if (!row) return json({ error: "not_found" }, 404);
  const redeemedBy = (await env.DB.prepare("SELECT user_id AS user FROM grants WHERE kind = 'code' AND ref = ?").bind(row.code_id).all<{ user: string }>())
    .results.map((one) => one.user);
  if (body?.done === true && !row.refunded) {
    await env.DB.batch([
      env.DB.prepare("UPDATE purchases SET refunded = ? WHERE charge = ?").bind(now(), charge),
      env.DB.prepare("UPDATE codes SET revoked = 1 WHERE id = ?").bind(row.code_id),
    ]);
    row.refunded = now();
  }
  return json({ charge: row.charge, telegram: Number(row.telegram), stars: row.stars, codeId: row.code_id, created: row.created, refunded: row.refunded, redeemedBy });
}

// The admin pages' list: GET /v1/admin/purchases?limit=50&offset=0 (codes shown by their last four characters).
export async function purchases(env: Env, url: URL): Promise<Response> {
  const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || 50, 1), 200);
  const offset = Math.max(Number(url.searchParams.get("offset")) || 0, 0);
  const rows = await env.DB.prepare(
    "SELECT p.charge, p.telegram, p.product, p.stars, p.code_id AS codeId, c.hint, c.used, p.created, p.refunded FROM purchases p JOIN codes c ON c.id = p.code_id ORDER BY p.created DESC LIMIT ? OFFSET ?",
  ).bind(limit, offset).all();
  const total = await env.DB.prepare("SELECT COUNT(*) AS count, COALESCE(SUM(stars), 0) AS stars FROM purchases WHERE refunded IS NULL").first<{ count: number; stars: number }>();
  return json({ purchases: rows.results, sold: total?.count ?? 0, stars: total?.stars ?? 0, limit, offset });
}

// POST /v1/telegram/pro-members, from the bot's Worker with the shared secret -> {users: [Telegram user IDs]}: everyone
// whose Yingxia account has Pro now. The bot gives them the group's "Pro" member tag (yx-tg src/protag.ts).
export async function proMembers(request: Request, env: Env): Promise<Response> {
  if (!env.TELEGRAM_WEBHOOK_SECRET) return new Response(null, { status: 503 });
  if (!allowed(request, env)) return new Response(null, { status: 401 });
  const rows = await env.DB.prepare(
    "SELECT i.subject FROM identities i JOIN users u ON u.id = i.user_id WHERE i.provider = 'telegram' AND u.pro_until > ?",
  ).bind(now()).all<{ subject: string }>();
  return json({ users: rows.results.map((row) => Number(row.subject)).filter(Boolean) });
}
