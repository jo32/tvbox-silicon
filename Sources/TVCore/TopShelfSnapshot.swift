import Foundation

// Apple TV's Top Shelf (#3686). The app (App/TopShelfPublisher.swift) writes what the open profile is watching into the
// App Group container; the Top Shelf extension (TopShelf/) only reads it, never the app's stores or the network. This
// file is compiled into both TVCore and the extension, so it uses Foundation alone: the extension links none of the
// app's runtimes. The item, link and folder layout follow the iPhone and Mac widgets' (Docs/widgets.md), so the two can
// share one model later.

/// One poster on the Top Shelf.
public struct TopShelfItem: Codable, Hashable, Sendable, Identifiable {
    /// Stable within its section; also what the item's links carry.
    public var id: String
    public var title: String
    /// The episode, or the source.
    public var subtitle: String?
    /// How far through, 0...1: the Top Shelf draws it under the poster.
    public var progress: Double?
    /// The poster's file name in the container's images folder.
    public var image: String?
    /// What Select opens, and what Play does (Select's when nil): `TopShelfLink` URLs.
    public var link: String?
    public var playLink: String?

    public init(id: String, title: String, subtitle: String? = nil, progress: Double? = nil, image: String? = nil,
                link: TopShelfLink? = nil, playLink: TopShelfLink? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle
        self.progress = progress.map { min(1, max(0, $0)) }; self.image = image
        self.link = link?.url.absoluteString; self.playLink = playLink?.url.absoluteString
    }
}

/// A row of posters, titled in the app's language (the extension has no strings of its own).
public struct TopShelfSection: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var items: [TopShelfItem]
    public init(id: String, title: String, items: [TopShelfItem]) { self.id = id; self.title = title; self.items = items }
}

/// What the Top Shelf shows: the open profile's rows. No rows (a locked profile, nothing watched yet) shows the app's
/// own Top Shelf image instead.
public struct TopShelfSnapshot: Codable, Equatable, Sendable {
    public var profile: String
    public var sections: [TopShelfSection]
    /// Absent from older snapshots. The extension can display only one layout at a time.
    public var carousel: [TopShelfItem]?
    public var updated: Date

    public init(profile: String, sections: [TopShelfSection], carousel: [TopShelfItem] = [], updated: Date = Date()) {
        self.carousel = carousel.isEmpty ? nil : carousel
        self.profile = profile; self.sections = sections.filter { !$0.items.isEmpty }; self.updated = updated
    }

    /// Every poster the rows name, so the others can be deleted.
    public var images: Set<String> { Set((sections.flatMap(\.items) + (carousel ?? [])).compactMap(\.image)) }

    /// Equal but for `updated`: whether writing it again would change anything.
    public func sameContent(as other: TopShelfSnapshot?) -> Bool {
        guard var other else { return false }
        other.updated = updated
        return other == self
    }

    /// What the app may write now. Incognito writes nothing new (what was there stays, as the app's own history
    /// does); a locked profile or App Lock, and an App Store build before a subscription is added, write empty rows.
    public enum Write: Equatable, Sendable { case nothing, empty, rows }

    public static func write(incognito: Bool, locked: Bool, gated: Bool) -> Write {
        if incognito { return .nothing }
        return locked || gated ? .empty : .rows
    }
}

/// What a poster opens: `yingxia://widget/<action>?id=...&profile=...`, the widgets' link form (Docs/widgets.md).
public enum TopShelfLink: Hashable, Sendable {
    /// Resumes a title from the watch history (`PlaybackHistoryContext.id`).
    case watch(id: String, profile: String?)
    /// A favorite video's page (`FavoriteItem.key`).
    case favorite(id: String, profile: String?)
    case discover(id: String, profile: String?)

    /// A poster may outlive a change to the sources shown in history.
    public func watchEntry<Entry: Identifiable>(in visibleHistory: [Entry]) -> Entry? where Entry.ID == String {
        guard case .watch(let id, _) = self else { return nil }
        return visibleHistory.first { $0.id == id }
    }

    public static let scheme = "yingxia"
    public static let host = "widget"

    public var profile: String? {
        switch self {
        case let .watch(_, profile), let .favorite(_, profile), let .discover(_, profile): profile
        }
    }

    public var url: URL {
        let (action, id, profile): (String, String, String?) = switch self {
        case let .watch(id, profile): ("watch", id, profile)
        case let .discover(id, profile): ("discover", id, profile)
        case let .favorite(id, profile): ("favorite", id, profile)
        }
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = Self.host
        parts.path = "/" + action
        // Ids hold subscription addresses, whose & and = `queryItems` would leave as they are.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let encode = { (value: String) in value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value }
        parts.percentEncodedQueryItems = [URLQueryItem(name: "id", value: encode(id))]
            + (profile.map { [URLQueryItem(name: "profile", value: encode($0))] } ?? [])
        return parts.url!
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.host,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var query: [String: String] = [:]
        for item in parts.queryItems ?? [] where query[item.name] == nil { query[item.name] = item.value }
        guard let id = query["id"], !id.isEmpty else { return nil }
        let profile = query["profile"].flatMap { $0.isEmpty ? nil : $0 }
        switch parts.path.split(separator: "/").first.map(String.init) {
        case "watch": self = .watch(id: id, profile: profile)
        case "discover": self = .discover(id: id, profile: profile)
        case "favorite": self = .favorite(id: id, profile: profile)
        default: return nil
        }
    }
}

/// The Top Shelf's folder in the App Group container:
///
///     Library/Caches/TopShelf/snapshot.json     TopShelfSnapshot
///     Library/Caches/TopShelf/images/<sha256>   posters, JPEG
///
/// On an Apple TV the container's top level is read-only, so the folder lives in its Library/Caches: one at the top
/// level failed with NSCocoaErrorDomain 513 on every Apple TV (build 79; the Simulator doesn't enforce it). The system
/// may empty Caches; the app writes the rows again each time it leaves the screen.
public struct TopShelfStorage: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// The Info.plist key with the App Group (project.yml), as the widgets use; never hard-coded in code.
    public static let groupKey = "YingxiaAppGroup"

    /// The container the app and its Top Shelf extension share, or nil without one (an unsigned build).
    public static func appGroup(bundle: Bundle = .main) -> TopShelfStorage? {
        guard let group = bundle.object(forInfoDictionaryKey: groupKey) as? String, !group.isEmpty, !group.contains("$("),
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return TopShelfStorage(container: url)
    }

    /// The Top Shelf's folder in the App Group `container`.
    public init(container: URL) {
        self.init(root: container.appendingPathComponent("Library/Caches/TopShelf", isDirectory: true))
    }

    public var snapshotFile: URL { root.appendingPathComponent("snapshot.json") }
    public var imagesFolder: URL { root.appendingPathComponent("images", isDirectory: true) }
    public func imageFile(_ name: String) -> URL { imagesFolder.appendingPathComponent(name) }

    public func read() -> TopShelfSnapshot? {
        guard let data = try? Data(contentsOf: snapshotFile) else { return nil }
        return try? Self.decoder.decode(TopShelfSnapshot.self, from: data)
    }

    public func write(_ snapshot: TopShelfSnapshot) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.encoder.encode(snapshot).write(to: snapshotFile, options: .atomic)
    }

    public func hasImage(_ name: String) -> Bool { FileManager.default.fileExists(atPath: imageFile(name).path) }

    public func saveImage(_ data: Data, name: String) throws {
        try FileManager.default.createDirectory(at: imagesFolder, withIntermediateDirectories: true)
        try data.write(to: imageFile(name), options: .atomic)
    }

    /// Deletes the posters the snapshot no longer names.
    public func removeImages(keeping names: Set<String>) {
        for file in (try? FileManager.default.contentsOfDirectory(at: imagesFolder, includingPropertiesForKeys: nil)) ?? []
        where !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
