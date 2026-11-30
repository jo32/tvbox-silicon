import Foundation

/// ✨ on the search page: the assistant's model puts the results of a search in the order the viewer most likely wants
/// and names the ones that aren't the work searched for. One request with no tools; the model sees the keyword and
/// what each result says of itself (title, year, notes, kind, how many sources have it, the picture they claim), never
/// a source's address or the viewer's subscriptions.
public enum SearchAIRanking {
    /// What the model is told about one result.
    public struct Entry: Equatable, Sendable {
        public var id: String
        public var title: String
        public var year: String?
        public var note: String
        public var kind: String?
        public var sources: Int
        public var quality: String?
        public init(id: String, title: String, year: String? = nil, note: String = "", kind: String? = nil, sources: Int = 1, quality: String? = nil) {
            self.id = id; self.title = title; self.year = year; self.note = note; self.kind = kind; self.sources = sources; self.quality = quality
        }
    }

    /// The model's answer, applied: every id once, best first; `unrelated` folds behind "Other Results".
    public struct Ranking: Equatable, Sendable {
        public var order: [String]
        public var unrelated: Set<String>
        public init(order: [String], unrelated: Set<String>) { self.order = order; self.unrelated = unrelated }
    }

    /// More than this many results would cost the viewer's plan a lot for little: the rest keep their place after them.
    public static let limit = 150

    static let instructions = """
    You rank the results of a video search in a streaming app. The user typed a search; each result is one title \
    found in their video sources, given as a JSON line with an "id". Put first what the user most likely wants to \
    watch: the work whose name is what they typed, the main work before spin-offs, clips, trailers, reaction or \
    commentary videos, the complete or most-updated release before partial ones, and the sharper picture before a \
    worse one. Results that are not the work searched for at all are "unrelated". Reply with JSON only, no prose: \
    {"order": [ids, best first], "unrelated": [ids]}. Use only ids you were given.
    """

    /// The request's text: the keyword, then one compact JSON line per entry.
    static func prompt(keyword: String, entries: [Entry]) -> String {
        var lines = ["Search: \(keyword)"]
        for entry in entries.prefix(limit) {
            var object: [String: Any] = ["id": entry.id, "title": String(entry.title.prefix(120))]
            if let year = entry.year, !year.isEmpty { object["year"] = year }
            if !entry.note.isEmpty { object["note"] = String(entry.note.prefix(60)) }
            if let kind = entry.kind, !kind.isEmpty { object["kind"] = String(kind.prefix(40)) }
            if entry.sources > 1 { object["sources"] = entry.sources }
            if let quality = entry.quality { object["quality"] = quality }
            if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
               let line = String(data: data, encoding: .utf8) { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    /// The model's reply, read leniently (a code fence or words around the JSON are skipped), applied to `ids`: the
    /// ids it ordered, then the ones it left out in their old order; ids it made up are dropped. Nil when there is no
    /// JSON object with an "order" in it.
    static func parse(_ reply: String, ids: [String]) -> Ranking? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any],
              let ordered = object["order"] as? [Any] else { return nil }
        let known = Set(ids)
        var seen = Set<String>()
        let order = ordered.compactMap { value -> String? in
            let id = (value as? String) ?? (value as? NSNumber)?.stringValue
            guard let id, known.contains(id), seen.insert(id).inserted else { return nil }
            return id
        }
        let unrelated = Set(((object["unrelated"] as? [Any]) ?? []).compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }).intersection(known)
        // A result that is everything the search found isn't unrelated: the fold would leave the page empty.
        guard !order.isEmpty || !unrelated.isEmpty, unrelated.count < ids.count else { return nil }
        return Ranking(order: order + ids.filter { !seen.contains($0) }, unrelated: unrelated)
    }

    /// Asks the model. Entries are numbered for it ("1", "2", …) so its reply is short; the ranking names the entries' own ids.
    public static func rank(keyword: String, entries: [Entry], client: any AgentModelClient, model: String) async throws -> Ranking {
        let asked = Array(entries.prefix(limit))
        let numbered = asked.enumerated().map { index, entry in var entry = entry; entry.id = String(index + 1); return entry }
        let message = AgentMessage(role: .user, text: prompt(keyword: keyword, entries: numbered))
        var reply = ""
        for try await event in client.stream(model: model, instructions: instructions, messages: [message], tools: []) {
            if case .text(let words) = event { reply += words }
        }
        guard let ranking = parse(reply, ids: numbered.map(\.id)) else {
            throw AgentFailure(.invalidResponse, AgentFailures.unreadable)
        }
        let byNumber = Dictionary(uniqueKeysWithValues: zip(numbered.map(\.id), asked.map(\.id)))
        let rest = entries.dropFirst(limit).map(\.id)
        return Ranking(order: ranking.order.compactMap { byNumber[$0] } + rest,
                       unrelated: Set(ranking.unrelated.compactMap { byNumber[$0] }))
    }
}
