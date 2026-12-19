// node --test test/*.test.ts
import assert from "node:assert/strict";
import { test } from "node:test";
import { identify } from "../src/agent.ts";
import { MIN_RUNS, SAMPLE, sourceSkip, sourceSkipMode } from "../src/source-skip.ts";
import { TMDB } from "../src/tmdb.ts";

const stats = (runs: number, matched = 0, ambiguous = 0) => ({ runs, matched, ambiguous });

test("a source is skipped only after 50 runs without a single match or ambiguous answer", () => {
  assert.equal(MIN_RUNS, 50);
  assert.equal(sourceSkip(stats(49), "on", 0.5), null);
  assert.equal(sourceSkip(stats(50), "on", 0.5), "skip");
  assert.equal(sourceSkip(stats(5000), "on", 0.5), "skip");
  // One match or ambiguous answer ever, and the source always goes to the model.
  assert.equal(sourceSkip(stats(5000, 1), "on", 0.5), null);
  assert.equal(sourceSkip(stats(5000, 0, 1), "on", 0.5), null);
  // A source with no runs yet, or a failed read, gets no decision.
  assert.equal(sourceSkip(null, "on", 0.5), null);
});

test("with on, a sample of would-be skips still goes to the model; shadow and off never skip", () => {
  assert.equal(SAMPLE, 0.05);
  assert.equal(sourceSkip(stats(60), "on", 0), "sample");
  assert.equal(sourceSkip(stats(60), "on", 0.049), "sample");
  assert.equal(sourceSkip(stats(60), "on", 0.05), "skip");
  const draws = Array.from({ length: 10000 }, (_, index) => sourceSkip(stats(60), "on", index / 10000));
  assert.equal(draws.filter((value) => value === "sample").length, 500);
  // Shadow: every would-be skip runs (no sampling) and is counted.
  assert.equal(sourceSkip(stats(60), "shadow", 0.5), "shadow");
  assert.equal(sourceSkip(stats(60), "shadow", 0), "shadow");
  assert.equal(sourceSkip(stats(60, 1), "shadow", 0.5), null);
  assert.equal(sourceSkip(stats(60), "off", 0.5), null);
  assert.equal(sourceSkipMode("on"), "on");
  assert.equal(sourceSkipMode("shadow"), "shadow");
  assert.equal(sourceSkipMode(undefined), "off");
  assert.equal(sourceSkipMode("yes"), "off");
});

test("a sampled match turns the rule off for that source", () => {
  // What source_stats holds after the sampled run matched.
  const before = stats(80);
  assert.equal(sourceSkip(before, "on", 0.5), "skip");
  const after = { ...before, runs: before.runs + 1, matched: 1 };
  for (const random of [0, 0.03, 0.5, 0.99]) assert.equal(sourceSkip(after, "on", random), null);
});

test("identify sums the model's output tokens: Gemini candidates and thoughts", async () => {
  const tmdb = new TMDB("t", async () => Response.json({ results: [] }), null);
  const turns = [
    { parts: [{ functionCall: { name: "search", args: { query: "x", type: "multi" }, id: "s" } }], usage: { totalTokenCount: 1000, cachedContentTokenCount: 600, candidatesTokenCount: 20, thoughtsTokenCount: 30 } },
    { parts: [{ functionCall: { name: "submit", args: { status: "notFound", confidence: 0, reason: "x" }, id: "f" } }], usage: { totalTokenCount: 1200, candidatesTokenCount: 15 } },
  ];
  const fetcher = async () => {
    const turn = turns.shift()!;
    return Response.json({ candidates: [{ content: { role: "model", parts: turn.parts } }], usageMetadata: turn.usage });
  };
  const outcome = await identify({ title: "x" }, tmdb, { key: "k", model: "m", fetcher }, () => {});
  assert.equal(outcome.tokens, 2200);
  assert.equal(outcome.cachedTokens, 600);
  assert.equal(outcome.outputTokens, 65);
});

test("identify takes OpenAI's output tokens, reasoning included", async () => {
  const tmdb = new TMDB("t", async () => Response.json({ results: [] }), null);
  const config = {
    provider: "openai" as const, key: "k", model: "gpt-6-luna",
    fetcher: async () => Response.json({ status: "completed", output: [{ type: "function_call", id: "fc", call_id: "1", name: "submit", arguments: JSON.stringify({ status: "notFound", confidence: 0, reason: "x" }) }],
      usage: { total_tokens: 500, output_tokens: 42, output_tokens_details: { reasoning_tokens: 30 } } }),
  };
  const outcome = await identify({ title: "x" }, tmdb, config, () => {});
  assert.equal(outcome.outputTokens, 42);
});
