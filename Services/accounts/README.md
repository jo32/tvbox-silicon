# Yingxia accounts

Worker `yingxia-accounts` at `https://yingxia-accounts.getmegaportal.com`, with its own D1 database `yingxia-accounts`.
It does five things:

- **Sign-in.** Sign in with Apple, where the build has the entitlement, and Telegram through a bot, which works on
  every device; Apple TV shows a QR code. One person can add both.
- **Feedback that counts.** Feedback sent from Settings › Send Feedback while signed in counts for the person. So does
  feedback the same install sent in the 30 days before it signed in, and `/feedback` sent in the Telegram group (the
  bot passes it on, keyed by Telegram user ID). GitHub decides whether a message was **adopted** (labeled `fixed` or
  `adopted`: closing alone isn't enough), just closed, or declined (closed as not planned, or labeled `duplicate`,
  `invalid`, `wontfix` or `spam`). `REWARD_DAYS` > 0 also gives that many Pro days for each adopted message, once per
  issue.
- **Points**, which reward feedback and code that get used far more than volume (`src/points.ts`):

  | For | Points | Limits |
  |---|---|---|
  | each day the app is open, signed in | `POINTS_DAILY` (1) | once a day per account; each device gives its day to one account |
  | each feedback message | `POINTS_SENT` (1) | 3 a day; none for duplicates or declined ones |
  | each reported bug that's fixed | `POINTS_FIXED` (50) | only by the `fixed` label; once per issue |
  | each suggested idea that's adopted | `POINTS_ADOPTED` (100) | only by the `adopted` label (it wins over `fixed`); once per issue |
  | each merged pull request | `POINTS_PR` (500) | see below |

  A merged pull request counts for the account its description names on a line `Yingxia account: <ID>` (the ID is
  in Settings › Account; `.github/pull_request_template.md` asks for it), or the person's Telegram `@username`, or
  the email of their Sign in with Apple. Once a GitHub user's claim has matched, their later pull requests count for
  the same account without it. Never counted: pull requests by `PR_EXCLUDE` (the owner) and bots, ones labeled
  `no-points`, claims inside HTML comments, and claims that fit more than one account. The admin can hand a pull
  request to someone, take it out, or add and take away points (below). Days start at midnight UTC+8. The total is
  counted again from these rows each time, never kept as a running number.
- **Pro.** Pro comes from redeem codes made by the admin pages, or bought in the Telegram bot with Telegram Stars
  (`/buy`, a lifetime code per payment; see "Selling Pro" below). People redeem them in the app (Settings › Account) or
  with the Telegram bot (`/redeem CODE`). Pro also comes from rewards, or from the admin by hand. The app keeps an
  Ed25519-signed entitlement, so Pro also works offline. TestFlight, direct Mac downloads, and sideloaded builds
  show Pro status and support in-app code redemption.
- **An admin API** for the admin pages, described below.

The app's side is `Sources/TVCore/Account.swift`, `App/AccountStore.swift` and `App/AccountView.swift`.

It reads (never writes) the error-reports database `yingxia-reports`, whose `feedback` table ties issue numbers to
installs. That table keeps rows for 30 days only, so a job every 15 minutes copies the rows of signed-in installs
here and asks GitHub what became of their issues.

## Setup (once)

From this folder, with `W=../../website/node_modules/.bin/wrangler`:

1. `$W d1 create yingxia-accounts`. Put its id in `wrangler.jsonc`, then run
   `$W d1 execute yingxia-accounts --remote --file schema.sql`.
2. The bot is the Yingxia group helper, [@yingxia_sup_bot](https://t.me/yingxia_sup_bot) (`TELEGRAM_BOT` in
   `wrangler.jsonc`). Its Worker, `yx-tg` (repository jo32/yx-tg), keeps Telegram's webhook and the bot's token. In
   private chats it passes `/start <code>`, `/redeem` and `/me` to `/v1/telegram/webhook` here through a service
   binding and sends the `{text}` this Worker answers. This Worker never calls Telegram.
3. Add the secrets:
   - `$W secret put TELEGRAM_WEBHOOK_SECRET`: a random string, e.g. `openssl rand -hex 24`. yx-tg sends it; set the
     same value there as `ACCOUNTS_SECRET`.
   - `$W secret put ADMIN_TOKEN`: a long random string the admin pages send.
   - `$W secret put ENTITLEMENT_KEY < ~/.config/yingxia/accounts-entitlement.key`: on the M5. Its public half is
     `ProEntitlement.publicKey` in `Sources/TVCore/Account.swift`. If you replace the key, change both.
   - `$W secret put GITHUB_TOKEN`: read access to the issues of jo32/tvbox-silicon is enough. The error-reports token
     works too.
   - Optional: `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY`, a Sign in with Apple key (.p8) from the developer site. With
     them, deleting an account also revokes the person's Apple sign-in, as App Review asks.
4. `$W deploy`
5. `curl https://yingxia-accounts.getmegaportal.com/v1/health` should show `true` for everything you set.

Sign in with Apple also needs the capability on the App IDs `com.jo32.yingxia.ios`, `.tv`, `.macos`, `.ios.beta` and `.ios.pro` (all in `APPLE_AUDIENCES`), and
regenerated profiles. After that:
- TestFlight: `APPLE_SIGN_IN=1 Scripts/testflight-upload.sh <build>`.
- The Mac release: `Scripts/package-mac-release.sh` turns it on by itself when the Developer ID profile has it.
- Debug builds: pass `ICLOUD_ENTITLEMENTS=Config/AppleSignIn.entitlements APPLE_SIGN_IN=YES`.

Until then the app only offers Telegram. Sideloaded builds are re-signed with someone else's profile, so they always
offer Telegram only.

## TestFlight invitations (/tf, /pro)

Yingxia's own TestFlight is full, so two copies of the app take new testers by email invitation (src/tf.ts):

- **Yingxia Beta** (app 6838344462): `TF_DAILY` places (100) open every day at `TF_OPEN_HOUR` (20:00, UTC+8). Unused
  places don't carry over. `GET /v1/tf/slots` (public, CORS `*`) answers `{day, total, used, left, opens}` for the
  website; the bot announces them in the group.
- **Yingxia Pro** (app 6838347717), with `/pro`: anyone with Pro, no daily limit. One address per Pro account at a
  time; it can be changed `TF_PRO_CHANGE_DAYS` (90) after it was invited, and the old address then leaves Yingxia Pro
  (only that app). `TF_PRO_GRACE_DAYS` (3) after Pro ends, or once the account is deleted, the 15-minute cron removes
  the address from Yingxia Pro. Redeeming a code in the bot points to `/pro`. Yingxia Pro is never cleaned up for
  not using it.
- **Yingxia** (the original, full at 10,000): nothing removes its testers any more.

In a private chat with the bot, `/tf name@icloud.com` (or `/pro ...`) emails a 6-digit code (30 minutes, 5 tries);
`/tf 123456` (or `/pro 123456`) confirms it, takes a place (Beta) and has App Store Connect add the address to the app's
external group, which makes Apple send the invitation. Accepted domains are in `TF_DOMAINS`, including Microsoft
personal email (outlook.com, live.com, hotmail.com and msn.com). Beta: one invitation per mailbox
(+tags, Gmail dots and me.com/mac.com folded together) and per Telegram account, and a Telegram account uses one address only:
the first one it asks a code for (table `tf_telegram`); it can get new codes for that one, never for another. A code needs a minute
after the last one, at most 5 a day per person and per mailbox, 1,000 a day in all.

The daily cleanup on the M5 (`build/tfprune/tfdaily.py`) removes Yingxia Beta testers who haven't used it for 7 days and
reports them (`POST /v1/admin/tf/removed`, Beta rows only); they may ask again after `TF_AGAIN_DAYS` (7). Admin routes, with the admin token:

- `GET /v1/admin/tf/invites?app=beta|pro`: invited testers (`tester` is the App Store Connect betaTester ID).
- `POST /v1/admin/tf/removed` `{testers: [id, ...]}`: the cleanup removed them.
- `GET /v1/admin/tf/pro-accounts`: Pro accounts and their last active day.

Setup:

1. Cloudflare dashboard › Compute › Email Service › Email Sending › Onboard Domain: `getmegaportal.com` (the codes
   come from `TF_FROM`, yingxia@getmegaportal.com). Email Sending needs the Workers Paid plan.
2. An App Store Connect API key with the App Manager role (on the M5: key 8FL38XXYFU):
   `$W secret put ASC_KEY_ID` and `$W secret put ASC_PRIVATE_KEY < ~/.appstoreconnect/private_keys/AuthKey_<id>.p8`.
3. `$W d1 execute yingxia-accounts --remote --file schema.sql` (adds `tf_slots` and `tf_invites`), then deploy.

## Admin API

Every call sends `Authorization: Bearer <ADMIN_TOKEN>`. Browsers may call it from the origins in `ADMIN_ORIGINS`
(comma-separated, in `wrangler.jsonc`). Times are Unix seconds unless a name says otherwise. Errors look like
`{"error": "...", "message": "..."}`.

| Call | Body or query | Answer |
|---|---|---|
| `POST /v1/admin/codes` | `{count, days, maxUses, expires, batch, note}`. Or `{codes: ["MY-CODE", ...], ...}` to choose the codes. `days: null` = lifetime. `maxUses` defaults to 1. At most 500 per call. | `201 {batch, days, maxUses, expires, codes: [{id, code, hint}]}`. **This is the only time the codes are shown.** Only their hashes are kept. |
| `GET /v1/admin/codes` | `?batch=&limit=50&offset=0` | `{codes: [{id, hint, batch, note, days, maxUses, used, created, expires, revoked}]}` |
| `GET /v1/admin/codes/<id>` | | the code plus `redemptions: [{user, name, via, at (ms)}]` |
| `POST /v1/admin/codes/revoke` | `{ids: [...]}` and/or `{batch}` | `{revoked: n}` |
| `GET /v1/admin/batches` | | `{batches: [{batch, codes, used, uses, revoked, created, days}]}` |
| `GET /v1/admin/users` | `?q=` (ID, name, email, @username, Telegram ID or install ID), `&pro=1`, `&sort=adopted`, `&limit&offset` | `{users: [{id, name, created, proUntil, identities, sent, adopted}]}` |
| `GET /v1/admin/users/<id>` | | `{id, name, proUntil, lifetime, identities, feedback, grants, installs}` |
| `POST /v1/admin/users/<id>/pro` | `{days: 30}` adds days, `{days: null}` = lifetime, `{until: 0}` ends Pro, `{until: t}` sets the end. Optional `note`. | the person, as above |
| `DELETE /v1/admin/users/<id>` | | `{deleted}` |
| `POST /v1/admin/users/<id>/points` | `{points: n, note}`; negative takes away | the person, as above, with `points` and `adjustments` |
| `POST /v1/admin/users/<id>/merge` | `{from: "u_…"}`: moves that account into `<id>` and deletes it (see below) | the person, as above, plus `merged` (the deleted ID) |
| `GET /v1/admin/pull-requests` | `?unmatched=1` (nobody's yet), `&limit&offset` | `{pullRequests: [{number, author, title, merged, claim, user, name, how, excluded}]}` |
| `POST /v1/admin/pull-requests/<n>` | `{user: "u_…"}` (also remembers its author), `{user: null}`, `{excluded: true}`, or `{auto: true}` to match by its description again | the pull request |
| `GET /v1/admin/purchases` | `?limit=50&offset=0` | `{purchases: [{charge, telegram, product, stars, codeId, hint, used, created, refunded}], sold, stars}` (sold and stars leave out refunds) |
| `GET /v1/admin/stats` | | `{users, pro, newThisWeek, codes, redeemed, feedback, adopted, pullRequests, pullRequestsUnmatched, activeToday}` |

Merging accounts (`src/merge.ts`): the bot's `/redeem`, `/me`, `/tf` and `/pro` make an account for any Telegram user
it hasn't seen, so someone who used the bot before signing in to the app with Apple has two. When they add Telegram
in the app (Settings › Account › Add Telegram), the bot-made account is merged into the signed-in one: sign-ins and
sessions, Pro (the later end is kept; grants move), points (feedback, days, admin points, pull requests and GitHub
logins), Yingxia Pro TestFlight invitations and the Supporters opt-out. When both have a Yingxia Pro address, the newer
stays and the older leaves Yingxia Pro with the next cron run. The merge is refused, and the bot tells the person to contact
an admin of the Yingxia Telegram group, when the other account also has Apple, or when both have Pro from different
grants. The admin merge above does the same merge without those refusals: find the two IDs with `GET
/v1/admin/users?q=<Telegram ID or @username>`, and add Pro days by hand if both Pro times should count.

Codes are case-insensitive and ignore spaces and dashes. O reads as 0, and I and L read as 1. Generated codes look
like `7KQ2-M9XD-4TRB-WN3H`.

Example:

```sh
curl -X POST https://yingxia-accounts.getmegaportal.com/v1/admin/codes \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d '{"count": 10, "days": 30, "batch": "2026-11 giveaway"}'
```

## The app's API

- `POST /v1/auth/apple`: `{identityToken, authorizationCode, name, install, platform}` → `{token, account}`.
- `POST /v1/auth/telegram`: `{install, platform}` → `{code, url, expires}`.
- `POST /v1/auth/telegram/poll`: `{code}` → 202 while waiting, then `{token, account}`.
- `GET /v1/me` → the account. `DELETE /v1/me` deletes it.
- `POST /v1/me/day`: the app is open today → `{counted, account}`. The app sends it once a day when it becomes active.
- `POST /v1/me/redeem`: `{code}` → `{days, account}`. On a 404 or 409 the reason is `not_found`, `revoked`,
  `expired`, `used_up` or `already_redeemed`.
- `GET /v1/me/testflight` → `{pro, invite: {email, invited, changeFrom} | null, pending: {email, expires} | null,
  changeDays, domains}`: Settings › Account › Join Yingxia Pro on TestFlight (`src/tfapp.ts`).
- `POST /v1/me/testflight/email`: `{email}` → `{sent, expires, testflight}`; a 6-digit code is emailed.
- `POST /v1/me/testflight/confirm`: `{code}` → `{invited, previous, testflight}`; App Store Connect invites the address.
  These follow `/pro`'s rules (the core is shared in `src/tf.ts`): `TF_DOMAINS`, one address per Pro account, changeable
  `TF_PRO_CHANGE_DAYS` after it was invited, the same code limits. Refusals are `{error}`: `invalid`, `domain`,
  `not_pro`, `current`, `too_soon` (with `changeFrom`), `taken`, `wait`, `too_many`, `unavailable`, `failed`, `none`,
  `wrong` (with `left`), `tries`, `not_sent`. Their rows in `tf_invites` have `telegram = 'app:<account ID>'`.
- `POST /v1/sign-out`.

Every one of these needs `Authorization: Bearer <session token>`, except starting a sign-in.

## Test

`test/run.sh` runs the Worker on `wrangler dev` against a throwaway local D1, with stand-ins for Apple, Telegram,
GitHub, App Store Connect, ifdian and the mail sender, and checks about 200 cases end to end.

## Selling Pro (Telegram Stars)

The bot (jo32/yx-tg, `src/store.ts`) sells lifetime Pro for Telegram Stars: `/buy` sends an invoice for its
`PRO_STARS`, Telegram takes the payment, and the bot passes it to `POST /v1/telegram/purchase` (behind
`TELEGRAM_WEBHOOK_SECRET`). `src/store.ts` here makes one lifetime code per payment (batch `telegram-stars`), even if the
same payment comes twice, and keeps it in `purchases` with the code itself so `/paysupport` (`POST
/v1/telegram/paysupport`) can show it again. `STORE_SUPPORT` (e.g. `@name`) is who `/paysupport` tells buyers to write
to. A refund is the bot's `POST /refund {charge}`: it gives the Stars back, then `POST /v1/telegram/refund` marks the
purchase refunded and revokes the code. Pro already redeemed from that code stays; the answer's `redeemedBy` lists
those accounts, and `POST /v1/admin/users/<id>/pro {until: 0}` ends it.

### ifdian (爱发电)

Pro is also sold on ifdian. The buyer sends `/afdian <order number>` (or just the number) to the bot in a private
chat, and the bot passes it to `POST /v1/telegram/afdian {from, order}`. `src/afdian.ts` asks ifdian's API about the
order (`query-order`, signed with `AFDIAN_USER_ID` and the `AFDIAN_TOKEN` secret, from https://afdian.com/dashboard/dev)
and, when it is paid (`status` 2) and its `plan_id` is in `AFDIAN_PLANS`, makes one lifetime code per item bought
(batch `afdian`). They are kept in `purchases` as product `afdian-lifetime`, charge `afdian:<order>` (more codes:
`afdian:<order>:2`, ...), so each order is claimed once, by one Telegram account; asking again shows the same codes.
ifdian's webhook isn't used (it isn't signed). Without `AFDIAN_TOKEN`, `/afdian` says it isn't open yet.

```sh
wrangler secret put AFDIAN_TOKEN < ~/.config/yingxia/afdian-token
```

Buyers without Telegram or the app claim on the website instead (the Pro card's Claim Pro, `src/proweb.ts`): `POST
/v1/pro/web/claim {order}` makes the order's codes the same way (owner `web:<account>` in `purchases`) and redeems the
first for a new Yingxia account of the order's own, with no sign-in; the order number is its key. More codes are shown
as gifts. `POST /v1/pro/web/invite {order, email}` then invites the address to Yingxia Pro right away (no emailed
code: the paid order proves it), with the app's rules otherwise (one address, changeable every `TF_PRO_CHANGE_DAYS`).
Any address that gets mail is taken: not on the `disposable-email-domains` list (npm, so run `npm ci` here before
`wrangler deploy`) and with mail servers in DNS (DNS-over-HTTPS, `DNS_API`). Only `TF_WEB_ORIGINS` may call them from a
browser. An order claimed in the bot stays the bot's, and the other way round.

Someone already signed in to the app (an older TestFlight user, say) brings the order into their own account: Settings ›
Account › the redeem field takes the order number as well as a code (`POST /v1/me/afdian {order}`, `attachOrder` in
`src/proweb.ts`). It claims the order if nobody has, then merges the order's website account into the signed-in one
(`mergeAccounts`: Pro, grants and the Yingxia Pro address move, and the order's `web:` ownership follows). The other
codes of an order of several items come back as `gifts`. An order of a Telegram account, or one already attached to another
signed-in account, answers `telegram` or `taken`.
