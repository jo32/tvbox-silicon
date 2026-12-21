import Foundation

/// A Rex home package (`video.fika.rex.home-package`, the `.rex` file): a named home page of sections, each holding
/// cards bound to a widget function with parameters, in grid sizes and styles (#4900). Yingxia cannot run the
/// widget's script or its HTML templates, so a package is read for its layout alone — which rows, in what order,
/// under what titles — and each card is mapped onto a source the viewer already has (see `RexHomeMapping`).
public struct RexHomePackage: Equatable, Sendable {
    public struct Card: Equatable, Sendable {
        public let title: String
        public let subtitle: String
        /// The widget the card calls: its display name and ids, as the package names them.
        public let widgetName: String
        public let widgetID: String
        public let functionID: String
        public let style: String
        /// Columns by rows; a negative column count is the full width, as Rex writes it.
        public let gridColumns: Double
        public let gridRows: Double
        public let params: [String: String]
    }
    public struct Section: Equatable, Sendable {
        public let title: String
        public let isActive: Bool
        public let cards: [Card]
    }
    public let title: String
    public let description: String
    public let sections: [Section]
    /// Every card of every active section, in the package's order.
    public var cards: [Card] { sections.filter(\.isActive).flatMap(\.cards) }
}

public enum RexHomeError: Error, Equatable {
    case notAPackage
    case noLayout
    case tooLarge
}

/// Reading a Rex home package, or a bare `rex-layout.json`, from the bytes the viewer picked.
public enum RexHome {
    public static let format = "video.fika.rex.home-package"
    /// More cards than any home page shows; a package past this is not a home page.
    static let cardLimit = 1000
    /// The most bytes read from the picked file; a home package is a layout beside a script, not a download.
    public static let fileLimit = 16 << 20
    /// The most the layout may expand to, in the package or as a bare file.
    static let entryLimit = 4 << 20
    /// The manifest and the home's name are a few fields each.
    static let smallEntryLimit = 1 << 20
    /// The most the three files read from a package may expand to together.
    static let expandedLimit = entryLimit + 2 * smallEntryLimit

    public static func parse(_ data: Data) throws -> RexHomePackage {
        guard data.count <= fileLimit else { throw RexHomeError.tooLarge }
        // A package is a zip holding the manifest, the home's name and the layout beside the widget's own files,
        // which are never read or expanded here. Each file read is capped, and the three together with it, so a
        // package cannot expand past `expandedLimit` however its entries are packed or repeated.
        let manifests = ZipArchive.entries(in: data, where: { $0 == "rex-manifest.json" },
                                           entryLimit: smallEntryLimit, totalLimit: smallEntryLimit)
        let layouts = ZipArchive.entries(in: data, where: { $0 == "rex-layout.json" },
                                         entryLimit: entryLimit, totalLimit: entryLimit)
        if !manifests.isEmpty || !layouts.isEmpty {
            if let manifest = manifests.first,
               let fields = (try? JSONSerialization.jsonObject(with: manifest)) as? [String: Any],
               let format = fields["format"] as? String, format != Self.format {
                throw RexHomeError.notAPackage
            }
            guard let layout = layouts.first else { throw RexHomeError.noLayout }
            let homeData = ZipArchive.entries(in: data, where: { $0 == "rex-home.json" },
                                              entryLimit: smallEntryLimit, totalLimit: smallEntryLimit).first
            guard (manifests.first?.count ?? 0) + layout.count + (homeData?.count ?? 0) <= expandedLimit
            else { throw RexHomeError.tooLarge }
            let home = homeData.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            return try package(title: home["title"] as? String ?? "",
                               description: home["description"] as? String ?? "", layout: layout)
        }
        // A bare layout file: the sections array itself, or wrapped under its own name.
        if let object = try? JSONSerialization.jsonObject(with: data) {
            if object is [Any] { return try package(title: "", description: "", layout: data) }
            if let fields = object as? [String: Any], let layout = fields["layout"] ?? fields["sections"],
               let wrapped = try? JSONSerialization.data(withJSONObject: layout) {
                return try package(title: fields["title"] as? String ?? "",
                                   description: fields["description"] as? String ?? "", layout: wrapped)
            }
        }
        throw RexHomeError.notAPackage
    }

    private static func package(title: String, description: String, layout: Data) throws -> RexHomePackage {
        guard layout.count <= entryLimit else { throw RexHomeError.tooLarge }
        guard let raw = (try? JSONSerialization.jsonObject(with: layout)) as? [Any] else { throw RexHomeError.noLayout }
        var count = 0
        let sections: [RexHomePackage.Section] = raw.compactMap { entry in
            guard let fields = entry as? [String: Any] else { return nil }
            let cards: [RexHomePackage.Card] = (fields["items"] as? [Any] ?? []).compactMap { item in
                guard let card = item as? [String: Any] else { return nil }
                count += 1
                let grid = (card["gridSize"] as? [Any] ?? []).map { ($0 as? NSNumber)?.doubleValue ?? 1 }
                var params: [String: String] = [:]
                for param in card["params"] as? [Any] ?? [] {
                    guard let pair = param as? [String: Any], let key = pair["key"] as? String else { continue }
                    if let value = pair["value"] as? String { params[key] = value }
                    else if let value = pair["value"] as? NSNumber { params[key] = value.stringValue }
                }
                return RexHomePackage.Card(
                    title: (card["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    subtitle: card["subtitle"] as? String ?? "",
                    widgetName: card["name"] as? String ?? "",
                    widgetID: card["widgetId"] as? String ?? card["widgetBundleId"] as? String ?? "",
                    functionID: card["functionId"] as? String ?? "",
                    style: card["style"] as? String ?? "",
                    gridColumns: grid.first ?? 1, gridRows: grid.count > 1 ? grid[1] : 1,
                    params: params)
            }
            return RexHomePackage.Section(title: fields["title"] as? String ?? "",
                                          isActive: fields["isActive"] as? Bool ?? true, cards: cards)
        }
        guard count > 0, count <= cardLimit else { throw RexHomeError.noLayout }
        return RexHomePackage(title: title, description: description, sections: sections)
    }
}

/// One Watch Now row a Rex card becomes, before it is tied to the viewer's subscription.
public enum RexHomeRow: Equatable, Sendable {
    /// The source's own home picks, as Add a Source's Row makes.
    case source(key: String)
    /// A titled row of one source: its category, or it searched for the card's title.
    case custom(sourceKey: String, kind: WatchNowLayout.CustomRow.Kind, value: String, title: String)
}

/// Mapping a package's cards onto sources the viewer has. A card names its widget; a source of that name (or key)
/// answers for it. A card whose title is one of that source's categories — or whose parameters name one — becomes
/// that category's row. Any other titled card becomes the source searched for its title, which is what an actress,
/// maker or tag card asks its widget for. A card for a widget no source answers, and repeats, are counted skipped.
public enum RexHomeMapping {
    public struct Source: Equatable, Sendable {
        public let name: String
        public let key: String
        public let categories: [(id: String, name: String)]
        public init(name: String, key: String, categories: [(id: String, name: String)] = []) {
            self.name = name; self.key = key; self.categories = categories
        }
        public static func == (lhs: Source, rhs: Source) -> Bool {
            lhs.name == rhs.name && lhs.key == rhs.key
                && lhs.categories.map(\.id) == rhs.categories.map(\.id)
        }
    }

    public static func rows(for package: RexHomePackage, sources: [Source]) -> (rows: [RexHomeRow], skipped: Int) {
        var rows: [RexHomeRow] = []
        var seen = Set<String>()
        var skipped = 0
        for card in package.cards {
            guard let source = source(for: card, in: sources) else { skipped += 1; continue }
            let row: RexHomeRow
            if let category = category(for: card, in: source) {
                row = .custom(sourceKey: source.key, kind: .category, value: category.id,
                              title: card.title.isEmpty ? category.name : card.title)
            } else if card.title.isEmpty || card.functionID.isEmpty || matches(card.title, source.name) {
                row = .source(key: source.key)
            } else {
                row = .custom(sourceKey: source.key, kind: .search, value: card.title, title: card.title)
            }
            let identity: String
            switch row {
            case .source(let key): identity = "source|" + key
            case .custom(let key, let kind, let value, _): identity = "custom|\(key)|\(kind.rawValue)|\(value)"
            }
            if seen.insert(identity).inserted { rows.append(row) } else { skipped += 1 }
        }
        return (rows, skipped)
    }

    private static func source(for card: RexHomePackage.Card, in sources: [Source]) -> Source? {
        let names = [card.widgetName, card.widgetID].filter { !$0.isEmpty }
        return sources.first { source in names.contains { matches($0, source.name) || matches($0, source.key) } }
            ?? sources.first { source in
                names.contains { name in
                    let name = normalized(name), other = normalized(source.name)
                    return name.count >= 2 && other.count >= 2 && (other.contains(name) || name.contains(other))
                }
            }
    }

    private static func category(for card: RexHomePackage.Card, in source: Source) -> (id: String, name: String)? {
        source.categories.first { matches(card.title, $0.name) || matches(card.title, $0.id) }
            ?? source.categories.first { category in card.params.values.contains { matches($0, category.id) } }
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    private static func matches(_ lhs: String, _ rhs: String) -> Bool {
        !lhs.isEmpty && normalized(lhs) == normalized(rhs)
    }
}
