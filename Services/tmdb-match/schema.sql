-- One answer per source title (key = version|title|year|type, see cacheKey in src/index.ts), shared by every viewer.
CREATE TABLE IF NOT EXISTS matches (
  key TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  year TEXT,
  type TEXT,
  status TEXT NOT NULL,          -- matched | ambiguous | notFound
  media_type TEXT,               -- tv | movie, when matched
  tmdb_id INTEGER,
  season INTEGER,
  numbering TEXT NOT NULL,       -- season | absolute
  episode_offset INTEGER NOT NULL DEFAULT 0, -- TMDB episodes before the source's first, when TMDB merges two seasons into one
  confidence REAL NOT NULL,
  unmatched TEXT NOT NULL,       -- words of the source title outside the TMDB name, e.g. 第四季
  reason TEXT NOT NULL,          -- the model's one-line reason, for checking answers by hand
  candidates TEXT NOT NULL,      -- JSON: cards of the other plausible works
  model TEXT NOT NULL,
  turns INTEGER NOT NULL,
  requests INTEGER NOT NULL,     -- TMDB requests the run made
  tokens INTEGER NOT NULL,
  cached_tokens INTEGER NOT NULL DEFAULT 0, -- of those, read from Gemini's context cache (a tenth of the price)
  millis INTEGER NOT NULL,
  created INTEGER NOT NULL,
  expires INTEGER NOT NULL,
  hits INTEGER NOT NULL DEFAULT 0,
  variant TEXT NOT NULL DEFAULT '', -- prefetch | control: the PREFETCH_PERCENT canary (src/prefetch.ts); source-sample
  category TEXT NOT NULL DEFAULT '', -- the source's category as sent
  source TEXT NOT NULL DEFAULT '',   -- the source's key, when the request names the video
  output_tokens INTEGER NOT NULL DEFAULT 0 -- of tokens, the model's output (Gemini candidates + thoughts)
);
CREATE INDEX IF NOT EXISTS matches_expires ON matches (expires);

-- Agent runs per UTC day, against DAILY_RUNS.
CREATE TABLE IF NOT EXISTS usage (
  day TEXT PRIMARY KEY,
  runs INTEGER NOT NULL DEFAULT 0,
  skipped INTEGER NOT NULL DEFAULT 0,        -- answered by skip.ts without the model
  skipped_source INTEGER NOT NULL DEFAULT 0, -- answered by the per-source rule (shadow: would have been)
  source_sampled INTEGER NOT NULL DEFAULT 0, -- would-be per-source skips sent to the model anyway
  would_skip INTEGER NOT NULL DEFAULT 0,     -- SOURCE_SKIP=shadow: runs the per-source rule would have skipped,
  would_skip_not_found INTEGER NOT NULL DEFAULT 0, -- by the model's answer,
  would_skip_matched INTEGER NOT NULL DEFAULT 0,
  would_skip_ambiguous INTEGER NOT NULL DEFAULT 0,
  would_skip_tokens INTEGER NOT NULL DEFAULT 0     -- and their tokens
);

-- Model runs per source (the subscription's source key), for the per-source rule (src/source-skip.ts).
CREATE TABLE IF NOT EXISTS source_stats (
  source TEXT PRIMARY KEY,
  source_name TEXT NOT NULL,
  runs INTEGER NOT NULL DEFAULT 0,
  matched INTEGER NOT NULL DEFAULT 0,
  not_found INTEGER NOT NULL DEFAULT 0,
  ambiguous INTEGER NOT NULL DEFAULT 0,
  tokens INTEGER NOT NULL DEFAULT 0,
  last INTEGER NOT NULL DEFAULT 0
);

-- Source videos found to be a TMDB work, for the reverse lookup (GET /v1/sources): one row per source video.
-- via: agent (a matched answer) or viewer (picked in the app); an agent answer never replaces a viewer's pick.
CREATE TABLE IF NOT EXISTS links (
  source TEXT NOT NULL,          -- the source's key in the subscription
  item TEXT NOT NULL,            -- the video's ID on that source
  source_name TEXT NOT NULL,
  title TEXT NOT NULL,
  year TEXT,
  media_type TEXT NOT NULL,
  tmdb_id INTEGER NOT NULL,
  season INTEGER,
  via TEXT NOT NULL,
  seen INTEGER NOT NULL,
  PRIMARY KEY (source, item)
);
CREATE INDEX IF NOT EXISTS links_work ON links (tmdb_id, media_type, seen DESC);

-- Gemini context caches of the agent's prefix (instructions and tools), by a hash of the prefix and model.
CREATE TABLE IF NOT EXISTS gemini_cache (
  version TEXT PRIMARY KEY,
  name TEXT NOT NULL,            -- cachedContents/…
  expires INTEGER NOT NULL
);

-- The week's airing calendars (GET /v1/calendar), one per kind and language (anime: '*'), rebuilt every few hours.
CREATE TABLE IF NOT EXISTS calendars (
  kind TEXT NOT NULL,            -- anime | tv
  language TEXT NOT NULL,
  source TEXT NOT NULL,          -- bangumi | anilist | bangumi-data | tmdb | tvmaze
  built INTEGER NOT NULL,
  body TEXT NOT NULL,            -- JSON, as served
  PRIMARY KEY (kind, language)
);

-- Other sites' scores for a TMDB title from Trakt (src/ratings.ts), kept a day. key = tv:<id> | movie:<id>.
CREATE TABLE IF NOT EXISTS trakt_ratings (
  key TEXT PRIMARY KEY,
  body TEXT NOT NULL,            -- JSON ratings, or null when Trakt has none worth showing
  expires INTEGER NOT NULL
);

-- Douban titles' TMDB titles for Discover's Douban rows (src/douban-tmdb.ts). tmdb = JSON search result, or NULL when
-- TMDB has none that fits. checked = unix seconds; a match is looked up again after 30 days, a miss after 3.
CREATE TABLE IF NOT EXISTS douban_tmdb (
  douban_id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  tmdb TEXT,
  checked INTEGER NOT NULL
);

-- Server pass (src/attest.ts, src/attest-routes.ts): App Attest keys, and soft-mode counts of what requests carried.
CREATE TABLE IF NOT EXISTS attest_keys (
  key_id TEXT PRIMARY KEY,      -- base64 SHA-256 of the key's public point (Apple's key ID)
  public_key TEXT NOT NULL,     -- base64 SPKI, for later assertions
  app_id TEXT NOT NULL,         -- team.bundle Apple certified it for
  environment TEXT NOT NULL,    -- production | development
  counter INTEGER NOT NULL,     -- last assertion counter
  created INTEGER NOT NULL,
  seen INTEGER NOT NULL
);

-- Sampled request counts (n already scaled by ATTEST_LOG_SAMPLE). pass: absent | none:<why> | ok:<env>:<bundle> | bad | expired.
CREATE TABLE IF NOT EXISTS attest_stats (
  day TEXT NOT NULL,
  route TEXT NOT NULL,
  pass TEXT NOT NULL,
  bundle TEXT NOT NULL,
  name TEXT NOT NULL,
  ua TEXT NOT NULL,
  n INTEGER NOT NULL,
  PRIMARY KEY (day, route, pass, bundle, name, ua)
);

-- Attest/assert outcomes per day: ok:<env>, or the reason it was refused (app-id:<hash>, chain, nonce…).
CREATE TABLE IF NOT EXISTS attest_events (
  day TEXT NOT NULL,
  kind TEXT NOT NULL,
  result TEXT NOT NULL,
  n INTEGER NOT NULL,
  PRIMARY KEY (day, kind, result)
);

-- Daily request counts of clients without a valid App Attest pass (src/daily-limit.ts). day = days since 1970 in UTC+8.
CREATE TABLE IF NOT EXISTS client_daily (
  day INTEGER NOT NULL,
  key TEXT NOT NULL,            -- app:<App ID hash> | ip:<IPv4 or IPv6 /64>
  n INTEGER NOT NULL,
  PRIMARY KEY (day, key)
) WITHOUT ROWID;
