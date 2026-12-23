import Foundation

/// A display-only compact source preview (#2938). Never reorders the saved source configuration.
public enum FoldedSourcePreview {
    public static let limit = 3

    /// Keep enabled items only, preferring those with known recent use. Ties and unknown use follow the
    /// existing order. In particular, an unused source can fill a slot without being called recently used.
    public static func active<Item>(_ items: [Item], enabled: (Item) -> Bool, usedAt: (Item) -> Date?) -> [Item] {
        let choices = items.enumerated().compactMap { index, item -> (index: Int, item: Item, date: Date?)? in
            enabled(item) ? (index, item, usedAt(item)) : nil
        }
        return choices.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?): x == y ? a.index < b.index : x > y
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.index < b.index
            }
        }.prefix(limit).map(\.item)
    }
}
