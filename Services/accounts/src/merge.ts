// Merging two accounts of one person: `from` (B) goes into `into` (A), and B is deleted.
// Why: the bot's /redeem, /me, /tf and /pro make an account for any Telegram user they haven't seen. Someone who used
// the bot first and signed in to the app with Apple then has two accounts, and adding Telegram to the Apple one
// (Settings › Account) found the Telegram identity taken. Now that link moves B into A instead (linkTelegram), unless
// B is a real account of its own (it has Apple too, or Pro from other grants than A's): an admin decides those, with
// POST /v1/admin/users/<A>/merge {from: B}, which merges without these rules.
//
// What moves (every table that names an account):
//   identities, sessions, installs, telegram_logins (user_id, link_user)       sign-ins
//   users.pro_until = the later end, grants (a grant both have stays once)     Pro
//   feedback_issues, active_days (a day both have counts once), install_days,  points
//   point_adjustments, pull_requests, github_logins
//   tf_invites (user_id): both with a Yingxia Pro address keep the newer one   TestFlight
//   supporters_hidden: hidden if either asked
// Keyed by the Telegram ID, so they follow the identity with nothing to move: purchases, tf_telegram, the bot's own
// /tf and /pro codes (tf_invites.telegram). codes has no account column (its redeemers are grants), nor has marks.

import { isPro } from "./pro";
import { addIdentity, Identity, User } from "./session";
import { Env } from "./util";

export type MergeRefusal = "apple" | "pro";

// Why `from` must not be merged into `into` without an admin, or null.
export async function mergeRefusal(env: Env, into: User, from: User): Promise<MergeRefusal | null> {
  const apple = await env.DB.prepare("SELECT 1 FROM identities WHERE user_id = ? AND provider = 'apple' LIMIT 1").bind(from.id).first();
  if (apple) return "apple";
  if (isPro(into) && isPro(from)) {
    // Both Pro: fine only when B's Pro came from grants A has too (the same code redeemed twice); the later end is
    // kept, so two separate Pro times would lose one.
    const other = await env.DB.prepare(
      "SELECT 1 FROM grants b WHERE b.user_id = ? AND NOT EXISTS (SELECT 1 FROM grants a WHERE a.user_id = ? AND a.kind = b.kind AND a.ref = b.ref) LIMIT 1",
    ).bind(from.id, into.id).first();
    if (other) return "pro";
  }
  return null;
}

// Moves everything of `from` into `into` and deletes `from`, in one transaction.
export async function mergeAccounts(env: Env, into: string, from: string) {
  if (into === from) throw new Error("the same account");
  const db = env.DB;
  // Yingxia Pro: one address per account. With one on each side, the newer stays (its 90-day change date then holds,
  // so a merge never brings a change forward); the older leaves Yingxia Pro through the cron (prunePro), unless it is
  // the same mailbox or tester.
  const pro = await db.prepare(
    "SELECT id, tester, canonical, invited FROM tf_invites WHERE app = 'pro' AND state = 'invited' AND user_id IN (?, ?) ORDER BY invited DESC",
  ).bind(into, from).all<{ id: string; tester: string | null; canonical: string; invited: number }>();
  const [kept, ...older] = pro.results;
  const move = (table: string, column = "user_id") => db.prepare(`UPDATE ${table} SET ${column} = ?1 WHERE ${column} = ?2`).bind(into, from);
  await db.batch([
    ...older.map((row) => db.prepare("UPDATE tf_invites SET state = ? WHERE id = ? AND state = 'invited'")
      .bind(row.canonical === kept.canonical || (row.tester && row.tester === kept.tester) ? "replaced" : "leaving", row.id)),
    db.prepare(
      `UPDATE users SET pro_until = (SELECT NULLIF(MAX(COALESCE(pro_until, 0)), 0) FROM users WHERE id IN (?1, ?2)),
         created = (SELECT MIN(created) FROM users WHERE id IN (?1, ?2)),
         name = CASE WHEN name = '' THEN (SELECT name FROM users WHERE id = ?2) ELSE name END
       WHERE id = ?1`).bind(into, from),
    move("identities"),
    db.prepare("UPDATE OR IGNORE grants SET user_id = ?1 WHERE user_id = ?2").bind(into, from),
    // A grant both had stays under a name that leads nowhere, as erase() does: a code's uses are counted from grants.
    db.prepare("UPDATE grants SET user_id = 'merged:' || user_id WHERE user_id = ?").bind(from),
    move("feedback_issues"),
    db.prepare("UPDATE OR IGNORE active_days SET user_id = ?1 WHERE user_id = ?2").bind(into, from),
    db.prepare("DELETE FROM active_days WHERE user_id = ?").bind(from),
    move("install_days"),
    move("point_adjustments"),
    move("pull_requests"),
    move("github_logins"),
    db.prepare("INSERT OR IGNORE INTO supporters_hidden (user_id, at) SELECT ?1, at FROM supporters_hidden WHERE user_id = ?2").bind(into, from),
    db.prepare("DELETE FROM supporters_hidden WHERE user_id = ?").bind(from),
    move("tf_invites"),
    // A website claim (src/proweb.ts) is kept under "web:<account>": it follows the account it was attached to (attachOrder).
    db.prepare("UPDATE purchases SET telegram = 'web:' || ?1 WHERE telegram = 'web:' || ?2").bind(into, from),
    db.prepare("UPDATE tf_invites SET telegram = 'web:' || ?1 WHERE telegram = 'web:' || ?2").bind(into, from),
    move("telegram_logins"),
    move("telegram_logins", "link_user"),
    move("sessions"),
    move("installs"),
    db.prepare("DELETE FROM users WHERE id = ?").bind(from),
  ]);
}

// Settings › Account › Add Telegram: the Telegram identity joins `user`'s account. When another account has it (one
// the bot made), that account is merged in, unless mergeRefusal says an admin must decide.
export async function linkTelegram(env: Env, user: User, identity: Identity): Promise<"added" | "merged" | "refused"> {
  if (await addIdentity(env, user, identity)) return "added";
  const owner = await env.DB.prepare("SELECT u.* FROM identities i JOIN users u ON u.id = i.user_id WHERE i.provider = ? AND i.subject = ?")
    .bind(identity.provider, identity.subject).first<User>();
  if (!owner || (await mergeRefusal(env, user, owner))) return "refused";
  await mergeAccounts(env, user.id, owner.id);
  return "merged";
}
