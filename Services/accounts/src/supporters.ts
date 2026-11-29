// The people who paid for Yingxia Pro most recently, for Settings › Supporters in the app (beside Contributors).
//   GET /v1/supporters                -> {supporters: [{name, avatar, paid}]}  newest payment first, at most 10
//   GET /v1/supporters/avatar/<id>     -> the supporter's Telegram profile picture, or 404
// A payment is a Telegram Stars purchase or an ifdian order (`purchases`, not refunded); admin codes, points and
// feedback rewards never count. It counts for the payer's Yingxia account (their Telegram sign-in), else for the account
// that redeemed its code. Only people with an account are listed: they can hide themselves in Settings › Account
// (POST /v1/me/supporter {shown}), so nobody is listed without a way to leave. Nothing but a display name, a picture
// and the payment's day goes out: no account IDs, usernames, amounts, codes or orders. The picture is fetched from
// Telegram here, so its address (which names the @username) never reaches the app.
import { Env, json, sha256 } from "./util";

export const SHOWN = 10;
const CACHE_SECONDS = 600;

interface Row { id: string; name: string; paid: number; label: string | null }
export interface Supporter { name: string; avatar: string | null; paid: string }

const day = (time: number) => new Date((time + 8 * 3600) * 1000).toISOString().slice(0, 10);
const avatarID = async (userID: string) => (await sha256(`supporter-avatar:${userID}`)).slice(0, 24);
const username = (label: string | null) => (label && /^@[A-Za-z0-9_]{4,32}$/.test(label) ? label.slice(1) : null);

async function rows(env: Env): Promise<Row[]> {
  const result = await env.DB.prepare(`
    WITH paid AS (
      SELECT p.created, COALESCE(
        (SELECT i.user_id FROM identities i WHERE i.provider = 'telegram' AND i.subject = p.telegram),
        (SELECT g.user_id FROM grants g WHERE g.kind = 'code' AND g.ref = p.code_id AND g.user_id NOT LIKE 'deleted:%' ORDER BY g.at LIMIT 1)
      ) AS user_id
      FROM purchases p WHERE p.refunded IS NULL
    )
    SELECT u.id, u.name, MAX(paid.created) AS paid,
      (SELECT i.label FROM identities i WHERE i.user_id = u.id AND i.provider = 'telegram' ORDER BY i.created LIMIT 1) AS label
    FROM paid JOIN users u ON u.id = paid.user_id
    WHERE u.name != '' AND NOT EXISTS (SELECT 1 FROM supporters_hidden h WHERE h.user_id = u.id)
    GROUP BY u.id ORDER BY paid DESC LIMIT ?`).bind(SHOWN).all<Row>();
  return result.results;
}

export async function supporters(request: Request, env: Env): Promise<Response> {
  const base = new URL(request.url).origin;
  const list: Supporter[] = [];
  for (const row of await rows(env)) {
    list.push({
      name: row.name.slice(0, 40),
      avatar: username(row.label) ? `${base}/v1/supporters/avatar/${await avatarID(row.id)}` : null,
      paid: day(row.paid),
    });
  }
  return json({ supporters: list }, 200, { "cache-control": `public, max-age=${CACHE_SECONDS}` });
}

// Only the pictures of people on the list right now; anything else is 404.
export async function supporterAvatar(env: Env, id: string): Promise<Response> {
  const missing = () => new Response(null, { status: 404, headers: { "cache-control": "public, max-age=3600" } });
  if (!/^[0-9a-f]{24}$/.test(id)) return missing();
  let name: string | null = null;
  for (const row of await rows(env)) {
    if ((await avatarID(row.id)) === id) { name = username(row.label); break; }
  }
  if (!name) return missing();
  const picture = await fetch(`${env.TELEGRAM_USERPIC ?? "https://t.me/i/userpic/320/"}${name}.jpg`, { redirect: "follow" }).catch(() => null);
  const type = picture?.headers.get("content-type") ?? "";
  if (!picture?.ok || !/^image\/(jpeg|png|webp)$/.test(type)) return missing();
  const body = await picture.arrayBuffer();
  if (!body.byteLength || body.byteLength > 512 * 1024) return missing();
  return new Response(body, { headers: { "content-type": type, "cache-control": "public, max-age=86400" } });
}

// Whether this account has paid (so Settings › Account offers the switch), and whether it is listed.
export async function supporterOf(env: Env, userID: string) {
  const row = await env.DB.prepare(`
    SELECT EXISTS (SELECT 1 FROM purchases p WHERE p.refunded IS NULL AND (
        p.telegram IN (SELECT subject FROM identities WHERE provider = 'telegram' AND user_id = ?1)
        OR p.code_id IN (SELECT ref FROM grants WHERE kind = 'code' AND user_id = ?1))) AS paid,
      EXISTS (SELECT 1 FROM supporters_hidden WHERE user_id = ?1) AS hidden`).bind(userID).first<{ paid: number; hidden: number }>();
  return { paid: Boolean(row?.paid), shown: !row?.hidden };
}

export async function setShown(env: Env, userID: string, shown: boolean) {
  await env.DB.prepare(shown ? "DELETE FROM supporters_hidden WHERE user_id = ?" : "INSERT OR IGNORE INTO supporters_hidden (user_id, at) VALUES (?, unixepoch())")
    .bind(userID).run();
}
