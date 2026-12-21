# TMDB match

Finds the TMDB movie or series behind a source's video, so the app's detail page can show TMDB's artwork, cast,
facts, episode stills and "you may like" (TMDB's recommendations, topped up with similar titles, in the same
TMDB request). Worker `yingxia-tmdb` at https://yingxia-tmdb.getmegaportal.com, D1 `yingxia-tmdb`.

## How it works

- `POST /v1/match` takes what the source knows about the video: `title`, and optionally `year`, `type` (`tv`|`movie`),
  `remarks`, `synopsis`, `area`, `category` (the source's category and genre tags), `episodes` (names, in order),
  `language` (`zh-CN`, `zh-TW`, `zh-HK`, `en-US`, `ja-JP`), and `source` (`{key, name}`) + `item` (the video's ID there).
  It answers with JSON lines: `{"type":"progress","step":"search","query":"…"}` while the agent works, then one
  `{"type":"result",…}` or `{"type":"error","code":"upstream|model|busy|internal",…}`.
- A result is `matched` (with `match` and `details`), `ambiguous` (with `candidates` to choose from) or `notFound`.
  Failures are errors, never `notFound`, and are not kept.
- An AI agent (`src/agent.ts`) defaults to OpenAI Responses with `gpt-6-luna` (`AI_PROVIDER=openai`,
  `OPENAI_MODEL=gpt-6-luna`). Set `AI_PROVIDER=gemini` to use the retained Gemini implementation and
  `GEMINI_MODEL` again. Both providers search TMDB with tools (`search`, `details`, `season`)
  and submit an answer. The agent may only name works the tools showed; `matched` needs confidence ≥ 0.8, else it becomes
  `ambiguous`. Budgets per run: 8 searches (pages count), 6 details, 3 seasons, 10 model turns. Before searching it
  decides whether the video can be on TMDB at all: AI-generated videos and short dramas are `notFound` (reason
  `AI-generated: …` / `Short drama: …`), kept 120 days. The app already skips videos whose source labels them so.
- A search's first 3 results come with their details, so most matches take 2–3 model calls (search, maybe one more
  check, submit). OpenAI replays tool calls and encrypted reasoning with `store: false`; prompt caching is automatic.
  `matches.model`, `tokens` and `cached_tokens` record the selected model and its usage.
  When Gemini is selected, the instructions and tools every call starts with sit in a Gemini context cache
  shared by all runs: cached tokens cost a tenth. A run that finds no live cache (table `gemini_cache`) makes one for an
  hour; a changed prompt, tool or model makes a new one. `matches.cached_tokens` shows how much of each run it covered.
- Model calls use the retained `GeminiRelay` Durable Object. OpenAI uses a US-jurisdiction subnamespace so compute
  runs in the US; a location hint alone is not a guarantee. Gemini keeps its existing objects and North American
  hint to avoid "User location is not supported" errors. The relay accepts only the two providers' API hosts.
  OpenAI requests run in an alarm event with fresh server headers, so the viewer's edge metadata is not forwarded.
  Pending requests stay in memory while their fetch handlers wait; only the alarm time is persisted. Buffered
  response bytes return to the corresponding caller, since streams cannot cross event contexts. Each upstream
  request has a 60-second timeout; a relay failure uses the transport's normal retry/error handling.
- Answers are kept in D1 by `version|title|year|type` for every viewer: matched 120 days, ambiguous 30, not found 7.
  The title is compared after NFKC, lower case and collapsed spaces only; `第四季` or a `2` still makes another title.
  Bump `VERSION` in `src/source.ts` when the prompt changes enough that old answers should go.
- `season`, `numbering` (`season`: the source counts from 1 in that season; `absolute`: across seasons) and `offset`
  (TMDB episodes before the source's first, when TMDB lists two broadcast seasons as one) let the app line its
  episodes up with TMDB's. `unmatched` holds the title's words outside the TMDB name, verbatim.
- `GET /v1/details?type=tv&id=…&season=…&language=…` gives one work's details, for a candidate the viewer picked.
- `GET /v1/catalog?feed=trending&page=1&language=zh-CN` supplies Discover's catalog rails. Feed names are
  allowlisted in `src/catalog.ts`; pages are limited to 1–500. Results retain movie/series identity, artwork,
  year, genre IDs and TMDB rating. Adult results and people are excluded from title lists.
- `GET /v1/catalog?feed=featured&language=zh-CN` supplies Discover's featured carousel (`src/featured.ts`, #631): IMDb's
  most popular films and series (its GraphQL charts) mixed with Douban's hot films and series, Douban first for Chinese,
  each resolved to its TMDB title (`/find` by IMDb ID; a name and year search for Douban), 10 titles with artwork.
  TMDB trending fills the list when a chart fails. The built list is kept per data center for 3 hours (15 minutes when a
  chart didn't answer). The app falls back to trending when this feed fails.
- `GET /v1/catalog/collections?language=zh-CN` supplies popular people with their known works and the
  allowlisted network/studio logos. A failed individual logo lookup does not discard the other brands.
  Both catalog endpoints reuse the details rate limiter and upstream cache; neither invokes an AI model nor
  writes to the match database. TMDB credentials remain on the Worker.
- `GET /v1/catalog/search` powers the separate Discover search. `mode=search&q=…&kind=movie|tv|person`
  returns paged title cards or people; `mode=recommend&feed=day|week|popular` supplies the initial groups.
  `mode=discover` supports bounded genre, year, rating, vote-count, runtime, language, region, network/studio,
  and keyword filters. `mode=keywords&q=…` resolves keyword IDs; `mode=person&id=…` returns a deduplicated
  filmography. The handler validates all parameters before accessing TMDB, has its own 120/minute limiter,
  and never accesses source-video search or AI models (D1 only for the ratings below). Search history stays on the device.
- Reverse lookup: matched answers and viewers' picks (`POST /v1/link`) are kept in `links`, one row per source video.
  `GET /v1/search?q=…` searches TMDB and says how many source videos each result has; `GET /v1/sources?type=&id=`
  lists them. An agent's answer never replaces a viewer's pick.
- Other sites' ratings (`src/ratings.ts`): catalog lists, the featured carousel, catalog search, the calendar and
  details (`/v1/details` and a match's `details`) carry `ratings` per TMDB title when Trakt has some:
  `{trakt: {rating, votes}, imdb: {rating, votes}, letterboxd: {rating /5, votes}, metascore, rottenTomatoes:
  {critics, criticsState, audience, audienceState}}`, each part only when present. One Trakt call answers them all
  (`/movies|shows/<id>/ratings?extended=all`, after `/search/tmdb/<id>` maps the ID). Scores with fewer than 10 votes
  and unrated Rotten Tomatoes scores are left out. Answers (and "none") are kept a day in D1 `trakt_ratings` and in the
  isolate's memory; a request asks Trakt for at most 6 titles not kept yet and waits for them at most 2.5 s, so a
  list fills in over its first few builds. The kept featured list and calendar (the inner copies) don't store ratings:
  they are added when the answer is built. Trakt's calls go out through the North American `GeminiRelay` objects: Trakt's edge answered the
  Worker's own calls with 429 "error code: 1015" in testing. Without `TRAKT_CLIENT_ID`, without the table, or when
  Trakt fails, answers simply come without `ratings`.
  Catalog items also carry TMDB's `votes` (vote_count) beside `rating`; the app shows TMDB's score from 10 votes.
- Discover's answers (`/v1/catalog` incl. `featured`, `/v1/catalog/collections`, `/v1/calendar`, `/v1/details`) are kept
  whole per data center (Cache API, keys `answers/<version>/<endpoint>/<parameters>`, `src/answers.ts`): served as
  they are for 30 minutes, so TMDB, Douban, IMDb, Bangumi and the rating lookups behind one are asked at most every
  30 minutes per key and data center. Past that the kept answer is still served while a new one is built in the
  background (up to 6 more hours; one isolate claims the build for a minute); a failed build keeps the old answer.
  Clients get `Cache-Control: public, max-age=<seconds until the next build>` and `x-yingxia-answer: hit|stale|miss`.
  None of these depends on the viewer; per-viewer answers (`POST /v1/ratings`, `POST /v1/douban/tmdb`) stay
  `private, no-store`. Bump `VERSION` in `src/answers.ts` when an answer's shape changes.
- TMDB answers are cached per data center for a day (Cache API); catalog lists for 30 minutes. 429s wait for Retry-After and try again. Model 429s
  wait when the wait is short (per-minute limits); exhausted quota and long waits fail at once.
- Prefetch canary (`src/prefetch.ts`): for `PREFETCH_PERCENT` of titles (by a stable hash of the cache key) the Worker
  runs the first searches itself before the model's first turn — the cleaned title and the title as given, as the
  source's type or as both series and movie — and puts their results (5 each, the first 3 with details, repeats left
  out) in the first message; they count toward the search limit. The prompt and tools don't change, so the cached
  prefix serves both. `matches.variant` says which variant answered (migration `0008-canary-and-source-stats.sql`). Compare:

  ```sql
  SELECT variant, COUNT(*) AS runs,
    ROUND(100.0 * SUM(status = 'matched') / COUNT(*), 1) AS matched_pct,
    ROUND(100.0 * SUM(status = 'ambiguous') / COUNT(*), 1) AS ambiguous_pct,
    ROUND(100.0 * SUM(status = 'notFound') / COUNT(*), 1) AS not_found_pct,
    ROUND(AVG(turns), 2) AS avg_turns, ROUND(AVG(tokens)) AS avg_tokens,
    ROUND(AVG(tokens - cached_tokens)) AS avg_uncached_tokens, ROUND(AVG(millis)) AS avg_millis
  FROM matches WHERE variant IN ('prefetch', 'control') GROUP BY variant;
  ```
- Per-source rule (`src/source-skip.ts`): `source_stats` counts every model run for a request that names its source
  video (runs, matched, notFound, ambiguous, tokens). A source with 50 or more runs and not one matched or ambiguous
  answer is a source TMDB has nothing from. `SOURCE_SKIP=on`: its titles are answered notFound without the model
  ("Skipped: this source's titles are not on TMDB.", not kept in `matches`, counted in `usage.skipped_source`), except
  a random 5% that still go to the model as variant `source-sample` (`usage.source_sampled`); a sampled match makes
  `matched` > 0 and the source is never skipped again. `SOURCE_SKIP=shadow` (the default for now): every title goes
  to the model, and the runs the rule would have skipped are counted by the model's answer (`usage.would_skip*`).
  Stats are read by primary key and kept 5 minutes per isolate. `usage.skipped` counts skip.ts answers.
- Cost columns: `matches.output_tokens` (Gemini candidates + thoughts; OpenAI output incl. reasoning), so input
  uncached = `tokens - cached_tokens - output_tokens`; `matches.category` and `matches.source` as sent.

  ```sql
  -- Daily cost by variant
  SELECT date(created, 'unixepoch') AS day, variant, COUNT(*) AS runs,
    SUM(tokens - cached_tokens - output_tokens) AS input_uncached, SUM(cached_tokens) AS input_cached, SUM(output_tokens) AS output
  FROM matches WHERE created > CAST(strftime('%s', 'now', '-14 days') AS INTEGER) AND variant != ''
  GROUP BY day, variant ORDER BY day DESC, variant;

  -- Answered without the model per day (skip.ts; the per-source rule and its sample)
  SELECT day, runs, skipped, skipped_source, source_sampled FROM usage ORDER BY day DESC LIMIT 14;

  -- Per-source rule in shadow: daily hit rate (share of all notFound runs it would have skipped) and recall loss
  WITH nf AS (SELECT date(created, 'unixepoch') AS day, COUNT(*) AS not_found_runs FROM matches WHERE status = 'notFound' GROUP BY day)
  SELECT u.day, u.would_skip, u.would_skip_not_found, nf.not_found_runs,
    ROUND(100.0 * u.would_skip_not_found / NULLIF(nf.not_found_runs, 0), 1) AS hit_rate_pct,
    u.would_skip_matched, u.would_skip_ambiguous, u.would_skip_matched + u.would_skip_ambiguous AS recall_loss, u.would_skip_tokens
  FROM usage u LEFT JOIN nf ON nf.day = u.day ORDER BY u.day DESC LIMIT 14;

  -- Sources the rule would skip now
  SELECT source, source_name, runs, tokens, datetime(last, 'unixepoch') AS last_run FROM source_stats
  WHERE runs >= 50 AND matched = 0 AND ambiguous = 0 ORDER BY runs DESC;

  -- Top sources by notFound share (30+ runs)
  SELECT source, source_name, runs, matched, ambiguous, not_found, ROUND(100.0 * not_found / runs, 1) AS not_found_pct, tokens
  FROM source_stats WHERE runs >= 30 ORDER BY not_found_pct DESC, runs DESC LIMIT 30;
  ```
- Limits: 200 runs a minute per IP (only cache misses). `DAILY_RUNS` (0 = none, the default) caps agent runs a day in all; the `usage` table counts them either way.

## Deploy

```sh
../../website/node_modules/.bin/wrangler d1 execute yingxia-tmdb --remote --file schema.sql
../../website/node_modules/.bin/wrangler secret put OPENAI_API_KEY
../../website/node_modules/.bin/wrangler secret put GEMINI_API_KEY # retained; only needed for Gemini
../../website/node_modules/.bin/wrangler secret put TMDB_TOKEN   # TMDB's v4 read access token
../../website/node_modules/.bin/wrangler secret put TRAKT_CLIENT_ID # Trakt app's client ID, for ratings
../../website/node_modules/.bin/wrangler deploy
```

Credentials belong in Worker secrets. For local development use an ignored `.dev.vars` file; never put keys in
`wrangler.jsonc`, app sources or the website. Missing selected-provider credentials fail explicitly; there is no
automatic fallback to another provider. Existing cached matches remain valid and are reused until expiry.

An existing database gets new columns and tables from `migrations/` (`wrangler d1 execute … --file migrations/…`).

Test: `node --test test/*.test.ts`. Try the matcher on real sources with the probe (from the repo root):
`swift run TVBoxProbe --tmdb-sample <subscription> <per source> > samples.jsonl`, then
`swift run TVBoxProbe --tmdb-check samples.jsonl [parallel]`, which prints one JSON line per video: the answer, the
steps, the time and how its episodes line up.

Check answers: `wrangler d1 execute yingxia-tmdb --remote --command "SELECT title, status, media_type, tmdb_id, season, confidence, reason FROM matches ORDER BY created DESC LIMIT 50"`.
Fix a wrong one by deleting its row; the next viewer asks again.

This product uses the TMDB API but is not endorsed or certified by TMDB.

### People and related browsing

`GET /v1/catalog/search?mode=profile&id=<person-id>&language=<language>` returns a localized person profile and combined movie/TV credits. Each work retains its full date, roles and contribution departments; duplicate cast/crew appearances merge by typed media identity. Undated works follow dated works.

Title details retain optional person IDs, `genreItems` (ID and localized name), and studio IDs with `network`/`company` kind. Related pages query the existing discover mode with `genres`, `networks` or `companies`, preserving media type, sorting and pagination. Platform IDs accept bounded positive integers instead of only the home page's preset brands. Profile requests share the catalog search limiter.

## Calendar

`GET /v1/calendar?kind=anime|tv&language=zh-CN[&region=all|cn|hktw|us|jp|kr|gb]` gives this week's airing calendar,
Monday to Sunday in China time (`timeZone`, `days[].date`, `days[].weekday` 1–7). Each item has `title`,
`originalTitle`, `cover`, and when the source knows them `airsAt` (ISO), `episode`, `season`, `rating`, `network`,
`bangumi` (bgm.tv ID), `tmdb` (`{type, id, season}`: the app's detail page can open it) and `links` (streaming sites).
`region` (series only, default `all`) picks where they are made. Code: `src/calendar.ts`.

Each kind tries its sources in order. A source that fails, or answers with less than a real week (under 20 anime or
10 series), is skipped for the next:

| kind  | 1st choice | then | then |
|-------|------------|------|------|
| anime | Bangumi `api.bgm.tv/calendar` (Chinese names, covers, ratings), timed and linked by bangumi-data, numbered by Simkl | Simkl's `data.simkl.in/calendar/anime.json`, named in Chinese and timed by bangumi-data | bangumi-data's broadcast rules alone (no covers) |
| tv    | TMDB `/discover/tv` by air date and origin country (no animation, news, daily soaps or talk shows; reality only for cn, hktw, kr). `all` = Chinese-language first, then US, GB, KR, JP, TW, HK, TH | TVmaze `/schedule/web` + `/schedule` for the region's countries (English or pinyin names, with episodes and times) | — |

AniList's airing schedule is not used: it answers 403 "You have been manually blocked" to every request from
Cloudflare Workers. bangumi-data comes per month (this month and this and the last season's first month) from
jsDelivr, or from raw.githubusercontent.com when jsDelivr fails. Requests that fail with a network error, 429 or 5xx
are tried once more. The answer says which source it came from (`source`, and `fallback: true` when it isn't the
first choice), what failed on the way (`issues`), and whom to credit (`attribution`: the app must show these; TVmaze
is CC BY-SA, bangumi-data CC BY).

Calendars are kept in D1 (`calendars`, one row per kind and language|region; anime names don't depend on the
language, so anime is kept once as `*`). A request is answered from D1; a calendar older than 6 hours (1 hour when it
came from a fallback) is rebuilt in the background. With none kept for this week a request waits for a build, and
when every source fails it gets the last calendar kept, moved onto this week by weekday, with `stale: true` and no
episode numbers. A failed build is not retried for 5 minutes. With nothing kept at all, it answers 502 with the
reasons. A build makes at most about 30 outside requests (Workers Free allows 50).

Add the table to an existing database with `migrations/0005-calendars.sql`.

## Client check: App Attest pass + build key (count mode)

Renamed forks (Greasy TV, 影栗, XiMPlayer…) ship our app under another name and call our Workers. Two proofs tell the
real app apart, app side `Sources/TVCore/ServerPass.swift`:

- **App Attest pass** (`X-Yingxia-Pass`, this Worker only): `src/attest.ts` + `src/attest-routes.ts`. Apple certifies a
  Secure Enclave key for our App ID (WWNM49L69R + our bundle IDs); we answer with a 14-day token. Can't be copied.
  Outcomes per day in D1 `attest_events` (`app-id:<hash>` = certified for someone else's App ID: a fork).
- **Build key** (`X-Yingxia-Sig`, every Worker): `src/client-auth.ts`, the same file in error-reports, apple-music,
  yingxia-accounts and yingxia-sources (test/client-auth-copies.test.ts keeps the app repo's copies equal). Release and
  device builds sign each request with an Ed25519 key that is in no repo: `~/.config/yingxia/script-keys/api1.key`,
  embedded by Scripts/generate-script-vault.sh. Public half in each Worker's `CLIENT_KEYS`. Covers what App Attest can't
  (Macs, devices without a Secure Enclave, our own IPAs re-signed); weaker, since it ships inside our builds.

`CLIENT_AUTH` per Worker: `count` (now: nothing refused) | `enforce` (app-only routes need a valid signature or pass;
401 "please update" otherwise) | `off`. Before enforcing a Worker, check its counts: browsers (`ua` Mozilla) on
app-only routes, and the share of `none` from current versions. Old versions without the key break when enforcing.

Counts: Analytics Engine dataset `yingxia_client_auth`, blobs = worker, route, sig (ok/none/bad/stale/unknown-key),
pass (tmdb only: absent/none:<why>/ok:<p|d>:<bundle>/bad/expired), bundle, name, ua, app|open. Query with the SQL API
(`POST https://api.cloudflare.com/client/v4/accounts/<account>/analytics_engine/sql`, wrangler's OAuth token works):

```sql
SELECT blob1 AS worker, blob3 AS sig, blob4 AS pass, blob6 AS name, blob7 AS ua, SUM(_sample_interval) AS requests
FROM yingxia_client_auth WHERE timestamp > NOW() - INTERVAL '1' DAY
GROUP BY worker, sig, pass, name, ua ORDER BY requests DESC LIMIT 50
```

D1 `attest_stats` (soft-mode counts of the first deploy, 12-20) is no longer written.

## Daily limit

`src/daily-limit.ts` caps clients without a valid App Attest pass at `DAILY_LIMIT` requests a day (UTC+8), then answers
429 `daily-limit` with `Retry-After` until the day turns. A pass for our own App ID (`ok:…`) is never limited. The rest
are counted in D1 `client_daily` (migration `0010-client-daily.sql`) under one key each:

- `app:<hash>`: a copy re-signed under someone else's App ID (the app reports `none:failed:app-id:<hash>`). One
  self-signed copy is one person's, so all its devices share the day.
- `ip:<address>`: anything else (versions before the pass, devices without App Attest, forks, other apps). IPv6 by /64.

The number: 12-21 an attested install made about 90 requests a day here (3.9 per install-hour over 24 h; re-signed
App IDs: median 67, at most 361), so `DAILY_LIMIT` = 500 ≈ 5×. `DAILY_LIMIT_MODE`: enforce | count | off.
`DAILY_LIMIT_ALLOW`: keys never limited, comma-separated. The daily cron drops rows older than a week.

A refused request: 429, `Retry-After`, header `X-Yingxia-Limit: <code> <reason>`, body
`{"error": "daily-limit", "code", "reason", "limit", "retryAfter", "message"}` (message in English + Chinese):

| code | reason | the request |
|------|--------|-------------|
| 42901 | `resigned-app` | re-signed under another App ID (counted by that App ID) |
| 42902 | `no-pass` | no pass header: a version before the pass, a fork or another app |
| 42903 | `no-attest` | the app says why it has none: device without App Attest, pass pending, attestation failed |
| 42904 | `bad-pass` | a forged, expired or unchecked pass |

### Banned clients

`BLOCKED_AGENTS` (src/block.ts): User-Agent prefixes refused outright, case-insensitive, comma-separated, before any
other check (pictures too): 403 `{"error": "blocked", "code": 40301, "reason": "banned-client"}`. Now `CarAuto/`:
one Tencent Cloud server (154.8.220.238) that relayed ~10k requests a day as "CarAuto/1.0 (iOS)" (12-21).

Who hit it:

```sql
SELECT key, n FROM client_daily WHERE day = (strftime('%s','now') + 28800) / 86400 ORDER BY n DESC LIMIT 30
```
