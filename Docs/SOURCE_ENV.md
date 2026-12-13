# Drive sign-ins and Source Variables (`ENV`)

Python and JavaScript sources read the viewer's cloud-drive sign-ins, and values the viewer gives them, through
`ENV`, the same way drpy-node sources do. A drive's sign-in reaches a subscription's sources only after the viewer
allows it, and the answer is remembered per subscription and can be revoked. JAR sources don't use `ENV`; they get
sign-ins as before (see [Cloud drive accounts](DEVELOPMENT.md#cloud-drive-accounts-mac)).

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
- Yingxia's own sources and JAR sources don't read these answers or values.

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
- `Sources/TVCore/SourceVariables.swift` (Keychain account `source-variables`), `App/SourceVariablesView.swift`,
  `App/DriveAccessViews.swift` (Subscription Access).
- `Sources/TVCore/SourceCookies.swift` (Keychain account `source-cookies`): parsing a paste, merging, and the call's
  cookies, which `begin` adds to `drives` under `@cookies` (a JSON list of `[domain, name, value]`, a site before its
  subdomains; `@` keeps it apart from variable names). The hosts take it out before `ENV` and add the cookies to
  requests: `with_site_cookies` in `Runtime/PythonHost/host.py` (its `requests.Session.send` hook), `withSiteCookies`
  in `Runtime/ScriptHost/host.mjs` and `Sources/TVCore/ScriptAssets/tvbox/prelude.js`.
- JAR (`CloudDriveBridge`) and CatPaw (its config center and `yingxia-accounts.json`) keep reading the accounts as
  they did before `ENV`, so existing sources keep working.
- Tests: `swift test --filter "DriveAccessTests|viewersCookiesGoWithRequestsToTheirSite"`, `Scripts/test-python-env.py`,
  `Scripts/test-script-host.py`.
- QA in debug builds: `-qaSourceVariables 1` seeds sample values and sign-ins, `-qaDriveAccessPrompt 1` shows the
  question, `-qaPage source-variables`, `source-variables-sub`, `source-variable-new`, `source-cookies-site` or
  `source-cookies-new` opens those pages.
