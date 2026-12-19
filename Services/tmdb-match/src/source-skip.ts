// Sources whose titles TMDB never has (adult sites, short-drama apps, music and gossip feeds): after enough model runs
// for a source with not one match, its titles are answered "not found" without the model. Every model run for a
// source video is counted in `source_stats`; one match or ambiguous answer ever turns the rule off for that source.
// With "on", a small share of the titles it would skip still goes to the model, so a source that starts having real
// titles gets its first match and is never skipped again. SOURCE_SKIP (wrangler.jsonc): "on"; "shadow" = every title
// still goes to the model, and the ones the rule would skip are counted by the model's answer (usage.would_skip*), to
// measure its hit rate and what it would lose; "off".

export type SourceSkipMode = "on" | "shadow" | "off";
export const sourceSkipMode = (value: string | undefined): SourceSkipMode => (value === "on" || value === "shadow" ? value : "off");

/** Model runs a source needs, all "not found", before its titles are skipped. */
export const MIN_RUNS = 50;
/** Of the titles that would be skipped, the share still sent to the model. */
export const SAMPLE = 0.05;

export interface SourceStats {
  runs: number;
  matched: number;
  ambiguous: number;
}

export const SKIP_REASON = "Skipped: this source's titles are not on TMDB.";

/** skip: answer "not found" now; sample: would skip, but the model answers (and its answer counts); shadow: would skip
 * in "on"; null: the model answers as usual. `random` in [0, 1). */
export function sourceSkip(stats: SourceStats | null, mode: SourceSkipMode, random = Math.random()): "skip" | "sample" | "shadow" | null {
  if (mode === "off" || !stats) return null;
  if (stats.runs < MIN_RUNS || stats.matched > 0 || stats.ambiguous > 0) return null;
  if (mode === "shadow") return "shadow";
  return random < SAMPLE ? "sample" : "skip";
}
