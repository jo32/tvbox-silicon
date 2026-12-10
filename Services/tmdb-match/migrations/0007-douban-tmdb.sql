-- Douban titles' TMDB titles for Discover's Douban rows (src/douban-tmdb.ts). tmdb = JSON search result, or NULL when
-- TMDB has none that fits. checked = unix seconds; a match is looked up again after 30 days, a miss after 3.
CREATE TABLE IF NOT EXISTS douban_tmdb (
  douban_id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  tmdb TEXT,
  checked INTEGER NOT NULL
);
