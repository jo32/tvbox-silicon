import Foundation

/// iCloud sync of the sources people collect by hand besides video subscriptions (#3023, #3014, #2065, #2270): music
/// sources and extensions, comic sources and repositories, book source lists and their switches, live plugins. Each kind
/// is one `CloudSync` ledger, keyed so that the same source added on two devices is one item: its address when it came
/// from one, else its script's checksum. A device that adopts a source with an address fetches the script from there
/// when it first needs it, as Apple TV already does after clearing its caches; a script imported from a file travels in
/// the ledger while it fits its kind's share of iCloud's 1 MB. Sign-ins, cookies and source settings stay on each device.
public enum SourceSync {
    /// Compressed script bytes each kind may carry. Favorites, history, subscriptions and imported files (160 KB) share
    /// the rest of the 1 MB.
    nonisolated static let musicScriptBudget = 96 * 1024
    nonisolated static let extensionScriptBudget = 48 * 1024
    nonisolated static let mangaScriptBudget = 48 * 1024

    /// The address, when a device can fetch the script from it again.
    static func fetchable(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    /// A script source's name in the ledger: its address, else its script's checksum, else (its file gone) its local id.
    static func key(origin: URL?, checksum: String?, id: String) -> String {
        if let origin = fetchable(origin) { return "url:" + origin.absoluteString }
        if let checksum { return "sha:" + checksum }
        return "id:" + id
    }

    /// The local id for a source another device added: the one its key carries, else a new one.
    static func localID(for key: String) -> String { key.hasPrefix("id:") ? String(key.dropFirst(3)) : UUID().uuidString }
    static func checksum(in key: String) -> String? { key.hasPrefix("sha:") ? String(key.dropFirst(4)) : nil }

    /// Items in list order: by place, then key, so additions two devices made at one place keep one order everywhere.
    static func ordered<Value>(_ items: [CloudSyncItem<Value>], rank: (Value) -> Int) -> [CloudSyncItem<Value>] {
        items.sorted { (rank($0.value), $0.id) < (rank($1.value), $1.id) }
    }

    struct ScriptFile: Sendable {
        let checksum: String
        /// Nil when the file isn't text or is far past every budget.
        let text: String?
        let compressed: Int
    }

    /// Script files as sync reads them, read again only when they change: every flush asks, and hashing and compressing
    /// a large script each time would cost the main thread for nothing.
    @MainActor private static var scriptFiles: [String: (stamp: String, file: ScriptFile?)] = [:]

    @MainActor static func scriptFile(_ url: URL) -> ScriptFile? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = values.fileSize else { return nil }
        let stamp = "\(size)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        if let cached = scriptFiles[url.path], cached.stamp == stamp { return cached.file }
        var file: ScriptFile?
        if let data = try? Data(contentsOf: url) {
            let packed = data.count <= 2 << 20 ? (try? (data as NSData).compressed(using: .lzfse))?.length : nil
            let text = packed == nil ? nil : String(data: data, encoding: .utf8)
            file = ScriptFile(checksum: PluginChecksum.sha256(data), text: text, compressed: text == nil ? .max : packed ?? .max)
        }
        scriptFiles[url.path] = (stamp, file)
        return file
    }

    /// The file's text while the budget lasts, first come first served.
    static func take(_ file: ScriptFile?, used: inout Int, budget: Int) -> String? {
        guard let file, let text = file.text, file.compressed <= budget - used else { return nil }
        used += file.compressed
        return text
    }

    /// Writes a script that arrived from another device, unless the file already holds it. True when it wrote.
    @discardableResult static func write(_ text: String, to file: URL) -> Bool {
        let data = Data(text.utf8)
        guard (try? Data(contentsOf: file)) != data else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            Diagnostics.shared.failure("icloud", "write synced script", error)
            return false
        }
    }
}

// MARK: - Music sources (LX Music)

/// An LX Music source as sync carries it.
public struct SyncedLXSource: Codable, Equatable, Sendable {
    public var info: LXSourceInfo
    public var sources: [String: [String]]
    public var origin: URL?
    public var enabled: Bool
    public var added: Date
    /// Its place in the list: sources are asked in order (#1537).
    public var rank: Int
    /// The text of a source imported from a file, while it fits; nil for one with an address.
    public var script: String?
}

extension LXSourceLibrary {
    @MainActor func syncKey(_ source: LXSource) -> String {
        let origin = SourceSync.fetchable(source.origin)
        return SourceSync.key(origin: origin, checksum: origin != nil ? nil : source.checksum ?? SourceSync.scriptFile(file(source.id))?.checksum, id: source.id)
    }

    /// Every source by its sync key, as iCloud sync compares them.
    @MainActor public var syncValues: [String: SyncedLXSource] {
        var values: [String: SyncedLXSource] = [:], used = 0
        for (rank, source) in sources.enumerated() {
            let key = syncKey(source)
            guard values[key] == nil else { continue }
            let origin = SourceSync.fetchable(source.origin)
            let script = origin != nil ? nil : SourceSync.take(SourceSync.scriptFile(file(source.id)), used: &used, budget: SourceSync.musicScriptBudget)
            values[key] = SyncedLXSource(info: source.info, sources: source.sources, origin: origin, enabled: source.enabled, added: source.added,
                                         rank: rank, script: script)
        }
        return values
    }

    /// The list merged with other devices': their order and switches, their additions (fetched from their address on
    /// first use), and their removals. A source changed there runs its newer text here.
    @MainActor public func adopt(_ items: [CloudSyncItem<SyncedLXSource>]) {
        let keys = Dictionary(sources.map { ($0.id, syncKey($0)) }, uniquingKeysWith: { first, _ in first })
        var restart = Set<String>(), refetch = Set<String>(), removed: [String] = [], scripts: [String: String] = [:]
        update { list in
            var mine: [String: LXSource] = [:]
            for source in list { if let key = keys[source.id], mine[key] == nil { mine[key] = source } }
            var next: [LXSource] = []
            for item in SourceSync.ordered(items, rank: \.rank) {
                let value = item.value
                var source = mine[item.id] ?? LXSource(id: SourceSync.localID(for: item.id), info: value.info, sources: value.sources,
                                                       origin: value.origin, enabled: value.enabled, added: value.added)
                if mine[item.id] != nil, source.info != value.info || source.sources != value.sources {
                    restart.insert(source.id)
                    if value.origin != nil { refetch.insert(source.id) }
                }
                if source.enabled, !value.enabled { restart.insert(source.id) }
                source.info = value.info; source.sources = value.sources; source.origin = value.origin
                source.enabled = value.enabled; source.added = value.added
                if let checksum = SourceSync.checksum(in: item.id) { source.checksum = checksum }
                if let script = value.script { scripts[source.id] = script }
                next.append(source)
            }
            let kept = Set(next.map(\.id))
            for source in list where !kept.contains(source.id) {
                // Added here while the merge ran: it stays, and goes up with the next pass.
                if keys[source.id] == nil { next.append(source) } else { removed.append(source.id) }
            }
            list = next
        }
        for id in removed { try? FileManager.default.removeItem(at: file(id)) }
        for id in refetch where scripts[id] == nil { try? FileManager.default.removeItem(at: file(id)) }
        for (id, script) in scripts where SourceSync.write(script, to: file(id)) { restart.insert(id) }
        let closing = restart.union(removed)
        if !closing.isEmpty { Task { for id in closing { await LXSourceRuntime.shared.close(id) } } }
    }
}

// MARK: - Music extensions

/// A music extension as sync carries it.
public struct SyncedMusicExtension: Codable, Equatable, Sendable {
    public var name: String
    public var summary: String
    public var version: String
    public var author: String
    public var functions: [String]
    public var format: MusicExtension.Format? = nil
    public var origin: URL?
    public var enabled: Bool
    public var added: Date
    public var rank: Int
    /// The text of an extension imported from a file, while it fits; nil for one with an address.
    public var script: String?
}

extension MusicExtensionLibrary {
    @MainActor func syncKey(_ item: MusicExtension) -> String {
        let origin = SourceSync.fetchable(item.origin)
        return SourceSync.key(origin: origin, checksum: origin != nil ? nil : item.checksum ?? SourceSync.scriptFile(file(item.id))?.checksum, id: item.id)
    }

    @MainActor public var syncValues: [String: SyncedMusicExtension] {
        var values: [String: SyncedMusicExtension] = [:], used = 0
        for (rank, item) in extensions.enumerated() {
            let key = syncKey(item)
            guard values[key] == nil else { continue }
            let origin = SourceSync.fetchable(item.origin)
            let script = origin != nil ? nil : SourceSync.take(SourceSync.scriptFile(file(item.id)), used: &used, budget: SourceSync.extensionScriptBudget)
            values[key] = SyncedMusicExtension(name: item.name, summary: item.summary, version: item.version, author: item.author, functions: item.functions, format: item.format,
                                               origin: origin, enabled: item.enabled, added: item.added, rank: rank, script: script)
        }
        return values
    }

    /// The list merged with other devices', as `LXSourceLibrary.adopt` does.
    @MainActor public func adopt(_ items: [CloudSyncItem<SyncedMusicExtension>]) {
        let keys = Dictionary(extensions.map { ($0.id, syncKey($0)) }, uniquingKeysWith: { first, _ in first })
        var restart = Set<String>(), refetch = Set<String>(), removed: [String] = [], scripts: [String: String] = [:]
        update { list in
            var mine: [String: MusicExtension] = [:]
            for item in list { if let key = keys[item.id], mine[key] == nil { mine[key] = item } }
            var next: [MusicExtension] = []
            for synced in SourceSync.ordered(items, rank: \.rank) {
                let value = synced.value
                var item = mine[synced.id] ?? MusicExtension(id: SourceSync.localID(for: synced.id), name: value.name)
                if mine[synced.id] != nil, item.version != value.version || item.functions != value.functions || item.format != value.format {
                    restart.insert(item.id)
                    if value.origin != nil { refetch.insert(item.id) }
                }
                if item.enabled, !value.enabled { restart.insert(item.id) }
                item.name = value.name; item.summary = value.summary; item.version = value.version; item.author = value.author
                item.format = value.format
                item.functions = value.functions; item.origin = value.origin; item.enabled = value.enabled; item.added = value.added
                if let checksum = SourceSync.checksum(in: synced.id) { item.checksum = checksum }
                if let script = value.script { scripts[item.id] = script }
                next.append(item)
            }
            let kept = Set(next.map(\.id))
            for item in list where !kept.contains(item.id) {
                if keys[item.id] == nil { next.append(item) } else { removed.append(item.id) }
            }
            list = next
        }
        for id in removed { try? FileManager.default.removeItem(at: file(id)) }
        for id in refetch where scripts[id] == nil { try? FileManager.default.removeItem(at: file(id)) }
        for (id, script) in scripts where SourceSync.write(script, to: file(id)) { restart.insert(id) }
        let closing = restart.union(removed)
        if !closing.isEmpty { Task { for id in closing { await MusicExtensionRuntime.shared.close(id) } } }
    }

    /// Each extension's Allow answer for Source Variables and cookies (`MusicExtensionAccess`, #7304) under the
    /// extension's own sync key, so it travels with the extension: its own ledger, apart from "musicExtensions", which
    /// older builds read and write whole. An answer that arrived before its extension is kept aside and travels on
    /// unchanged; the extension takes it when it arrives (here, on the next flush). The answer of an extension another
    /// device removed (gone from here in the merge just before) is forgotten here too.
    @MainActor public func accessSyncValues(_ access: MusicExtensionAccess = .shared) -> [String: Bool] {
        claimPendingAccess(access)
        let ids = Set(extensions.map(\.id))
        let orphans = access.answers().keys.filter { !ids.contains($0) }
        if !orphans.isEmpty { access.adopt(Dictionary(uniqueKeysWithValues: orphans.map { ($0, Bool?.none) }), pending: access.pendingAnswers()) }
        let answers = access.answers()
        var values: [String: Bool] = [:], local = Set<String>()
        for item in extensions {
            let key = syncKey(item)
            local.insert(key)
            if values[key] == nil, let answer = answers[item.id] { values[key] = answer }
        }
        for (key, answer) in access.pendingAnswers() where !local.contains(key) { values[key] = answer }
        return values
    }

    /// The answers merged with other devices': an extension here takes its key's answer, or forgets its own when
    /// another device forgot it (Ask First, or the extension removed); the rest wait for their extension.
    @MainActor public func adoptAccess(_ items: [CloudSyncItem<Bool>], access: MusicExtensionAccess = .shared) {
        let synced = Dictionary(items.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
        let answers = access.answers()
        var changes: [String: Bool?] = [:], local = Set<String>()
        for item in extensions {
            let key = syncKey(item)
            local.insert(key)
            if answers[item.id] != synced[key] { changes[item.id] = .some(synced[key]) }
        }
        access.adopt(changes, pending: synced.filter { !local.contains($0.key) })
    }

    /// An extension added since an answer for it arrived takes that answer, unless it was answered here meanwhile.
    @MainActor private func claimPendingAccess(_ access: MusicExtensionAccess) {
        var pending = access.pendingAnswers()
        guard !pending.isEmpty else { return }
        let answers = access.answers(), before = pending
        var changes: [String: Bool?] = [:]
        for item in extensions {
            guard let answer = pending.removeValue(forKey: syncKey(item)) else { continue }
            if answers[item.id] == nil { changes[item.id] = .some(answer) }
        }
        if pending != before { access.adopt(changes, pending: pending) }
    }
}

// MARK: - Comic sources (Venera)

/// An installed comic source as sync carries it, under its key.
public struct SyncedMangaSource: Codable, Equatable, Sendable {
    public var name: String
    public var version: String
    public var origin: URL?
    public var rank: Int
    /// The code of a source pasted or imported from a file, while it fits; nil for one with an address.
    public var script: String?
    /// `"py"` for a TVBox Python spider; nil for a Venera script, as older builds sent.
    public var kind: String? = nil
}

extension MangaSources {
    @MainActor public var syncValues: [String: SyncedMangaSource] {
        var values: [String: SyncedMangaSource] = [:], used = 0
        for (rank, source) in installed.enumerated() where values[source.key] == nil {
            let origin = SourceSync.fetchable(source.origin)
            // A comic file is not a script and never travels as one: `scriptFile` reads its
            // file whole, and an archive added from a file (no address to fetch it from
            // again) runs to hundreds of megabytes. Its name and address sync; its copy
            // stays on the device that has it.
            let script = origin != nil || source.isFile ? nil
                : SourceSync.take(SourceSync.scriptFile(file(source.key)), used: &used, budget: SourceSync.mangaScriptBudget)
            values[source.key] = SyncedMangaSource(name: source.name, version: source.version, origin: origin, rank: rank, script: script, kind: source.kind)
        }
        return values
    }

    /// The installed sources merged with other devices'. One they installed or updated is downloaded from its address
    /// when it is first used (`fetchedCode`); pasted code arrives with it.
    @MainActor public func adopt(_ items: [CloudSyncItem<SyncedMangaSource>]) {
        var reset = Set<String>(), removed: [String] = []
        lock.withLock {
            var next: [MangaInstalledSource] = []
            for item in SourceSync.ordered(items, rank: \.rank) {
                let value = item.value
                var source = list.first { $0.key == item.id }
                    ?? MangaInstalledSource(key: item.id, name: value.name, version: value.version, origin: value.origin, installed: Date(), revision: "")
                if let script = value.script, value.kind != "file" {
                    if SourceSync.write(script, to: file(item.id, kind: value.kind)) { reset.insert(item.id) }
                    source.revision = PluginChecksum.sha256(Data(script.utf8))
                } else if source.version != value.version, value.origin != nil {
                    // Updated on another device: this one fetches the newer code from the address.
                    try? FileManager.default.removeItem(at: file(item.id, kind: value.kind))
                    source.revision = ""
                    reset.insert(item.id)
                }
                source.name = value.name; source.version = value.version; source.origin = value.origin; source.kind = value.kind
                next.append(source)
            }
            let kept = Set(next.map(\.key))
            removed = list.map(\.key).filter { !kept.contains($0) }
            guard next != list else { return }
            list = next
            save()
        }
        for key in removed {
            try? FileManager.default.removeItem(at: file(key, kind: nil))
            try? FileManager.default.removeItem(at: file(key, kind: "py"))
            if self === Self.shared { forgetData(key) }
        }
        let resetting = reset.union(removed)
        if !resetting.isEmpty { Task { for key in resetting { await MangaRuntime.shared.reset(key) } } }
    }

    /// The repositories by address, with their names and places (#3501), as book source lists sync.
    public var syncRepositories: [String: SyncedMangaRepository] {
        var values: [String: SyncedMangaRepository] = [:]
        for repository in namedRepositories where values[repository.address.absoluteString] == nil {
            values[repository.address.absoluteString] = SyncedMangaRepository(name: repository.name, rank: values.count)
        }
        return values
    }

    public func adoptRepositories(_ items: [CloudSyncItem<SyncedMangaRepository>]) {
        let next = SourceSync.ordered(items, rank: \.rank).compactMap { item in
            URL(string: item.id).map { MangaRepository(address: $0, name: item.value.name) }
        }
        lock.withLock {
            guard next != repositoryList else { return }
            repositoryList = next
            save()
        }
    }
}

/// A subscribed comic source list as sync carries it, under its address. Older builds sent the place
/// alone; that still reads, with no name.
public struct SyncedMangaRepository: Codable, Equatable, Sendable {
    public var name: String?
    public var rank: Int

    public init(name: String?, rank: Int) { self.name = name; self.rank = rank }

    private enum CodingKeys: String, CodingKey { case name, rank }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let rank = try? single.decode(Int.self) {
            self.init(name: nil, rank: rank)
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try box.decodeIfPresent(String.self, forKey: .name),
                  rank: try box.decode(Int.self, forKey: .rank))
    }

    /// A nameless list goes up as the place alone, as older builds send and read it: they cannot read a
    /// copy holding names and leave it alone, so only lists that have a name stop syncing to them.
    public func encode(to encoder: Encoder) throws {
        guard let name else {
            var single = encoder.singleValueContainer()
            try single.encode(rank)
            return
        }
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(name, forKey: .name)
        try box.encode(rank, forKey: .rank)
    }
}

// MARK: - Book sources (Legado)

/// A subscribed book source list as sync carries it, under its address. Its sources are downloaded again from there.
public struct SyncedNovelList: Codable, Equatable, Sendable {
    public var name: String?
    public var rank: Int
}

extension NovelSources {
    /// The lists with an address another device can download them from, by that address.
    public var syncLists: [String: SyncedNovelList] {
        var values: [String: SyncedNovelList] = [:]
        for list in lists where SourceSync.fetchable(list.address) != nil && values[list.address.absoluteString] == nil {
            values[list.address.absoluteString] = SyncedNovelList(name: list.name, rank: values.count)
        }
        return values
    }

    /// The viewer's own on/off choices, by source key.
    public var syncSwitches: [String: Bool] { lock.withLock { switches } }

    /// The lists merged with other devices': a list they added shows at once and downloads in the background (one that
    /// fails is tried again by `downloadMissing`), a list they removed goes, and names and order follow. Tests pass
    /// `downloads: false`.
    public func adoptLists(_ items: [CloudSyncItem<SyncedNovelList>], downloads: Bool = true) {
        var added: [URL] = [], removed: [URL] = []
        let changed: Bool = lock.withLock {
            var next: [NovelSourceList] = []
            for item in SourceSync.ordered(items, rank: \.rank) {
                guard let address = URL(string: item.id), SourceSync.fetchable(address) != nil else { continue }
                var list = listed.first { $0.address == address } ?? NovelSourceList(address: address, count: 0, updated: .distantPast)
                if !listed.contains(where: { $0.address == address }) { added.append(address) }
                list.name = item.value.name
                next.append(list)
            }
            // Lists without an address another device could use stay, after the others.
            next += listed.filter { SourceSync.fetchable($0.address) == nil }
            let kept = Set(next.map(\.address))
            removed = listed.map(\.address).filter { !kept.contains($0) }
            for address in removed { sourcesByList[address] = nil }
            guard next != listed else { return false }
            listed = next
            save()
            return true
        }
        for address in removed { try? FileManager.default.removeItem(at: file(address)) }
        guard changed else { return }
        self.changed()
        if downloads, !added.isEmpty {
            Task.detached(priority: .utility) { [weak self] in await self?.downloadMissing(after: 0) }
        }
    }

    public func adoptSwitches(_ items: [CloudSyncItem<Bool>]) {
        let next = Dictionary(items.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
        let changed: Bool = lock.withLock {
            guard next != switches else { return false }
            switches = next
            save()
            return true
        }
        if changed { self.changed() }
    }
}

// MARK: - Comic shelf (#2983)

extension MangaLibrary {
    /// Continue Reading keeps this many comics.
    public static let historyLimit = 300

    /// A comic as sync carries it: without its description, which its page loads again.
    static func synced(_ comic: MangaComic) -> MangaComic {
        var comic = comic
        comic.description = ""
        return comic
    }

    public static func syncValues(_ favorites: [Favorite]) -> [String: Favorite] {
        Dictionary(favorites.map { ($0.id, Favorite(comic: synced($0.comic), added: $0.added)) }, uniquingKeysWith: { first, _ in first })
    }

    /// The favorites merged with other devices', newest first. A comic this device already has keeps its description.
    public static func adopt(_ items: [CloudSyncItem<Favorite>], into local: [Favorite]) -> [Favorite] {
        let mine = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return items.map { item in
            guard var kept = mine[item.id] else { return item.value }
            kept.comic = keeping(kept.comic, item.value.comic); kept.added = item.value.added
            return kept
        }
        .sorted { ($0.added, $1.id) > ($1.added, $0.id) }
    }

    public static func syncValues(_ history: [Progress]) -> [String: Progress] {
        Dictionary(history.map { entry in
            var entry = entry
            entry.comic = synced(entry.comic)
            return (entry.id, entry)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Where reading stopped in each comic, merged with other devices', most recent first.
    public static func adopt(_ items: [CloudSyncItem<Progress>], into local: [Progress]) -> [Progress] {
        let mine = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = items.map { item in
            var entry = item.value
            if let kept = mine[item.id] { entry.comic = keeping(kept.comic, entry.comic) }
            return entry
        }
        return Array(merged.sorted { ($0.updated, $1.id) > ($1.updated, $0.id) }.prefix(historyLimit))
    }

    /// The synced comic, with this device's description when it is the same comic.
    private static func keeping(_ local: MangaComic, _ synced: MangaComic) -> MangaComic {
        var comic = synced
        if comic.identity == local.identity { comic.description = local.description }
        return comic
    }
}

// MARK: - Bookshelf and reading places (#2165)

extension NovelLibrary {
    /// A shelf book as sync carries it: without the book's blurb, which its page loads again, and without what its source
    /// kept with it (`variables`), which can hold a source's session.
    static func synced(_ entry: ShelfBook) -> ShelfBook {
        var entry = entry
        entry.book.intro = ""
        entry.book.variables = [:]
        return entry
    }

    public static func syncValues(_ shelf: [ShelfBook]) -> [String: ShelfBook] {
        Dictionary(shelf.map { ($0.id, synced($0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Two copies of a shelf book that changed on different devices (#8254): the reading place of `place` (the copy
    /// read more recently) with the bookmarks and chapter updates of `edits`.
    public static func combining(_ place: ShelfBook, _ edits: ShelfBook) -> ShelfBook {
        edits.takingPlace(of: place)
    }

    /// The shelf merged with other devices', most recently read first, and the books it no longer holds. A book still read
    /// from the same source keeps this device's blurb and source variables.
    public static func adopt(_ items: [CloudSyncItem<ShelfBook>], into shelf: [ShelfBook]) -> (shelf: [ShelfBook], removed: [ShelfBook]) {
        let mine = Dictionary(shelf.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = items.map { item in
            var entry = item.value
            if let kept = mine[item.id], kept.book.id == entry.book.id {
                entry.book.intro = kept.book.intro
                entry.book.variables = kept.book.variables
            }
            return entry
        }
        let kept = Set(items.map(\.id))
        return (merged.sorted { ($0.updated, $1.id) > ($1.updated, $0.id) }, shelf.filter { !kept.contains($0.id) })
    }
}
