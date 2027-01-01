-- The subscriptions the app sent with a message: the public issue says only how many there are, the developer reads the
-- list here (Scripts/error-reports.py --issue). Addresses are domains only. Kept 30 days like the reports.
CREATE TABLE IF NOT EXISTS feedback_subscriptions (
  id INTEGER PRIMARY KEY,
  received INTEGER NOT NULL,   -- unix seconds
  issue INTEGER NOT NULL,      -- the GitHub issue number
  list TEXT NOT NULL           -- as the app wrote it
);
CREATE INDEX IF NOT EXISTS feedback_subscriptions_received ON feedback_subscriptions(received);
