import Foundation

/// One line's cover answer for a resource, as read from a source's detail (`vod_pic` and friends) or its page head
/// (`og:image`). Only cover data lives here: playback addresses, episode lists and line order are never touched.
public struct CoverLine: Sendable, Hashable {
    /// The line/source that answered (its key), kept only for the report's "source line" column.
    public let line: String
    /// The source's `vod_id` for the title; empty when the answer had none.
    public let vodID: String
    public let title: String
    /// Cover candidates by field name, in the order the answer wrote them. `UnifiedCover.fieldPriority` decides which
    /// one wins, not this dictionary's order.
    public let fields: [String: String]
    /// A cover the viewer set by hand. It is protected: never replaced, and never offered to other lines.
    public var protectedCover: Bool

    public init(line: String, vodID: String, title: String, fields: [String: String], protectedCover: Bool = false) {
        self.line = line; self.vodID = vodID; self.title = title; self.fields = fields; self.protectedCover = protectedCover
    }
}

/// The merged card for one resource across all its lines, plus the bookkeeping the report needs.
public struct MergedCover: Sendable, Hashable {
    public let key: String
    public let vodID: String
    public let title: String
    /// The URL shared by every line that had no usable cover, or nil when no line had one.
    public let coverURL: URL?
    /// The line the winning cover came from; nil when the resource has no cover.
    public let sourceLine: String?
    /// Lines whose empty cover was filled from `coverURL`.
    public let filledLines: [String]
    /// Lines still without a cover after merging (a run with no usable cover at all).
    public let missingLines: [String]
    /// Lines that kept a cover of their own — either one they already had or one the viewer protected.
    public let keptLines: [String]
    /// Whether `coverURL` was routed through the image proxy.
    public let proxied: Bool

    public var missing: Bool { coverURL == nil }
}

/// One row of the cover-merge report, matching the requested columns exactly.
public struct CoverReportRow: Sendable, Hashable {
    public let vodID: String
    public let title: String
    public let coverURL: String
    public let filledLines: String
    public let missingLines: String
    public let sourceLine: String
}

public struct CoverReport: Sendable, Hashable {
    public let rows: [CoverReportRow]
    public let totalResources: Int
    public let coveredResources: Int
    public let missingResources: Int
    public let proxiedResources: Int

    /// Coverage as a fraction in 0...1; 0 when there are no resources.
    public var coverage: Double { totalResources == 0 ? 0 : Double(coveredResources) / Double(totalResources) }
}

/// Unifies each resource's cover across all its playback lines.
///
/// A resource is identified by its `vod_id` when present, otherwise by a normalized title (spaces, resolution
/// suffixes and case folded) so the same film from different sources folds together. Of every line's answer the
/// highest-priority valid URL becomes the resource's main cover; lines that had no usable cover are filled from it.
/// A cover already present on a line is never replaced, and a viewer-protected cover is neither replaced nor used as
/// the source for others. Lines with no image at all are reported as missing — no placeholder or generated picture is
/// ever invented. If the winning URL needs anti-hotlink handling it is routed through the `/images` proxy before it
/// is emitted, so the raw image host is not exposed.
public enum UnifiedCover {
    /// Cover field priority, highest first. `og:image` is included for page-head answers.
    public static let fieldPriority = ["vod_pic", "cover", "poster", "pic", "thumb", "og:image"]

    /// Strings that mark a "no picture" placeholder rather than a real cover.
    private static let placeholders: Set<String> = [
        "", "null", "nil", "none", "no", "nopicture", "noimage", "no-picture", "no-image", "default",
        "defaultimage", "default-image", "placeholder", "blank", "empty", "transparent", "loading", "tbd", "n/a", "na",
    ]

    /// A 1x1 (or near-1x1) transparent GIF/PNG is a common placeholder; reject it by its well-known forms.
    private static let transparentPixels: Set<String> = [
        "data:image/gif;base64,r0lgodlhaqabaaaaaaaaaaaaa",
        "data:image/png;base64,ivborgw0kgoaaaansuhjcayaaaaaaaaaaaacwmacaaaaaaaaaaaaaadwlraaaaaelftkqugc",
    ]

    /// The resource key: `vod_id` when the answer gave one (sources reuse it across lines), otherwise the normalized
    /// title. Returns nil for an answer that identifies neither.
    public static func resourceKey(vodID: String, title: String) -> String? {
        let id = vodID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { return "id:" + id }
        let name = normalizedTitle(title)
        return name.isEmpty ? nil : "name:" + name
    }

    /// Every key a line answers to. Two lines belong to one resource when they share **any** key: the same `vod_id`
    /// (an aggregator reuses it across its lines) or the same normalized title (different sources list the film under
    /// different ids). A line with neither identifies nothing and is dropped by `merge`.
    public static func resourceKeys(vodID: String, title: String) -> [String] {
        var keys: [String] = []
        let id = vodID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { keys.append("id:" + id) }
        let name = normalizedTitle(title)
        if !name.isEmpty { keys.append("name:" + name) }
        return keys
    }

    /// Lower case, half-width, Traditional folded to Simplified, with spaces, punctuation, resolution and edition
    /// suffixes dropped, so "The Matrix 4K", "THE_MATRIX 1080P" and "黑客帝国" fold to one comparison key.
    public static func normalizedTitle(_ text: String) -> String {
        var value = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        value = value.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? value
        value = value.lowercased()
        value = stripSuffixes(value)
        return String(value.filter { $0.isLetter || $0.isNumber })
    }

    /// Resolution / edition words repeated at the end of a title by different sources. Only stripped at the tail so
    /// a name such as "1080P 生死时速" keeps its number.
    private static func stripSuffixes(_ value: String) -> String {
        var result = value
        for _ in 0..<3 {
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            var changed = false
            for suffix in ["4k", "1080p", "720p", "2160p", "480p", "bluray", "blu-ray", "remux", "hdr", "h265", "h264", "x264", "x265", "国配", "国语", "粤语", "双语", "修复版", "未删减", "剧场版"] {
                if lower.hasSuffix(suffix), lower.count > suffix.count {
                    result = String(trimmed.dropLast(suffix.count))
                    changed = true
                    break
                }
            }
            if !changed {
                let tail = String(trimmed.reversed().prefix { !$0.isWhitespace && !$0.isPunctuation }.reversed())
                if ["4k", "1080p", "720p", "2160p"].contains(tail.lowercased()), tail.count < trimmed.count {
                    result = String(trimmed.dropLast(tail.count))
                    changed = true
                }
            }
            guard changed else { break }
        }
        return result
    }

    /// Whether `raw` is a usable cover address: an http(s) URL that is not a known placeholder. Other schemes (data,
    /// file, ftp), relative paths and blank strings are all rejected — none of them can be shown as a cover.
    public static func isValidCover(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), !host.isEmpty else { return false }
        let lowered = text.lowercased()
        guard !placeholders.contains(lowered), !transparentPixels.contains(lowered) else { return false }
        let path = url.path(percentEncoded: false).lowercased()
        guard !["null", "none", "noimage", "no-image", "placeholder", "default", "blank"].contains(path) else { return false }
        return true
    }

    /// The highest-priority valid cover in `fields`, with the field it came from. Protected fields are not considered
    /// by the caller; this function only ranks what it is given.
    public static func bestCover(in fields: [String: String]) -> (url: URL, field: String)? {
        for field in fieldPriority {
            guard let raw = fields[field], isValidCover(raw), let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
            else { continue }
            return (url, field)
        }
        return nil
    }

    /// A line already has a cover when any of its fields is a valid URL — a cover kept from an earlier open counts,
    /// so it is not replaced by another line's.
    public static func lineHasCover(_ line: CoverLine) -> Bool { bestCover(in: line.fields) != nil }

    /// Whether `url` should go through the `/images` proxy. Hosts that hand out referer-bound image addresses, and
    /// addresses carrying a signed query, would leak the raw image host (or fail to load) if emitted directly.
    public static func needsProxy(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        let refererBound = ["img.alicdn.com", "alicdn.com", "tbcdn.cn", "qpic.cn", "qq.com", "weibo.com", "sinaimg.cn",
                            "bdstatic.com", "baidu.com", "360buyimg.com", "jd.com", "doubanio.com", "itc.cn", "3600cdn.com"]
        if refererBound.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        let query = url.query(percentEncoded: false)?.lowercased() ?? ""
        return ["sign=", "token=", "auth=", "expires=", "seckey=", "signature="].contains { query.contains($0) }
    }

    /// The public proxy address for `url`. Raw image hosts are never emitted for a URL that `needsProxy`.
    /// `base` is the app's image-proxy root (e.g. `https://worker.example/images`); the original goes in `url`.
    public static func proxied(_ url: URL, base: URL) -> URL? {
        guard needsProxy(url) else { return url }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return components?.url
    }

    /// Merges `lines` into one card per resource, preserving first-seen order. Lines sharing a `vod_id` or a normalized
    /// title fold together (a union-find over both keys). Protected lines are skipped both as fill targets and as cover
    /// sources; lines that already have a cover keep theirs. Missing resources get no image.
    public static func merge(_ lines: [CoverLine], proxyBase: URL? = nil) -> [MergedCover] {
        var parent = Array(0..<lines.count)
        func root(_ index: Int) -> Int {
            var i = index
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        func union(_ a: Int, _ b: Int) {
            let (x, y) = (root(a), root(b))
            guard x != y else { return }
            parent[max(x, y)] = min(x, y)
        }
        var keyOwner: [String: Int] = [:]
        for (index, line) in lines.enumerated() {
            for key in resourceKeys(vodID: line.vodID, title: line.title) {
                if let owner = keyOwner[key] { union(owner, index) } else { keyOwner[key] = index }
            }
        }
        var groups: [Int: [CoverLine]] = [:]
        for (index, line) in lines.enumerated() {
            guard !resourceKeys(vodID: line.vodID, title: line.title).isEmpty else { continue }
            groups[root(index), default: []].append(line)
        }
        return groups.keys.sorted().compactMap { key in
            let group = groups[key] ?? []
            guard let first = group.first else { return nil }
            // A viewer-protected cover is authoritative for its own line and never a source for others.
            let donors = group.filter { !$0.protectedCover }
            let winner = donors.compactMap { line -> (line: CoverLine, url: URL)? in
                guard let best = bestCover(in: line.fields) else { return nil }
                return (line, best.url)
            }.first
            let cover = winner?.url
            let routed = cover.flatMap { url in
                guard let base = proxyBase, needsProxy(url) else { return url }
                return proxied(url, base: base)
            }
            let filled = group.filter { line in
                !line.protectedCover && !lineHasCover(line) && cover != nil
            }.map(\.line)
            let missing = group.filter { line in
                !line.protectedCover && !lineHasCover(line) && cover == nil
            }.map(\.line)
            let kept = group.filter { line in line.protectedCover || lineHasCover(line) }.map(\.line)
            let id = first.vodID.isEmpty ? "" : first.vodID
            return MergedCover(key: resourceKey(vodID: first.vodID, title: first.title) ?? id,
                               vodID: id, title: first.title, coverURL: routed,
                               sourceLine: winner?.line.line, filledLines: filled, missingLines: missing,
                               keptLines: kept, proxied: routed != nil && cover != nil && routed != cover)
        }
    }

    /// Builds the requested table and summary statistics from merged cards.
    public static func report(_ merged: [MergedCover]) -> CoverReport {
        let rows = merged.map { card in
            CoverReportRow(vodID: card.vodID, title: card.title,
                           coverURL: card.coverURL?.absoluteString ?? "",
                           filledLines: card.filledLines.joined(separator: "、"),
                           missingLines: card.missingLines.joined(separator: "、"),
                           sourceLine: card.sourceLine ?? "")
        }
        return CoverReport(rows: rows, totalResources: merged.count,
                           coveredResources: merged.filter { !$0.missing }.count,
                           missingResources: merged.filter(\.missing).count,
                           proxiedResources: merged.filter(\.proxied).count)
    }

    /// A full merge from raw lines, returning the merged cards and the report together.
    public static func unify(_ lines: [CoverLine], proxyBase: URL? = nil) -> (merged: [MergedCover], report: CoverReport) {
        let merged = merge(lines, proxyBase: proxyBase)
        return (merged, report(merged))
    }
}

extension CoverReport {
    /// The requested table as text, with the four summary counts underneath. Suitable for a diagnostics export.
    public var tableText: String {
        var lines = ["| vod_id | 片名 | 主封面URL | 已补全线路 | 仍缺封面线路 | 来源线路 |",
                     "| --- | --- | --- | --- | --- | --- |"]
        for row in rows {
            lines.append("| \(row.vodID) | \(row.title) | \(row.coverURL.isEmpty ? "—" : row.coverURL) | "
                         + "\(row.filledLines.isEmpty ? "—" : row.filledLines) | "
                         + "\(row.missingLines.isEmpty ? "—" : row.missingLines) | "
                         + "\(row.sourceLine.isEmpty ? "—" : row.sourceLine) |")
        }
        let percent = String(format: "%.1f%%", coverage * 100)
        lines.append("")
        lines.append("总资源数: \(totalResources) | 封面覆盖率: \(percent) | 缺封面条数: \(missingResources) | 代理转发条数: \(proxiedResources)")
        return lines.joined(separator: "\n")
    }
}
