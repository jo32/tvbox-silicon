import Foundation

/// The sources a viewer keeps at the top of a book's Change Source list (#4600): for each book, by its `match` key
/// (title and author, an audiobook apart), the source keys pinned in pin order. A source stays pinned when the found
/// list changes, and unpinning the last one removes the book's entry. Kept apart from `found-sources.json` so the
/// found lists keep their stored shape.
public struct NovelSourcePins: Codable, Equatable, Sendable {
    /// Per book match, source keys in pin order.
    private var pins: [String: [String]]

    public init(pins: [String: [String]] = [:]) {
        self.pins = pins.filter { !$0.key.isEmpty && !$0.value.isEmpty }.mapValues { keys in
            var seen = Set<String>()
            return keys.filter { !$0.isEmpty && seen.insert($0).inserted }
        }
    }

    private enum CodingKeys: String, CodingKey { case pins }

    /// A saved file may hold a blank key or a source twice; drop those on load instead of trusting it.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? values.decode([String: [String]].self, forKey: .pins)) ?? [:]
        self.init(pins: raw)
    }

    /// Whether nothing is pinned for any book.
    public var isEmpty: Bool { pins.isEmpty }

    /// The source keys pinned for `book`, in pin order.
    public func keys(for book: NovelBook) -> [String] { pins[book.match] ?? [] }

    public func isPinned(_ sourceKey: String, for book: NovelBook) -> Bool {
        pins[book.match]?.contains(sourceKey) ?? false
    }

    /// Pins `sourceKey` at the end of the book's pinned sources, or unpins it when it is already pinned. Returns
    /// whether it is pinned now. A blank source key is ignored.
    @discardableResult
    public mutating func toggle(_ sourceKey: String, for book: NovelBook) -> Bool {
        guard !sourceKey.isEmpty else { return false }
        var keys = pins[book.match] ?? []
        if let index = keys.firstIndex(of: sourceKey) {
            keys.remove(at: index)
            if keys.isEmpty { pins.removeValue(forKey: book.match) } else { pins[book.match] = keys }
            return false
        }
        keys.append(sourceKey)
        pins[book.match] = keys
        return true
    }

    /// `books` with the book's pinned sources first, in pin order, then the rest in their given order. A pinned key
    /// with no book in `books` is skipped; books sharing a source keep their given order.
    public func ordered(_ books: [NovelBook], for book: NovelBook) -> [NovelBook] {
        let keys = keys(for: book)
        guard !keys.isEmpty else { return books }
        let rank = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
        return books.enumerated().sorted { a, b in
            let left = rank[a.element.sourceKey] ?? Int.max
            let right = rank[b.element.sourceKey] ?? Int.max
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
    }
}
