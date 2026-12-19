-- Which variant of the PREFETCH_PERCENT canary answered (src/prefetch.ts): prefetch | control | source-sample (a run
-- the per-source rule would have skipped, src/source-skip.ts); '' for older answers.
ALTER TABLE matches ADD COLUMN variant TEXT NOT NULL DEFAULT '';
-- The source's category as sent, the source's key (when the request names the video), and the model's output tokens
-- (Gemini candidates + thoughts; OpenAI output incl. reasoning), for cost by variant and source.
ALTER TABLE matches ADD COLUMN category TEXT NOT NULL DEFAULT '';
ALTER TABLE matches ADD COLUMN source TEXT NOT NULL DEFAULT '';
ALTER TABLE matches ADD COLUMN output_tokens INTEGER NOT NULL DEFAULT 0;
-- Requests answered without the model by skip.ts (words, codes, categories) and by the per-source rule
-- (src/source-skip.ts, SOURCE_SKIP=on); source_sampled = its would-be skips sent to the model anyway (on).
-- would_skip*: SOURCE_SKIP=shadow, runs the per-source rule would have skipped, by the model's answer, and their tokens.
ALTER TABLE usage ADD COLUMN skipped INTEGER NOT NULL DEFAULT 0;
ALTER TABLE usage ADD COLUMN skipped_source INTEGER NOT NULL DEFAULT 0;
ALTER TABLE usage ADD COLUMN source_sampled INTEGER NOT NULL DEFAULT 0;
ALTER TABLE usage ADD COLUMN would_skip INTEGER NOT NULL DEFAULT 0;
ALTER TABLE usage ADD COLUMN would_skip_not_found INTEGER NOT NULL DEFAULT 0;
ALTER TABLE usage ADD COLUMN would_skip_matched INTEGER NOT NULL DEFAULT 0;
ALTER TABLE usage ADD COLUMN would_skip_ambiguous INTEGER NOT NULL DEFAULT 0;
ALTER TABLE usage ADD COLUMN would_skip_tokens INTEGER NOT NULL DEFAULT 0;
-- Model runs per source (the subscription's source key), for the per-source rule (src/source-skip.ts).
CREATE TABLE IF NOT EXISTS source_stats (
  source TEXT PRIMARY KEY,
  source_name TEXT NOT NULL,
  runs INTEGER NOT NULL DEFAULT 0,
  matched INTEGER NOT NULL DEFAULT 0,
  not_found INTEGER NOT NULL DEFAULT 0,
  ambiguous INTEGER NOT NULL DEFAULT 0,
  tokens INTEGER NOT NULL DEFAULT 0,
  last INTEGER NOT NULL DEFAULT 0  -- unix seconds of the last run
);
