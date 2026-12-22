import Foundation

/// Turns raw source answers into `CoverLine`s. Network fetching stays with the caller (the detail/play client): this
/// type reads only cover fields out of a TVBox detail entry or a page head, so it can be unit-tested without I/O.
public enum UnifiedCoverResolver {
    /// Fields read from a TVBox detail entry, in priority order. A source may name a poster differently; all are kept
    /// and `UnifiedCover.fieldPriority` decides the winner.
    public static let detailFields = ["vod_pic", "cover", "poster", "pic", "thumb", "og:image"]

    /// Builds a line from a detail entry. `vod_id`/`vod_name` identify the resource; the rest are cover candidates.
    /// A field is only kept when its value is a string — nested objects and numbers are not image addresses.
    public static func line(line: String, detail: [String: JSONValue], protected: Bool = false) -> CoverLine {
        var fields: [String: String] = [:]
        for key in detailFields {
            if let text = detail[key]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fields[key] = text
            }
        }
        let id = detail["vod_id"]?.string ?? ""
        let name = detail["vod_name"]?.string ?? ""
        return CoverLine(line: line, vodID: id, title: name, fields: fields, protectedCover: protected)
    }

    /// Builds a line from a page head's `og:image` (a detail page whose poster is only in its HTML metadata).
    public static func line(line: String, vodID: String, title: String, ogImage: String?, protected: Bool = false) -> CoverLine {
        var fields: [String: String] = [:]
        if let image = ogImage, !image.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fields["og:image"] = image }
        return CoverLine(line: line, vodID: vodID, title: title, fields: fields, protectedCover: protected)
    }

    /// Reads cover lines from a list of detail entries under their source key, marking protected resources. Lines
    /// without any identifying field are dropped — they cannot be merged into a resource.
    public static func lines(entries: [String: [[String: JSONValue]]], protectedKeys: Set<String> = []) -> [CoverLine] {
        var result: [CoverLine] = []
        for (line, details) in entries {
            for detail in details {
                let candidate = self.line(line: line, detail: detail)
                guard UnifiedCover.resourceKey(vodID: candidate.vodID, title: candidate.title) != nil else { continue }
                var marked = candidate
                if let key = UnifiedCover.resourceKey(vodID: candidate.vodID, title: candidate.title), protectedKeys.contains(key) {
                    marked.protectedCover = true
                }
                result.append(marked)
            }
        }
        return result
    }
}
