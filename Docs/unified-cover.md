# Unified covers across playback lines

One film often appears on several playback lines (sources) with different cover fields: the Quark 2 line returns a
valid `vod_pic`, while the others answer with an empty or missing one. The app then shows no cover on those lines.
This module unifies the cover **per resource** so every line can show the same picture, without touching playback
addresses, episode lists or line order.

## Where it lives

- `Sources/TVCore/UnifiedCover.swift` — pure value logic: resource keys, field priority, URL validation, merge,
  proxy routing and the report. No I/O, fully unit-tested.
- `Sources/TVCore/UnifiedCoverResolver.swift` — reads cover fields out of a TVBox detail entry or a page head
  (`og:image`) into `CoverLine`s. Network fetching stays with the caller.
- `Sources/TVCore/UnifiedCoverProtection.swift` — the per-device "protected" marks for covers the viewer set by hand.

## Rules

1. **Resource key** — `vod_id` when the answer has one (sources reuse it across lines), otherwise a normalized title:
   half-width, Simplified, lower case, with spaces, punctuation, resolution and edition suffixes (`4K`, `1080P`,
   `国语`, …) folded. So `THE MATRIX 4K` and `the matrix 1080p` merge into one resource.
2. **Field priority** — `vod_pic > cover > poster > pic > thumb > og:image`. The highest-priority valid URL wins.
3. **Valid URL** — non-empty, `http`/`https`, with a host, and not a known placeholder (`noimage`, `default`,
   `placeholder`, `data:`/1×1 pixels, `…/null`).
4. **Fill only blanks** — a line that already has a usable cover keeps it; only lines with no usable cover are filled
   from the resource's main cover. A cover marked **protected** (set by hand) is never replaced and is never offered
   as the source for other lines.
5. **Anti-hotlink proxy** — a winning cover on a referer-bound host or with a signed query is routed through the app's
   `/images` proxy (`?url=<original>`) before it is emitted, so the raw image host is not exposed.
6. **No cover anywhere** — the resource is marked missing and counted in the pending list. No placeholder, screenshot
   or generated picture is ever substituted.
7. **Incremental only** — existing covers are never overwritten in bulk; only empty values are filled.

## Output

The report is a table with exactly the requested columns:

| vod_id | 片名 | 主封面URL | 已补全线路 | 仍缺封面线路 | 来源线路 |
| --- | --- | --- | --- | --- | --- |
| 42 | 影片一 | https://img/q.jpg | 线路B、线路C | — | 夸克2 |
| 43 | 缺封面 | — | — | 线路A、线路B | — |
| 44 | 影片二 | https://worker.example/images?url=… | — | — | 夸克2 |

And a summary:

| 总资源数 | 封面覆盖率 | 缺封面条数 | 代理转发条数 |
| --- | --- | --- | --- |
| 3 | 66.7% | 1 | 1 |

Build it with `UnifiedCover.unify(lines, proxyBase:)`; the returned `CoverReport` carries the rows and the four counts
(`coverage` is a 0...1 fraction).

## Integration

The detail page's Change Source list already groups a resource's lines into `SourceTitleMatch.Candidate`s. When the
answers arrive, feed each line's detail fields through `UnifiedCoverResolver`, mark any resource in
`UnifiedCoverProtection`, and merge. Apply the resulting `coverURL` only to lines with `Video.poster == nil`
(`Video.keepingPoster`) so existing and protected covers stay untouched.

## Checks

Run `swift test` (CI / macOS). Unit tests cover keys, normalization, field priority, placeholder rejection, fill-only,
protected behaviour, cross-line merge, missing resources, proxy routing and the report columns/statistics.
