---
name: yingxia-cli
description: Write, debug and test TVBox sources (JavaScript/drpy, Python, JAR spiders, CatPaw bundles, CMS API sources) with the Yingxia CLI (`yingxia`), which runs them on the same runtimes as the Yingxia app and shows what will happen on iPhone, iPad and Apple TV. Use when a user wants to make a new source, fix a source that fails in Yingxia, check a subscription, find out why a source works on the Mac but not on the iPhone, or try their source in the app while editing it.
---

# Yingxia CLI

`yingxia` runs TVBox sources the way the Yingxia app does, on macOS, Windows and Linux. One download holds
everything (Node, Python with the spider libraries, Java with unidbg, the app's QuickJS engine); nothing else needs
installing. Its source is [Tools/yingxia-cli](../../../Tools/yingxia-cli) and its full manual is the
[README](../../../Tools/yingxia-cli/README.md).

## 0. Check the computer first

You need to run commands on the person's computer. If you can't (a web chat, or a phone app without computer
access), say so and suggest an agent that can: Claude Code, Codex, Gemini CLI, WorkBuddy or Doubao's desktop app
(work mode). Agents that drive the screen rather than a shell should open a Terminal (macOS/Linux) or PowerShell
(Windows) window and type the commands there.

Find out which OS you're on first (`uname -s` on macOS/Linux; on Windows `$env:OS` is `Windows_NT`). On Windows use
**PowerShell**, write paths with `\`, and the command is `yingxia` (it runs `yingxia.cmd`).

## 1. Install

Skip this if `yingxia --version` already prints a version; run `yingxia update` to get the newest one instead.

```sh
curl -fsSL https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/yingxia-cli/install.sh | sh   # macOS, Linux
```
```powershell
irm https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/yingxia-cli/install.ps1 | iex      # Windows
```

The installer puts it in `~/.yingxia` (Windows: `%LOCALAPPDATA%\Yingxia\cli`) and adds its `bin` folder to PATH.
**Open a new terminal afterwards**, or call it by its full path (`~/.yingxia/bin/yingxia`,
`$env:LOCALAPPDATA\Yingxia\cli\bin\yingxia.cmd`) in the current one. Then:

```sh
yingxia doctor
```

Every line should be ✓ (the Simulator line is optional). Releases are the `cli-v*` tags at
https://github.com/jo32/tvbox-silicon/releases?q=cli-v (`yingxia-<version>-<macos|linux|windows>-<arm64|x64>`);
an archive can also be unpacked anywhere and run from its folder.

## 2. What to pass it

Every command takes a **subscription** (`<sub>`), which can be:

- a `tvbox.json` file, or a folder holding one (no argument = `tvbox.json` in the current folder);
- a single spider file: `my.js`, `my.mjs`, `my.py`, or `spider.jar --api csp_Xxx` (a JAR needs its class name);
- any subscription address (`https://…`). Addresses load exactly like in the app: its User-Agent, comments and
  trailing commas allowed, image-wrapped (`…**base64`), `2423…`-encrypted and CatPawOpen (`index.js`,
  `index.js.md5`) subscriptions decoded. An address that lists other subscriptions (`urls`/`storeHouse`) prints them;
  pick one.

A **site** is a source's `key` (or its name) from `yingxia sites <sub>`. Quote names with spaces or emoji.

## 3. Commands

| Goal | Command |
| --- | --- |
| See the sources and which runtime each uses | `yingxia sites <sub>` |
| Start a new source | `yingxia init my-site --type js` (`py`, `api`) |
| Call one method | `yingxia run <sub> [site] home` |
| | `yingxia run <sub> [site] category <type_id> [page]` (`--filters '{"year":"2024"}'`) |
| | `yingxia run <sub> [site] detail <vod_id>` |
| | `yingxia run <sub> [site] search <keyword> [page]` (`--filters '{"days":"7"}'` with `searchFilters`) |
| | `yingxia run <sub> [site] play <episode id> [flag]` |
| Test whole sources | `yingxia check <sub> [--site <key>]… [--runtime js\|python\|jar\|catpaw\|api]` |
| Find mistakes before running | `yingxia lint <sub>` |
| Use it in the app while editing | `yingxia serve <folder>` |
| Encrypt a finished source so only Yingxia opens it | `yingxia encrypt my.py` (the `yingxia-private-scripts` skill) |

Useful options:

- `run --raw` prints only the spider's JSON (pipe it to a file or `jq`); `--verbose` also prints the spider's log.
- `check --json` prints machine-readable results; `--output <dir>` writes `results.json` plus each call's params,
  log and error in `<dir>/evidence/<n>-<site>/` (`<n>` = the source's place in the run). Read those instead of guessing.
- In those results `ok` is always a Boolean: `true` passed, `false` failed (`failed` names the stage, `error` says why).
  A source that works up to play but needs the app's web sniffer (`SNIF`) has `ok: true` and `partial: true`.
- `check` plays the first episode of each line (up to 3) and passes a source when any line plays; `lines` in the
  results (and the `lines:` row under a source in the output) gives each line's verdict, so a dead line shows even when
  the source passes. A line that failed at the media fetch (`stage: "media"`) also has `mediaFailedMinute` (the UTC
  minute, `2026-12-08T14:05Z`) and `mediaUnverified: true`: signed play URLs expire within minutes, so check the line
  again before calling the source dead. The line still counts as failed.
- Search filters (Yingxia only, JavaScript sources): a home answer may carry `searchFilters`, a list shaped like one
  category's `filters` (`[{"key":"days","name":"发布时间","init":"","value":[{"n":"不限","v":""},{"n":"最近一周","v":"7"}]}]`).
  The app shows them over the source's search and passes the non-empty choices as a fourth argument:
  `search(wd, quick, pg, extend)`. Without a choice the argument is missing, so default it to `{}`.
- When home works, `check` also searches once with the first keyword. A failed search is only a warning
  (`warning: search for … failed` under the source; `search: {ok: false, error}` and `warnings` in the results): it
  never fails the source, so look at it separately. `search: {ok: true, results: 0}` just means no match.
- `check` exits 0 only when every checked source passed. Check a few sources at a time (`--site`, `--only <text>`);
  a big subscription takes minutes.
- `--timeout <seconds>` per call (default 60).

Typical flow for one source: `sites` → `run … home` → `run … category <a type_id from home>` → `run … detail <a vod_id>`
→ `run … play <an id from vod_play_url> <its flag>` → `check --site <key>`. In `detail`, `vod_play_from` lists the
lines (`$$$`-separated), `vod_play_url` the episodes of each line (`#` between episodes, `name$id` each); `play`
takes one `id` and its line's name as the flag.

## 4. iPhone, iPad and Apple TV: `--device`

The app does not run sources the same way everywhere. **Always test with `--device iphone` too** when the person
uses an iPhone, iPad or Apple TV, because something that passes on the Mac can fail there:

| `--device` | JavaScript | Python | CatPaw | JAR |
| --- | --- | --- | --- | --- |
| `mac` (default; Windows and Linux too) | Node | CPython 3.12 | Node | Java + unidbg |
| `iphone` (iPhone, iPad) | the app's QuickJS: **no** `require`, `process`, `fs`, Node `crypto` or full `Buffer` | iOS Python: **no** `cryptography`, `cffi`, subprocesses | Node without JIT, device memory | interpreter-only Java, shorter deadlines (play 90 s, search 60 s) |
| `tv` (Apple TV) | like `iphone`, 128 MB heap | like `iphone` | **does not run** | like `iphone` |

`yingxia lint` finds most of these problems with line numbers, without running anything. To fix them:
JavaScript should use the app's globals (`req(url, {headers, method, data})`, `md5X`, `local.get/set`, `pdfh/pdfa`, and the
bundled libraries: `import 'assets://js/lib/crypto-js.js'` for `CryptoJS`, `import cheerio from
'assets://js/lib/cheerio.min.js'`) instead of Node modules; Python should use `Crypto` (pycryptodome) instead of
`cryptography`, and `requests` instead of starting programs.

On a Mac with Xcode and the SourceSweep simulator app, `--exact` runs JAR and Python sources in the app's real
Apple runtime instead of the emulation.

## 5. Reading failures

`check` names the stage that failed and why:

| Message | Meaning |
| --- | --- |
| `[home] download failed: … HTTP 4xx/5xx` or `Network request … failed` | the spider file or its site is unreachable; not a code problem. Try it in a browser or later. |
| `[home] The source <host> returned HTTP 403` | the site refuses the request: wrong headers/User-Agent, a cookie or sign-in needed, or region blocking |
| `[detail] detail returned no list` / `has no playable episodes` | `detail` answered but without `list[0].vod_play_url` |
| `[play] … 还没有配置夸克 Cookie` and similar | the source needs a cloud drive sign-in. The CLI holds none, so `ENV` drive keys (`quark_cookie`, …) read empty; test that path in the app with `yingxia serve` (the `yingxia-source-env` skill). A JAR source's own config page can't be filled from the CLI either |
| `SNIF … play needs the app's web sniffer (parse=1 …)` | everything works; the last step plays through the app's web sniffer or parse lines, which only the app has. Counts as passing. The `target page contains .m3u8` / `no .m3u8/.mp4 found` note after it (`sniffProbe` in the results) is a hint from one light fetch of that page, not proof it plays. |
| `warning: search for 爱 failed: …` under a `PASS` | home, detail and play work, but `searchContent` fails; viewers searching this source get nothing. Fix it with `run … search <keyword>` |
| `[media] the play URL serves a web page` / `answered text` | `play` returned a page or an error text, not a video |
| `[play] all 3 lines failed: <line>: …; <line>: …` | every line tried failed; each line's own reason follows (and is in `lines`) |
| `TypeError: … not a function` or `ReferenceError` with `--device iphone` only | Node-only JavaScript; see section 4 |
| `ModuleNotFoundError … not in Yingxia's iOS Python` | a Python module iOS doesn't have; see section 4 |

A Python or JavaScript source that needs a drive sign-in or a site cookie reads it with `ENV` (`self.env` in Python):
see the `yingxia-source-env` skill and [Docs/SOURCE_ENV.md](../../../Docs/SOURCE_ENV.md).

Failures caused by the site (unreachable, 403, sign-in needed) are not bugs in the CLI or the app. Say so, and don't
rewrite working code because of them.

## 6. Try it in the app: `yingxia serve`

```sh
yingxia serve my-site
```

It prints addresses like `http://192.168.1.20:8686/tvbox.json`. The person adds that address in Yingxia
(Settings › Subscriptions) on a device **on the same Wi-Fi**. From then on, while `serve` runs:

- saving a file makes the app reload the source within about a second and run the new code;
- each call the app makes (`✓ home 60 ms 2 categories`, `✗ play … error`) and the spider's `console.log` lines print
  in the terminal, so you can see what happened on the phone without touching it.

`serve` keeps running until stopped (Ctrl+C), so run it in its own terminal or as a background job. If the phone
can't connect: both devices must be on the same network (not a guest network), and on Windows the firewall prompt for
Node.js must be allowed on **Private networks** (macOS: allow incoming connections).

## 7. Safety

Spiders are code from the internet. On macOS each runs in the app's sandbox (no access to the home folder); on Linux
the CLI uses `bubblewrap` when it is installed. **Windows has no sandbox**: only run sources the person trusts there,
and tell them so before running someone else's subscription. Don't pass `--sandbox off` unless the person asks.

## 8. When the CLI itself seems wrong

Run `yingxia doctor`, and `yingxia update` if a newer release exists. Report CLI problems at
https://github.com/jo32/tvbox-silicon/issues with the command, the `--verbose` output and `yingxia --version`.
