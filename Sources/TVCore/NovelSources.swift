import Foundation

/// A subscribed Legado book source file: one address that lists many sources.
public struct NovelSourceList: Codable, Hashable, Sendable, Identifiable {
    public var address: URL
    public var count: Int
    public var updated: Date
    /// The viewer's name for it (#1099); nil shows `NovelSources.title(of:)` of the address.
    public var name: String? = nil
    /// Entries of the saved file that couldn't be converted (a Xiangse list converted in part), as
    /// "alias: reason"; nil when the whole file converted. Kept with the list so adding it can name
    /// what was left out instead of dropping those entries silently.
    public var failures: [String]? = nil
    public var id: URL { address }
}

/// The Legado book source lists the viewer subscribed to, their sources, and which sources are switched on.
/// A list is added like any subscription (Add Subscription detects it) and feeds the Novels section.
public final class NovelSources: @unchecked Sendable {
    public static let shared = NovelSources()
    /// Posted on the main queue when lists or switches change.
    public static let changedNotification = Notification.Name("NovelSources.changed")
    /// Posted on the main queue whenever the lists, names or switches are saved, renames included, for iCloud sync.
    public static let savedNotification = Notification.Name("NovelSources.saved")

    let lock = NSLock()
    var listed: [NovelSourceList]
    var sourcesByList: [URL: [NovelSource]] = [:]
    /// The viewer's own on/off choices, over the list's `enabled`.
    var switches: [String: Bool]
    /// Lists a page of lists offered (see `NovelSourceIndex`), for Book Sources to add one by one.
    private var offered: [NovelSourceOffer]
    let root: URL
    private var listsFile: URL { root.appendingPathComponent("lists.json") }
    private var switchesFile: URL { root.appendingPathComponent("switches.json") }
    private var offersFile: URL { root.appendingPathComponent("offers.json") }
    private var folder: URL { root.appendingPathComponent("Lists", isDirectory: true) }
    func file(_ url: URL) -> URL { folder.appendingPathComponent(PluginChecksum.sha256(Data(url.absoluteString.utf8)) + ".json") }

    /// `root` is the Novels section's folder; tests pass their own.
    init(root: URL = NovelLibrary.root) {
        self.root = root
        listed = (try? JSONDecoder().decode([NovelSourceList].self, from: Data(contentsOf: root.appendingPathComponent("lists.json")))) ?? []
        switches = (try? JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: root.appendingPathComponent("switches.json")))) ?? [:]
        offered = (try? JSONDecoder().decode([NovelSourceOffer].self, from: Data(contentsOf: root.appendingPathComponent("offers.json")))) ?? []
        // A complete list is 20 MB of JSON and takes a second or more to read on Apple TV, so the saved lists load off
        // the main thread; views fill in on `changedNotification`, and lookups that need a source wait (`loaded()`).
        let saved = listed.map(\.address), files = Dictionary(saved.map { ($0, file($0)) }, uniquingKeysWith: { first, _ in first })
        loading = Task.detached(priority: .userInitiated) { [weak self] in
            var read: [URL: [NovelSource]] = [:]
            for address in saved {
                if let file = files[address], let data = try? Data(contentsOf: file) { read[address] = NovelSource.list(from: data) ?? [] }
            }
            guard let self else { return }
            self.lock.withLock {
                // A list added meanwhile is newer; a list removed meanwhile stays removed.
                for (address, sources) in read where self.sourcesByList[address] == nil && self.listed.contains(where: { $0.address == address }) {
                    self.sourcesByList[address] = sources
                }
            }
            if !read.isEmpty { self.changed() }
        }
    }

    private var loading: Task<Void, Never>?
    /// Returns once the saved lists are read.
    public func loaded() async { await loading?.value }

    private var downloading: Task<Void, Never>?
    private var lastDownload = Date.distantPast

    /// Downloads the lists whose sources this device doesn't have, one after another: a list another device added syncs as
    /// its address alone, and one that didn't download then (or whose file the system cleared, as Apple TV may) stayed
    /// empty until it was refreshed by hand, its books "no longer in your book source lists" (#7294). Callers that ask
    /// while a pass runs wait for it. A pass that ended less than `interval` seconds ago isn't repeated, so books of a
    /// list whose address is down don't each wait for it.
    public func downloadMissing(after interval: TimeInterval = 30) async {
        await loaded()
        let pass: Task<Void, Never>? = lock.withLock {
            if let downloading { return downloading }
            guard nextMissing(tried: []) != nil, Date().timeIntervalSince(lastDownload) >= interval else { return nil }
            let task = Task.detached(priority: .utility) { [weak self] in
                var tried = Set<URL>()
                while let self, let address = self.takeMissing(&tried) {
                    // A list removed while it downloaded stays removed.
                    guard let data = try? await Self.download(address), self.lists.contains(where: { $0.address == address }) else { continue }
                    _ = try? self.add(address, data: data)
                }
            }
            downloading = task
            return task
        }
        await pass?.value
    }
    /// The next list to download in a pass; with none left, the pass ends.
    private func takeMissing(_ tried: inout Set<URL>) -> URL? {
        lock.withLock {
            guard let address = nextMissing(tried: tried) else {
                downloading = nil; lastDownload = Date()
                return nil
            }
            tried.insert(address)
            return address
        }
    }
    /// Callers hold `lock`.
    private func nextMissing(tried: Set<URL>) -> URL? {
        listed.first { sourcesByList[$0.address] == nil && SourceSync.fetchable($0.address) != nil && !tried.contains($0.address) }?.address
    }

    public var lists: [NovelSourceList] { lock.withLock { listed } }
    public var isEmpty: Bool { lock.withLock { listed.isEmpty } }

    /// Every source of every list, in list order; a key listed twice keeps its first copy.
    public var all: [NovelSource] {
        lock.withLock {
            var seen = Set<String>()
            return listed.flatMap { sourcesByList[$0.address] ?? [] }.filter { seen.insert($0.key).inserted }
        }
    }
    public func sources(in list: URL) -> [NovelSource] { lock.withLock { sourcesByList[list] ?? [] } }
    public var enabled: [NovelSource] { all.filter(isEnabled) }
    public func source(_ key: String) -> NovelSource? { all.first { $0.key == key } }

    public func isEnabled(_ source: NovelSource) -> Bool { lock.withLock { switches[source.key] ?? !source.disabledByList } }
    public func setEnabled(_ enabled: Bool, for keys: [String]) {
        lock.withLock {
            for key in keys { switches[key] = enabled }
            save()
        }
        changed()
    }

    // MARK: Lists

    /// Adds (or replaces) a list from data already downloaded from `address`. Throws when it isn't one. A list added again
    /// keeps the name the viewer gave it, unless `name` gives another.
    @discardableResult
    public func add(_ address: URL, data: Data, name: String? = nil) throws -> NovelSourceList {
        let failures = XiangseSources.failures(from: data)
        guard let sources = NovelSource.list(from: data), !sources.isEmpty else {
            if !failures.isEmpty {
                throw TVError.unsupported(L10n.text("This Xiangse book source can't be converted: %@.", failures.joined(separator: "; ")))
            }
            throw TVError.unsupported(L10n.text("This address is not a Legado book source list."))
        }
        // A replacement that converts only in part is refused before anything is written, so the
        // previous list — its saved file, sources, count, failures and update time — is untouched:
        // the entries that failed this time were readable before, or the saved list already says
        // what a complete (or differently partial) copy held. The one partial file let through
        // over a known list is the very one another device saved and synced (same failures, same
        // count) whose file never arrived here: importing it fills the list in instead of leaving
        // it empty, and its failures stay saved on the list. A first add imports what converted
        // and carries the failures on the list instead.
        if !failures.isEmpty {
            let existing = lock.withLock { listed.first { $0.address == address } }
            let savedCopy = lock.withLock { sourcesByList[address]?.isEmpty == false }
                || FileManager.default.fileExists(atPath: file(address).path)
            let syncedPartial = !savedCopy && existing?.failures == failures && existing?.count == sources.count
            if let existing, !syncedPartial, savedCopy || existing.count > 0 || !(existing.failures ?? []).isEmpty {
                throw TVError.unsupported(L10n.text("The refreshed list couldn't be converted in full, so the previous list was kept: %@.", failures.joined(separator: "; ")))
            }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file(address), options: .atomic)
        var list = NovelSourceList(address: address, count: sources.count, updated: Date(), name: Self.cleaned(name),
                                   failures: failures.isEmpty ? nil : failures)
        lock.withLock {
            if list.name == nil { list.name = listed.first { $0.address == address }?.name }
            sourcesByList[address] = sources
            if let index = listed.firstIndex(where: { $0.address == address }) { listed[index] = list } else { listed.append(list) }
            save()
        }
        changed()
        Diagnostics.shared.record(.info, "novel.list", "host=\(address.host() ?? "-") sources=\(sources.count)")
        return list
    }

    /// The lists the last page of lists offered; adding a list leaves it here, shown as added.
    public var offers: [NovelSourceOffer] { lock.withLock { offered } }
    /// Replaces the offered lists (an empty array clears them).
    public func offer(_ offers: [NovelSourceOffer]) {
        lock.withLock { offered = offers; save() }
        changed()
    }

    /// Downloads a list again.
    @discardableResult
    public func refresh(_ address: URL, name: String? = nil) async throws -> NovelSourceList {
        try add(address, data: try await Self.download(address), name: name)
    }
    public func refreshAll(_ mode: SubscriptionAutoUpdate = .onLaunch, http: HTTPClient = HTTPClient()) async -> [SourceRefresh.Failure] {
        var failures: [SourceRefresh.Failure] = []
        for list in lists {
            if Task.isCancelled { break }
            guard SourceSync.fetchable(list.address) != nil, mode.isDue(fetched: list.updated) else { continue }
            do {
                let data = try await Self.download(list.address, http: http)
                try Task.checkCancellation()
                guard lists.contains(where: { $0.address == list.address && $0.updated == list.updated }) else { continue }
                try add(list.address, data: data)
            } catch {
                if let failure = SourceRefresh.failure(.bookSourceList, item: list.address.absoluteString, name: Self.title(of: list), error) {
                    failures.append(failure)
                }
            }
        }
        return failures
    }

    private static func download(_ address: URL, http: HTTPClient = HTTPClient()) async throws -> Data {
        try await http.get(address, headers: ["User-Agent": HTTPClient.subscriptionUserAgent], fresh: true, limit: HTTPClient.subscriptionLimit).0
    }

    /// Names a list (#1099); an empty name goes back to the one its address gives. Only the list's row changes, so no
    /// `changedNotification`, which would make the Novels section work out every source again.
    public func rename(_ address: URL, to name: String) {
        lock.withLock {
            guard let index = listed.firstIndex(where: { $0.address == address }), listed[index].name != Self.cleaned(name) else { return }
            listed[index].name = Self.cleaned(name)
            save()
        }
    }

    private static func cleaned(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    public func remove(_ address: URL) {
        lock.withLock {
            listed.removeAll { $0.address == address }
            sourcesByList[address] = nil
            save()
        }
        try? FileManager.default.removeItem(at: file(address))
        changed()
    }

    /// Writes the lists; callers hold `lock`.
    func save() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(listed) { try? data.write(to: listsFile, options: .atomic) }
        if let data = try? JSONEncoder().encode(switches) { try? data.write(to: switchesFile, options: .atomic) }
        if let data = try? JSONEncoder().encode(offered) { try? data.write(to: offersFile, options: .atomic) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.savedNotification, object: nil) }
    }

    func changed() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changedNotification, object: nil) }
    }

    /// A list's name for rows: the one the viewer gave it, else what its address gives.
    public static func title(of list: NovelSourceList) -> String { list.name ?? title(of: list.address) }

    /// A list's name from its address: its file name, or its host.
    public static func title(of url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        if !name.isEmpty, name != "/", name.count <= 40 { return (url.host().map { $0 + " · " } ?? "") + name }
        return url.host() ?? url.absoluteString
    }

    /// The address a Legado import link carries (`legado://import/bookSource?src=…`, `yuedu://booksource/importonline?src=…`),
    /// or nil when `url` isn't one.
    public static func importAddress(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "legado" || scheme == "yuedu",
              let src = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "src" })?.value else { return nil }
        return URL(string: src)
    }
}
