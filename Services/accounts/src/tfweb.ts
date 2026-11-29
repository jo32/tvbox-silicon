// Yingxia Beta invitations on the website (the iPhone & iPad TestFlight panel), next to the bot's /tf:
//
//   POST /v1/tf/web/hold                     takes one of today's places for TF_HOLD_MINUTES (10) → {hold, expires}
//   POST /v1/tf/web/email   {hold, email}    emails a 6-digit code to an Apple account, Gmail, Yahoo, QQ Mail or 163 Mail address
//   POST /v1/tf/web/confirm {hold, code}     checks the code and has App Store Connect invite the address
//   POST /v1/tf/web/release {hold}           gives the place back (Cancel)
//
// A held place counts as used (tf_slots) until it's confirmed or runs out; releaseHolds() gives back the ones that ran
// out (tf.ts, whenever the places are counted, and the cron). Sending a code gives the person 10 more minutes, at most HOLD_MAX_MINUTES
// after the hold began. The invitation itself is a tf_invites row like the bot's (telegram = "web:<hold>"), so the
// mailbox rules, the daily cleanup and "ask again 7 days after removal" are the same.
//
// Only the website's origins (TF_WEB_ORIGINS) may call it from a browser. Per network (CF-Connecting-IP, stored
// hashed): HOLDS_ACTIVE holds at a time and HOLDS_PER_DAY a day; CODES_PER_HOLD codes per hold.

import { blocking, CODE_GAP, CODE_MINUTES, CODE_TRIES, CODES_PER_DAY, EMAILS_PER_DAY, giveBack, invite, mailbox, mask, releaseHolds, sendMail, sixDigits, slotDay, slots, takeSlot } from "./tf";
import { DAY, Env, json, list, now, number, parse, randomText, same, sha256 } from "./util";

const HOLD_MAX_MINUTES = 30;
const HOLDS_ACTIVE = 3; // per network: people behind one carrier NAT share an address
const HOLDS_PER_DAY = 10;
const CODES_PER_HOLD = 3;

export interface Hold { id: string; day: number; created: number; expires: number; state: string }

const holdSeconds = (env: Env) => number(env.TF_HOLD_MINUTES, 10) * 60;

function cors(request: Request, env: Env): Record<string, string> | null {
  const origin = request.headers.get("origin");
  if (!origin) return {}; // not a browser
  if (!list(env.TF_WEB_ORIGINS).includes(origin)) return null;
  return {
    "access-control-allow-origin": origin, vary: "origin", "access-control-allow-methods": "POST, OPTIONS",
    "access-control-allow-headers": "content-type", "access-control-max-age": "86400",
  };
}

export async function tfWeb(request: Request, env: Env, path: string): Promise<Response> {
  const headers = cors(request, env);
  if (!headers) return json({ error: "origin" }, 403);
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (request.method !== "POST") return json({ error: "method" }, 405, headers);
  const answer = (body: Record<string, unknown>, status = 200) => json(body, status, { ...headers, "cache-control": "no-store" });
  const network = await sha256("tfweb:" + (request.headers.get("cf-connecting-ip") ?? "local"));
  // Codes and guesses at them, per network (holds have their own limits below).
  if ((path === "/v1/tf/web/email" || path === "/v1/tf/web/confirm") && !(await env.LIMITER.limit({ key: `tfweb:${network}` })).success) {
    return answer({ error: "slow_down" }, 429);
  }
  const body = await parse(request);
  if (body instanceof Response) return answer({ error: "bad_request" }, 400);
  await releaseHolds(env);

  if (path === "/v1/tf/web/hold") {
    const time = now();
    const mine = await env.DB.prepare(
      "SELECT SUM(CASE WHEN state = 'held' AND expires >= ? THEN 1 ELSE 0 END) AS active, COUNT(*) AS today FROM tf_holds WHERE network = ? AND created > ?")
      .bind(time, network, time - DAY).first<{ active: number | null; today: number }>();
    if ((mine?.active ?? 0) >= HOLDS_ACTIVE) return answer({ error: "busy" }, 429);
    if ((mine?.today ?? 0) >= HOLDS_PER_DAY) return answer({ error: "limit" }, 429);
    const day = slotDay(env);
    if (!(await takeSlot(env, day))) return answer({ error: "full", ...(await slots(env)) }, 409);
    const id = "h_" + randomText(24);
    const expires = time + holdSeconds(env);
    await env.DB.prepare("INSERT INTO tf_holds (id, day, network, created, expires, state) VALUES (?, ?, ?, ?, ?, 'held')")
      .bind(id, day, network, time, expires).run();
    return answer({ hold: id, expires, ...(await slots(env)) });
  }

  const hold = typeof body?.hold === "string" && /^h_[A-Za-z0-9]{24}$/.test(body.hold)
    ? await env.DB.prepare("SELECT * FROM tf_holds WHERE id = ?").bind(body.hold).first<Hold>()
    : null;
  if (!hold) return answer({ error: "expired" }, 410);
  if (hold.state === "used") return answer({ error: "used" }, 409);
  if (hold.state !== "held" || hold.expires < now()) return answer({ error: "expired" }, 410);
  const telegram = `web:${hold.id}`;

  if (path === "/v1/tf/web/release") {
    const done = await env.DB.prepare("UPDATE tf_holds SET state = 'released' WHERE id = ? AND state = 'held'").bind(hold.id).run();
    if (done.meta.changes) await giveBack(env, hold.day);
    return answer({ released: true });
  }

  if (path === "/v1/tf/web/email") {
    const box = mailbox(env, String(body?.email ?? ""));
    if (box === "invalid" || box === "domain") return answer({ error: box }, 400);
    const held = await blocking(env, box.canonical, telegram);
    if (held?.state === "removed") return answer({ error: "removed", again: (held.removed ?? now()) + number(env.TF_AGAIN_DAYS, 7) * DAY }, 409);
    if (held) return answer({ error: "invited" }, 409);
    const time = now();
    const recent = await env.DB.prepare(
      `SELECT COUNT(*) AS everyone, MAX(CASE WHEN telegram = ? THEN code_sent END) AS last,
         SUM(CASE WHEN telegram = ? THEN 1 ELSE 0 END) AS mine, SUM(CASE WHEN canonical = ? THEN 1 ELSE 0 END) AS box
       FROM tf_invites WHERE code_sent > ?`)
      .bind(telegram, telegram, box.canonical, time - DAY).first<{ everyone: number; last: number | null; mine: number | null; box: number | null }>();
    if (recent?.last && recent.last > time - CODE_GAP) return answer({ error: "wait" }, 429);
    if ((recent?.mine ?? 0) >= CODES_PER_HOLD || (recent?.box ?? 0) >= CODES_PER_DAY) return answer({ error: "too_many" }, 429);
    if ((recent?.everyone ?? 0) >= EMAILS_PER_DAY || !(env.EMAIL || env.EMAIL_API)) return answer({ error: "unavailable" }, 503);
    const id = "tf_" + randomText(16);
    const code = sixDigits();
    try {
      await sendMail(env, {
        to: box.email,
        from: env.TF_FROM,
        subject: `映匣验证码 ${code} · Yingxia code ${code}`,
        text:
          `你的验证码是 ${code}，${CODE_MINUTES} 分钟内有效。请在映匣网站上输入它。\n` +
          `确认后，Apple 会把映匣 Beta 的 TestFlight 邀请发到这个邮箱。如果不是你本人申请的，忽略这封邮件即可。\n\n` +
          `Your code is ${code}, valid for ${CODE_MINUTES} minutes. Enter it on the Yingxia website.\n` +
          `Apple will then email a TestFlight invitation to Yingxia Beta to this address. If you didn't ask for this, ignore this email.\n`,
      });
    } catch (problem) {
      console.error(`tf web email: ${(problem as any)?.code ?? ""} ${problem}`);
      return answer({ error: "mail_failed" }, 502);
    }
    const expires = Math.min(hold.created + HOLD_MAX_MINUTES * 60, Math.max(hold.expires, time + holdSeconds(env)));
    await env.DB.batch([
      env.DB.prepare("UPDATE tf_invites SET state = 'replaced', code_hash = NULL WHERE telegram = ? AND state = 'pending'").bind(telegram),
      env.DB.prepare("INSERT INTO tf_invites (id, app, telegram, user_id, email, canonical, code_hash, code_sent, state) VALUES (?, 'beta', ?, NULL, ?, ?, ?, ?, 'pending')")
        .bind(id, telegram, box.email, box.canonical, await sha256(id + code), time),
      env.DB.prepare("UPDATE tf_holds SET expires = ? WHERE id = ?").bind(expires, hold.id),
    ]);
    return answer({ sent: box.email, expires });
  }

  if (path === "/v1/tf/web/confirm") {
    const code = String(body?.code ?? "").replace(/\s/g, "");
    const row = await env.DB.prepare("SELECT * FROM tf_invites WHERE telegram = ? AND state = 'pending' ORDER BY code_sent DESC LIMIT 1")
      .bind(telegram).first<{ id: string; email: string; canonical: string; code_hash: string | null; code_sent: number; tries: number }>();
    if (!row || row.code_sent < now() - CODE_MINUTES * 60 || row.tries >= CODE_TRIES) return answer({ error: "no_code" }, 400);
    if (!/^\d{6}$/.test(code) || !same(await sha256(row.id + code), row.code_hash ?? "")) {
      await env.DB.prepare("UPDATE tf_invites SET tries = tries + 1 WHERE id = ?").bind(row.id).run();
      return answer({ error: "wrong", left: Math.max(CODE_TRIES - row.tries - 1, 0) }, 400);
    }
    const held = await blocking(env, row.canonical, telegram);
    if (held) {
      await env.DB.prepare("UPDATE tf_invites SET state = 'replaced', code_hash = NULL WHERE id = ?").bind(row.id).run();
      return answer({ error: "invited" }, 409);
    }
    let tester: string;
    try {
      tester = await invite(env, "beta", row.email);
    } catch (problem) {
      console.error(`tf web invite: ${problem}`);
      return answer({ error: "apple" }, 502);
    }
    await env.DB.batch([
      env.DB.prepare("UPDATE tf_invites SET state = 'invited', invited = ?, tester = ?, code_hash = NULL, slot_day = ? WHERE id = ?")
        .bind(now(), tester, hold.day, row.id),
      env.DB.prepare("UPDATE tf_holds SET state = 'used' WHERE id = ?").bind(hold.id),
    ]);
    return answer({ invited: row.email, masked: mask(row.email) });
  }

  return answer({ error: "not_found" }, 404);
}
