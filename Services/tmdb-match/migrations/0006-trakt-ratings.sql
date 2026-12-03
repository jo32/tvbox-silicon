-- Other sites' scores for a TMDB title from Trakt (src/ratings.ts), kept a day. key = tv:<id> | movie:<id>.
CREATE TABLE IF NOT EXISTS trakt_ratings (
  key TEXT PRIMARY KEY,
  body TEXT NOT NULL,            -- JSON ratings, or null when Trakt has none worth showing
  expires INTEGER NOT NULL
);
