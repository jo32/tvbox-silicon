-- Which variant of the PREFETCH_PERCENT canary answered (src/prefetch.ts): prefetch | control; '' for older answers.
ALTER TABLE matches ADD COLUMN variant TEXT NOT NULL DEFAULT '';
