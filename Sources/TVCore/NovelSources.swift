import Foundation

/// A subscribed Legado book source file: one address that lists many sources.
public struct NovelSourceList: Codable, Hashable, Sendable, Identifiable {
    public var address: URL
    public var count: Int
    public var updated: Date
    /// The viewer's name for it (#1099); nil shows `NovelSources.title(of:)` of the address.
    public var name: String? = nil
    public var id: URL { address }
}

/// The Legado book source lists the viewer subscribed to, their sources, and which sources are switched on.
/// A list is added like any subscription (Add Subscription detects it) and feeds the Novels section.
///
/// Each profile has its own (#7599): `shared` is the open profile's, and `open(root:)` moves it to another profile's
/// folder when the profile changes (`NovelProfileStorage`). The main profile's stay where they always were.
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
    /// Apart from `lock`: `save()` reads it while holding that one.
    private let rootLock = NSLock()
    private var openRoot: URL
    /// The open profile's book folder (`NovelProfileStorage.root`).
    public var root: URL { rootLock.withLock { openRoot } }
    /// Bumps when another profile's lists open (`open(root:)`), so a read or a download begun for the last profile never
    /// lands in this one. Read and written holding `lock`.
    private var generation = 0
    /// The generation whose saved lists are read (`hasLoaded`).
    private var loadedGeneration = -1
    private var listsFile: URL { root.appendingPathComponent("lists.json") }
    private var switchesFile: URL { root.appendingPathComponent("switches.json") }
    private var offersFile: URL { root.appendingPathComponent("offers.json") }
    private var folder: URL { root.appendingPathComponent("Lists", isDirectory: true) }
    func file(_ url: URL) -> URL { folder.appendingPathComponent(PluginChecksum.sha256(Data(url.absoluteString.utf8)) + ".json") }

    /// `root` is a profile's book folder (`NovelProfileStorage.root`), the main profile's by default; tests pass their own.
    init(root: URL = NovelLibrary.root) {
        openRoot = root
        let stored = Self.saved(in: root)
        listed = stored.lists; switches = stored.switches; offered = stored.offers
        loading = startLoading(stored.lists.map(\.address), root: root, generation: 0)
    }

    /// The lists, switches and offered lists a book folder holds, as `save()` wrote them.
    static func saved(in root: URL) -> (lists: [NovelSourceList], switches: [String: Bool], offers: [NovelSourceOffer]) {
        func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
            try? JSONDecoder().decode(type, from: Data(contentsOf: root.appendingPathComponent(name)))
        }
        return (read("lists.json", [NovelSourceList].self) ?? [], read("switches.json", [String: Bool].self) ?? [:],
                read("offers.json", [NovelSourceOffer].self) ?? [])
    }

    /// Reads the saved lists' sources of `root`. A complete list is 20 MB of JSON and takes a second or more to read on
    /// Apple TV, so the saved lists load off the main thread; views fill in on `changedNotification`, and lookups that
    /// need a source wait (`loaded()`).
    private func startLoading(_ addresses: [URL], root: URL, generation: Int) -> Task<Void, Never> {
        let folder = root.appendingPathComponent("Lists", isDirectory: true)
        let files = Dictionary(addresses.map { ($0, folder.appendingPathComponent(PluginChecksum.sha256(Data($0.absoluteString.utf8)) + ".json")) },
                               uniquingKeysWith: { first, _ in first })
        return Task.detached(priority: .userInitiated) { [weak self] in
            var read: [URL: [NovelSource]] = [:]
            for address in addresses {
                if Task.isCancelled { return }
                if let file = files[address], let data = try? Data(contentsOf: file) { read[address] = NovelSource.list(from: data) ?? [] }
            }
            guard let self else { return }
            let current: Bool = self.lock.withLock {
                // Another profile opened meanwhile: what was read is the last profile's.
                guard self.generation == generation else { return false }
                // A list added meanwhile is newer; a list removed meanwhile stays removed.
                for (address, sources) in read where self.sourcesByList[address] == nil && self.listed.contains(where: { $0.address == address }) {
                    self.sourcesByList[address] = sources
                }
                self.loadedGeneration = generation
                return true
            }
            if current, !read.isEmpty { self.changed() }
        }
    }

    private var loading: Task<Void, Never>?
    /// Returns once the saved lists are read.
    public func loaded() async { await lock.withLock({ loading })?.value }
    /// Whether the open profile's saved lists are read: until then a source missing from `all` may only not be read yet.
    public var hasLoaded: Bool { lock.withLock { loadedGeneration == generation } }

    /// Shows another profile's book source lists, their sources and switches from now on (#7599): what this one added
    /// stays in its own folder, so a list added in one profile is never listed in another. A read or a download still
    /// running for the last profile is dropped.
    public func open(root next: URL) {
        guard next.standardizedFileURL != root.standardizedFileURL else { return }
        let stored = Self.saved(in: next)
        switching.withLock { lock.withLock {
            rootLock.withLock { openRoot = next }
            generation += 1
            loading?.cancel()
            downloading?.cancel()
            downloading = nil
            lastDownload = .distantPast
            listed = stored.lists
            switches = stored.switches
            offered = stored.offers
            sourcesByList = [:]
            loading = startLoading(stored.lists.map(\.address), root: next, generation: generation)
        } }
        changed()
    }

    /// The open profile's lists' generation, for a task that runs long to compare later (`add(_:data:ifOpen:)`).
    var currentGeneration: Int { lock.withLock { generation } }

    /// Held while another profile opens, and while a list downloaded in the background is added (`add(_:data:ifOpen:)`),
    /// so a list never lands in a profile other than the one it was downloaded for. Taken before `lock`.
    private let switching = NSLock()

    /// Adds a list downloaded for the profile whose generation was `profile`, unless another profile opened since.
    /// Returns nil then, and throws as `add` does.
    @discardableResult
    func add(_ address: URL, data: Data, ifOpen profile: Int) throws -> NovelSourceList? {
        try switching.withLock {
            guard lock.withLock({ generation == profile }) else { return nil }
            return try add(address, data: data)
        }
    }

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
            let profile = generation
            let task = Task.detached(priority: .utility) { [weak self] in
                var tried = Set<URL>()
                while let self, let address = self.takeMissing(&tried, generation: profile) {
                    // A list removed while it downloaded stays removed.
                    guard let data = try? await Self.download(address), self.lists.contains(where: { $0.address == address }) else { continue }
                    // Another profile opened while it downloaded: the list was the last profile's (#7599).
                    _ = try? self.add(address, data: data, ifOpen: profile)
                }
            }
            downloading = task
            return task
        }
        await pass?.value
    }
    /// The next list to download in a pass; with none left, the pass ends.
    private func takeMissing(_ tried: inout Set<URL>, generation profile: Int) -> URL? {
        lock.withLock {
            // A pass begun for another profile ends without touching this one's.
            guard generation == profile, !Task.isCancelled else { return nil }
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
        guard let sources = NovelSource.list(from: data), !sources.isEmpty else {
            throw TVError.unsupported(L10n.text("This address is not a Legado book source list."))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file(address), options: .atomic)
        var list = NovelSourceList(address: address, count: sources.count, updated: Date(), name: Self.cleaned(name))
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
        let profile = currentGeneration
        for list in lists {
            if Task.isCancelled { break }
            guard SourceSync.fetchable(list.address) != nil, mode.isDue(fetched: list.updated) else { continue }
            do {
                let data = try await Self.download(list.address, http: http)
                try Task.checkCancellation()
                guard lists.contains(where: { $0.address == list.address && $0.updated == list.updated }) else { continue }
                // The lists are another profile's now (#7599): the rest of the pass was this one's.
                guard try add(list.address, data: data, ifOpen: profile) != nil else { break }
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
