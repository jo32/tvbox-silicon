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
