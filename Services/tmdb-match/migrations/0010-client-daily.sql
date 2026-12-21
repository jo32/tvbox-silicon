-- Daily request counts of clients without a valid App Attest pass (src/daily-limit.ts). day = days since 1970 in UTC+8.
CREATE TABLE IF NOT EXISTS client_daily (
  day INTEGER NOT NULL,
  key TEXT NOT NULL,            -- app:<App ID hash> | ip:<IPv4 or IPv6 /64>
  n INTEGER NOT NULL,
  PRIMARY KEY (day, key)
) WITHOUT ROWID;
