-- One row per error group per upload; the app has already summed repeats into `count`.
CREATE TABLE IF NOT EXISTS reports (
  id INTEGER PRIMARY KEY,
  received INTEGER NOT NULL,   -- unix seconds
  install TEXT NOT NULL,       -- random per install, nothing else identifies it
  platform TEXT NOT NULL,      -- macos, ios, tvos
  os TEXT NOT NULL,
  model TEXT NOT NULL DEFAULT '',  -- hardware model, e.g. AppleTV14,1 (added 2026-10-16: migrations/0002)
  lang TEXT NOT NULL DEFAULT '',   -- the app's language
  app TEXT NOT NULL,
  build TEXT NOT NULL,
  country TEXT NOT NULL,
  signature TEXT NOT NULL,     -- groups one bug across installs and versions
  category TEXT NOT NULL,
  message TEXT NOT NULL,
  count INTEGER NOT NULL,
  first INTEGER NOT NULL,
  last INTEGER NOT NULL
);
-- The only index: each one costs a write per row.
CREATE INDEX IF NOT EXISTS reports_received ON reports(received);

-- Feedback sent from Settings, one row per GitHub issue: caps how much one install (and everyone)
-- can post a day, and ties an issue to the install's error reports. Kept 30 days like the reports.
CREATE TABLE IF NOT EXISTS feedback (
  id INTEGER PRIMARY KEY,
  received INTEGER NOT NULL,   -- unix seconds
  install TEXT NOT NULL,
  platform TEXT NOT NULL,
  app TEXT NOT NULL,
  issue INTEGER NOT NULL       -- the GitHub issue number
);
CREATE INDEX IF NOT EXISTS feedback_received ON feedback(received);

-- Pictures, videos and logs uploaded with feedback (/v1/feedback/uploads), one row per file in the FILES
-- bucket: caps how much one install (and everyone) can upload a day, and ties each file to its issue.
-- Rows go after 30 days; a file no message took goes (with its row) after a day, a log after 30 days.
CREATE TABLE IF NOT EXISTS uploads (
  id TEXT PRIMARY KEY,         -- random, also the file's name
  received INTEGER NOT NULL,   -- unix seconds
  install TEXT NOT NULL,
  kind TEXT NOT NULL,          -- image, video or log
  type TEXT NOT NULL,          -- its content type
  size INTEGER NOT NULL,       -- bytes
  key TEXT NOT NULL,           -- where it is in the bucket
  issue INTEGER                -- the GitHub issue it went with; null until the message is sent
);
CREATE INDEX IF NOT EXISTS uploads_received ON uploads(received);

-- Add Details (/v1/feedback/details): each issue's key, as a SHA-256 hash. The app that sent the issue was given the
-- key and is the only one that can add to it. Kept as long as the issue: a hash and a number, nothing about the install.
CREATE TABLE IF NOT EXISTS feedback_keys (
  issue INTEGER PRIMARY KEY,   -- the GitHub issue number
  hash TEXT NOT NULL,          -- hex SHA-256 of the key
  created INTEGER NOT NULL     -- unix seconds
);
-- What was added, one row per comment: caps how much one install, one issue and everyone can add a day. 30 days.
CREATE TABLE IF NOT EXISTS feedback_details (
  id INTEGER PRIMARY KEY,
  received INTEGER NOT NULL,   -- unix seconds
  install TEXT NOT NULL,
  issue INTEGER NOT NULL,
  comment INTEGER NOT NULL     -- the GitHub comment id
);
CREATE INDEX IF NOT EXISTS feedback_details_received ON feedback_details(received);

-- The subscriptions the app sent with a message: the public issue says only how many there are, the developer reads the
-- list here (Scripts/error-reports.py --issue). Addresses are domains only. Kept 30 days like the reports.
CREATE TABLE IF NOT EXISTS feedback_subscriptions (
  id INTEGER PRIMARY KEY,
  received INTEGER NOT NULL,   -- unix seconds
  issue INTEGER NOT NULL,      -- the GitHub issue number
  list TEXT NOT NULL           -- as the app wrote it
);
CREATE INDEX IF NOT EXISTS feedback_subscriptions_received ON feedback_subscriptions(received);

-- The store's "I Want One" (/v1/wishes): who wants something that isn't on sale yet, one row per install and thing, gone
-- when they take it back. Kept until the thing is on sale; the country is where it would be shipped.
CREATE TABLE IF NOT EXISTS wishes (
  item TEXT NOT NULL,          -- shirt or bundle
  install TEXT NOT NULL,       -- random per install, nothing else identifies it
  platform TEXT NOT NULL,
  country TEXT NOT NULL,
  created INTEGER NOT NULL,    -- unix seconds
  PRIMARY KEY (item, install)
) WITHOUT ROWID;
