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
