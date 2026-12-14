---
name: yingxia-source-env
description: Make a TVBox Python or JavaScript source read cloud-drive sign-ins (Quark, UC, Aliyun, Baidu, 115, …) or a site's cookie in Yingxia through ENV (`ENV.get('quark_cookie')`, `self.env`, `self.cloudDrive`), and explain the app's "Allow … to Use Your … Sign-In?" question, Subscription Access and Source Variables (插件源变量). Use when a source can't find a drive cookie or 网盘 Cookie in Yingxia, someone asks how to give a source their cookie or token, ports a drpy-node source that uses ENV, or asks why Yingxia asked to share a sign-in or how to undo the answer.
---

# Drive sign-ins and cookies for sources (`ENV`)

Yingxia gives Python and JavaScript sources the viewer's cloud-drive sign-ins and their own values through `ENV`, as
drpy-node does, but only after the viewer allows each drive for each subscription. The full reference is
[Docs/SOURCE_ENV.md](../../../Docs/SOURCE_ENV.md); read it before changing app code. To run and test sources, use the
`yingxia-cli` skill.

## 1. Which kind of source is it?

| Source | How it gets sign-ins |
| --- | --- |
| Python (`.py`, `.yxpy`) | `self.env.get('quark_cookie')`, or `self.cloudDrive['quarkCookie']` |
| JavaScript / drpy (`.js`, `.yxjs`) | `ENV.get('quark_cookie')` |
| CatPaw bundle | `ENV.get(...)` under the same rules, and its own config center as before |
| JAR spider | no `ENV`: the app's accounts as before (`Cloud-drive` JSON, `ext` references) |
| Yingxia's own sources | not affected |

## 2. Write the source

```python
def playerContent(self, flag, id, vipFlags):
    cookie = self.env.get('quark_cookie')
    if not cookie:
        raise Exception('Sign in to Quark in Settings › Cloud Drive Accounts, then allow this subscription')
    ...
```

```js
const cookie = ENV.get('quark_cookie');
if (!cookie) throw new Error('Sign in to Quark in Settings › Cloud Drive Accounts, then allow this subscription');
```

Drive keys: `quark_cookie`, `quark_service_ticket`, `uc_cookie`, `uc_token`, `ali_token`, `baidu_cookie`,
`pan115_cookie`, `tianyi_token`, `pan123_token`, `yun139_authorization`. Any other name is the source's own value
(`ENV.set` / `ENV.get` / `ENV.delete`, kept like `local`) unless the viewer set a Source Variable with that name,
which `ENV.get` returns first.

The viewer's Yingxia account (read-only, asked about on its own): `yingxia_tier` (`pro`, `core`, `normal`),
`yingxia_points`, `yingxia_telegram_id`, `yingxia_skus` (comma-separated: `ifdian-pro-1`, `ifdian-pro-2`,
`telegram-stars`, `ifdian`). Empty while the viewer is signed out or hasn't allowed it. They are what the app says,
not proof of payment.

Rules to follow:

- A drive key reads `''` until the viewer allows that drive for the subscription. The first such read finishes the
  call empty, Yingxia asks, and after Allow it restarts the source and repeats the call once. Never cache the empty
  value in a file or `local`.
- Read only the keys the source really uses; each drive is a question to the viewer.
- `ENV.set('quark_cookie', renewed)` hands back a refreshed cookie. Only `quark_cookie`, `uc_cookie`,
  `baidu_cookie` and `pan115_cookie` can be renewed, and only for the same account (`__pus`, `BDUSS`, `UID`).
  Never use it to swap in another account; Yingxia drops that.
- For a site cookie the app doesn't sign in to (for example Bilibili), read a key of your own (`bili_cookie`) and
  tell viewers to add it in Source Variables. Or don't read anything: viewers can paste the site's cookies under
  Source Variables › Cookies, and Yingxia sends them with your requests to that site (`req`/`fetch`, `self.fetch`,
  `self.net`, `requests`), in place of a cookie of the same name you send.
- Never put a real cookie or token in the source file, encrypted or not.

## 3. Test it

- `yingxia run` / `yingxia check`: `ENV` exists, but the CLI holds no sign-ins, so drive keys read `''`. Check
  that the empty case gives the clear message above.
- With the sign-in: `yingxia serve <folder>`, add the address in the app, play something that needs the drive,
  and choose Allow when asked. Or add the value as a Source Variable for that subscription.

## 4. Help a viewer

| They say | Answer |
| --- | --- |
| "Yingxia asks: Allow “…” to Use Your Quark Sign-In?" | The subscription's sources want the Quark sign-in. Allow if they trust that subscription; the answer covers all its sources. |
| "I pressed Don't Allow and now it fails" | Settings › Cloud Drive Accounts › Subscription Access › Revoke, then play again and allow. Or Source Variables › the subscription › Drive Access › Allow. |
| "The source says no Quark cookie but nothing asked" | Yingxia only asks for drives it has a sign-in for. Sign in under Settings › Cloud Drive Accounts first. |
| "How do I give the source my cookie?" | If the source reads it through `ENV`: Sources › Source Variables › Add Variable, with the name the source documents. If it just sends the site's cookie: Source Variables › Cookies › Add Cookies, the site, and the cookies pasted all at once (a Cookie header, name=value lines, cookies.txt or a browser extension's JSON). Yingxia adds them to the source's requests to that site in place of the same-named ones; a new paste is merged into what is saved. Python and JavaScript only, not CatPaw or JAR. Both are for that subscription or All Subscriptions and kept in the Keychain. |
| "A JAR source can't see my sign-in" | `ENV` and these answers don't apply to JAR sources; they read Cloud Drive Accounts as before. |

Source Variables shows only when a subscription has Python or JavaScript sources. A value for one subscription
beats one for all subscriptions, and either beats the drive sign-in with the same name.

## 5. Changing the app

A new drive key goes into `DriveAccess.keys` (`Sources/TVCore/DriveAccess.swift`), `Runtime/PythonHost/base/spider.py`,
`Sources/TVCore/ScriptAssets/tvbox/prelude.js`, `Runtime/ScriptHost/host.mjs`, `Runtime/NodeHost/worker.mjs`,
`CloudDriveAccounts` and Docs/SOURCE_ENV.md. Never cut JAR or CatPaw sources off the accounts they read today. Check
with `swift test --filter DriveAccessTests` and `Scripts/test-python-env.py`.
