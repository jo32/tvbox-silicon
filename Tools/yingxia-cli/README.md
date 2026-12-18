# Yingxia CLI

`yingxia` is a toolkit for people who write TVBox sources (JavaScript/drpy, Python, JAR spiders, CatPaw bundles)
or Venera comic sources (`class X extends ComicSource`). It runs your source on the runtimes the Yingxia app uses. One download per platform holds everything: Node, CPython
with the spider libraries, a Java runtime with unidbg, and the app's QuickJS engine. Nothing else needs installing.

## Install

macOS and Linux:

```sh
curl -fsSL https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/yingxia-cli/install.sh | sh
```

Windows (PowerShell):

```powershell
irm https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/yingxia-cli/install.ps1 | iex
```

Or download `yingxia-<version>-<os>-<arch>` from the
[releases](https://github.com/jo32/tvbox-silicon/releases?q=cli-v) (tags `cli-v*`), unpack it anywhere and run
`yingxia` (`yingxia.cmd` on Windows) from that folder. Later, `yingxia update` installs a new release.

| Platform | Archive |
| --- | --- |
| macOS, Apple silicon | `yingxia-<v>-macos-arm64.tar.gz` |
| macOS, Intel | `yingxia-<v>-macos-x64.tar.gz` |
| Linux x64 / arm64 | `yingxia-<v>-linux-x64.tar.gz`, `…-linux-arm64.tar.gz` |
| Windows x64 (also Windows on ARM) | `yingxia-<v>-windows-x64.zip` |

## Start a source

```sh
yingxia init my-site            # tvbox.json + my-site.js (--type py for Python, --type api for a CMS API)
cd my-site
yingxia run tvbox.json my-site home
yingxia check                   # home → category → detail → play → the first bytes of the media
yingxia check --device iphone   # the same, the way iPhone and iPad run it
yingxia serve                   # use it in Yingxia on your phone or TV while you edit
```

## Commands

| Command | What it does |
| --- | --- |
| `yingxia run <sub> [site] home\|category <id>\|detail <id>\|search <kw>\|play <id> [flag]` | One call; prints the spider's JSON answer and its log (`--verbose`). |
| `yingxia check [sub]` | Every source through the whole viewer flow (comic sources: load → explore → category → details → first image → settings). `--site`, `--only`, `--runtime js\|python\|jar\|catpaw\|api\|comic`, `--output <dir>` keeps each call's log. `--json` adds `verdict`/`stage`; `--summary` prints counts and failed stages. |
| `yingxia sites <sub>` | The sources of a subscription and the runtime the app picks for each (comic sources show `QuickJS-ng 0.17 + Venera`). |
| `yingxia ext <sub>` | View or edit the `ext` settings a spider keeps in a subscription. `--site`, `--json`, `--set key=value`, `--unset`, `-o`; values masked unless `--show`. |
| `yingxia bundle <folder>` | Writes one subscription pointing at every local spider in a folder (`--name`, `--recursive`, `-o`). |
| `yingxia lint [sub]` | Mistakes the app rejects, and code that works on the Mac but not on iPhone. |
| `yingxia serve [folder]` | Serves the folder on your network; Yingxia reloads it when you save and sends its logs here. |
| `yingxia encrypt <file.py\|file.js>…` | Encrypts sources into private scripts (`.yxpy`, `.yxjs`) that only the Yingxia app opens. `--check` shows what one holds. `--subscription <file.json>` seals every spider a subscription refers to and writes a copy with rewritten `api` values. See [Docs/PRIVATE_SCRIPTS.md](../../Docs/PRIVATE_SCRIPTS.md). |
| `yingxia doctor` | The bundled runtimes and whether they start. |
| `yingxia update` | Installs the newest release. |

Each entry in `results.json` has a Boolean `ok`. `ok: true` means the check reached a successful outcome; `partial: true` means it reached playback but the CLI could not inspect media bytes because the source needs the app's web sniffer or parse lines. Partial results still count as a successful command exit, but are reported separately from full-pipeline passes. Failed checks have `ok: false`.

Each row also has a `verdict` (`PASS`, `FAIL` or `SNIF`) to branch on directly and a `stage` naming where a failed source stopped (`null` when it passed); `seconds` is that source's runtime. These fields are in `--json`, in the saved `results.json`, and — wrapped with a `summary` block — in `--summary`:

```sh
yingxia check --json                 # [{ key, verdict: "PASS", stage: null, seconds, ... }, ...]
yingxia check --summary              # { summary: { total, passed, failed, partial, searchFailed, seconds, failedStages, exitCode } }
yingxia check --summary --json       # { summary: {...}, results: [...] }
yingxia check --compare before/ after/  # what changed between two --output folders (or results.json / --json files): new, gone, now failing, now passing, another stage; exit 1 when a passing source fails now
```

`summary.seconds` is the slowest single source, not wall-clock time (sources run concurrently); `summary.failedStages` counts failures by stage, and `summary.exitCode` is the code the command returns (0 when every source passed or sniffed).

`check` plays the first episode of each line (`vod_play_from` flag), up to 3 lines, and `lines` in `results.json` holds one verdict per line: `flag`, `ok`, `partial: true` for a line that needs the web sniffer, `media` for one that played, `stage` and `error` for one that failed. A line whose media probe failed (`stage: "media"`) also has `mediaFailedMinute`, the UTC minute it failed in (`2026-12-08T14:05Z`), and `mediaUnverified: true`: a signed play URL can expire within minutes, so one failed fetch does not prove the line dead; the line still counts as failed. A source passes when any line plays (`partial` only when every working line needs the sniffer) and fails when every line fails; the top-level `playUrlFull`, `media` and `sniff` describe the first line that worked.

When home or category already has videos, `check` still searches once with the first keyword (`--keyword`, default `爱`), since viewers search these sources too. `search` in `results.json` holds `keyword` and either `ok: true` with the number of `results` (0 is fine: the keyword may not match) or `ok: false` with the `error`. A failed search is a warning only: it is listed in `warnings` and as a `warning:` line under the source, and the source still passes or fails on detail, play and media alone. A search that times out gets a fresh host, so detail and play are not held up behind it. Sources marked `searchable: 0` are not searched.

For a `partial` source `check` also fetches the first 64 KB of the page that line points at, once, and `sniffProbe` says whether it mentions a `.m3u8` or `.mp4` link (or why the page could not be fetched). It is a hint for whether the app's sniffer is likely to find a video there, not proof that it plays, and it never changes the verdict.

`<sub>` is a `tvbox.json` file, a folder holding one, a single spider file (`my.js`, `my.mjs`, `my.py`, `spider.jar --api
csp_X`) or any subscription address. Subscriptions load the way the app loads them: with its User-Agent,
comments and trailing commas allowed, image-wrapped (`…**base64`) and `2423…` encrypted configurations decoded.

## Bundling local spiders into one subscription

`yingxia bundle <folder>` writes a `tvbox.json` in that folder with one type 3 source per local `.js`, `.mjs`, `.py`,
`.yxjs` or `.yxpy` file. The scripts stay where they are; the subscription only points at them, with a unique source
key even when two scripts share a file name. Use `--recursive` for subfolders, `--name` for the subscription's display
name and `-o` if `tvbox.json` already exists (the command never overwrites it).

```sh
yingxia bundle ./my-sources --name "My sources" --recursive
yingxia serve ./my-sources    # add the printed address in Yingxia; all scripts appear in one subscription
```

JAR spiders are skipped because the app needs a class name for each. Venera comic sources and private scripts are
included: the app picks their runtime from the file content and extension, as it does for any other source.

## Encrypting a whole subscription

`yingxia encrypt --subscription tvbox.json` seals every Python or JavaScript source the subscription points at in one
step, then writes `tvbox.private.json` with each source's `api` pointing at the new `.yxpy`/`.yxjs`. Local scripts and
remote script addresses both work; remote scripts are downloaded once. Native, JAR, CatPaw, Venera and already-private
sources are left unchanged. `-o` names the new subscription and `--out-dir` chooses where the encrypted scripts go
(default: beside the new subscription).

```sh
yingxia encrypt --subscription tvbox.json -o share/private.json --out-dir share/scripts
yingxia encrypt --check share/scripts/one.yxpy
```

When `-o` puts the copy in another folder, the addresses that stay as they were (`spider`, `jar`, `ext` rules, other
sources and `lives`) are rewritten so they still find the same files.

Upload the encrypted scripts with the new subscription and test the plain sources first; the CLI cannot run private
scripts. See [Docs/PRIVATE_SCRIPTS.md](../../Docs/PRIVATE_SCRIPTS.md).


## Viewing and editing a source's ext

Some spiders keep their account settings in the subscription's `ext` field (for example a JavDB login), but Yingxia
has no screen to show or change it. `yingxia ext` reads the decoded subscription — including `py_` legacy sources and
the image/encrypted configuration formats — and writes a new copy when you edit one:

```sh
yingxia ext tvbox.json                         # every source, with ext values masked
yingxia ext tvbox.json --site avdb --show      # reveal just that source's value
yingxia ext tvbox.json --json                  # machine-readable rows
yingxia ext tvbox.json --set 'avdb=user=me;pass=pw'
yingxia ext tvbox.json --set 'cfg={"user":"me","token":"abc"}' -o edited.json
yingxia ext tvbox.json --unset avdb -o edited.json
```

`ext` values are masked by default because they often hold a password; `--show` reveals them, so run it somewhere
private. A JSON object or array passed to `--set` stays structured, other text stays a string. The original
subscription is never overwritten: the edited copy is written beside it, or to `-o`. If `-o` moves the copy to
another folder, `api`, `jar`, `spider`, `lives` and path-like `ext` values are rewritten so they still find the same files.

## Venera comic sources

A source starting with `class X extends ComicSource` is detected before it is run as a TVBox spider. The CLI loads
the app's `assets://tvbox/prelude.js` and `assets://venera/prelude.js`, evaluates `init.js` as a global script and
eval's the source — the same path as MangaRuntime on iPhone — so ESM `export`, Node-only APIs and codecs that the app cannot answer fail before the
source is installed.

```sh
yingxia check my-comic.js --device iphone       # also works with --device mac: comics run on QuickJS everywhere
yingxia run my-comic.js info <comic id> --device iphone
yingxia run my-comic.js call comic.loadEp <comic id> <ep id> --device iphone
yingxia lint my-comic.js                        # flags ESM export/import and iPhone-only JS APIs
```

`check` opens the first chapter by its id (a comic without chapters as a one-shot, `loadEp(id, null)`) and requests the
first of `loadEp`'s `images` the way the app does, with the source's `onImageLoad` and `onResponse`: its HTTP
status, content type and first bytes are reported, so a page that answers ciphertext instead of an image is visible rather than silently passing. Additional `run` methods for comic
sources: `init`, `explore [index] [page]` (the first page as the app opens it: 1, or null for shelves and `loadNext`), `category <name> [param]` and `search <keyword>` (with the options the app starts on), `info <id>`, `ep <comic id> <ep id>`, `settings`.

## Devices: what will happen on iPhone

Yingxia does not run sources the same way everywhere. `--device` picks which app to behave like:

| | `mac` (default; also Windows and Linux) | `iphone` (iPhone, iPad) and `tv` (Apple TV) |
| --- | --- | --- |
| JavaScript | Node 26 (`Runtime/ScriptHost/host.mjs`) | **QuickJS-ng 0.17**, the app's own engine and bridge (`Vendor/QuickJS`), with the app's prelude, 256 MB heap (128 MB on `tv`, the Apple TV HD), 12 MB stack, 60 s per call. No `require`, `process`, Node `crypto` or full `Buffer`. |
| CatPaw | Node 26, one process per source | `Runtime/NodeHost` as nodejs-mobile runs it: one Node, a worker per bundle with the device's heap, `--jitless` (iOS has no JIT). |
| Python | CPython 3.12, `host.py --serve` | `host.py` through `handle()` as the app embeds it. No `cryptography`/`cffi`, no subprocesses, 140 s per call. |
| JAR | Java 21 + unidbg | The same `host.jar` on an interpreter-only JVM (`-Xint`) like the iPhone's OpenJDK Zero, the device's heap, deadlines play 90 s / search 60 s / others 150 s. With `--exact` on a Mac with Xcode, JAR and Python sources run in the app's real Apple runtime on an iOS simulator (SourceSweep). |

`yingxia lint` finds most iPhone-only problems before anything runs.

## Try it in the app: `yingxia serve`

`yingxia serve` prints an address such as `http://192.168.1.20:8686/tvbox.json`. Add it in Yingxia
(Settings › Subscriptions) on a phone, iPad, Apple TV or Mac on the same network. Yingxia sees a development
server and then:

- reloads the subscription a moment after you save a file, and
- sends each call it makes to your sources (method, time, result or error) and the spiders' logs back to your terminal.

On Windows, the first `yingxia serve` makes Windows Firewall ask about Node.js: allow it on **Private networks**, or
your phone can't reach the computer. On macOS, allow incoming connections if asked.

## Safety

Spiders are code from the internet. On macOS each one runs in the app's own sandbox profile (no access to your home
folder). On Linux the CLI uses bubblewrap when it is installed. Windows has no sandbox, so only run sources you trust
there. `--sandbox off|on` overrides this.

## Developing the CLI

The CLI lives in the app's repository so it always runs the app's current hosts. In a checkout,
`Tools/yingxia-cli/bin/yingxia.mjs` uses `Runtime/` directly and the interpreters from `build/` (made by
`Scripts/build-*-host.sh`). `native/build.sh build/yingxia-cli/yx-tvscript` builds the QuickJS helper.
`node --test Tools/yingxia-cli/test/*.test.mjs` runs the tests. Releases: see [RELEASING.md](RELEASING.md).

License: GPL-3.0, like Yingxia. The bundles include Node.js (MIT), CPython (PSF), OpenJDK (GPL-2.0 with the
Classpath Exception), unidbg/Unicorn and the libraries listed in `LICENSES/`.
