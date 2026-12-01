// TestFlight invitations through the bot. Yingxia's own TestFlight is full (10,000 testers), so two copies of the app
// take new testers by email invitation:
//   - /tf  → Yingxia Beta (also on the website, src/tfweb.ts): TF_DAILY places open every day at TF_OPEN_HOUR (UTC+8). The bot announces them in the group
//     and the website shows what's left (GET /v1/tf/slots). The daily cleanup on the M5 (build/tfprune/tfdaily.py)
//     removes Beta testers who stopped using it and reports them here (POST /v1/admin/tf/removed); they may ask again
//     TF_AGAIN_DAYS later.
//   - /pro → Yingxia Pro (also in the app, src/tfapp.ts, with the same core: proBlock, emailCode, checkCode, invitePro):
//     for anyone with Pro, no daily limit. One address per Pro account at a time; it can be changed
//     TF_PRO_CHANGE_DAYS after it was invited (the old address leaves Yingxia Pro). When Pro ends (TF_PRO_GRACE_DAYS
//     later), or the account is deleted, the cron removes the address from Yingxia Pro (prunePro).
//
//   /tf name@icloud.com   checks the address against TF_DOMAINS and emails it a code; /pro does the same
//   /tf 123456            confirms the code (also /pro 123456) and has App Store Connect invite the address
//
// Beta: one invitation per mailbox and per Telegram account, and each Telegram account uses one address only (the
// first one it asked a code for, tf_telegram): it may get new codes for it, never for another.

import DISPOSABLE from "disposable-email-domains";
import { isPro } from "./pro";
import { User } from "./session";
import { DAY, Env, error, json, jwtES256, list, now, number, parse, randomText, same, say, sha256 } from "./util";

type App = "beta" | "pro";
const NAME: Record<App, [string, string]> = { beta: ["Yingxia Beta", "映匣 Beta"], pro: ["Yingxia Pro", "映匣 Pro"] };
const COMMAND: Record<App, string> = { beta: "/tf", pro: "/pro" };

export const CODE_MINUTES = 30;
export const CODE_TRIES = 5;
export const CODE_GAP = 60; // seconds between two codes for one person
export const CODES_PER_DAY = 5; // per Telegram account, and per mailbox
export const EMAILS_PER_DAY = 1000; // everyone together: a cap on what the codes can cost

export interface Invite {
  id: string;
  app: App;
  telegram: string;
  user_id: string | null;
  email: string;
  canonical: string;
  code_hash: string | null;
  code_sent: number;
  tries: number;
  state: string; // pending, replaced, invited, leaving (Pro: to be removed), removed
  invited: number | null;
  tester: string | null;
  removed: number | null;
}

// Places. A place day starts at TF_OPEN_HOUR in UTC+8.
const shift = (env: Env) => (8 - number(env.TF_OPEN_HOUR, 20)) * 3600;
export const slotDay = (env: Env, time = now()) => Math.floor((time + shift(env)) / DAY);
const opens = (env: Env, day: number) => (day + 1) * DAY - shift(env);
const hour = (env: Env) => `${String(number(env.TF_OPEN_HOUR, 20)).padStart(2, "0")}:00`;
export const changeDays = (env: Env) => number(env.TF_PRO_CHANGE_DAYS, 90);

// Places held on the website (src/tfweb.ts) that ran out go back. Each one only once, even when two requests race.
export async function releaseHolds(env: Env) {
  const stale = await env.DB.prepare("SELECT id, day FROM tf_holds WHERE state = 'held' AND expires < ? LIMIT 100").bind(now()).all<{ id: string; day: number }>();
  for (const hold of stale.results) {
    const done = await env.DB.prepare("UPDATE tf_holds SET state = 'released' WHERE id = ? AND state = 'held'").bind(hold.id).run();
    if (done.meta.changes) await giveBack(env, hold.day);
  }
}

export async function slots(env: Env) {
  await releaseHolds(env);
  const day = slotDay(env);
  const row = await env.DB.prepare("SELECT total, used FROM tf_slots WHERE day = ?").bind(day).first<{ total: number; used: number }>();
  const total = row?.total ?? number(env.TF_DAILY, 100);
  const used = row?.used ?? 0;
  return { day, total, used, left: Math.max(total - used, 0), opens: opens(env, day) };
}

// GET /v1/tf/slots: today's Yingxia Beta places, for the website and the bot's announcement. Public.
export const slotsRoute = async (_request: Request, env: Env) =>
  json(await slots(env), 200, { "access-control-allow-origin": "*", "cache-control": "public, max-age=30" });

export async function takeSlot(env: Env, day: number) {
  await env.DB.prepare("INSERT OR IGNORE INTO tf_slots (day, total, used) VALUES (?, ?, 0)").bind(day, number(env.TF_DAILY, 100)).run();
  const taken = await env.DB.prepare("UPDATE tf_slots SET used = used + 1 WHERE day = ? AND used < total").bind(day).run();
  return taken.meta.changes > 0;
}
export const giveBack = (env: Env, day: number) => env.DB.prepare("UPDATE tf_slots SET used = MAX(used - 1, 0) WHERE day = ?").bind(day).run();

// Addresses. The canonical spelling stops one mailbox from asking twice: +tags dropped, Gmail's dots dropped, and
// me.com and mac.com as icloud.com (one Apple account answers on all three), and Yahoo's -keyword disposable addresses.
// TF_DOMAINS entries ending in * also take country domains: yahoo.com* is yahoo.com, yahoo.com.tw, yahoo.com.hk...
const ADDRESS = /^[a-z0-9._%+-]{1,64}@([a-z0-9-]+\.)+[a-z]{2,}$/;
const APPLE = new Set(["icloud.com", "me.com", "mac.com"]);
const GMAIL = new Set(["gmail.com", "googlemail.com"]);

// Show yahoo.com* as yahoo.com in the domain list.
export const invitationDomains = (env: Env) => list(env.TF_DOMAINS).map((domain) => domain.replace(/\*$/, ""));

export function mailbox(env: Env, input: string): { email: string; canonical: string } | "invalid" | "domain" {
  const email = input.trim().toLowerCase();
  if (email.length > 254 || !ADDRESS.test(email)) return "invalid";
  let [local, domain] = email.split("@");
  const allowed = list(env.TF_DOMAINS).map((d) => d.toLowerCase()).some((d) => d.endsWith("*")
    ? domain === d.slice(0, -1) || (domain.startsWith(d.slice(0, -1) + ".") && /^[a-z]{2}$/.test(domain.slice(d.length)))
    : domain === d);
  if (!allowed) return "domain";
  return fold(email, local, domain);
}

function fold(email: string, local: string, domain: string): { email: string; canonical: string } | "invalid" {
  local = local.split("+")[0];
  if (domain === "yahoo.com" || domain.startsWith("yahoo.com.")) local = local.split("-")[0];
  if (GMAIL.has(domain)) [local, domain] = [local.replace(/\./g, ""), "gmail.com"];
  if (APPLE.has(domain)) domain = "icloud.com";
  if (!local) return "invalid";
  return { email, canonical: `${local}@${domain}` };
}

// Pro bought on the website (src/proweb.ts) takes any address that gets mail, not only TF_DOMAINS: not a throwaway
// domain (the disposable-email-domains list, its subdomains too) and one whose DNS has mail servers (MX, else an
// address), asked over DNS-over-HTTPS. When DNS can't be asked, the address is let through.
let throwaway: Set<string> | null = null;

export async function openMailbox(env: Env, input: string): Promise<{ email: string; canonical: string } | "invalid" | "disposable" | "no_mail"> {
  const email = input.trim().toLowerCase();
  if (email.length > 254 || !ADDRESS.test(email)) return "invalid";
  const [local, domain] = email.split("@");
  throwaway ??= new Set(DISPOSABLE as string[]);
  const labels = domain.split(".");
  for (let i = 0; i < labels.length - 1; i++) if (throwaway.has(labels.slice(i).join("."))) return "disposable";
  if (!(await getsMail(env, domain))) return "no_mail";
  return fold(email, local, domain);
}

async function getsMail(env: Env, domain: string) {
  const ask = async (type: string) => {
    const response = await fetch(`${env.DNS_API || "https://cloudflare-dns.com/dns-query"}?name=${encodeURIComponent(domain)}&type=${type}`,
      { headers: { accept: "application/dns-json" } });
    if (!response.ok) throw new Error(`DNS ${response.status}`);
    return (await response.json()) as { Status: number; Answer?: { type: number; data: string }[] };
  };
  try {
    const mx = await ask("MX");
    if (mx.Status === 3) return false; // no such domain
    const servers = (mx.Answer ?? []).filter((answer) => answer.type === 15);
    if (servers.length) return servers.some((answer) => !/^\d+\s+\.?$/.test(answer.data.trim())); // "0 ." = takes no mail
    return ((await ask("A")).Answer ?? []).some((answer) => answer.type === 1);
  } catch (problem) {
    console.error(`dns ${domain}: ${problem}`);
    return true;
  }
}

export const mask = (email: string) => {
  const [local, domain] = email.split("@");
  return `${local.slice(0, Math.min(2, local.length))}***@${domain}`;
};
const date = (seconds: number) => new Date((seconds + 8 * 3600) * 1000).toISOString().slice(0, 10);
function wait(from: any, seconds: number) {
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.max(Math.ceil((seconds % 3600) / 60), hours ? 0 : 1);
  return say(from, hours ? `${hours} h ${minutes} min` : `${minutes} min`, hours ? `${hours} 小时 ${minutes} 分钟` : `${minutes} 分钟`);
}

// Beta: the invitation that stops another for this mailbox or this Telegram account: one sent, or one removed lately.
export function blocking(env: Env, canonical: string, telegram: string) {
  const since = now() - number(env.TF_AGAIN_DAYS, 7) * DAY;
  return env.DB.prepare(
    `SELECT * FROM tf_invites WHERE app = 'beta' AND (canonical = ? OR telegram = ?)
       AND (state = 'invited' OR (state = 'removed' AND removed > ?)) ORDER BY COALESCE(removed, invited) DESC LIMIT 1`)
    .bind(canonical, telegram, since).first<Invite>();
}

function heldText(env: Env, from: any, held: Invite) {
  const [en, cn] = NAME.beta;
  if (held.state === "removed") {
    const again = (held.removed ?? now()) + number(env.TF_AGAIN_DAYS, 7) * DAY;
    return say(from,
      `This invitation to ${en} was removed on ${date(held.removed!)} because it wasn't used for 7 days. You can ask again from ${date(again)}.`,
      `这个${cn}邀请已在 ${date(held.removed!)} 因 7 天没有使用被移除，${date(again)} 起可以重新申请。`);
  }
  if (held.telegram === String(from.id)) {
    return say(from,
      `You already have an invitation to ${en}, sent to ${mask(held.email)}. Look for Apple's TestFlight email there (check the spam folder too), or open the TestFlight app on that Apple account.`,
      `你已经有${cn}的邀请了，发到了 ${mask(held.email)}。请在这个邮箱里找 Apple 发来的 TestFlight 邮件（也看看垃圾邮件），或者在登录这个 Apple 账号的设备上打开 TestFlight。`);
  }
  return say(from, `This address has already been invited to ${en}.`, `这个邮箱已经收到过${cn}的邀请。`);
}

// Beta: the one address a Telegram account may use with /tf, set by its first code.
const boundTo = (env: Env, telegram: string) =>
  env.DB.prepare("SELECT email, canonical FROM tf_telegram WHERE telegram = ? AND app = 'beta'").bind(telegram).first<{ email: string; canonical: string }>();
const otherAddressText = (from: any, email: string) =>
  say(from,
    `This Telegram account already used ${email} for Yingxia Beta, and each Telegram account can use only one address. Send /tf ${email} to get a new code for it.`,
    `这个 Telegram 账号已经用 ${email} 申请过映匣 Beta，每个 Telegram 账号只能用一个邮箱。发送 /tf ${email} 可以给这个邮箱重新获取验证码。`);

// Pro: the account's current Yingxia Pro address, and what stops `canonical` from being invited for it now. Shared by
// the bot's /pro and the app's Join Yingxia Pro on TestFlight (src/tfapp.ts).
export const proInvite = (env: Env, user: User) =>
  env.DB.prepare("SELECT * FROM tf_invites WHERE app = 'pro' AND user_id = ? AND state = 'invited' ORDER BY invited DESC LIMIT 1")
    .bind(user.id).first<Invite>();
export const proChangeFrom = (env: Env, invite: Invite) => (invite.invited ?? now()) + changeDays(env) * DAY;

export type ProBlock =
  | { reason: "not_pro" }
  | { reason: "current"; invite: Invite } // this mailbox is already the account's address
  | { reason: "too_soon"; invite: Invite; next: number } // the address can't change before `next`
  | { reason: "taken" }; // another Pro account has this mailbox

export async function proBlock(env: Env, user: User, canonical: string): Promise<ProBlock | null> {
  if (!isPro(user)) return { reason: "not_pro" };
  const current = await proInvite(env, user);
  if (current && current.canonical === canonical) return { reason: "current", invite: current };
  if (current) {
    const next = proChangeFrom(env, current);
    if (next > now()) return { reason: "too_soon", invite: current, next };
  }
  const taken = await env.DB.prepare(
    "SELECT 1 FROM tf_invites WHERE app = 'pro' AND canonical = ? AND state IN ('invited', 'leaving') AND user_id IS NOT ? LIMIT 1")
    .bind(canonical, user.id).first();
  return taken ? { reason: "taken" } : null;
}

function proBlockText(env: Env, from: any, block: ProBlock) {
  switch (block.reason) {
    case "not_pro":
      return notProText(from);
    case "current":
      return say(from,
        `${mask(block.invite.email)} is already your Yingxia Pro address. Look for Apple's TestFlight email there (check the spam folder too), or open the TestFlight app on that Apple account.`,
        `${mask(block.invite.email)} 已经是你的映匣 Pro 邮箱了。请在这个邮箱里找 Apple 发来的 TestFlight 邮件（也看看垃圾邮件），或者在登录这个 Apple 账号的设备上打开 TestFlight。`);
    case "too_soon":
      return say(from,
        `Your Yingxia Pro address is ${mask(block.invite.email)}, invited on ${date(block.invite.invited!)}. It can be changed once every ${changeDays(env)} days: from ${date(block.next)}.`,
        `你的映匣 Pro 邮箱是 ${mask(block.invite.email)}，${date(block.invite.invited!)} 发出邀请。每 ${changeDays(env)} 天可以换一次，${date(block.next)} 起可以更换。`);
    case "taken":
      return say(from, "This address is already used by another Pro account.", "这个邮箱已经被另一个 Pro 账号使用了。");
  }
}

const notProText = (from: any) =>
  say(from,
    "Yingxia Pro on TestFlight is for Pro members. This Telegram account has no Pro: redeem a code with /redeem <code> first. Got Pro in the app with Sign in with Apple? Add Telegram to that account in the app (Settings › Account › Add Telegram), then send /pro again. For everyone, /tf asks for a place in Yingxia Beta.",
    "映匣 Pro 的 TestFlight 只对 Pro 会员开放。这个 Telegram 账号还没有 Pro：请先用 /redeem 兑换码 兑换。如果你是在 App 里用 Apple 登录开通的 Pro，请先在 App 的「设置 › 账号 › 添加 Telegram」把这个 Telegram 加到该账户，再发送 /pro。所有人都可以用 /tf 申请映匣 Beta 的名额。");

const fullText = (env: Env, from: any, total: number, opensAt: number) =>
  say(from,
    `Today's ${total} places in Yingxia Beta are all taken. New places open every day at ${hour(env)} (UTC+8), in ${wait(from, opensAt - now())}.`,
    `今天的 ${total} 个映匣 Beta 名额已经发完了。每天 ${hour(env)}（北京时间）开放新名额，还有 ${wait(from, opensAt - now())}。`);

async function usage(env: Env, from: any, user: User, app: App) {
  if (app === "pro") {
    if (!isPro(user)) return notProText(from);
    const current = await proInvite(env, user);
    const change = current
      ? say(from,
        `\nNow: ${mask(current.email)}, invited on ${date(current.invited!)}. You can change it from ${date(current.invited! + changeDays(env) * DAY)}.`,
        `\n当前：${mask(current.email)}，${date(current.invited!)} 发出邀请，${date(current.invited! + changeDays(env) * DAY)} 起可以更换。`)
      : "";
    return say(from,
      `Pro includes Yingxia Pro on TestFlight. Send /pro with a supported email address, for example /pro name@outlook.com. You'll get a code by email to confirm it's yours. You can change your address every ${changeDays(env)} days. Each Pro account can use one address.${change}`,
      `Pro 会员可以加入映匣 Pro 的 TestFlight。发送 /pro 加上受支持的邮箱地址，例如 /pro name@outlook.com。我们会给这个邮箱发验证码，确认是你本人。每个 Pro 账号绑定一个邮箱，每 ${changeDays(env)} 天可以换一次。${change}`);
  }
  const places = await slots(env);
  const pro = isPro(user) ? say(from, "\nYou have Pro: /pro gets you Yingxia Pro instead, no place needed.", "\n你是 Pro 会员：发送 /pro 加入映匣 Pro，不占名额。") : "";
  return say(from,
    `To get a TestFlight invitation to Yingxia Beta, send /tf with a supported email address, for example /tf name@outlook.com. You'll get a code by email to confirm it's yours.\n${places.total} places open every day at ${hour(env)} (UTC+8). ${places.left} left now.${pro}`,
    `申请映匣 Beta 的 TestFlight 邀请：发送 /tf 加上受支持的邮箱地址，例如 /tf name@outlook.com。我们会给这个邮箱发验证码，确认是你本人。\n每天 ${hour(env)}（北京时间）开放 ${places.total} 个名额，现在还剩 ${places.left} 个。${pro}`);
}

// Cloudflare Email Sending; tests post the message to EMAIL_API instead.
export async function sendMail(env: Env, message: { to: string; from: string; subject: string; text: string }) {
  if (env.EMAIL_API) {
    const response = await fetch(env.EMAIL_API, { method: "POST", body: JSON.stringify(message) });
    if (!response.ok) throw new Error(`mail ${response.status}`);
    return;
  }
  await env.EMAIL!.send(message);
}

export function sixDigits() {
  return String(crypto.getRandomValues(new Uint32Array(1))[0] % 1_000_000).padStart(6, "0");
}

// Emails a code for `box` and keeps it as a pending invitation of `key`: the Telegram ID in the bot, app:<account> in
// the app (src/tfapp.ts). `letter` writes the email's text around the code. The limits are per key and per mailbox.
export type Sent = "sent" | "wait" | "too_many" | "unavailable" | "failed";
const SENT_TEXT: Record<Exclude<Sent, "sent">, [string, string]> = {
  wait: ["A code was just sent. Wait a minute before asking for another.", "刚刚已经发过验证码了，请等一分钟再重新获取。"],
  too_many: ["Too many codes today. Try again tomorrow.", "今天获取验证码的次数太多了，明天再试。"],
  unavailable: ["Codes can't be sent right now. Try again later.", "暂时无法发送验证码，请稍后再试。"],
  failed: ["The email couldn't be sent. Check the address, or try again later.", "邮件发送失败。请检查邮箱地址，或稍后再试。"],
};

export async function emailCode(env: Env, key: string, user: User, app: App, box: { email: string; canonical: string },
  letter: (code: string) => string): Promise<Sent> {
  const time = now();
  const recent = await env.DB.prepare(
    `SELECT COUNT(*) AS everyone, MAX(CASE WHEN telegram = ? THEN code_sent END) AS last,
       SUM(CASE WHEN telegram = ? THEN 1 ELSE 0 END) AS mine, SUM(CASE WHEN canonical = ? THEN 1 ELSE 0 END) AS box
     FROM tf_invites WHERE code_sent > ?`)
    .bind(key, key, box.canonical, time - DAY).first<{ everyone: number; last: number | null; mine: number | null; box: number | null }>();
  if (recent?.last && recent.last > time - CODE_GAP) return "wait";
  if ((recent?.mine ?? 0) >= CODES_PER_DAY || (recent?.box ?? 0) >= CODES_PER_DAY) return "too_many";
  if ((recent?.everyone ?? 0) >= EMAILS_PER_DAY || !(env.EMAIL || env.EMAIL_API)) return "unavailable";
  const id = "tf_" + randomText(16);
  const code = sixDigits();
  try {
    await sendMail(env, { to: box.email, from: env.TF_FROM, subject: `映匣验证码 ${code} · Yingxia code ${code}`, text: letter(code) });
  } catch (problem) {
    console.error(`tf email: ${(problem as any)?.code ?? ""} ${problem}`);
    return "failed";
  }
  await env.DB.batch([
    env.DB.prepare("UPDATE tf_invites SET state = 'replaced', code_hash = NULL WHERE telegram = ? AND state = 'pending'").bind(key),
    env.DB.prepare("INSERT INTO tf_invites (id, app, telegram, user_id, email, canonical, code_hash, code_sent, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending')")
      .bind(id, app, key, user.id, box.email, box.canonical, await sha256(id + code), time),
    ...(app === "beta"
      ? [env.DB.prepare("INSERT OR IGNORE INTO tf_telegram (telegram, app, email, canonical, bound) VALUES (?, 'beta', ?, ?, ?)").bind(key, box.email, box.canonical, time)]
      : []),
  ]);
  return "sent";
}

// /tf <address> or /pro <address>: emails a code.
async function ask(env: Env, from: any, user: User, app: App, input: string): Promise<string> {
  const command = COMMAND[app];
  const box = mailbox(env, input);
  if (box === "invalid") {
    return say(from, `That isn't an email address. Send ${command} followed by your address, for example ${command} name@icloud.com.`,
      `这不是邮箱地址。请发送 ${command} 加上你的邮箱，例如 ${command} name@icloud.com。`);
  }
  if (box === "domain") {
    const domains = invitationDomains(env);
    return say(from, `Use an email address at one of these domains: ${domains.join(", ")}.`,
      `请使用以下域名的邮箱：${domains.join("、")}。`);
  }
  const telegram = String(from.id);
  if (app === "pro") {
    const blocked = await proBlock(env, user, box.canonical);
    if (blocked) return proBlockText(env, from, blocked);
  } else {
    const held = await blocking(env, box.canonical, telegram);
    if (held) return heldText(env, from, held);
    const bound = await boundTo(env, telegram);
    if (bound && bound.canonical !== box.canonical) return otherAddressText(from, bound.email);
    const places = await slots(env);
    if (!places.left) return fullText(env, from, places.total, places.opens);
  }
  const [en, cn] = NAME[app];
  const sent = await emailCode(env, telegram, user, app, box, (code) =>
    `你的验证码是 ${code}，${CODE_MINUTES} 分钟内有效。\n请在 Telegram 里给 @${env.TELEGRAM_BOT} 发送：${command} ${code}\n` +
    `确认后，Apple 会把${cn}的 TestFlight 邀请发到这个邮箱。如果不是你本人申请的，忽略这封邮件即可。\n\n` +
    `Your code is ${code}, valid for ${CODE_MINUTES} minutes.\nSend this to @${env.TELEGRAM_BOT} on Telegram: ${command} ${code}\n` +
    `Apple will then email a TestFlight invitation to ${en} to this address. If you didn't ask for this, ignore this email.\n`);
  if (sent !== "sent") return say(from, ...SENT_TEXT[sent]);
  return say(from,
    `We emailed a 6-digit code to ${box.email}. Send ${command} followed by the code within ${CODE_MINUTES} minutes, for example ${command} 123456. (Not there? Check the spam folder.)`,
    `验证码已发到 ${box.email}。请在 ${CODE_MINUTES} 分钟内发送 ${command} 加上 6 位验证码，例如 ${command} 123456。（没收到的话看看垃圾邮件。）`);
}

// The newest pending code of `key` (as in emailCode), checked: its invitation, "none" (no code, or it ran out), or
// the tries left after a wrong one.
export async function checkCode(env: Env, key: string, code: string): Promise<Invite | "none" | { wrong: number; app: App }> {
  const row = await env.DB.prepare("SELECT * FROM tf_invites WHERE telegram = ? AND state = 'pending' ORDER BY code_sent DESC LIMIT 1")
    .bind(key).first<Invite>();
  if (!row || row.code_sent < now() - CODE_MINUTES * 60 || row.tries >= CODE_TRIES) return "none";
  if (!same(await sha256(row.id + code), row.code_hash ?? "")) {
    await env.DB.prepare("UPDATE tf_invites SET tries = tries + 1 WHERE id = ?").bind(row.id).run();
    return { wrong: CODE_TRIES - row.tries - 1, app: row.app };
  }
  return row;
}

const dropCode = (env: Env, id: string) => env.DB.prepare("UPDATE tf_invites SET state = 'replaced', code_hash = NULL WHERE id = ?").bind(id).run();

// Pro: invites the confirmed address of `row` to Yingxia Pro for `user`; the account's previous address leaves it (the
// cron retries if Apple fails). "failed": App Store Connect didn't take it, and the code still works.
export async function invitePro(env: Env, user: User, row: Invite): Promise<ProBlock | "failed" | { previous: Invite | null }> {
  const blocked = await proBlock(env, user, row.canonical);
  if (blocked) { await dropCode(env, row.id); return blocked; }
  const previous = await proInvite(env, user);
  let tester: string;
  try {
    tester = await invite(env, "pro", row.email);
  } catch (problem) {
    console.error(`tf invite: ${problem}`);
    return "failed";
  }
  await env.DB.prepare("UPDATE tf_invites SET state = 'invited', invited = ?, tester = ?, code_hash = NULL, slot_day = NULL, user_id = ? WHERE id = ?")
    .bind(now(), tester, user.id, row.id).run();
  if (previous && previous.tester !== tester) {
    await env.DB.prepare("UPDATE tf_invites SET state = 'leaving' WHERE id = ?").bind(previous.id).run();
    await removePro(env, previous.id, previous.tester);
  } else if (previous) {
    await env.DB.prepare("UPDATE tf_invites SET state = 'replaced' WHERE id = ?").bind(previous.id).run();
  }
  return { previous };
}

const notSentText = (from: any, app: App, code: string) =>
  say(from, `The invitation couldn't be sent right now. Your code still works for ${CODE_MINUTES} minutes from when it was sent: send ${COMMAND[app]} ${code} again in a little while.`,
    `暂时无法发送邀请。验证码在发出后 ${CODE_MINUTES} 分钟内仍然有效，请稍后再发送一次 ${COMMAND[app]} ${code}。`);

// <command> <code>: confirms the address and invites it. The code knows which app it was for.
async function confirm(env: Env, from: any, user: User, code: string): Promise<string> {
  const telegram = String(from.id);
  const row = await checkCode(env, telegram, code);
  if (row === "none") {
    return say(from, "No valid code. Send /tf (or /pro) with your email address to get a new one.", "没有有效的验证码。请发送 /tf（或 /pro）加上你的邮箱，重新获取。");
  }
  if ("wrong" in row) {
    const left = row.wrong;
    return left > 0
      ? say(from, `That code isn't right. ${left} ${left === 1 ? "try" : "tries"} left.`, `验证码不对，还可以试 ${left} 次。`)
      : say(from, `That code isn't right. Send ${COMMAND[row.app]} with your email address to get a new one.`, `验证码不对。请发送 ${COMMAND[row.app]} 加上你的邮箱，重新获取。`);
  }
  const app = row.app;
  const [en, cn] = NAME[app];
  let after = ["", ""];
  if (app === "pro") {
    const done = await invitePro(env, user, row);
    if (done === "failed") return notSentText(from, app, code);
    if ("reason" in done) return proBlockText(env, from, done);
    const next = date(now() + changeDays(env) * DAY);
    after = done.previous
      ? [`\n${mask(done.previous.email)} has been removed from Yingxia Pro. You can change the address again from ${next}.`,
         `\n${mask(done.previous.email)} 已从映匣 Pro 移除。${next} 起可以再次更换邮箱。`]
      : [`\nThis address stays with your Pro account; you can change it from ${next}.`, `\n这个邮箱绑定你的 Pro 账号，${next} 起可以更换。`];
  } else {
    const held = await blocking(env, row.canonical, telegram);
    if (held) { await dropCode(env, row.id); return heldText(env, from, held); }
    const bound = await boundTo(env, telegram);
    if (bound && bound.canonical !== row.canonical) { await dropCode(env, row.id); return otherAddressText(from, bound.email); }
    const day = slotDay(env);
    if (!(await takeSlot(env, day))) {
      const places = await slots(env);
      return fullText(env, from, places.total, places.opens);
    }
    let tester: string;
    try {
      tester = await invite(env, app, row.email);
    } catch (problem) {
      console.error(`tf invite: ${problem}`);
      await giveBack(env, day);
      return notSentText(from, app, code);
    }
    await env.DB.prepare("UPDATE tf_invites SET state = 'invited', invited = ?, tester = ?, code_hash = NULL, slot_day = ?, user_id = ? WHERE id = ?")
      .bind(now(), tester, day, user.id, row.id).run();
    after = ["\nPlaces are limited: every day, testers who haven't opened Yingxia Beta for 7 days are removed to make room for others.",
      "\n名额有限：每天会移除 7 天没有打开映匣 Beta 的测试者，把名额留给别人。"];
  }
  return say(from,
    `Done. Apple will email a TestFlight invitation to ${en} to ${row.email} (if the current build is still in review, once it's approved). Open it on your iPhone or iPad and install TestFlight if asked.${after[0]}`,
    `完成。Apple 会把${cn}的 TestFlight 邀请发到 ${row.email}（如果当前版本还在审核，会在审核通过后发出）。请在 iPhone 或 iPad 上打开邀请邮件，按提示安装 TestFlight。${after[1]}`);
}

async function command(env: Env, from: any, user: User, app: App, argument: string) {
  const input = argument.trim();
  if (/^\d{6}$/.test(input)) return confirm(env, from, user, input);
  if (!input) return usage(env, from, user, app);
  return ask(env, from, user, app, input);
}

// The bot's /tf: Yingxia Beta, for everyone.
export const tfCommand = (env: Env, from: any, user: User, argument: string) => command(env, from, user, "beta", argument);
// The bot's /pro: Yingxia Pro, for Pro members.
export const proCommand = (env: Env, from: any, user: User, argument: string) => command(env, from, user, "pro", argument);

// App Store Connect.
const ASC = "https://api.appstoreconnect.apple.com";

async function asc(env: Env, path: string, method = "GET", body?: unknown) {
  const time = now();
  const token = await jwtES256(env.ASC_PRIVATE_KEY!, { kid: env.ASC_KEY_ID }, { iss: env.ASC_ISSUER, iat: time, exp: time + 600, aud: "appstoreconnect-v1" });
  const response = await fetch((env.ASC_API ?? ASC) + path, {
    method,
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return { status: response.status, data: (await response.json().catch(() => ({}))) as any };
}

// Adds `email` to the app's external group; Apple emails the invitation (for a group whose build isn't approved yet,
// once it is). Answers the tester's ID.
export async function invite(env: Env, app: App, email: string): Promise<string> {
  if (!env.ASC_KEY_ID || !env.ASC_PRIVATE_KEY) throw new Error("no App Store Connect key");
  const group = app === "beta" ? env.TF_BETA_GROUP : env.TF_PRO_GROUP;
  const made = await asc(env, "/v1/betaTesters", "POST", {
    data: { type: "betaTesters", attributes: { email }, relationships: { betaGroups: { data: [{ type: "betaGroups", id: group }] } } },
  });
  if (made.status === 201) return made.data.data.id;
  if (made.status !== 409) throw new Error(`betaTesters ${made.status} ${made.data?.errors?.[0]?.detail ?? ""}`);
  // Already a tester of the team (of Yingxia, say): add them to this group and send this app's invitation.
  const found = await asc(env, `/v1/betaTesters?filter[email]=${encodeURIComponent(email)}&limit=1`);
  const id: string | undefined = found.data?.data?.[0]?.id;
  if (!id) throw new Error(`betaTesters 409, then not found (${found.status})`);
  const added = await asc(env, `/v1/betaGroups/${group}/relationships/betaTesters`, "POST", { data: [{ type: "betaTesters", id }] });
  if (added.status >= 300) throw new Error(`betaGroups add ${added.status} ${added.data?.errors?.[0]?.detail ?? ""}`);
  const sent = await asc(env, "/v1/betaTesterInvitations", "POST", {
    data: { type: "betaTesterInvitations", relationships: {
      app: { data: { type: "apps", id: app === "beta" ? env.TF_BETA_APP : env.TF_PRO_APP } },
      betaTester: { data: { type: "betaTesters", id } },
    } },
  });
  if (sent.status >= 300) console.error(`tf invitation email: ${sent.status} ${sent.data?.errors?.[0]?.detail ?? ""}`);
  return id;
}

// Takes a tester out of Yingxia Pro only (their other apps, Yingxia or Beta, stay). True once they're gone.
async function removePro(env: Env, id: string, tester: string | null) {
  if (tester) {
    const gone = await asc(env, `/v1/apps/${env.TF_PRO_APP}/relationships/betaTesters`, "DELETE", { data: [{ type: "betaTesters", id: tester }] });
    if (gone.status >= 300 && gone.status !== 404) {
      console.error(`tf pro remove ${tester}: ${gone.status} ${gone.data?.errors?.[0]?.detail ?? ""}`);
      return false;
    }
  }
  await env.DB.prepare("UPDATE tf_invites SET state = 'removed', removed = ? WHERE id = ?").bind(now(), id).run();
  return true;
}

// Cron: Yingxia Pro addresses whose account has no Pro any more (TF_PRO_GRACE_DAYS after it ended) or was deleted leave
// Yingxia Pro, and so do changed addresses Apple didn't remove the first time.
export async function prunePro(env: Env) {
  if (!env.ASC_KEY_ID || !env.ASC_PRIVATE_KEY) return;
  const until = now() - number(env.TF_PRO_GRACE_DAYS, 3) * DAY;
  await env.DB.prepare(
    `UPDATE tf_invites SET state = 'leaving' WHERE app = 'pro' AND state = 'invited'
       AND (user_id IS NULL OR user_id NOT IN (SELECT id FROM users WHERE COALESCE(pro_until, 0) > ?))`).bind(until).run();
  const rows = await env.DB.prepare("SELECT id, tester FROM tf_invites WHERE app = 'pro' AND state = 'leaving' LIMIT 50")
    .all<{ id: string; tester: string | null }>();
  for (const row of rows.results) await removePro(env, row.id, row.tester);
}

// Admin API for the daily cleanup (build/tfprune/tfdaily.py on the M5), with the admin token:
//   GET  /v1/admin/tf/invites?app=beta    invited testers: tester ID, when, and whether their account is Pro
//   POST /v1/admin/tf/removed             {testers: [ID...]}: the cleanup removed them from Beta; they may ask again later
//   GET  /v1/admin/tf/pro-accounts        Pro accounts and their last active day (the cleanup's Pro guard)
export async function tfAdmin(request: Request, env: Env, path: string): Promise<Response> {
  const url = new URL(request.url);
  if (path === "/v1/admin/tf/invites" && request.method === "GET") {
    const app = url.searchParams.get("app") === "pro" ? "pro" : "beta";
    const rows = await env.DB.prepare(
      `SELECT i.tester, i.invited, i.user_id, COALESCE(u.pro_until, 0) > ? AS pro FROM tf_invites i LEFT JOIN users u ON u.id = i.user_id
       WHERE i.app = ? AND i.state = 'invited' ORDER BY i.invited`).bind(now(), app).all();
    return json({ app, invites: rows.results });
  }
  if (path === "/v1/admin/tf/removed" && request.method === "POST") {
    const body = await parse(request);
    if (body instanceof Response) return body;
    const testers: string[] = Array.isArray(body?.testers) ? body.testers.filter((t: unknown) => typeof t === "string" && /^[A-Za-z0-9-]{1,64}$/.test(t)) : [];
    if (!testers.length || testers.length > 5000) return error(400, "bad_testers");
    const time = now();
    let changed = 0;
    for (let start = 0; start < testers.length; start += 90) {
      const part = testers.slice(start, start + 90);
      const result = await env.DB.prepare(`UPDATE tf_invites SET state = 'removed', removed = ? WHERE app = 'beta' AND state = 'invited' AND tester IN (${part.map(() => "?").join(",")})`)
        .bind(time, ...part).run();
      changed += result.meta.changes;
    }
    return json({ removed: changed });
  }
  if (path === "/v1/admin/tf/pro-accounts" && request.method === "GET") {
    const rows = await env.DB.prepare(
      "SELECT u.id, u.created, (SELECT MAX(day) FROM active_days a WHERE a.user_id = u.id) AS last FROM users u WHERE u.pro_until > ?").bind(now()).all();
    return json({ accounts: rows.results });
  }
  return error(404, "not_found");
}

// Codes nobody confirmed, a week on (kept until then for the daily limits).
export const cleanInvites = (env: Env) =>
  env.DB.prepare("DELETE FROM tf_invites WHERE state IN ('pending', 'replaced') AND code_sent < ?").bind(now() - 7 * DAY).run();
