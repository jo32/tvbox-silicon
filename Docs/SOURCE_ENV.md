# Drive sign-ins and Source Variables (`ENV`)

Python and JavaScript sources read the viewer's cloud-drive sign-ins, and values the viewer gives them, through
`ENV`, the same way drpy-node sources do. A drive's sign-in reaches a subscription's sources only after the viewer
allows it, and the answer is remembered per subscription and can be revoked. JAR sources don't use `ENV`; they get
sign-ins as before (see [Cloud drive accounts](DEVELOPMENT.md#cloud-drive-accounts-mac)), with one exception: a
subscription explicitly granted `uc_tv_token` / `quark_tv_token` also gets that OAuth JSON seeded into its plugin
profile's `external/TVBox/uc_token.txt` (or `quark_token.txt`), so original-quality sources don't need a separate
QR sign-in in their Config Center.

## For source authors

### Reading a value

Python (`base.spider`):

```python
cookie = self.env.get('quark_cookie')            # '' when there is none to give
token = self.env.get('my_site_token', 'none')    # your default when there is none
```

`self.cloudDrive` (fields `quarkCookie`, `quarkServiceTicket`, `ucCookie`, `ucToken`, `token`, `baiduCookie`,
`pan115Cookie`, `tianyiToken`, `pan123Token`, `yun139Authorization`) reads the same keys under the same rules.

JavaScript (drpy and plain JS spiders, CatPaw bundles):

```js
const cookie = ENV.get('quark_cookie');
const token = ENV.get('my_site_token', 'none');
```

### Drive keys

The names are drpy-node's where it has one, so its sources run unchanged.

| Key | Drive | A source may renew it |
| --- | --- | --- |
| `quark_cookie` | Quark | yes, same `__pus` |
| `quark_service_ticket` | Quark | no |
| `uc_cookie` | UC | yes, same `__pus` |
| `uc_token` | UC | no |
| `ali_token` | Aliyun Drive (refresh token) | no |
| `baidu_cookie` | Baidu Netdisk | yes, same `BDUSS` |
| `pan115_cookie` | 115 Cloud | yes, same `UID` |
| `tianyi_token` | Tianyi Cloud | no |
| `pan123_token` | 123pan | no |
| `yun139_authorization` | China Mobile Cloud | no |
| `uc_tv_token` | UC TV sign-in (OAuth JSON) | no |
| `quark_tv_token` | Quark TV sign-in (OAuth JSON) | no |

### The viewer's Yingxia account

A source can also ask who is watching, in Yingxia's terms. These keys are read-only and come under a question of
their own ("Allow “<subscription>” to See Your Yingxia Account?"), with the same rules as a drive: `''` until the
viewer allows it, then a restart and one retry; never asked while the viewer is signed out.

| Key | Value |
| --- | --- |
| `yingxia_tier` | `pro`, `core` or `normal` (signed in, neither) |
| `yingxia_points` | the account's points, e.g. `1234` |
| `yingxia_telegram_id` | the numeric Telegram user ID, when Telegram is linked |
| `yingxia_skus` | the Pro bought, comma-separated SKU IDs, oldest first: `ifdian-pro-1` (ifdian "Yingxia Pro"), `ifdian-pro-2` (ifdian "Yingxia Pro" 2 号库存), `telegram-stars` (Telegram Stars in the bot), `ifdian` (an ifdian order whose item isn't known) |

```python
if self.env.get('yingxia_tier') in ('pro', 'core'):
    ...
```

```js
const skus = ENV.get('yingxia_skus').split(',').filter(Boolean);   // [] when none, or not allowed
```

- "Bought" covers a purchase made from the viewer's Telegram account, claimed on the website for their account, or a
  bought code they redeemed (a gift too). Refunded ones don't count. A Pro code from a giveaway or the developer gives
  `pro` with no SKU.
- Builds that don't offer Pro (App Store) give `core` or `normal` and no SKUs.
- `ENV.set` on these keys does nothing, and a Source Variable can't use these names.
- The values are what the app knows and a modified app can say anything: use them to tailor what a source shows,
  not as proof of payment.

### What a read returns

- The sign-in, when the viewer allowed that drive for the source's subscription, or the viewer's own value when they
  set one under that key (Source Variables, below).
- Otherwise `''` (or your default): Yingxia has no sign-in for that drive, the viewer refused, or hasn't answered yet.

The first time a source reads a drive key the viewer hasn't answered for, that call runs to the end with the empty
value. Then Yingxia asks the viewer, once for the whole subscription. If they allow it, Yingxia restarts the source
(so `init()` runs again) and repeats the call once with the sign-in. CatPaw bundles get the retry but not the
restart. A drive Yingxia holds no sign-in for is never asked about. So:

- Read the key where you need it; `init()` works too.
- Don't keep an empty answer somewhere that outlives the spider (a file, `local`), or the retry still sees nothing.
- When the value is empty, fail with a clear message ("Sign in to Quark in Settings › Cloud Drive Accounts and allow
  this subscription") instead of calling the drive without a cookie.
- Read only the keys you need: each drive read can be a question to the viewer.

### Renewing a sign-in

`ENV.set('quark_cookie', renewed)` (`self.env.set(...)` in Python) hands a refreshed cookie back. Yingxia keeps it only
when the drive is allowed for the subscription, the key can be renewed (table above), and the new cookie names the
same account as the one Yingxia holds. Anything else is dropped with a warning in the app's log. `ENV.get` returns the
old value until the next call.

### Original-quality TV tokens

`uc_tv_token` and `quark_tv_token` are the OAuth JSON that the drives' TV apps use, kept in their own Keychain item
(`drive-tv-sign-ins`) rather than in the plugin accounts file. They are read-only (`ENV.set` cannot renew them), never
included in subscription exports, and sent only to subscriptions the viewer explicitly allowed. An allowed
subscription's JAR sources also find the OAuth JSON in `external/TVBox/uc_token.txt` (or `quark_token.txt`), written as
the plugin starts, unless the plugin has a newer sign-in of its own there. CatPawOpen bundles don't get a file. Both
sides share one `device_id`; because the partner rotates `refresh_token` on every refresh, the app takes over the
plugin's newer refresh, and hands on its own when the plugin next starts. Taking the permission back removes the app's
token from the plugin's profile. One JAR has one profile, so subscriptions that list the same JAR share what it holds.

### Your own keys

Any other name is the source's own storage, kept with its profile like `local`:

```js
ENV.set('my_site_token', token);   // ENV.get('my_site_token') on later calls
ENV.delete('my_site_token');
```

If the viewer set a Source Variable under the same name, `ENV.get` returns theirs. To let viewers supply a site's
cookie, tell them the key to add (for example `bili_cookie`) in Source Variables.

### Cookies from the viewer

Viewers can also give a site's cookies without the source reading anything: Source Variables › Cookies. Yingxia adds
them to every request a Python or JavaScript source sends to that site or its subdomains (`req`/`fetch` in JS,
`self.fetch`/`self.post`, `self.net` and plain `requests` in Python), in place of a cookie of the same name the request
sets itself; the request's other cookies stay. So a source that sends a guest or placeholder cookie gets the viewer's
signed-in one instead. `ENV` doesn't show them. Not covered: CatPaw bundles, JAR sources, and Python requests made with
`urllib` or another HTTP library.

### Music extensions

An imported music extension (Listenify / XPTV format) belongs to no subscription, so the answers above don't cover
it. It gets nothing until the viewer allows that extension: the first time it reads an `ENV` key the viewer has a
value for, or requests a site they kept cookies for, Yingxia asks "Allow “<extension>” to Use Your Source Variables
and Cookies?" and, after Allow, runs the call again. Once allowed, `ENV.get` returns the viewer's values for All
Subscriptions (never one subscription's own, never the `yingxia_*` keys, never a drive sign-in), and Yingxia adds the
viewer's cookies for All Subscriptions to the extension's requests (`$fetch`, `req`) to their own site and its
subdomains, over the request's own cookie of the same name. The extension can't read the cookies. Other keys are its
own storage, as for sources. Not covered: musicdl (Python) extensions.

### Testing

- The CLI (`yingxia run`, `yingxia check`) has `ENV`, but holds no sign-ins and no Source Variables: drive keys
  always read `''`. Your own keys work as they do in the app.
- To test the path that needs a sign-in, run the source in the app with `yingxia serve` (it shows the question
  the first time), or add the value as a Source Variable for that subscription.

## For viewers

- **The question.** "Allow “<subscription>” to Use Your Quark Sign-In?" (允许“…”使用你的夸克登录信息吗？), with
  Allow and Don't Allow. The answer covers every source in that subscription. Closing it without answering asks again
  next time. It appears only for drives you signed in to under Settings › Cloud Drive Accounts.
- **Changing an answer.** Settings › Cloud Drive Accounts › Subscription Access lists each subscription with Revoke.
  Or open Source Variables, pick the subscription, and set each drive under Drive Access to Allow, Don't Allow or
  Ask First.
- **Source Variables** (插件源变量) is on the Sources page next to Arrange Subscriptions, and appears once a
  subscription has Python or JavaScript sources; Settings search finds it too. Add Variable takes a name (letters,
  digits, `_`, `-`, `.`, up to 64) and a value, for one subscription or All Subscriptions. Values are kept in the
  Keychain. When the same name has several values, the subscription's own wins, then the all-subscriptions value, then
  the drive sign-in.
- **Cookies** (Source Variables › Cookies, and the same group on each subscription's page): Add Cookies takes a site
  (an address or domain; `www.` is dropped, and subdomains are included) and one or many cookies pasted at once:
  `name=value` pairs split by `;` or new lines, a `Cookie:` header, `Set-Cookie` lines, a Netscape cookies.txt file, or
  a browser extension's JSON export (Cookie-Editor, EditThisCookie). A line can start with its own site
  (`example.com a=1; b=2`), and cookies.txt and JSON exports bring theirs. Every paste is merged: a saved cookie of the
  same site and name takes the new value, the others stay. A site's page lists its cookies by name (values masked);
  each opens to edit or delete, and Delete All Cookies clears the site. A subscription's own cookie replaces the same
  one for all subscriptions. Kept in the Keychain.
- **Music extensions** ask on their own (see [Music extensions](#music-extensions)); the answer is on the extension's
  page under Source Variables and Cookies (Allow, Don't Allow or Ask First), kept per extension, and forgotten when
  the extension is removed. Apple TV doesn't ask (it has no extension page).
- Yingxia's own sources (the recommended music channels included) and JAR sources don't read these answers or
  values.

## How it works (app code)

- `Sources/TVCore/DriveAccess.swift`: the keys (`DriveAccess.keys`), the answers (UserDefaults `driveAccessGrants`,
  one `DriveGrant` per subscription address), `begin` / `finish`, and `DriveAccessPrompt`, which queues the questions
  (shown by `App/RootView.swift`; one at a time, given up after 120 s; never asked in tests or the CLI).
- `Catalog.perform` (`Sources/TVCore/Catalog.swift`) wraps each call of a Python or JavaScript source from a
  subscription (`DriveAccess.applies(to:)`): `begin` collects the allowed sign-ins and Source Variables, the host gets
  them as the call's `drives`, its answer reports `driveRequests` (drive keys read without a value) and `driveUpdates`
  (keys set), `finish` keeps renewals and asks, then `restartForDrives` and one retry follow an Allow.
- The hosts: `Runtime/PythonHost/base/spider.py` (`Env`, `_CloudDrive`) with `host.py`,
  `Sources/TVCore/ScriptAssets/tvbox/prelude.js` (QuickJS), `Runtime/ScriptHost/host.mjs` (Mac Node, drpy and CatPaw)
  and `Runtime/NodeHost/worker.mjs` (CatPaw in the device apps). **The key list is copied in all four and in
  `DriveAccess.keys`**: a new key goes into every one, plus `CloudDriveAccounts` and this page.
- The Yingxia account is `DriveKind.yingxia`: its keys (`DriveKey(member:)`) read `YingxiaMember.current`, which
  `App/AccountStore.swift` (`publishMember`) keeps from the signed-in account; `finish` asks about it apart from the
  drives (`DriveAccessRequest.isAccount`), and `begin` never lets a Source Variable replace it. The server side is
  yingxia-accounts `/v1/me` (`skus` from `src/skus.ts`, Telegram's `subject` in `identities`); the ifdian SKU IDs are
  named in its `AFDIAN_PLANS`.
- `Sources/TVCore/SourceVariables.swift` (Keychain account `source-variables`), `App/SourceVariablesView.swift`,
  `App/DriveAccessViews.swift` (Subscription Access).
- `Sources/TVCore/SourceCookies.swift` (Keychain account `source-cookies`): parsing a paste, merging, and the call's
  cookies, which `begin` adds to `drives` under `@cookies` (a JSON list of `[domain, name, value]`, a site before its
  subdomains; `@` keeps it apart from variable names). The hosts take it out before `ENV` and add the cookies to
  requests: `with_site_cookies` in `Runtime/PythonHost/host.py` (its `requests.Session.send` hook), `withSiteCookies`
  in `Runtime/ScriptHost/host.mjs` and `Sources/TVCore/ScriptAssets/tvbox/prelude.js`.
- Music extensions: `Sources/TVCore/MusicExtensionAccess.swift` keeps the answers (UserDefaults
  `musicExtensionAccess`, extension ID → allowed) and builds each call's `MusicExtensionGrant`. Unlike
  `driveAccessGrants`, the answers travel with their extension: backups keep each one on the extension
  (`BackupScript.access`, backup version 5; Replace takes Ask First too, Merge keeps an answer given on the device), and
  iCloud sync has them in their own ledger `sync.musicExtensionAccess`, keyed like the `musicExtensions` ledger (address,
  else script checksum), so older builds never see them (`MusicExtensionLibrary.accessSyncValues`/`adoptAccess` in
  `SourceSync.swift`). Apple TV takes none. `MusicExtensionRuntime.call` passes its values to `__music.call` (the music prelude's `ENV`
  reads them first and reports keys read without one as `envAsked`), and `MusicExtensionHost` adds the cookies in
  `ScriptBridge` (`withHostCookies`) to `http`/`httpStart` requests, noting the hosts asked. A runtime started under
  other values is started again, so revoking takes back what its top-level code read. The question is
  `DriveAccessRequest.isMusicExtension`; the row is `MusicExtensionAccessRow` in `App/MusicSourcePages.swift`.
- JAR (`CloudDriveBridge`) and CatPaw (its config center and `yingxia-accounts.json`) keep reading the accounts as
  they did before `ENV`, so existing sources keep working.
- Tests: `swift test --filter "DriveAccessTests|viewersCookiesGoWithRequestsToTheirSite|MusicExtension"`, `Scripts/test-python-env.py`,
  `Scripts/test-script-host.py`.
- QA in debug builds: `-qaSourceVariables 1` seeds sample values and sign-ins, `-qaDriveAccessPrompt 1` shows the
  question (`music` shows a music extension's), `-qaPage source-variables`, `source-variables-sub`, `source-variable-new`, `source-cookies-site` or
  `source-cookies-new` opens those pages.
