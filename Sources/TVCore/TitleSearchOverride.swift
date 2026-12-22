import Foundation

/// How Discover's title page looks its title up on the viewer's sources, set by the viewer for one title (#8141).
/// The page searches by the title's own name; some sources list a work under another one, and some titles are only
/// worth asking one source for. The viewer can give the title a keyword to search by, and a source to ask instead of
/// all of them. Nothing set keeps the page searching the way it always did.
///
/// Kept by the title's own id in the open profile's defaults (passed in, never the standard defaults by itself), for
/// at most `limit` titles. A keyword is matched as one more of the title's names, so the names the page already matches
/// still find it. The source is kept by its subscription's address and its own key, the way hides are, so another
/// subscription's source with the same key is never taken for it.
public enum TitleSearchOverride {
    public struct Context: Hashable, Sendable {
        public let profile: String
        public let session: UUID?

        public init(profile: String, privacy: Incognito = .shared) {
            self.profile = profile
            session = privacy.sessionID
        }

        @MainActor public func searchModel() -> SearchModel {
            SearchModel(store: session == nil ? .shared : nil)
        }
    }

    public static let key = "discover.titleSearchOverrides"
    /// How many titles are kept; once more are set, the one set longest ago goes first.
    public static let limit = 200
    /// A keyword longer than this is refused rather than cut: a cut one would search for something else.
    public static let maxKeywordLength = 60
    /// A title id, subscription address or source key longer than this is not kept.
    static let maxIDLength = 512

    /// One source of one subscription: the address the source resolves against and the key the subscription gave it.
    public struct Source: Codable, Hashable, Sendable {
        public let origin: String
        public let key: String

        public init(origin: String, key: String) {
            self.origin = origin; self.key = key
        }

        public init(_ site: Site, origin: URL) {
            self.init(origin: site.origin(or: origin).absoluteString, key: site.sourceKey)
        }

        public func matches(_ site: Site, origin: URL) -> Bool {
            site.sourceKey == key && site.origin(or: origin).absoluteString == self.origin
        }

        public var isValid: Bool {
            !origin.isEmpty && !key.isEmpty && origin.count <= TitleSearchOverride.maxIDLength && key.count <= TitleSearchOverride.maxIDLength
        }
    }

    /// What the viewer set for one title. Either part may be missing; with neither, nothing is kept.
    public struct Choice: Codable, Equatable, Sendable {
        public var keyword: String?
        public var source: Source?
        /// One of the viewer's own source groups (`SourceFolder.id`), whose sources are the ones asked (owner, 12-22).
        /// Never set together with `source`.
        public var group: String?
        public var updated: Date

        public init(keyword: String? = nil, source: Source? = nil, group: String? = nil, updated: Date = Date()) {
            self.keyword = keyword; self.source = group == nil ? source : nil; self.group = group; self.updated = updated
        }

        public var isEmpty: Bool { keyword == nil && source == nil && group == nil }

        enum CodingKeys: String, CodingKey { case keyword, source, group, updated }

        /// Every field optional, so a later version's entry, or one missing a field, still reads.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            keyword = try? container.decodeIfPresent(String.self, forKey: .keyword)
            source = try? container.decodeIfPresent(Source.self, forKey: .source)
            group = try? container.decodeIfPresent(String.self, forKey: .group)
            updated = (try? container.decodeIfPresent(Date.self, forKey: .updated)) ?? .distantPast
        }
    }

    /// What a keyword typed by the viewer comes to.
    public enum Keyword: Equatable, Sendable {
        /// Blank: the title is searched by its own name again.
        case cleared
        case keyword(String)
        /// Too long, or holding control characters: refused, and what was kept stays.
        case invalid
    }

    /// The keyword trimmed; refused when it is too long or holds control characters (a pasted line break, a tab).
    public static func keyword(_ text: String) -> Keyword {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .cleared }
        guard trimmed.count <= maxKeywordLength,
              !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return .invalid }
        return .keyword(trimmed)
    }

    public static func choice(for title: String, defaults: UserDefaults) -> Choice? {
        load(defaults)[title]
    }

    /// Keeps what the viewer set for the title, or removes it when both parts are empty. False, and nothing changed,
    /// when the keyword is refused, the source can't be kept or the title has no id.
    @discardableResult
    public static func set(keyword text: String, source: Source?, group: String? = nil, for title: String, defaults: UserDefaults,
                           now: Date = Date()) -> Bool {
        guard !title.isEmpty, title.count <= maxIDLength else { return false }
        let word: String?
        switch Self.keyword(text) {
        case .invalid: return false
        case .cleared: word = nil
        case .keyword(let value): word = value
        }
        if let source, !source.isValid { return false }
        if let group, !Self.isValidGroup(group) { return false }
        var choices = load(defaults)
        let choice = Choice(keyword: word, source: source, group: group, updated: now)
        if choice.isEmpty {
            guard choices[title] != nil else { return true }
            choices[title] = nil
        } else {
            choices[title] = choice
            if choices.count > limit {
                let stale = choices.sorted { ($0.value.updated, $0.key) < ($1.value.updated, $1.key) }.prefix(choices.count - limit)
                for (key, _) in stale { choices[key] = nil }
            }
        }
        save(choices, defaults)
        return true
    }

    /// Back to searching the title by its own name, every source asked.
    public static func clear(_ title: String, defaults: UserDefaults) {
        var choices = load(defaults)
        guard choices.removeValue(forKey: title) != nil else { return }
        save(choices, defaults)
    }

    /// What the page searches for: the viewer's keyword when there is one, else the title's own name.
    public static func searchKeyword(_ name: String, choice: Choice?) -> String {
        choice?.keyword ?? name
    }

    /// The names a result may carry to be the title: the page's own, with the viewer's keyword added, so a source that
    /// lists the title under its own name is still found when the search asks by the keyword.
    public static func names(_ names: [String], choice: Choice?) -> [String] {
        guard let word = choice?.keyword, !names.contains(word) else { return names }
        return names + [word]
    }

    /// A missing selection pauses the search until the viewer chooses again or clears it.
    public static func onlySite(_ choice: Choice?, in sites: [Site], origin: URL) -> Site? {
        guard let source = choice?.source else { return nil }
        return sites.first { source.matches($0, origin: origin) }
    }

    static func isValidGroup(_ id: String) -> Bool { !id.isEmpty && id.count <= maxIDLength }

    /// The sources of the group chosen for the title, among `sites`: nil when no group is chosen, empty when the group
    /// is gone or none of its sources is left.
    public static func groupSites(_ choice: Choice?, in sites: [Site], folders: [SourceFolder], origin: URL) -> [Site]? {
        guard let id = choice?.group else { return nil }
        let keys = Set(folders.first { $0.id == id }?.keys ?? [])
        return sites.filter { keys.contains(SourceFolders.key($0, origin: origin)) }
    }

    /// Whether the viewer chose a source that is no longer among `sites`.
    public static func sourceMissing(_ choice: Choice?, in sites: [Site], origin: URL) -> Bool {
        choice?.source != nil && onlySite(choice, in: sites, origin: origin) == nil
    }

    /// Saved choices, each read on its own so one that can't be read doesn't lose the others; a keyword or source
    /// that is no longer valid is dropped from its entry.
    static func load(_ defaults: UserDefaults) -> [String: Choice] {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode([String: Lossy].self, from: data) else { return [:] }
        var choices: [String: Choice] = [:]
        for (title, entry) in saved {
            guard var choice = entry.choice, !title.isEmpty, title.count <= maxIDLength else { continue }
            if let word = choice.keyword, Self.keyword(word) != .keyword(word) { choice.keyword = nil }
            if let source = choice.source, !source.isValid { choice.source = nil }
            if let group = choice.group, !isValidGroup(group) { choice.group = nil }
            if choice.group != nil { choice.source = nil }
            if !choice.isEmpty { choices[title] = choice }
        }
        return choices
    }

    static func save(_ choices: [String: Choice], _ defaults: UserDefaults) {
        guard !choices.isEmpty else { defaults.removeObject(forKey: key); return }
        guard let data = try? JSONEncoder().encode(choices) else { return }
        defaults.set(data, forKey: key)
    }

    private struct Lossy: Decodable {
        let choice: Choice?
        init(from decoder: Decoder) throws { choice = try? Choice(from: decoder) }
    }
}
