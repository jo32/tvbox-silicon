import Foundation
import Observation

/// A page's rows in the viewer's order: the page's own sections, and on Watch Now the home rows of sources the viewer
/// added (#3808, #3663). A section the saved order doesn't name yet (new in an update) goes where it stands by default.
public enum RowOrder {
    /// `saved` in its order, then each default row it lacks, placed after the default row before it.
    /// Rows in `saved` that aren't in `defaults` stay only when `keeps` says so (a source's row); others are dropped.
    public static func arrange(_ saved: [String], defaults: [String], keeps: (String) -> Bool = { _ in false }) -> [String] {
        let known = Set(defaults)
        var seen = Set<String>()
        var rows = saved.filter { (known.contains($0) || keeps($0)) && seen.insert($0).inserted }
        for (index, row) in defaults.enumerated() where !seen.contains(row) {
            // After the nearest default row before it that is placed, else first.
            let before = defaults[..<index].reversed().first { seen.contains($0) }
            let at = before.flatMap { rows.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            rows.insert(row, at: at)
            seen.insert(row)
        }
        return rows
    }

    /// `rows` with the rows at `offsets` moved before `destination`, as a list's drag does.
    public static func move(_ rows: [String], fromOffsets offsets: IndexSet, toOffset destination: Int) -> [String] {
        let moving = offsets.filter { rows.indices.contains($0) }.map { rows[$0] }
        var rest = rows.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let at = destination - offsets.filter { $0 < destination }.count
        rest.insert(contentsOf: moving, at: min(max(0, at), rest.count))
        return rest
    }

    /// `rows` with `row` one place earlier (`by: -1`) or later (`by: 1`).
    public static func step(_ rows: [String], _ row: String, by offset: Int) -> [String] {
        guard let index = rows.firstIndex(of: row), rows.indices.contains(index + offset) else { return rows }
        var rows = rows
        rows.swapAt(index, index + offset)
        return rows
    }
}

/// Watch Now's rows in the viewer's order, the sources whose home rows it shows (#3808), and the sections switched off.
/// Kept with the profile's playback settings, as pinned sources are; the order is synced the same way.
@MainActor @Observable public final class WatchNowLayout {
    nonisolated public static let sourcePrefix = "source:"
    static let key = "watchNowLayout.v1"
    static let hiddenKey = "watchNowLayout.hidden.v1"
    /// Each section's switch was one setting for the whole app, `homeShows.<section>`, before it was the profile's.
    public static let legacySwitchPrefix = "homeShows."
    public let categoryRows: WatchNowRows
    private var saved: [String]
    /// The sections switched off, by id.
    private var hidden: [String]
    /// The sources whose rows Discover shows (#10953), in order, named as Watch Now's are. Kept with the profile, apart
    /// from Watch Now's own rows.
    static let discoverKey = "discoverSourceRows.v1"
    public private(set) var discoverRows: [String] = []
    /// Bumps on every change, so rows built from it are rebuilt.
    public private(set) var revision = 0
    private let defaults: UserDefaults
    /// Called after the order changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    /// `legacy` holds the app-wide switches of older builds (`defaults` itself when nil). `answers: nil` keeps
    /// tests and QA's isolated data off disk.
    public init(defaults: UserDefaults = .standard, legacy: UserDefaults? = nil, profile: String = Profile.mainID,
                answers: AnswerCache? = nil) {
        self.categoryRows = WatchNowRows(answers: answers, profile: profile)
        self.defaults = defaults
        let original = defaults.stringArray(forKey: Self.key) ?? []
        saved = Self.normalized(original)
        hidden = Self.hiddenSections(defaults, legacy: legacy ?? defaults)
        if saved != original { defaults.set(saved, forKey: Self.key) }
        discoverRows = Self.normalized(defaults.stringArray(forKey: Self.discoverKey) ?? []).filter { Self.isSource($0) || Self.parseCustom($0) != nil }
    }

    /// The profile's switched-off sections. The first read in a profile copies the app-wide switches it had before,
    /// so every profile opens Watch Now as it looked; from then on each profile keeps its own.
    static func hiddenSections(_ defaults: UserDefaults, legacy: UserDefaults) -> [String] {
        if let saved = defaults.stringArray(forKey: hiddenKey) { return saved }
        let off = legacy.dictionaryRepresentation().compactMap { key, value -> String? in
            guard key.hasPrefix(legacySwitchPrefix), (value as? Bool) == false else { return nil }
            return String(key.dropFirst(legacySwitchPrefix.count))
        }.sorted()
        defaults.set(off, forKey: hiddenKey)
        return off
    }

    /// The sections that stay off until switched on (#7014, #10787). `hidden` names one that is on, after a plus: an older build
    /// that reads the list back from a backup finds no section of that name and leaves its own as they are.
    public nonisolated static let offAtFirst: Set<String> = ["mangaFavorites", "novelFavorites", "mangaRecent", "novelRecent"]

    /// Whether the section `id` is switched on.
    public func shows(_ id: String) -> Bool { Self.offAtFirst.contains(id) ? hidden.contains("+" + id) : !hidden.contains(id) }
    public func setShows(_ id: String, _ on: Bool) {
        let mark = Self.offAtFirst.contains(id) ? "+" + id : id
        let marked = Self.offAtFirst.contains(id) ? on : !on
        adoptHidden(hidden.filter { $0 != mark } + (marked ? [mark] : []))
    }
    /// The sections switched off (and, after a plus, the ones off at first that are on), as backups carry them.
    public var hiddenSections: [String] { hidden }
    public func adoptHidden(_ ids: [String]) {
        let next = Array(Set(ids)).sorted()
        guard next != hidden else { return }
        hidden = next
        defaults.set(next, forKey: Self.hiddenKey)
        revision += 1
    }

    /// A source's row, as saved: subscription-qualified like a pin, so it survives imports.
    public nonisolated static func row(_ site: Site, origin: URL) -> String {
        sourceRow(origin: site.origin(or: origin).absoluteString, key: site.sourceKey)
    }

    /// The sources `rows` show, by their source row. Only sources with a key some row names have theirs worked out: doing
    /// it for every source of a large subscription, on every draw of the page, held the app for seconds.
    public nonisolated static func sites(for rows: [String], among sites: @autoclosure () -> [Site], origin: URL) -> [String: Site] {
        let keys = Set(rows.compactMap { isSource($0) ? sourceParts($0)?[1] : parseCustom($0)?.sourceKey })
        guard !keys.isEmpty else { return [:] }
        return Dictionary(sites().filter { keys.contains($0.sourceKey) }.map { (row($0, origin: origin), $0) }, uniquingKeysWith: { first, _ in first })
    }

    private nonisolated static func subscriptionID(_ address: String) -> String {
        if address.count == 64 && address.allSatisfy(\.isHexDigit) { return address }
        return PluginChecksum.sha256(Data(address.utf8))
    }

    private nonisolated static func sourceRow(origin: String, key: String) -> String {
        sourcePrefix + String(decoding: try! JSONEncoder().encode([subscriptionID(origin), key, ""]), as: UTF8.self)
    }

    /// Migrate both kinds of saved rows, including removed rows still in the sync ledger.
    public nonisolated static func migratedID(_ row: String) -> String? {
        if row.hasPrefix(customPrefix) { return parseCustom(row).map(customRow) }
        guard row.hasPrefix(sourcePrefix) else { return row }
        guard let parts = sourceParts(row) else { return nil }
        return sourceRow(origin: parts[0], key: parts[1])
    }

    private nonisolated static func sourceParts(_ row: String) -> [String]? {
        guard let parts = try? JSONDecoder().decode([String].self, from: Data(row.dropFirst(sourcePrefix.count).utf8)),
              parts.count == 3 else { return nil }
        return parts
    }

    nonisolated static func normalized(_ rows: [String]) -> [String] {
        var seen = Set<String>()
        return rows.compactMap(migratedID).filter { seen.insert(identity($0)).inserted }
    }

    /// A category's name may change without its ID changing.
    nonisolated static func identity(_ row: String) -> String {
        guard let custom = parseCustom(row) else { return row }
        return customPrefix + String(decoding: try! JSONEncoder().encode([custom.origin, custom.sourceKey, custom.kind.rawValue, custom.value]), as: UTF8.self)
    }
    public nonisolated static func isSource(_ row: String) -> Bool { row.hasPrefix(sourcePrefix) }

    /// A row the viewer named: one source's category, or one source searched for a word, under a title of its own.
    /// Many titled rows bound to one source make a home page of the viewer's own (#4900); kept in the same saved
    /// order as the sections and source rows, so it reorders, hides and syncs with them.
    public struct CustomRow: Equatable, Sendable {
        public enum Kind: String, Sendable { case category, search }
        public let origin: String
        public let sourceKey: String
        public let kind: Kind
        /// The category's id, or the word searched for.
        public let value: String
        public let title: String
        public init(origin: String, sourceKey: String, kind: Kind, value: String, title: String) {
            self.origin = WatchNowLayout.subscriptionID(origin); self.sourceKey = sourceKey; self.kind = kind; self.value = value; self.title = title
        }
        /// The source row this row's source would have, for looking the source up among the subscription's.
        public var sourceRow: String {
            WatchNowLayout.sourceRow(origin: origin, key: sourceKey)
        }
    }
    nonisolated public static let customPrefix = "custom:"
    public nonisolated static func isCustom(_ row: String) -> Bool { row.hasPrefix(customPrefix) }
    /// A custom row as saved: JSON, as a source row's scope is, so titles and ids with delimiters cannot collide.
    public static func customRow(_ site: Site, origin: URL, kind: CustomRow.Kind, value: String, title: String) -> String {
        customRow(CustomRow(origin: site.origin(or: origin).absoluteString, sourceKey: site.sourceKey,
                            kind: kind, value: value, title: title))
    }
    nonisolated public static func customRow(_ custom: CustomRow) -> String {
        let parts = [custom.origin, custom.sourceKey, custom.kind.rawValue, custom.value, custom.title]
        return customPrefix + String(data: try! JSONEncoder().encode(parts), encoding: .utf8)!
    }
    /// Only categories can load automatically. A synced search must never issue a query on opening Watch Now.
    public nonisolated static func parseCustom(_ row: String) -> CustomRow? {
        guard isCustom(row),
              let parts = try? JSONDecoder().decode([String].self, from: Data(row.dropFirst(customPrefix.count).utf8)),
              parts.count == 5, let kind = CustomRow.Kind(rawValue: parts[2]), kind == .category,
              !parts[3].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return CustomRow(origin: parts[0], sourceKey: parts[1], kind: kind, value: parts[3], title: parts[4])
    }

    /// Every row in order: the sections (`sections`, in their default order) and the rows added.
    public func rows(sections: [String]) -> [String] {
        RowOrder.arrange(saved, defaults: sections, keeps: { Self.isSource($0) || Self.isCustom($0) })
    }
    /// The sources added, in order.
    public var sourceRows: [String] { saved.filter(Self.isSource) }
    /// The custom rows added, in order.
    public var customRows: [String] { saved.filter { Self.parseCustom($0) != nil } }
    public func contains(_ site: Site, origin: URL) -> Bool { saved.contains(Self.row(site, origin: origin)) }
    public func containsCustom(_ row: String) -> Bool {
        let id = Self.identity(row)
        return saved.contains { Self.identity($0) == id }
    }

    public func refreshTitles(_ categories: [Category], site: Site, origin: URL) {
        let source = Self.row(site, origin: origin)
        let names = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        save(saved.map { row in
            guard let custom = Self.parseCustom(row), custom.sourceRow == source, let name = names[custom.value] else { return row }
            return Self.customRow(site, origin: origin, kind: .category, value: custom.value, title: name)
        })
    }

    /// Adds custom rows after the rows already there, skipping ones already shown; answers how many were added.
    @discardableResult public func addCustom(_ rows: [String], sections: [String]) -> Int {
        var seen = Set(saved.map(Self.identity))
        let added = rows.filter { Self.parseCustom($0) != nil && seen.insert(Self.identity($0)).inserted }
        if !added.isEmpty { save(self.rows(sections: sections) + added) }
        return added.count
    }

    /// Adds the source's row after the rows already there, or takes it away.
    public func toggle(_ site: Site, origin: URL, sections: [String]) {
        let row = Self.row(site, origin: origin)
        if saved.contains(row) { remove(row) } else { save(rows(sections: sections) + [row]) }
    }
    public func remove(_ row: String) {
        let id = Self.identity(row)
        save(saved.filter { Self.identity($0) != id })
    }
    public func showsOnDiscover(_ site: Site, origin: URL) -> Bool { discoverRows.contains(Self.row(site, origin: origin)) }
    /// Adds the source's row to Discover after the ones there, or takes it away.
    public func toggleDiscover(_ site: Site, origin: URL) {
        let row = Self.row(site, origin: origin)
        reorderDiscover(discoverRows.contains(row) ? discoverRows.filter { $0 != row } : discoverRows + [row])
    }
    public func containsDiscoverCustom(_ row: String) -> Bool {
        let id = Self.identity(row)
        return discoverRows.contains { Self.identity($0) == id }
    }
    /// Adds a category row to Discover after the ones there, or takes it away.
    public func toggleDiscoverCustom(_ row: String) {
        guard Self.parseCustom(row) != nil else { return }
        let id = Self.identity(row)
        reorderDiscover(containsDiscoverCustom(row) ? discoverRows.filter { Self.identity($0) != id } : discoverRows + [row])
    }
    public func reorderDiscover(_ rows: [String]) {
        let next = Self.normalized(rows).filter { Self.isSource($0) || Self.parseCustom($0) != nil }
        guard next != discoverRows else { return }
        discoverRows = next
        defaults.set(next, forKey: Self.discoverKey)
    }

    /// Saves `rows` as the order, as the editor shows it.
    public func reorder(_ rows: [String]) { save(rows) }

    /// Rows saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        reorderDiscover(discoverRows.map { row in
            if let custom = Self.parseCustom(row), custom.origin == Self.subscriptionID(old.absoluteString) {
                return Self.customRow(CustomRow(origin: new.absoluteString, sourceKey: custom.sourceKey,
                                                kind: custom.kind, value: custom.value, title: custom.title))
            }
            guard let parts = Self.sourceParts(row), parts[0] == Self.subscriptionID(old.absoluteString) else { return row }
            return Self.sourceRow(origin: new.absoluteString, key: parts[1])
        })
        var seen = Set<String>()
        let moved = saved.map { row -> String in
            if Self.isSource(row) {
                guard let parts = Self.sourceParts(row), parts[0] == Self.subscriptionID(old.absoluteString) else { return row }
                return Self.sourceRow(origin: new.absoluteString, key: parts[1])
            }
            if let custom = Self.parseCustom(row), custom.origin == Self.subscriptionID(old.absoluteString) {
                return Self.customRow(CustomRow(origin: new.absoluteString, sourceKey: custom.sourceKey,
                                                kind: custom.kind, value: custom.value, title: custom.title))
            }
            return row
        }.filter { seen.insert($0).inserted }
        save(moved)
    }

    /// The saved order, as iCloud sync compares it.
    public var savedKeys: [String] { saved }
    /// The order merged with other devices'.
    public func adopt(_ keys: [String]) {
        let keys = Self.normalized(keys)
        guard keys != saved else { return }
        saved = keys
        defaults.set(keys, forKey: Self.key)
        revision += 1
    }

    private func save(_ rows: [String]) {
        let rows = Self.normalized(rows)
        guard rows != saved else { return }
        saved = rows
        defaults.set(rows, forKey: Self.key)
        revision += 1
        onChange?()
    }
}

/// Watch Now's category rows, kept until the profile changes. A row older than ten minutes loads again when it comes on
/// screen, showing the old covers until the new ones arrive; a load runs to the end even if the row scrolls away. Apple TV and iPhone share it.
@MainActor @Observable public final class WatchNowRows {
    public struct Row { public var videos: [Video]; var date: Date }
    public private(set) var rows: [String: Row] = [:]
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let answers: AnswerCache?
    private let profile: String
    @ObservationIgnored private var restoring: Task<Void, Never>?
    private var restored = false
    /// Kept row keys in write order, oldest first, so the oldest can be evicted without a disk read on the main thread.
    @ObservationIgnored private var index: [String] = []
    /// The profile closed: a load still waiting for the disk must not start on the retired rows.
    @ObservationIgnored private var closed = false

    /// `answers: nil` for tests and QA's isolated data, which keep nothing on disk.
    public init(answers: AnswerCache? = nil, profile: String = Profile.mainID) {
        self.answers = answers; self.profile = profile
    }

    /// Sync may still retain the outgoing layout after the profile closes.
    public func close() {
        closed = true
        restoring?.cancel(); restoring = nil
        for task in loading.values { task.cancel() }
        loading.removeAll()
        rows.removeAll()
    }

    /// The origin in a client's address may carry a signature, so it is hashed before it enters a row key or the
    /// on-disk index. Including `profile` keeps one profile's rows apart from another's.
    public static func key(category: Category, client: CatalogClient, profile: String = Profile.mainID) -> String {
        let filters = CategoryFilter.initialChoices(category.filters)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return AnswerCache.watchNowRowKey(profile,
            AnswerCache.key(AnswerCache.watchNowOrigin(client.origin.absoluteString), client.site.key, category.id,
                            String(decoding: try! encoder.encode(filters), as: UTF8.self)))
    }

    /// Reads the kept rows of this profile once, shared by the app's preload and the page's own loads. Each row goes
    /// on screen as soon as it is decoded, before the source is asked for a new answer.
    public func restore() async {
        guard let answers, !restored else { return }
        if let restoring { return await restoring.value }
        let task = Task { await read() }
        restoring = task
        await task.value
    }
    private func read() async {
        guard let answers else { return }
        let indexKey = AnswerCache.watchNowRowsIndex(profile)
        let keys = await Task.detached(priority: .userInitiated) { answers.kept([String].self, for: indexKey)?.value ?? [] }.value
        guard !Task.isCancelled else { return }
        index = keys
        for key in keys {
            guard !Task.isCancelled else { break }
            let kept = await Task.detached(priority: .userInitiated) { answers.kept([Video].self, for: key) }.value
            guard !Task.isCancelled else { return }
            if let kept, rows[key] == nil {
                rows[key] = Row(videos: kept.value, date: kept.fetched)
                await Task.yield()
            }
        }
        restored = true
        restoring = nil
    }

    public func load(category: Category, client: CatalogClient, force: Bool = false) {
        let key = Self.key(category: category, client: client, profile: profile)
        load(key, force: force, context: client.reportContext) {
            let filters = CategoryFilter.initialChoices(category.filters)
            return try await PluginQueue.retrying {
                try await client.list(category: category.id, query: "", page: 1, filters: filters).videos
            }
        }
    }

    func load(_ key: String, force: Bool, context: String, fetch: @escaping @Sendable () async throws -> [Video]) {
        Task {
            await restore()
            guard !closed else { return }
            loadRestored(key, force: force, context: context, fetch: fetch)
        }
    }

    private func loadRestored(_ key: String, force: Bool, context: String, fetch: @escaping @Sendable () async throws -> [Video]) {
        if !force, let row = rows[key], Date().timeIntervalSince(row.date) < 600 { return }
        guard loading[key] == nil else { return }
        loading[key] = Task { [weak self] in
            defer { if !Task.isCancelled { self?.loading[key] = nil } }
            guard !Task.isCancelled else { return }
            do {
                // Rows of one plugin source start together (Discover starts four at once), and its queue turns
                // away calls past the few it holds: wait and ask again, or the row would be gone for ten minutes.
                let page = try await fetch()
                guard let self, !Task.isCancelled else { return }
                var seen = Set<String>()
                let videos = page.filter { seen.insert($0.id).inserted }
                let date = Date()
                if rows[key]?.videos != videos { rows[key] = Row(videos: videos, date: date) } else { rows[key]?.date = date }
                keep(key, videos: videos, date: date)
            } catch {
                guard let self, !Task.isCancelled else { return }
                Diagnostics.shared.failure("catalog", "watch now row \(context)", error)
                // Keep covers already shown; a row that never loaded goes away.
                if rows[key] == nil { rows[key] = Row(videos: [], date: Date()) }
            }
            guard let self else { return }
            if rows.count > 40, let oldest = rows.min(by: { $0.value.date < $1.value.date })?.key {
                rows[oldest] = nil
                evict(oldest)
            }
        }
    }

    private func keep(_ key: String, videos: [Video], date: Date) {
        guard let answers else { return }
        index.removeAll { $0 == key }
        index.append(key)
        while index.count > 40, let oldest = index.first {
            index.removeFirst()
            rows[oldest] = nil
            evict(oldest)
        }
        let current = index, profile = profile
        AnswerCache.watchNowWriter.async {
            answers.store(videos, for: key, fetched: date)
            answers.store(current, for: AnswerCache.watchNowRowsIndex(profile))
        }
    }

    private func evict(_ key: String) {
        guard let answers else { return }
        index.removeAll { $0 == key }
        AnswerCache.watchNowWriter.async { answers.remove(key) }
    }
}
