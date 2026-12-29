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
