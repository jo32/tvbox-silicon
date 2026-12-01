// Join Yingxia Pro on TestFlight in the app (Settings › Account), for Pro members signed in with any method. The rules
// are the bot's /pro (src/tf.ts), shared: the mail domains in TF_DOMAINS, one address per Pro account, changeable
// TF_PRO_CHANGE_DAYS after it was invited (the old address then leaves Yingxia Pro), and codes limited per account and
// per mailbox. Its codes and invitations are tf_invites rows with telegram = 'app:<account ID>' (as the website's are
// 'web:<hold>'); the invitation itself is the account's, like the bot's, so either one shows and changes it.
//   GET  /v1/me/testflight           -> {pro, invite: {email, invited, changeFrom} | null, pending: {email, expires} | null,
//                                        changeDays, domains}
//   POST /v1/me/testflight/email     {email} -> {sent, expires, testflight}: a 6-digit code is on its way
//   POST /v1/me/testflight/confirm   {code}  -> {invited, previous, testflight}: App Store Connect invited the address
// Failures are {error}: invalid or domain (the address), not_pro, current (already the account's address), too_soon
// (with changeFrom), taken (another Pro account's), wait, too_many, unavailable, failed (the email), none (no valid
// code), wrong (with left), tries (too many guesses a minute), not_sent (Apple failed; the same code works again).

import { isPro } from "./pro";
import { authenticate, User } from "./session";
import { checkCode, CODE_MINUTES, CODE_TRIES, emailCode, invitationDomains, invitePro, mailbox, ProBlock, proBlock, proChangeFrom, changeDays, proInvite } from "./tf";
import { Env, error, json, now, parse, text } from "./util";

const keyOf = (user: User) => `app:${user.id}`;

// The account's Yingxia Pro invitation, and a code waiting for confirmation under `key` (the website's is "web:<account>").
export async function status(env: Env, user: User, key = keyOf(user)) {
  const current = await proInvite(env, user);
  const pending = await env.DB.prepare(
    "SELECT email, code_sent FROM tf_invites WHERE telegram = ? AND app = 'pro' AND state = 'pending' AND code_sent > ? AND tries < ? ORDER BY code_sent DESC LIMIT 1",
  ).bind(key, now() - CODE_MINUTES * 60, CODE_TRIES).first<{ email: string; code_sent: number }>();
  return {
    pro: isPro(user),
    invite: current ? { email: current.email, invited: current.invited, changeFrom: proChangeFrom(env, current) } : null,
    pending: pending ? { email: pending.email, expires: pending.code_sent + CODE_MINUTES * 60 } : null,
    changeDays: changeDays(env),
    domains: invitationDomains(env),
  };
}

function blocked(block: ProBlock) {
  switch (block.reason) {
    case "not_pro": return error(403, "not_pro");
    case "current": return error(409, "current", { email: block.invite.email });
    case "too_soon": return error(409, "too_soon", { email: block.invite.email, changeFrom: block.next });
    case "taken": return error(409, "taken");
  }
}

const letter = (code: string) =>
  `你的验证码是 ${code}，${CODE_MINUTES} 分钟内有效。\n请在映匣 App 的「设置 › 账号 › 加入映匣 Pro 的 TestFlight」中输入。\n` +
  `确认后，Apple 会把映匣 Pro 的 TestFlight 邀请发到这个邮箱。如果不是你本人申请的，忽略这封邮件即可。\n\n` +
  `Your code is ${code}, valid for ${CODE_MINUTES} minutes.\nEnter it in Yingxia: Settings › Account › Join Yingxia Pro on TestFlight.\n` +
  `Apple will then email a TestFlight invitation to Yingxia Pro to this address. If you didn't ask for this, ignore this email.\n`;

const SENT_STATUS = { wait: 429, too_many: 429, unavailable: 503, failed: 502 } as const;

export async function testFlightRoute(request: Request, env: Env, path: string): Promise<Response> {
  const signedIn = await authenticate(request, env);
  if (signedIn instanceof Response) return signedIn;
  const user = signedIn.user;
  if (path === "/v1/me/testflight" && request.method === "GET") return json(await status(env, user));
  if (request.method !== "POST") return new Response(null, { status: 405 });
  const body = await parse(request);
  if (body instanceof Response) return body;

  if (path === "/v1/me/testflight/email") {
    const box = mailbox(env, text(body?.email, 254));
    if (box === "invalid" || box === "domain") return error(400, box);
    const block = await proBlock(env, user, box.canonical);
    if (block) return blocked(block);
    const sent = await emailCode(env, keyOf(user), user, "pro", box, letter);
    if (sent !== "sent") return error(SENT_STATUS[sent], sent);
    return json({ sent: box.email, expires: now() + CODE_MINUTES * 60, testflight: await status(env, user) });
  }

  if (path === "/v1/me/testflight/confirm") {
    const code = text(body?.code, 16).trim();
    if (!/^\d{6}$/.test(code)) return error(400, "wrong", { left: null });
    if (!(await env.REDEEM_LIMITER.limit({ key: `tf:${keyOf(user)}` })).success) return error(429, "tries");
    const row = await checkCode(env, keyOf(user), code);
    if (row === "none") return error(410, "none");
    if ("wrong" in row) return error(400, "wrong", { left: row.wrong });
    const done = await invitePro(env, user, row);
    if (done === "failed") return error(502, "not_sent");
    if ("reason" in done) return blocked(done);
    return json({ invited: row.email, previous: done.previous?.email ?? null, testflight: await status(env, user) });
  }
  return error(404, "not_found");
}
